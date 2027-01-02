//! The block's promises: a plan written reads back as itself, and a reader
//! that never trusts the bytes reads any bytes to a plan or to `Malformed`,
//! refusing a block that does not end where its last record does.
const std = @import("std");
const shakedown = @import("shakedown");
const block = @import("block.zig");
const calendar = @import("calendar.zig");

const testing = std.testing;
const expect = @import("shakedown").expect;

// Sets of places within the block's bounds.
fn sets(a: std.mem.Allocator, list: []const []const calendar.Want) ![]const []const calendar.Want {
    const out = try a.dupe([]const calendar.Want, list[0..@min(list.len, block.max_sets)]);
    for (out) |*wants| wants.* = wants.*[0..@min(wants.len, block.max_wants)];
    return out;
}

/// A plan within the block's bounds.
fn plan(s: *shakedown.Source, a: std.mem.Allocator) !block.Plan {
    const gen = shakedown.gen;
    var p = try gen.any(s, block.Plan, a);
    if (p.clocks.len > block.max_clocks) p.clocks = p.clocks[0..block.max_clocks];
    if (p.calendars.len > block.max_calendars) p.calendars = p.calendars[0..block.max_calendars];
    if (p.derived.len > block.max_derived) p.derived = p.derived[0..block.max_derived];
    const cals = try a.dupe(block.Cal, p.calendars);
    for (cals) |*c| {
        if (c.units.len > calendar.max_units) c.units = c.units[0..calendar.max_units];
        if (c.cycles.len > calendar.max_cycles) c.cycles = c.cycles[0..calendar.max_cycles];
        const units = try a.dupe(block.Unit, c.units);
        for (units) |*u| switch (u.size) {
            .cycle => |sizes| if (sizes.len > block.max_sizes) {
                u.size = .{ .cycle = sizes[0..block.max_sizes] };
            },
            .fixed => {},
        };
        c.units = units;
        const cycles = try a.dupe(block.Cycle, c.cycles);
        for (cycles) |*y| y.outside = try sets(a, y.outside);
        c.cycles = cycles;
    }
    p.calendars = cals;
    const scheds = try a.dupe(block.Schedule, p.schedules);
    for (scheds) |*sched| if (sched.every) |*every| if (every.* == .pattern) switch (every.pattern) {
        .places => |*x| x.sets = try sets(a, x.sets),
        .ticks => |*ticks| ticks.* = ticks.*[0..@min(ticks.len, block.max_sets)],
    };
    p.schedules = scheds;
    return p;
}

test "any plan written reads back as itself" {
    try shakedown.check(testing.allocator, {}, struct {
        fn one(_: void, case: *shakedown.Case) anyerror!void {
            var state: std.heap.ArenaAllocator = .init(testing.allocator);
            defer state.deinit();
            const a = state.allocator();
            const p = try plan(case.source, a);
            const bytes = try block.write(a, p);
            const back = block.read(a, bytes) catch |err| {
                // A plan the generator made past a bound the reader holds
                // is the writer's to refuse too: none may read as malformed.
                std.debug.print("written plan refused: {s}\n", .{@errorName(err)});
                return err;
            };
            try expect.equalDeep(p, back);
        }
    }.one, .{ .cases = 2000, .seed = 0xb10c });
}

test "any bytes read to a plan or Malformed, and a block reads whole or not at all" {
    try shakedown.check(testing.allocator, {}, struct {
        fn one(_: void, case: *shakedown.Case) anyerror!void {
            var state: std.heap.ArenaAllocator = .init(testing.allocator);
            defer state.deinit();
            const a = state.allocator();
            const bytes = try block.write(a, try plan(case.source, a));
            var buffer: [1024]u8 = undefined;
            const mutated = shakedown.gen.mutated(case.source, &buffer, &.{bytes});
            _ = block.read(a, mutated) catch |err| switch (err) {
                error.Malformed => {},
                error.OutOfMemory => return err,
            };
            // A byte past the last record is refused, as is any cut.
            const longer = try std.mem.concat(a, u8, &.{ bytes, "\x00" });
            try expect.failure(error.Malformed, block.read(a, longer));
            if (bytes.len > 0) try expect.failure(error.Malformed, block.read(a, bytes[0 .. bytes.len - 1]));
        }
    }.one, .{ .cases = 3000, .seed = 0xb10d });
}

/// A plan with a record of every kind.
const every_record: block.Plan = .{
    .clocks = &.{ 3, 9 },
    .calendars = &.{.{ .section = 7, .clock = 1, .start = 2, .units = &.{
        .{ .name = "slot", .size = .{ .fixed = 4 }, .place = 4 },
        .{ .name = "month", .size = .{ .cycle = &.{ 31, 28 } }, .count = 5 },
    }, .cycles = &.{.{ .name = "week", .unit = 1, .length = 7, .offset = 3, .place = 6, .outside = &.{ &.{ .{ .what = .{ .place = 0 }, .value = 5 }, .{ .what = .{ .cycle = 1 }, .value = 2 } }, &.{} } }} }},
    .derived = &.{
        .{ .fact = 8, .what = .{ .until = .{ .clock = 0, .at = 136, .per = .{ .unit = .{ .calendar = 0, .unit = 1 } } } } },
        .{ .fact = 10, .what = .{ .since = .{ .clock = 1, .at = 12, .per = .{ .ticks = 4 } } } },
        .{ .fact = 11, .what = .{ .drift = .{ .a = 0, .b = 1, .per = 4 } } },
    },
    .schedules = &.{
        .{ .section = 2, .clock = 0, .first = 27 },
        .{ .section = 3, .clock = 0, .first = 1, .every = .{ .ticks = 6 }, .until = 300 },
        .{ .section = 4, .clock = 1, .first = 2, .every = .{ .units = .{ .calendar = 0, .unit = 1, .n = 7 } }, .times = 5, .policy = .once },
        .{ .section = 5, .clock = 1, .first = 3, .every = .{ .pattern = .{ .places = .{ .calendar = 0, .of = .{ .unit = 1 }, .n = 2, .sets = &.{&.{.{ .what = .{ .nth = .{ .cycle = 0, .of = 2, .last = true } }, .value = 6 }}} } } } },
        .{ .section = 6, .clock = 1, .first = 4, .every = .{ .pattern = .{ .places = .{ .calendar = 0, .of = .{ .cycle = 0 }, .sets = &.{} } } } },
        .{ .section = 7, .clock = 1, .first = 5, .every = .{ .pattern = .{ .ticks = &.{ 8, 20 } } } },
    },
};

test "a block is written as 0.3.0 wrote it, and what 0.3.0 wrote is read" {
    const written = @embedFile("testdata/block-0.3.0.bin");
    const bytes = try block.write(testing.allocator, every_record);
    defer testing.allocator.free(bytes);
    try expect.equalSlices(u8, written, bytes);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try expect.equalDeep(every_record, try block.read(arena.allocator(), written));
}

test "a count the bytes could not hold is refused before memory is reserved for it" {
    var none: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = 0 });
    // the clocks, the calendars, the derived facts and the schedules, each as many as a block holds
    for ([_][]const u8{
        "\x20",
        "\x00" ++ "\x10",
        "\x00" ++ "\x00" ++ "\x00\x01",
        "\x00" ++ "\x00" ++ "\x00\x00" ++ "\x00\x00\x01\x00",
    }) |bytes| try expect.failure(error.Malformed, block.read(none.allocator(), bytes));
}
