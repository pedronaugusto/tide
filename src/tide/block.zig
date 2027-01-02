//! tide's block in a compiled story: what the story declares of its time,
//! as tide's compile pass wrote it beside riverrun's graph. Clocks,
//! calendars, derived facts and schedules, every instant already worked out
//! from the calendar, so loading is a translation and no calendar is read
//! twice. Facts and sections are the compiled story's ids; names stay the
//! story's, read from it.
//!
//! Little-endian, in this order: the clocks, the calendars with their units
//! and cycles, the derived facts, the schedules. Each list is a count and its
//! records. A reader never trusts the bytes: every count is bounded, every
//! tag known, and the block must end where its last record does.

const std = @import("std");
const expect = @import("shakedown").expect;
const calendar = @import("calendar.zig");
const schedule = @import("schedule.zig");
const pattern = @import("pattern.zig");
const aegis = @import("aegis");
const saved = @import("riverrun").saved;
const Reader = saved.Reader;
const Writer = saved.Writer;

/// The block's name in a compiled story.
pub const name = "tide";
/// Bumped when a record changes; a reader refuses another.
pub const version: u32 = 2;

/// A fact or section that is not there.
pub const none16: u16 = 0xFFFF;

pub const max_clocks = 32;
pub const max_calendars = 16;
pub const max_derived = 256;
pub const max_schedules = 1 << 16;
/// As a calendar holds them: a calendar that holds together is written and read whole.
pub const max_sizes = calendar.max_sizes;
/// The most sets of places, or of ticks, in one list: what a cycle leaves out, the times of one schedule.
pub const max_sets = 64;
/// The most places in one set.
pub const max_wants = 32;

pub const Error = error{
    /// The bytes are not a block this reader wrote: cut short, too long, a count past its bound, an unknown tag.
    Malformed,
    OutOfMemory,
};

pub const Plan = struct {
    /// Each clock's `(clock)` fact; the fact's name is the clock's.
    clocks: []const u16,
    calendars: []const Cal,
    derived: []const Derived,
    schedules: []const Schedule,
};

pub const Cal = struct {
    /// The `(calendar)` section; its name is the calendar's.
    section: u32,
    clock: u8,
    start: u64,
    units: []const Unit,
    cycles: []const Cycle,
};

pub const Size = union(enum) { fixed: u64, cycle: []const u32 };

pub const Unit = struct {
    /// The part's name, which names the unit.
    name: []const u8,
    size: Size,
    /// The `one of` fact that holds its place in the next unit, whose values name the places.
    place: u16 = none16,
    /// The int fact that counts it since the calendar's zero.
    count: u16 = none16,
};

pub const Cycle = struct {
    name: []const u8,
    unit: u8,
    length: u32,
    offset: u32,
    place: u16 = none16,
    /// The units it does not count, as `calendar.Cycle.outside`. Where there are any, its place's values are one more
    /// than its length.
    outside: []const []const calendar.Want = &.{},
};

pub const Per = union(enum) { ticks: u64, unit: struct { calendar: u8, unit: u8 } };

pub const Derived = struct {
    fact: u16,
    what: union(enum) {
        until: struct { clock: u8, at: u64, per: Per },
        since: struct { clock: u8, at: u64, per: Per },
        drift: struct { a: u8, b: u8, per: u64 },
    },
};

/// How a schedule comes again: as `schedule.Every`, a pattern written out.
pub const Every = union(enum) {
    ticks: u64,
    units: struct { calendar: u8, unit: u8, n: u64 },
    /// It is known by the schedule's section.
    pattern: pattern.Pattern,
};

pub const Schedule = struct {
    /// The section that carries it, which is the key it comes due with.
    section: u32,
    clock: u8,
    first: u64,
    /// Null for one instant.
    every: ?Every = null,
    times: ?u64 = null,
    until: ?u64 = null,
    policy: schedule.Policy = .each,
};

// ---------------------------------------------------------------- writing

