//! What is scheduled: instants and recurrences, and when each comes due.
//!
//! A recurrence is kept as its declaration and its next occurrence, and each
//! occurrence is worked out from the one before when it is needed, one at a
//! time: "every Sunday evening" for ever costs one slot. Every so many ticks
//! is plain arithmetic; every so many units of a calendar falls at the same
//! places in each unit, so "the first of every month" stays the first
//! however long the month, and a place past a shorter unit's end falls on
//! that unit's last. What one step does not say is a pattern's to say.

const std = @import("std");
const expect = @import("shakedown").expect;
const calendar = @import("calendar.zig");
const pattern = @import("pattern.zig");

const Calendar = calendar.Calendar;
const Pattern = pattern.Pattern;

/// What a recurrence does when a jump passes several of its occurrences.
pub const Policy = enum(u8) {
    /// Each comes due on its own, in order.
    each = 0,
    /// They come due as one, with how many it stands for.
    once = 1,
};

pub const Every = union(enum) {
    ticks: u64,
    /// Every `n` of a calendar's unit `unit`, at the places in it the first occurrence has.
    units: struct { calendar: u8, unit: u8, n: u64 },
    /// As one of the tide's patterns says, by its place among them.
    pattern: u16,
};

/// What a recurrence is worked out with: the calendar and the pattern it names, where it names one.
pub const With = struct { calendar: ?*const Calendar = null, pattern: ?*const Pattern = null };

/// One occurrence of a recurrence: its number, from 0, and its tick. A pattern's next is found from the tick, not the
/// number.
pub const Occurrence = struct { k: u64 = 0, at: u64 };

/// What is scheduled, and how far it is.
pub const What = union(enum) {
    instant: u64,
    recurrence: Course,

    /// When it next comes due.
    pub fn due(w: What) u64 {
        return switch (w) {
            .instant => |at| at,
            .recurrence => |c| c.next.at,
        };
    }
};

/// A recurrence under way.
pub const Course = struct {
    r: Recurrence,
    next: Occurrence,
    /// How many times it came due.
    made: u64 = 0,

    /// How many times it may still come due.
    pub fn left(c: Course) u64 {
        return if (c.r.times) |n| n -| c.made else std.math.maxInt(u64);
    }
};

