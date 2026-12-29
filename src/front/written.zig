//! A calendar as its section is written: its units, cycles and time facts,
//! read from its parts' tags alone, and an instant's words read against
//! it. What a calendar declares, what tide's judges hold a tag to and what
//! the reader works out all start here, so the three agree.
//!
//!     == school (calendar)
//!       [clock turn] [scope time]
//!     = slot
//!       [size 1] [place slot] [names morning, noon, afternoon, evening]
//!     = day
//!       [size 4] [count day]
//!     = week
//!       [cycle day] [place weekday] [names monday, tuesday, wednesday, thursday, friday, saturday, sunday]
//!     = days_left
//!       [until day 34] [per day]
//!
//! An instant is words: a count (`day 34`) and places, each a place fact
//! and its value (`weekday sunday`) or a place's name alone where no other
//! place of the calendar takes it (`sunday evening`); and which of a
//! cycle's places in a longer unit, `second tuesday`, `last friday`.

const std = @import("std");
const expect = @import("shakedown").expect;
const riverrun = @import("riverrun-compiler");
const tide = @import("tide");

const ast = riverrun.syntax.ast;
const sym = riverrun.check.symbols;
const Want = tide.calendar.Want;

/// The kind of section a calendar is.
pub const kind = "calendar";

/// The place of a cycle that leaves units out, where it does not count: `{ weekday = outside }`.
pub const outside_name = "outside";

pub fn isCalendar(s: sym.Section) bool {
    return s.kind == .other and std.mem.eql(u8, s.kind.other, kind);
}

pub fn tagOf(tags: []const ast.Tag, key: []const u8) ?*const ast.Tag {
    for (tags) |*t| if (std.mem.eql(u8, t.key.text, key)) return t;
    return null;
}

/// A tag's one value; the checker holds a key to its count, so a missing one reads as empty.
pub fn only(t: *const ast.Tag) []const u8 {
    return if (t.values.len > 0) t.values[0] else "";
}

/// A whole number, its digits alone; null for anything else, and for one past a u64.
pub fn number(s: []const u8) ?u64 {
    for (s) |ch| if (!std.ascii.isDigit(ch)) return null;
    return std.fmt.parseInt(u64, s, 10) catch null;
}

/// What a calendar's part is, by its tags.
pub const What = enum {
    /// `size`: a unit, nested in the next.
    unit,
    /// `cycle`: a cycle round a unit.
    cycle,
    /// `until`, `since` or `drift`: a time fact the calendar keeps, named by the part.
    derived,
    other,
};

pub fn what(p: *const ast.Subsection) What {
    if (tagOf(p.tags, "size") != null) return .unit;
    if (tagOf(p.tags, "cycle") != null) return .cycle;
    if (tagOf(p.tags, "until") != null or tagOf(p.tags, "since") != null or tagOf(p.tags, "drift") != null) return .derived;
    return .other;
}

/// The names of a unit's or a cycle's places, its `names`; none where its places are numbers.
pub fn names(p: *const ast.Subsection) []const []const u8 {
    return if (tagOf(p.tags, "names")) |t| t.values else &.{};
}

/// How many places a cycle has: its `length`, else how many `names`; null for a length that is no number.
pub fn lengthOf(p: *const ast.Subsection) ?u64 {
    return if (tagOf(p.tags, "length")) |t| number(only(t)) else names(p).len;
}

// The place `v` names of a part that keeps one: one of its names, or `outside`, one past a cycle's last, where the
// cycle leaves units out.
fn placeNamed(p: *const ast.Subsection, v: []const u8) ?u64 {
    for (names(p), 0..) |n, k| if (std.mem.eql(u8, n, v)) return k;
    return if (tagOf(p.tags, "outside") != null and std.mem.eql(u8, v, outside_name)) lengthOf(p) else null;
}

/// The calendar's `n`th part of a kind, `.unit` or `.cycle`, as tide numbers units and cycles.
pub fn nth(s: *const ast.Section, of: What, n: usize) ?*const ast.Subsection {
    var i: usize = 0;
    for (s.subsections) |*p| if (what(p) == of) {
        if (i == n) return p;
        i += 1;
    };
    return null;
}

/// The number of the unit or cycle called `name`, as tide numbers them.
pub fn numbered(s: *const ast.Section, of: What, name: []const u8) ?u8 {
    var i: u8 = 0;
    for (s.subsections) |*p| if (what(p) == of) {
        if (std.mem.eql(u8, p.name.text, name)) return i;
        if (i == std.math.maxInt(u8)) return null;
        i += 1;
    };
    return null;
}