/// The block's bytes, on `gpa`, owned by the caller.
pub fn write(gpa: std.mem.Allocator, p: Plan) error{OutOfMemory}![]u8 {
    aegis.assert.invariant(p.clocks.len <= max_clocks, "a plan holds at most max_clocks clocks, as the compiler builds it");
    aegis.assert.invariant(p.calendars.len <= max_calendars, "a plan holds at most max_calendars calendars, as the compiler builds it");
    aegis.assert.invariant(p.derived.len <= max_derived, "a plan holds at most max_derived derived facts, as the compiler builds it");
    aegis.assert.invariant(p.schedules.len <= max_schedules, "a plan holds at most max_schedules schedules, as the compiler builds it");
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    writePlan(.{ .out = &out.writer }, p) catch |err| switch (err) {
        error.WriteFailed => return error.OutOfMemory,
    };
    return out.toOwnedSlice();
}

fn writePlan(w: Writer, p: Plan) std.Io.Writer.Error!void {
    try w.count(u8, p.clocks.len);
    for (p.clocks) |c| try w.int(u16, c);
    try w.count(u8, p.calendars.len);
    for (p.calendars) |c| try writeCal(w, c);
    try w.count(u16, p.derived.len);
    for (p.derived) |d| try writeDerived(w, d);
    try w.count(u32, p.schedules.len);
    for (p.schedules) |s| try writeSched(w, s);
}

fn writeCal(w: Writer, c: Cal) std.Io.Writer.Error!void {
    try w.int(u32, c.section);
    try w.int(u8, c.clock);
    try w.int(u64, c.start);
    aegis.assert.invariant(c.units.len <= calendar.max_units, "a calendar holds at most max_units units");
    aegis.assert.invariant(c.cycles.len <= calendar.max_cycles, "a calendar holds at most max_cycles cycles");
    try w.count(u8, c.units.len);
    for (c.units) |u| {
        try w.text(u16, u.name);
        switch (u.size) {
            .fixed => |s| {
                try w.int(u8, 0);
                try w.int(u64, s);
            },
            .cycle => |sizes| {
                try w.int(u8, 1);
                aegis.assert.invariant(sizes.len <= max_sizes, "a cycle holds at most max_sizes sizes");
                try w.count(u16, sizes.len);
                for (sizes) |s| try w.int(u32, s);
            },
        }
        try w.int(u16, u.place);
        try w.int(u16, u.count);
    }
    try w.count(u8, c.cycles.len);
    for (c.cycles) |y| {
        try w.text(u16, y.name);
        try w.int(u8, y.unit);
        try w.int(u32, y.length);
        try w.int(u32, y.offset);
        try w.int(u16, y.place);
        try writeSets(w, y.outside);
    }
}

fn writeSets(w: Writer, list: []const []const calendar.Want) std.Io.Writer.Error!void {
    aegis.assert.invariant(list.len <= max_sets, "a list holds at most max_sets sets of places, as the compiler builds it");
    try w.count(u8, list.len);
    for (list) |wants| {
        aegis.assert.invariant(wants.len <= max_wants, "a set holds at most max_wants places, as the compiler builds it");
        try w.count(u8, wants.len);
        for (wants) |want| {
            switch (want.what) {
                .place => |u| {
                    try w.int(u8, 0);
                    try w.int(u8, u);
                },
                .cycle => |j| {
                    try w.int(u8, 1);
                    try w.int(u8, j);
                },
                .nth => |n| {
                    try w.int(u8, 2);
                    try w.int(u8, n.cycle);
                    try w.int(u8, n.of);
                    try w.int(u8, @intFromBool(n.last));
                },
            }
            try w.int(u64, want.value);
        }
    }
}

fn writeFollowed(w: Writer, p: pattern.Pattern) std.Io.Writer.Error!void {
    switch (p) {
        .places => |x| {
            try w.int(u8, 0);
            try w.int(u8, x.calendar);
            switch (x.of) {
                .unit => |u| {
                    try w.int(u8, 0);
                    try w.int(u8, u);
                },
                .cycle => |j| {
                    try w.int(u8, 1);
                    try w.int(u8, j);
                },
            }
            try w.int(u64, x.n);
            try writeSets(w, x.sets);
        },
        .ticks => |ticks| {
            try w.int(u8, 1);
            aegis.assert.invariant(ticks.len <= max_sets, "a list holds at most max_sets ticks, as the compiler builds it");
            try w.count(u8, ticks.len);
            for (ticks) |t| try w.int(u64, t);
        },
    }
}