/// Something that comes due again and again: when first, how often, how many
/// times and until when.
pub const Recurrence = struct {
    /// The tick of the first occurrence; a pattern's first is the first it has from here on.
    first: u64,
    every: Every,
    /// How many times it comes due in all; null for ever.
    times: ?u64 = null,
    /// The last tick it may come due at; null for no end.
    until: ?u64 = null,
    policy: Policy = .each,

    /// The first occurrence, null where there is none a clock counts, or none by its end.
    pub fn start(r: Recurrence, with: With) ?Occurrence {
        return r.numbered(0, with) orelse if (r.every == .pattern) r.sought(r.first, 0, with) else null;
    }

    /// The occurrence after `o`, null where there is none a clock counts, or none by its end.
    pub fn after(r: Recurrence, o: Occurrence, with: With) ?Occurrence {
        const k = std.math.add(u64, o.k, 1) catch return null;
        return if (r.every == .pattern) r.sought(o.at +| 1, k, with) else r.numbered(k, with);
    }

    /// Occurrence `k` of one whose occurrences are a step apart; null for a pattern's, and past what a clock counts
    /// or its end.
    pub fn numbered(r: Recurrence, k: u64, with: With) ?Occurrence {
        const at = switch (r.every) {
            .ticks => |p| std.math.add(u64, r.first, std.math.mul(u64, k, p) catch return null) catch return null,
            .units => |u| blk: {
                const c = with.calendar.?;
                const own = r.first +| c.decl.start;
                const m = c.momentOf(own);
                const count = std.math.add(u64, m.counts[u.unit], std.math.mul(u64, k, u.n) catch return null) catch return null;
                const into = own - (c.startOf(0, m.counts[0]) orelse return null);
                const tick = c.placed(u.unit, count, m.places, into) orelse return null;
                break :blk std.math.sub(u64, tick, c.decl.start) catch return null;
            },
            .pattern => return null,
        };
        return r.kept(k, at);
    }

    // The first of a pattern's from `tick` on, as occurrence `k`.
    fn sought(r: Recurrence, tick: u64, k: u64, with: With) ?Occurrence {
        return r.kept(k, pattern.next(with.pattern.?.*, with.calendar, r.first, tick) orelse return null);
    }

    fn kept(r: Recurrence, k: u64, at: u64) ?Occurrence {
        return if (at > @min(r.until orelse max_tick, max_tick)) null else .{ .k = k, .at = at };
    }

    /// How many occurrences a stretch of time passes, and the first after it.
    pub const Passed = struct { count: u64, next: ?Occurrence };

    /// The occurrences from `o` on that come at or before `tick`, `most` of them at the most, and the one after those.
    pub fn upTo(r: Recurrence, o: Occurrence, tick: u64, most: u64, with: With) Passed {
        const target: u64 = @min(tick, r.until orelse max_tick, max_tick);
        if (o.at > target or most == 0) return .{ .count = 0, .next = o };
        const count = switch (r.every) {
            .ticks => |p| (target - o.at) / p + 1,
            .units => |u| blk: {
                const c = with.calendar.?;
                const k = (c.moment(target).counts[u.unit] - c.moment(r.first).counts[u.unit]) / u.n;
                // the occurrence in `target`'s unit may fall after it
                const over = k > o.k and (if (r.numbered(k, with)) |n| n.at > target else true);
                break :blk k - @intFromBool(over) - o.k + 1;
            },
            .pattern => return r.counted(o, target, most, with),
        };
        const passed = @min(count, most);
        return .{ .count = passed, .next = r.numbered(std.math.add(u64, o.k, passed) catch return .{ .count = passed, .next = null }, with) };
    }

    // A pattern's, counted one by one until it comes round, and from there by whole rounds. The round is taken from the
    // second on: the first may be one that a save kept and the pattern has no more.
    fn counted(r: Recurrence, first: Occurrence, target: u64, most: u64, with: With) Passed {
        var round = pattern.repeats(with.pattern.?.*, with.calendar);
        var o = first;
        var count: u64 = 1;
        var second: ?u64 = null;
        while (true) {
            var next = r.after(o, with) orelse return .{ .count = count, .next = null };
            if (next.at > target or count == most) return .{ .count = count, .next = next };
            const since = second orelse next.at;
            second = since;
            if (round) |ticks| if (next.at - since >= ticks) {
                // `count` holds the first and one round
                const each = count - 1;
                const rounds = @min((target - next.at) / ticks, (most - count - 1) / each);
                next.at += rounds * ticks;
                next.k +|= rounds * each;
                count += rounds * each;
                round = null;
            };
            o = next;
            count += 1;
        }
    }
};

/// Whether a recurrence can run: a step that moves time, a unit its calendar has, a pattern that can be followed.
pub fn valid(r: Recurrence, with: With) bool {
    return switch (r.every) {
        .ticks => |p| p > 0,
        .units => |u| u.n > 0 and with.calendar != null and u.unit < with.calendar.?.decl.units.len,
        .pattern => with.pattern != null and pattern.valid(with.pattern.?.*, with.calendar),
    };
}

/// The furthest a clock counts: a clock fact is a riverrun int.
pub const max_tick: u64 = std.math.maxInt(i64);

/// Why tide takes no recurrence of a shape.
pub const Refused = error{
    /// A step that moves no time, a unit its calendar does not have, or a pattern that cannot be followed.
    NoStep,
    /// It is to come due no times.
    NoTimes,
    /// Its first occurrence is past what a clock counts.
    PastTheClock,
    /// Its pattern never comes: a sixth Friday of a month.
    NeverComes,
    /// It is to end before its first occurrence.
    EndsFirst,
};