/// A time a calendar's words name.
pub const Instant = struct {
    /// The unit counted, and its count, the instant is at or after: `day 34`.
    count: ?struct { unit: u8, n: u64 } = null,
    /// The places that must hold, as `Calendar.next` takes them.
    wants: [tide.calendar.max_units + tide.calendar.max_cycles + 1]Want = undefined,
    len: usize = 0,

    pub fn places(i: *const Instant) []const Want {
        return i.wants[0..i.len];
    }

    /// One place more; there is room for each unit's, each cycle's and one that counts a cycle's.
    pub fn add(i: *Instant, w: Want) void {
        i.wants[i.len] = w;
        i.len += 1;
    }
};

/// What an instant's words are against a calendar: the instant, or what does not fit, for a writer.
pub const Read = union(enum) { instant: Instant, problem: []const u8 };

/// Which of a cycle's places in a longer unit a word means: `second tuesday`, `last friday`.
const ordinals = [_]struct { []const u8, u64, bool }{
    .{ "first", 1, false }, .{ "second", 2, false }, .{ "third", 3, false }, .{ "fourth", 4, false }, .{ "fifth", 5, false }, .{ "last", 1, true },
};

/// What a schedule's `every` names, where it has one.
pub fn everyOf(tags: []const ast.Tag) ?[]const u8 {
    return if (tagOf(tags, "every")) |t| only(t) else null;
}

/// An instant's words, one tag value split at its spaces, read against the calendar section `s`. `round` is the unit or
/// the cycle the schedule comes `every` of, which `second tuesday` is counted in where the words name no unit of its
/// own.
pub fn instant(a: std.mem.Allocator, s: *const ast.Section, value: []const u8, round: ?[]const u8) error{OutOfMemory}!Read {
    var words: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, value, ' ');
    while (it.next()) |w| try words.append(a, w);
    var out: Instant = .{};
    var ordinal: ?struct { word: []const u8, n: u64, last: bool } = null;
    // the cycle's place it counts, once that is read
    var counts: ?struct { cycle: u8, word: []const u8 } = null;
    var i: usize = 0;
    while (i < words.items.len) : (i += 1) {
        const w = words.items[i];
        const next: ?[]const u8 = if (i + 1 < words.items.len) words.items[i + 1] else null;
        if (counted(s, w)) |unit| {
            const n = number(next orelse "") orelse return problem(a, "`{s}` takes its count: `{s} 34`", .{ w, w });
            if (out.count != null) return problem(a, "a time has one count, and `{s}` is a second", .{w});
            out.count = .{ .unit = unit, .n = n };
            i += 1;
            continue;
        }
        // a place called so is that place
        if (ordinal == null and placed(s, w) == null and !isPlace(s, w)) {
            for (ordinals) |o| if (std.mem.eql(u8, o[0], w)) {
                ordinal = .{ .word = w, .n = o[1], .last = o[2] };
            };
            if (ordinal != null) continue;
        }
        const want = if (placed(s, w)) |at| blk: {
            i += 1;
            break :blk try valueOf(a, s, at, w, next orelse "");
        } else try named(a, s, w);
        switch (want) {
            .problem => |p| return .{ .problem = p },
            .want => |found| {
                const part = partOf(s, found.what);
                for (out.places()) |had| if (std.meta.eql(had.what, found.what)) return problem(a, "`{s}` is given twice", .{only(tagOf(part.tags, "place").?)});
                out.add(found);
                const o = ordinal orelse continue;
                if (counts != null) continue;
                if (found.what != .cycle or found.value == lengthOf(part)) return problem(a, "`{s}` counts a cycle's places, as `{s} sunday` does: `{s}` is not one", .{ o.word, o.word, w });
                counts = .{ .cycle = found.what.cycle, .word = words.items[i] };
            },
        }
    }
    const o = ordinal orelse return .{ .instant = out };
    const of = counts orelse return problem(a, "`{s}` counts the place after it, and there is none", .{o.word});
    const within = unitOf(s, of.cycle, out.places(), round) orelse return problem(a, "`{s} {s}` of what? Name a longer unit's place beside it, or come `every` one", .{ o.word, of.word });
    out.add(.{ .what = .{ .nth = .{ .cycle = of.cycle, .of = within, .last = o.last } }, .value = o.n });
    return .{ .instant = out };
}

// The unit a cycle's places are counted in: the finest longer than the cycle's own that the words name a place of, else
// the one the schedule comes every of.
fn unitOf(s: *const ast.Section, cycle: u8, wants: []const Want, round: ?[]const u8) ?u8 {
    const over = numbered(s, .unit, only(tagOf(nth(s, .cycle, cycle).?.tags, "cycle").?)) orelse return null;
    var found: ?u8 = null;
    for (wants) |w| if (w.what == .place and w.what.place > over) {
        found = @min(found orelse w.what.place, w.what.place);
    };
    if (found) |u| return u;
    const u = numbered(s, .unit, round orelse return null) orelse return null;
    return if (u > over) u else null;
}