fn writePer(w: Writer, p: Per) std.Io.Writer.Error!void {
    switch (p) {
        .ticks => |t| {
            try w.int(u8, 0);
            try w.int(u64, t);
        },
        .unit => |u| {
            try w.int(u8, 1);
            try w.int(u8, u.calendar);
            try w.int(u8, u.unit);
        },
    }
}

fn writeDerived(w: Writer, d: Derived) std.Io.Writer.Error!void {
    try w.int(u16, d.fact);
    switch (d.what) {
        inline .until, .since => |m, tag| {
            try w.int(u8, if (tag == .until) 0 else 1);
            try w.int(u8, m.clock);
            try w.int(u64, m.at);
            try writePer(w, m.per);
        },
        .drift => |m| {
            try w.int(u8, 2);
            try w.int(u8, m.a);
            try w.int(u8, m.b);
            try w.int(u64, m.per);
        },
    }
}

fn writeSched(w: Writer, s: Schedule) std.Io.Writer.Error!void {
    try w.int(u32, s.section);
    try w.int(u8, s.clock);
    try w.int(u64, s.first);
    if (s.every) |e| switch (e) {
        .ticks => |t| {
            try w.int(u8, 1);
            try w.int(u64, t);
        },
        .units => |u| {
            try w.int(u8, 2);
            try w.int(u8, u.calendar);
            try w.int(u8, u.unit);
            try w.int(u64, u.n);
        },
        .pattern => |p| {
            try w.int(u8, 3);
            try writeFollowed(w, p);
        },
    } else try w.int(u8, 0);
    for ([_]?u64{ s.times, s.until }) |end| {
        try w.int(u8, @intFromBool(end != null));
        try w.int(u64, end orelse 0);
    }
    try w.int(u8, @backingInt(s.policy));
}

// ---------------------------------------------------------------- reading

const ReadError = Error || Reader.Error;

// The fewest bytes each record takes, so a count no bytes could hold is refused before anything is made for it.
const calendar_bytes = 15;
const unit_bytes = 9;
const cycle_bytes = 14;
const want_bytes = 10;
const derived_bytes = 13;
const schedule_bytes = 33;

/// The plan in `bytes`, its lists on `arena`; names point into `bytes`, which must outlive it.
pub fn read(arena: std.mem.Allocator, bytes: []const u8) Error!Plan {
    var r: Reader = .{ .bytes = bytes };
    return readPlan(&r, arena) catch |err| switch (err) {
        error.TooShort, error.TooMany => error.Malformed,
        else => |e| e,
    };
}

fn readPlan(r: *Reader, arena: std.mem.Allocator) ReadError!Plan {
    const clocks = try arena.alloc(u16, try r.count(u8, max_clocks, 2));
    for (clocks) |*c| c.* = try r.int(u16);
    const cals = try arena.alloc(Cal, try r.count(u8, max_calendars, calendar_bytes));
    for (cals) |*c| c.* = try readCal(r, arena);
    const derived = try arena.alloc(Derived, try r.count(u16, max_derived, derived_bytes));
    for (derived) |*d| d.* = try readDerived(r);
    const scheds = try arena.alloc(Schedule, try r.count(u32, max_schedules, schedule_bytes));
    for (scheds) |*s| s.* = try readSched(r, arena);
    if (r.left() != 0) return error.Malformed;
    return .{ .clocks = clocks, .calendars = cals, .derived = derived, .schedules = scheds };
}

fn readCal(r: *Reader, arena: std.mem.Allocator) ReadError!Cal {
    var c: Cal = .{ .section = try r.int(u32), .clock = try r.int(u8), .start = try r.int(u64), .units = &.{}, .cycles = &.{} };
    const units = try arena.alloc(Unit, try r.count(u8, calendar.max_units, unit_bytes));
    for (units) |*u| {
        u.* = .{ .name = try r.text(u16, std.math.maxInt(u16)), .size = .{ .fixed = 0 } };
        u.size = switch (try r.int(u8)) {
            0 => .{ .fixed = try r.int(u64) },
            1 => blk: {
                const sizes = try arena.alloc(u32, try r.count(u16, max_sizes, 4));
                for (sizes) |*s| s.* = try r.int(u32);
                break :blk .{ .cycle = sizes };
            },
            else => return error.Malformed,
        };
        u.place = try r.int(u16);
        u.count = try r.int(u16);
    }
    const cycles = try arena.alloc(Cycle, try r.count(u8, calendar.max_cycles, cycle_bytes));
    for (cycles) |*y| y.* = .{ .name = try r.text(u16, std.math.maxInt(u16)), .unit = try r.int(u8), .length = try r.int(u32), .offset = try r.int(u32), .place = try r.int(u16), .outside = try readSets(r, arena) };
    c.units = units;
    c.cycles = cycles;
    return c;
}