/// A recurrence at its first occurrence, or why tide refuses it: the one rule `Tide.every` keeps and a story's checker
/// holds the story's schedules to, so a compiled story never asks for what the runtime refuses.
pub fn begin(r: Recurrence, with: With) Refused!Course {
    if (!valid(r, with)) return error.NoStep;
    if (r.times) |n| if (n == 0) return error.NoTimes;
    if (r.first > max_tick) return error.PastTheClock;
    var endless = r;
    endless.until = null;
    const next = endless.start(with) orelse return if (r.every == .pattern) error.NeverComes else error.PastTheClock;
    if (r.until) |last| if (next.at > last) return error.EndsFirst;
    return .{ .r = r, .next = next };
}

// ---------------------------------------------------------------- tests

const gpa = std.testing.allocator;

// How many of `r`, from its first on, come by `target`.
fn countOf(r: Recurrence, target: u64, with: With) u64 {
    return r.upTo(r.start(with).?, target, r.times orelse std.math.maxInt(u64), with).count;
}

test "every so many ticks, a number of times" {
    const r: Recurrence = .{ .first = 10, .every = .{ .ticks = 5 }, .times = 3 };
    try expect.equal(@as(u64, 20), r.numbered(2, .{}).?.at);
    try expect.equal(@as(u64, 3), countOf(r, 1000, .{}));
    try expect.equal(@as(u64, 2), countOf(r, 15, .{}));
    try expect.equal(@as(u64, 0), countOf(r, 9, .{}));
    try expect.equal(@as(u64, 25), r.upTo(.{ .k = 1, .at = 15 }, 20, 9, .{}).next.?.at);
}

test "none comes after the tick it ends at, and one that ends before it begins is refused" {
    const r: Recurrence = .{ .first = 10, .every = .{ .ticks = 5 }, .until = 20 };
    const all = r.upTo(r.start(.{}).?, 1000, 9, .{});
    try expect.equal(@as(u64, 3), all.count);
    try std.testing.expect(all.next == null);
    var sooner = r;
    sooner.until = 19;
    try expect.equal(@as(u64, 2), countOf(sooner, 1000, .{}));
    try std.testing.expect(sooner.after(.{ .k = 1, .at = 15 }, .{}) == null);
    // whichever is first, its end or its last time
    sooner.times = 1;
    try expect.equal(@as(u64, 1), countOf(sooner, 1000, .{}));
    sooner.until = 9;
    try expect.failure(error.EndsFirst, begin(sooner, .{}));
    // the last of each month, until a day before March's
    var c = try Calendar.init(gpa, calendar.persona);
    defer c.deinit(gpa);
    const months: Recurrence = .{ .first = 30 * 4, .every = .{ .units = .{ .calendar = 0, .unit = 2, .n = 1 } }, .until = 88 * 4 };
    const passed = months.upTo(months.start(.{ .calendar = &c }).?, max_tick, 9, .{ .calendar = &c });
    try expect.equal(@as(u64, 2), passed.count);
    try std.testing.expect(passed.next == null);
}

test "an occurrence in the last unit a count holds is past what a clock counts" {
    var c = try Calendar.init(gpa, calendar.persona);
    defer c.deinit(gpa);
    const last = std.math.maxInt(u64);
    const each: Recurrence = .{ .first = 0, .every = .{ .units = .{ .calendar = 0, .unit = 0, .n = 1 } } };
    try std.testing.expect(each.numbered(last, .{ .calendar = &c }) == null);
    const far: Recurrence = .{ .first = 0, .every = .{ .units = .{ .calendar = 0, .unit = 0, .n = last } } };
    try std.testing.expect(far.numbered(1, .{ .calendar = &c }) == null);
}

