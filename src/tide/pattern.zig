//! What a recurrence comes with where one step is not enough to say it:
//! several places in each week, the second Tuesday of every month, a list
//! of days. A pattern is data, declared before the tide is made as a
//! calendar is, so a schedule that follows one is as small as any other.
//!
//! In each round (a month, a week) every set of places is looked for anew.
//! One of plain places falls there at each of them, a place past a shorter
//! unit's end on that unit's last: the thirtieth of every month is the
//! twenty-eighth of February. One that names a cycle, as the fifth Friday,
//! is not in every round, and comes only in those it is in.

const std = @import("std");
const expect = @import("shakedown").expect;
const calendar = @import("calendar.zig");

const Calendar = calendar.Calendar;
const Want = calendar.Want;

pub const Pattern = union(enum) {
    places: Places,
    /// At each of these ticks, the earliest first, no two alike.
    ticks: []const u64,
};

/// Places looked for in every `n`-th round.
pub const Places = struct {
    /// The calendar they are of, by its place among the tide's.
    calendar: u8,
    of: calendar.Round,
    n: u64 = 1,
    /// Each comes once in a round, at the first tick where every want of it holds, one of no wants where the round
    /// begins; two at one tick come as one.
    sets: []const []const Want,
};

/// Whether a pattern can be followed: rounds its calendar has, a step above zero, places the calendar has, ticks in
/// order. `cal` is the calendar it names.
pub fn valid(p: Pattern, cal: ?*const Calendar) bool {
    switch (p) {
        .ticks => |ticks| {
            if (ticks.len == 0) return false;
            for (ticks[1..], ticks[0 .. ticks.len - 1]) |t, before| if (t <= before) return false;
            return true;
        },
        .places => |w| {
            const c = cal orelse return false;
            const has = switch (w.of) {
                .unit => |u| u < c.decl.units.len,
                .cycle => |j| j < c.decl.cycles.len,
            };
            if (!has or w.n == 0 or w.sets.len == 0) return false;
            for (w.sets) |set| for (set) |want| if (!c.has(want)) return false;
            return true;
        },
    }
}

/// The first tick at or after `tick` where the pattern comes, never before `first`, whose round is the one every `n`-th
/// is counted from; null where it comes no more. `cal` is the calendar it names.
pub fn next(p: Pattern, cal: ?*const Calendar, first: u64, tick: u64) ?u64 {
    const from = @max(first, tick);
    switch (p) {
        .ticks => |ticks| {
            const i = std.sort.partitionPoint(u64, ticks, from, isBefore);
            return if (i < ticks.len) ticks[i] else null;
        },
        .places => |w| {
            const c = cal.?;
            const at = nextOf(c, w, first +| c.decl.start, from +| c.decl.start) orelse return null;
            return std.math.sub(u64, at, c.decl.start) catch null;
        },
    }
}

fn isBefore(from: u64, tick: u64) bool {
    return tick < from;
}

// `next` in the calendar's own ticks.
fn nextOf(c: *const Calendar, w: Places, first: u64, from: u64) ?u64 {
    const anchor = c.roundOf(w.of, first);
    const last = from +| (comesRound(c, w) orelse std.math.maxInt(u64));
    var round = later(anchor, w.n, c.roundOf(w.of, from)) orelse return null;
    for (0..calendar.max_search) |_| {
        const begin = c.roundBegins(w.of, round) orelse return null;
        if (begin > last) return null;
        const end = c.roundBegins(w.of, std.math.add(u64, round, 1) catch return null) orelse return null;
        var found: ?u64 = null;
        // where the soonest of them comes after this round, and whether any is in it
        var ahead: ?u64 = null;
        var here = false;
        for (w.sets) |set| {
            const at = if (set.len == 0) begin else placed(c, w.of, round, set) orelse c.nextOf(begin, set) orelse continue;
            if (at >= end) {
                ahead = @min(ahead orelse at, at);
                continue;
            }
            here = true;
            if (at >= from) found = @min(found orelse at, at);
        }
        if (found) |at| return at;
        const following = std.math.add(u64, round, w.n) catch return null;
        round = if (here) following else later(following, w.n, c.roundOf(w.of, ahead orelse return null)) orelse return null;
    }
    return null;
}

// Where a set of places of finer units than the round's falls in it, a place past a shorter unit's end on its last;
// null for any other set, which is looked for.
fn placed(c: *const Calendar, of: calendar.Round, round: u64, set: []const Want) ?u64 {
    if (of != .unit) return null;
    var places: [calendar.max_units]u64 = @splat(0);
    for (set) |w| {
        if (w.what != .place or w.what.place >= of.unit) return null;
        places[w.what.place] = w.value;
    }
    return c.placed(of.unit, round, places, 0);
}

// The first of `anchor` and every `n`-th after it that is not before `round`; null past a u64.
fn later(anchor: u64, n: u64, round: u64) ?u64 {
    if (round <= anchor) return anchor;
    const over = (round - anchor) % n;
    return if (over == 0) round else std.math.add(u64, round, n - over) catch null;
}

/// How many ticks until the pattern comes as it did, each time that much later; null past a u64, and for a list of
/// ticks, which never does.
pub fn repeats(p: Pattern, cal: ?*const Calendar) ?u64 {
    return switch (p) {
        .ticks => null,
        .places => |w| comesRound(cal.?, w),
    };
}

fn comesRound(c: *const Calendar, w: Places) ?u64 {
    var ticks = c.repeats(if (w.of == .cycle) &.{.{ .what = .{ .cycle = w.of.cycle }, .value = 0 }} else &.{}) orelse return null;
    for (w.sets) |set| {
        const own = c.repeats(set) orelse return null;
        ticks = std.math.mul(u64, ticks, own / std.math.gcd(ticks, own)) catch return null;
    }
    // every `n`-th round is the same one again where as many rounds went by as `n` divides
    const rounds = c.roundOf(w.of, ticks);
    return std.math.mul(u64, ticks, w.n / std.math.gcd(w.n, rounds % w.n)) catch null;
}