fn readBoolean(r: *Reader) ReadError!bool {
    return switch (try r.int(u8)) {
        0 => false,
        1 => true,
        else => error.Malformed,
    };
}

fn readFollowed(r: *Reader, arena: std.mem.Allocator) ReadError!pattern.Pattern {
    switch (try r.int(u8)) {
        0 => {
            const id = try r.int(u8);
            const of: calendar.Round = switch (try r.int(u8)) {
                0 => .{ .unit = try r.int(u8) },
                1 => .{ .cycle = try r.int(u8) },
                else => return error.Malformed,
            };
            return .{ .places = .{ .calendar = id, .of = of, .n = try r.int(u64), .sets = try readSets(r, arena) } };
        },
        1 => {
            const ticks = try arena.alloc(u64, try r.count(u8, max_sets, 8));
            for (ticks) |*t| t.* = try r.int(u64);
            return .{ .ticks = ticks };
        },
        else => return error.Malformed,
    }
}

fn readSets(r: *Reader, arena: std.mem.Allocator) ReadError![]const []const calendar.Want {
    const list = try arena.alloc([]const calendar.Want, try r.count(u8, max_sets, 1));
    for (list) |*set| {
        const wants = try arena.alloc(calendar.Want, try r.count(u8, max_wants, want_bytes));
        for (wants) |*want| want.* = .{ .what = switch (try r.int(u8)) {
            0 => .{ .place = try r.int(u8) },
            1 => .{ .cycle = try r.int(u8) },
            2 => .{ .nth = .{ .cycle = try r.int(u8), .of = try r.int(u8), .last = try readBoolean(r) } },
            else => return error.Malformed,
        }, .value = try r.int(u64) };
        set.* = wants;
    }
    return list;
}

fn readPer(r: *Reader) ReadError!Per {
    return switch (try r.int(u8)) {
        0 => .{ .ticks = try r.int(u64) },
        1 => .{ .unit = .{ .calendar = try r.int(u8), .unit = try r.int(u8) } },
        else => error.Malformed,
    };
}

fn readDerived(r: *Reader) ReadError!Derived {
    const fact = try r.int(u16);
    return switch (try r.int(u8)) {
        0 => .{ .fact = fact, .what = .{ .until = .{ .clock = try r.int(u8), .at = try r.int(u64), .per = try readPer(r) } } },
        1 => .{ .fact = fact, .what = .{ .since = .{ .clock = try r.int(u8), .at = try r.int(u64), .per = try readPer(r) } } },
        2 => .{ .fact = fact, .what = .{ .drift = .{ .a = try r.int(u8), .b = try r.int(u8), .per = try r.int(u64) } } },
        else => error.Malformed,
    };
}

fn readSched(r: *Reader, arena: std.mem.Allocator) ReadError!Schedule {
    var s: Schedule = .{ .section = try r.int(u32), .clock = try r.int(u8), .first = try r.int(u64) };
    s.every = switch (try r.int(u8)) {
        0 => null,
        1 => .{ .ticks = try r.int(u64) },
        2 => .{ .units = .{ .calendar = try r.int(u8), .unit = try r.int(u8), .n = try r.int(u64) } },
        3 => .{ .pattern = try readFollowed(r, arena) },
        else => return error.Malformed,
    };
    for ([_]*?u64{ &s.times, &s.until }) |end| {
        const is = try readBoolean(r);
        const n = try r.int(u64);
        end.* = if (is) n else null;
    }
    s.policy = switch (try r.int(u8)) {
        0 => .each,
        1 => .once,
        else => return error.Malformed,
    };
    return s;
}