// Whether any place of the calendar is called `w`.
fn isPlace(s: *const ast.Section, w: []const u8) bool {
    for (s.subsections) |*p| if (placeOfPart(s, p) != null and placeNamed(p, w) != null) return true;
    return false;
}

/// One value of a cycle's `outside`, read: a time by the places of the cycle's unit, `over`, or coarser ones, and by
/// nothing else.
pub fn outside(a: std.mem.Allocator, s: *const ast.Section, over: u8, value: []const u8) error{OutOfMemory}!Read {
    const read = try instant(a, s, value, null);
    if (read == .problem) return read;
    var fits = read.instant.count == null and read.instant.len > 0;
    for (read.instant.places()) |w| fits = fits and w.what == .place and w.what.place >= over;
    if (fits) return read;
    return problem(a, "what a cycle leaves out is said by places of the unit it goes round or a coarser one: `{s}` is not", .{value});
}

fn problem(a: std.mem.Allocator, comptime fmt: []const u8, args: anytype) error{OutOfMemory}!Read {
    return .{ .problem = try a.print(fmt, args) };
}

/// A place of the calendar: a unit's in the next, or a cycle's.
const Place = @FieldType(Want, "what");

// The unit whose count fact is `name`.
fn counted(s: *const ast.Section, name: []const u8) ?u8 {
    for (0..tide.calendar.max_units) |u| {
        const p = nth(s, .unit, u) orelse return null;
        if (tagOf(p.tags, "count")) |t| if (std.mem.eql(u8, only(t), name)) return @intCast(u); // safe: below max_units
    }
    return null;
}

// The place whose fact is `name`.
fn placed(s: *const ast.Section, name: []const u8) ?Place {
    for (0..tide.calendar.max_units) |u| {
        const p = nth(s, .unit, u) orelse break;
        if (tagOf(p.tags, "place")) |t| if (std.mem.eql(u8, only(t), name)) return .{ .place = @intCast(u) }; // safe: below max_units
    }
    for (0..tide.calendar.max_cycles) |j| {
        const p = nth(s, .cycle, j) orelse break;
        if (tagOf(p.tags, "place")) |t| if (std.mem.eql(u8, only(t), name)) return .{ .cycle = @intCast(j) }; // safe: below max_cycles
    }
    return null;
}

/// The part a place is.
pub fn partOf(s: *const ast.Section, at: Place) *const ast.Subsection {
    return switch (at) {
        .place => |u| nth(s, .unit, u).?,
        .cycle => |j| nth(s, .cycle, j).?,
        .nth => |n| nth(s, .cycle, n.cycle).?,
    };
}

const Found = union(enum) { want: Want, problem: []const u8 };

// `weekday sunday`, or `date 5` where the places are numbers.
fn valueOf(a: std.mem.Allocator, s: *const ast.Section, at: Place, fact: []const u8, v: []const u8) error{OutOfMemory}!Found {
    const list = names(partOf(s, at));
    if (placeNamed(partOf(s, at), v)) |k| return .{ .want = .{ .what = at, .value = k } };
    if (list.len == 0) {
        const n = number(v) orelse return .{ .problem = try a.print("`{s}` takes a number: `{s}` is not one", .{ fact, v }) };
        return .{ .want = .{ .what = at, .value = n } };
    }
    return .{ .problem = try a.print("`{s}` is one of {s}: `{s}` is not one", .{ fact, try std.mem.join(a, ", ", list), v }) };
}

// A place's name alone, `sunday`, where it is the name of one place of the calendar.
fn named(a: std.mem.Allocator, s: *const ast.Section, w: []const u8) error{OutOfMemory}!Found {
    var found: ?Want = null;
    var first: []const u8 = "";
    for (s.subsections) |*p| {
        const at = placeOfPart(s, p) orelse continue;
        if (placeNamed(p, w)) |k| {
            const fact = only(tagOf(p.tags, "place").?);
            if (found != null) return .{ .problem = try a.print("`{s}` is a place of `{s}` and of `{s}`: say which, `{s} {s}`", .{ w, first, fact, first, w }) };
            found = .{ .what = at, .value = k };
            first = fact;
        }
    }
    if (found) |f| return .{ .want = f };
    return .{ .problem = try a.print("`{s}` is not a place or a count of `{s}`", .{ w, s.name.text }) };
}

// The place a part holds, where it is a unit or a cycle with a place fact: the part itself, by its place among
// the parts of its kind, never by its name, which another part may share.
fn placeOfPart(s: *const ast.Section, p: *const ast.Subsection) ?Place {
    if (tagOf(p.tags, "place") == null) return null;
    return switch (what(p)) {
        .unit => .{ .place = numberOf(s, .unit, p) orelse return null },
        .cycle => .{ .cycle = numberOf(s, .cycle, p) orelse return null },
        else => null,
    };
}