// ---------------------------------------------------------------- tests

const gpa = std.testing.allocator;

// The day of `calendar.persona`'s year a slot is in, and the slot.
fn slot(day: u64, of: u64) u64 {
    return day * 4 + of;
}

test "several places in each week come in the order they fall, from the week they start in" {
    var c = try Calendar.init(gpa, calendar.persona);
    defer c.deinit(gpa);
    const tuesday_noon = [_]Want{ .{ .what = .{ .cycle = 0 }, .value = 1 }, .{ .what = .{ .place = 0 }, .value = 1 } };
    const friday = [_]Want{.{ .what = .{ .cycle = 0 }, .value = 4 }};
    const p: Pattern = .{ .places = .{ .calendar = 0, .of = .{ .cycle = 0 }, .sets = &.{ &friday, &tuesday_noon } } };
    try std.testing.expect(valid(p, &c));
    var at: u64 = 0;
    for ([_]u64{ slot(1, 1), slot(4, 0), slot(8, 1), slot(11, 0) }) |want| {
        at = next(p, &c, 0, at).?;
        try expect.equal(want, at);
        at += 1;
    }
    // one of no wants is where the week begins
    var whole = p;
    whole.places.sets = &.{&.{}};
    try expect.equal(@as(?u64, slot(7, 0)), next(whole, &c, 0, 1));
    // every other week, from a Wednesday: this week's Friday, and both of the week after next
    var other = p;
    other.places.n = 2;
    at = slot(2, 0);
    for ([_]u64{ slot(4, 0), slot(15, 1), slot(18, 0), slot(29, 1) }) |want| {
        at = next(other, &c, slot(2, 0), at).?;
        try expect.equal(want, at);
        at += 1;
    }
    // two weeks of every month's lengths, a year of them, seven years till the weekdays come round
    try expect.equal(@as(?u64, 365 * 7 * 2 * 4), repeats(other, &c));
}

test "the second Tuesday, the last Friday and a fifth one, month by month" {
    var c = try Calendar.init(gpa, calendar.persona);
    defer c.deinit(gpa);
    const Case = struct { day: u64, n: u64, last: bool, falls: [4]u64 };
    // the year begins on a Monday: February on a Thursday (day 31), March on a Thursday (59), April on a Sunday (90),
    // May on a Tuesday (120)
    for ([_]Case{
        .{ .day = 1, .n = 2, .last = false, .falls = .{ 8, 43, 71, 99 } },
        .{ .day = 4, .n = 1, .last = true, .falls = .{ 25, 53, 88, 116 } },
        // January has four Fridays, February four, March five, April four, May four, June five
        .{ .day = 4, .n = 5, .last = false, .falls = .{ 88, 179, 242, 333 } },
    }) |case| {
        const set = [_]Want{
            .{ .what = .{ .cycle = 0 }, .value = case.day },
            .{ .what = .{ .nth = .{ .cycle = 0, .of = 2, .last = case.last } }, .value = case.n },
            .{ .what = .{ .place = 0 }, .value = 3 },
        };
        const p: Pattern = .{ .places = .{ .calendar = 0, .of = .{ .unit = 2 }, .sets = &.{&set} } };
        try std.testing.expect(valid(p, &c));
        var at: u64 = 0;
        for (case.falls) |day| {
            at = next(p, &c, 0, at).?;
            try expect.equal(slot(day, 3), at);
            at += 1;
        }
    }
    // no month has a sixth, and it is known without going through the years
    const sixth = [_]Want{ .{ .what = .{ .cycle = 0 }, .value = 4 }, .{ .what = .{ .nth = .{ .cycle = 0, .of = 2 } }, .value = 6 } };
    try expect.equal(@as(?u64, null), next(.{ .places = .{ .calendar = 0, .of = .{ .unit = 2 }, .sets = &.{&sixth} } }, &c, 0, 0));
}

test "a place past a shorter month's end is its last, and two that fall together come as one" {
    var c = try Calendar.init(gpa, calendar.persona);
    defer c.deinit(gpa);
    const thirtieth = [_]Want{ .{ .what = .{ .place = 1 }, .value = 29 }, .{ .what = .{ .place = 0 }, .value = 2 } };
    const last = [_]Want{ .{ .what = .{ .place = 1 }, .value = 30 }, .{ .what = .{ .place = 0 }, .value = 2 } };
    const p: Pattern = .{ .places = .{ .calendar = 0, .of = .{ .unit = 2 }, .sets = &.{ &last, &thirtieth } } };
    var at: u64 = 0;
    // both of January, the twenty-eighth of February once, both of March, the thirtieth of April once
    for ([_]u64{ 29, 30, 58, 88, 89, 119 }) |day| {
        at = next(p, &c, 0, at).?;
        try expect.equal(slot(day, 2), at);
        at += 1;
    }
}

test "a list of ticks comes at each, and is over" {
    const p: Pattern = .{ .ticks = &.{ 3, 9, 10 } };
    try std.testing.expect(valid(p, null));
    try expect.equal(@as(?u64, 3), next(p, null, 0, 0));
    try expect.equal(@as(?u64, 9), next(p, null, 0, 4));
    try expect.equal(@as(?u64, 10), next(p, null, 0, 10));
    try expect.equal(@as(?u64, null), next(p, null, 0, 11));
    for ([_][]const u64{ &.{}, &.{ 3, 3 }, &.{ 4, 3 } }) |ticks| try std.testing.expect(!valid(.{ .ticks = ticks }, null));
}