test "a plan reads back as it was written" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const plan: Plan = .{
        .clocks = &.{3},
        .calendars = &.{.{ .section = 7, .clock = 0, .start = 2, .units = &.{
            .{ .name = "slot", .size = .{ .fixed = 1 }, .place = 4 },
            .{ .name = "month", .size = .{ .cycle = &.{ 31, 28 } }, .count = 5 },
        }, .cycles = &.{.{ .name = "week", .unit = 1, .length = 7, .offset = 3, .place = 6, .outside = &.{&.{ .{ .what = .{ .place = 0 }, .value = 5 }, .{ .what = .{ .cycle = 1 }, .value = 2 } }} }} }},
        .derived = &.{
            .{ .fact = 8, .what = .{ .until = .{ .clock = 0, .at = 136, .per = .{ .unit = .{ .calendar = 0, .unit = 1 } } } } },
            .{ .fact = 9, .what = .{ .drift = .{ .a = 0, .b = 0, .per = 4 } } },
        },
        .schedules = &.{.{ .section = 2, .clock = 0, .first = 27, .every = .{ .units = .{ .calendar = 0, .unit = 1, .n = 7 } }, .times = 5, .until = 300, .policy = .once }},
    };
    const bytes = try write(std.testing.allocator, plan);
    defer std.testing.allocator.free(bytes);
    const back = try read(arena.allocator(), bytes);
    try expect.equal(@as(u16, 3), back.clocks[0]);
    try std.testing.expectEqualStrings("month", back.calendars[0].units[1].name);
    try expect.equal(@as(u32, 28), back.calendars[0].units[1].size.cycle[1]);
    try expect.equal(@as(u32, 3), back.calendars[0].cycles[0].offset);
    try expect.equalDeep(plan.calendars[0].cycles[0].outside, back.calendars[0].cycles[0].outside);
    try expect.equal(@as(u64, 136), back.derived[0].what.until.at);
    try expect.equal(@as(u64, 4), back.derived[1].what.drift.per);
    try expect.equal(@as(?u64, 5), back.schedules[0].times);
    try expect.equal(@as(?u64, 300), back.schedules[0].until);
    try expect.equal(schedule.Policy.once, back.schedules[0].policy);
    // cut short anywhere, or with a byte too many, it is refused
    for (0..bytes.len) |n| try expect.failure(error.Malformed, read(arena.allocator(), bytes[0..n]));
    const longer = try std.mem.concat(std.testing.allocator, u8, &.{ bytes, &.{0} });
    defer std.testing.allocator.free(longer);
    try expect.failure(error.Malformed, read(arena.allocator(), longer));
}

test "any bytes are read or refused, never crash" {
    const shakedown = @import("shakedown");
    try shakedown.check(std.testing.allocator, {}, struct {
        fn one(_: void, case: *shakedown.Case) anyerror!void {
            var input: [1024]u8 = undefined;
            const bytes = shakedown.gen.bytesInto(case.source, &input);
            var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
            defer arena.deinit();
            _ = read(arena.allocator(), bytes) catch |err| switch (err) {
                error.OutOfMemory => return err,
                error.Malformed => {},
            };
        }
    }.one, .{});
}

test "a record's fewest bytes are what its smallest takes" {
    const empty: Cal = .{ .section = 0, .clock = 0, .start = 0, .units = &.{}, .cycles = &.{} };
    const bytes = try lengthOf(writeCal, empty);
    try expect.equal(@as(usize, calendar_bytes), bytes);
    var one = empty;
    one.units = &.{.{ .name = "", .size = .{ .cycle = &.{} } }};
    try expect.equal(@as(usize, unit_bytes), try lengthOf(writeCal, one) - bytes);
    one = empty;
    one.cycles = &.{.{ .name = "", .unit = 0, .length = 0, .offset = 0 }};
    try expect.equal(@as(usize, cycle_bytes), try lengthOf(writeCal, one) - bytes);
    const wants: []const []const calendar.Want = &.{&.{.{ .what = .{ .place = 0 }, .value = 0 }}};
    try expect.equal(@as(usize, want_bytes), try lengthOf(writeSets, wants) - 2);
    try expect.equal(@as(usize, derived_bytes), try lengthOf(writeDerived, Derived{ .fact = 0, .what = .{ .drift = .{ .a = 0, .b = 0, .per = 0 } } }));
    try expect.equal(@as(usize, schedule_bytes), try lengthOf(writeSched, Schedule{ .section = 0, .clock = 0, .first = 0 }));
}

fn lengthOf(comptime writeOne: anytype, record: anytype) !usize {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try writeOne(.{ .out = &out.writer }, record);
    return out.written().len;
}