// The number of the unit or cycle `p` among the calendar's parts of its kind, as `nth` counts them; null for one past
// what a calendar holds, which the reader refuses.
fn numberOf(s: *const ast.Section, of: What, p: *const ast.Subsection) ?u8 {
    const most: u8 = if (of == .unit) tide.calendar.max_units else tide.calendar.max_cycles;
    var i: u8 = 0;
    for (s.subsections) |*q| if (what(q) == of) {
        if (i == most) return null;
        if (q == p) return i;
        i += 1;
    };
    return null;
}

/// The calendar a schedule's tags mean, by its section's number in `sections`: the one `calendar` names, else the
/// one whose places or counts its `at` or its `until` names, else the only one. Null where that is none or more than
/// one, which `which` says.
pub fn calendarFor(sections: []const sym.Section, tags: []const ast.Tag) ?usize {
    return switch (which(sections, tags)) {
        .one => |i| i,
        else => null,
    };
}

pub const Which = union(enum) { one: usize, named_none, none, several, unsaid };

/// Why a schedule has the calendar it has, or has none.
pub fn which(sections: []const sym.Section, tags: []const ast.Tag) Which {
    if (tagOf(tags, "calendar")) |t| {
        for (sections, 0..) |s, i| if (isCalendar(s) and std.mem.eql(u8, s.name, only(t))) return .{ .one = i };
        return .named_none;
    }
    var found: ?usize = null;
    var count: usize = 0;
    for (sections, 0..) |s, i| if (isCalendar(s)) {
        count += 1;
        const at = if (tagOf(tags, "at")) |t| mentions(s.node, t.values) else false;
        const until = if (tagOf(tags, "until")) |t| mentions(s.node, t.values) else false;
        if (!at and !until) continue;
        if (found != null) return .several;
        found = i;
    };
    if (found) |f| return .{ .one = f };
    if (count == 0) return .none;
    if (count > 1) return .unsaid;
    for (sections, 0..) |s, i| if (isCalendar(s)) return .{ .one = i };
    unreachable; // unreachable: one calendar was counted
}

// Whether the words name any place or count of the calendar.
fn mentions(s: *const ast.Section, values: []const []const u8) bool {
    for (values) |v| {
        var it = std.mem.tokenizeScalar(u8, v, ' ');
        while (it.next()) |w| {
            if (counted(s, w) != null or placed(s, w) != null or isPlace(s, w)) return true;
        }
    }
    return false;
}

test "an instant's words: counts, places by fact and by name" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const unit = [_]ast.Tag{
        .{ .span = .none, .key = .{ .text = "size", .span = .none }, .values = &.{"1"} },
        .{ .span = .none, .key = .{ .text = "place", .span = .none }, .values = &.{"slot"} },
        .{ .span = .none, .key = .{ .text = "names", .span = .none }, .values = &.{ "morning", "evening" } },
    };
    const day = [_]ast.Tag{ .{ .span = .none, .key = .{ .text = "size", .span = .none }, .values = &.{"2"} }, .{ .span = .none, .key = .{ .text = "count", .span = .none }, .values = &.{"day"} } };
    const parts = [_]ast.Subsection{
        .{ .span = .none, .name = .{ .text = "slot", .span = .none }, .when = null, .tags = &unit, .body = &.{} },
        .{ .span = .none, .name = .{ .text = "day", .span = .none }, .when = null, .tags = &day, .body = &.{} },
    };
    const s: ast.Section = .{ .span = .none, .name = .{ .text = "school", .span = .none }, .kind = .scene, .tags = &.{}, .body = &.{}, .subsections = &parts };
    const read = try instant(a, &s, "day 3 evening", null);
    try expect.equal(@as(u64, 3), read.instant.count.?.n);
    try expect.equal(@as(u64, 1), read.instant.places()[0].value);
    try expect.equal(@as(u64, 0), (try instant(a, &s, "slot morning day 1", null)).instant.places()[0].value);
    try std.testing.expectEqualStrings("`slot` is one of morning, evening: `noon` is not one", (try instant(a, &s, "slot noon", null)).problem);
    try std.testing.expectEqualStrings("`dawn` is not a place or a count of `school`", (try instant(a, &s, "dawn", null)).problem);
    try std.testing.expectEqualStrings("`day` takes its count: `day 34`", (try instant(a, &s, "day", null)).problem);
    try std.testing.expectEqualStrings("`slot` is given twice", (try instant(a, &s, "evening slot evening", null)).problem);
}