test "the same place in every month, however long the month" {
    var c = try Calendar.init(gpa, calendar.persona);
    defer c.deinit(gpa);
    const with: With = .{ .calendar = &c };
    // the thirty-first of January, in the evening: then the last of each month
    const r: Recurrence = .{ .first = 30 * 4 + 3, .every = .{ .units = .{ .calendar = 0, .unit = 2, .n = 1 } } };
    try expect.equal(@as(u64, 58 * 4 + 3), r.numbered(1, with).?.at);
    try expect.equal(@as(u64, 89 * 4 + 3), r.numbered(2, with).?.at);
    // three months on, the occurrence in April's last evening has come; the one in May has not
    try expect.equal(@as(u64, 4), countOf(r, 119 * 4 + 3, with));
    try expect.equal(@as(u64, 3), countOf(r, 119 * 4 + 2, with));
    // its noon stays noon, on the last day a shorter month has
    const noon: Recurrence = .{ .first = 30 * 4 + 1, .every = .{ .units = .{ .calendar = 0, .unit = 2, .n = 1 } } };
    try expect.equal(@as(u64, 58 * 4 + 1), noon.numbered(1, with).?.at);
}

test "the first of March every year is that, a leap day before it or not" {
    // March to December as one month; February has a day more every other year
    var c = try Calendar.init(gpa, .{ .name = "leaps", .units = &.{
        .{ .name = "day", .size = .{ .fixed = 1 } },
        .{ .name = "month", .size = .{ .cycle = &.{ 31, 28, 306, 31, 29, 306 } } },
        .{ .name = "year", .size = .{ .fixed = 3 } },
    } });
    defer c.deinit(gpa);
    const with: With = .{ .calendar = &c };
    const r: Recurrence = .{ .first = 59, .every = .{ .units = .{ .calendar = 0, .unit = 2, .n = 1 } } };
    try expect.equal(@as(u64, 365 + 60), r.numbered(1, with).?.at);
    try expect.equal(@as(u64, 731 + 59), r.numbered(2, with).?.at);
}

test "a pattern passed in one jump is counted as if it were passed one by one" {
    var c = try Calendar.init(gpa, calendar.persona);
    defer c.deinit(gpa);
    // the second Tuesday of every other month, and its last evening
    const tuesday = [_]calendar.Want{ .{ .what = .{ .cycle = 0 }, .value = 1 }, .{ .what = .{ .nth = .{ .cycle = 0, .of = 2 } }, .value = 2 } };
    const evening = [_]calendar.Want{ .{ .what = .{ .place = 1 }, .value = 30 }, .{ .what = .{ .place = 0 }, .value = 3 } };
    const p: Pattern = .{ .places = .{ .calendar = 0, .of = .{ .unit = 2 }, .n = 2, .sets = &.{ &tuesday, &evening } } };
    const with: With = .{ .calendar = &c, .pattern = &p };
    const r: Recurrence = .{ .first = 40, .every = .{ .pattern = 0 } };
    const first = r.start(with).?;
    // it comes round every seven years, with two in each of their forty-two months; a hundred years of it one by one
    var o = first;
    var n: u64 = 0;
    while (o.at <= 101 * 1460 + 700) : (n += 1) o = r.after(o, with).?;
    const passed = r.upTo(first, 101 * 1460 + 700, std.math.maxInt(u64), with);
    try expect.equal(n, passed.count);
    try expect.equal(o.at, passed.next.?.at);
    // one that ends there passes as many and has no other
    var ending = r;
    ending.until = 101 * 1460 + 700;
    const ended = ending.upTo(first, max_tick, std.math.maxInt(u64), with);
    try expect.equal(n, ended.count);
    try std.testing.expect(ended.next == null);
    // from a tick the pattern has not, as a save keeps one of a pattern changed since: that one, and those after it
    const kept: Occurrence = .{ .at = first.at - 1 };
    try expect.equal(n + 1, r.upTo(kept, 101 * 1460 + 700, std.math.maxInt(u64), with).count);
    // no more than are asked for, and as far as a clock counts at once
    try expect.equal(@as(u64, 500), r.upTo(first, max_tick, 500, with).count);
    try expect.equal(r.upTo(first, max_tick - 1460 * 7, std.math.maxInt(u64), with).count + 84, r.upTo(first, max_tick, std.math.maxInt(u64), with).count);
}
