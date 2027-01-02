//! tide in the shapes it serves: a calendar spent by actions, clocks at rates
//! the host changes, jumps that pass what was due, several calendars on one
//! clock, a resume that catches up, and a restore to an earlier moment that
//! replays exactly. Each writes through a riverrun store, counting its writes.

const std = @import("std");
const expect = @import("shakedown").expect;
const facts = @import("riverrun").facts;
const Tide = @import("Tide.zig");
const calendar = @import("calendar.zig");
const snapshot = @import("snapshot.zig");

const gpa = std.testing.allocator;

const world: facts.ScopeId = .fromRaw(0);

const time: facts.FactId = .fromRaw(0);
const slot: facts.FactId = .fromRaw(1);
const day: facts.FactId = .fromRaw(2);
const weekday: facts.FactId = .fromRaw(3);
const days_left: facts.FactId = .fromRaw(4);
const ship: facts.FactId = .fromRaw(5);
const drift: facts.FactId = .fromRaw(6);
const moon: facts.FactId = .fromRaw(7);

const schema: facts.Schema = .{ .scopes = &.{"world"}, .facts = &.{
    .{ .name = "time", .scope = world, .kind = .int, .role = .game },
    .{ .name = "slot", .scope = world, .kind = .one_of, .items = &.{ "morning", "noon", "afternoon", "evening" }, .role = .game },
    .{ .name = "day", .scope = world, .kind = .int, .role = .game },
    .{ .name = "weekday", .scope = world, .kind = .one_of, .items = &.{ "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday" }, .role = .game },
    .{ .name = "days_left", .scope = world, .kind = .int, .role = .game },
    .{ .name = "ship", .scope = world, .kind = .int, .role = .game },
    .{ .name = "drift", .scope = world, .kind = .int, .role = .game },
    .{ .name = "moon", .scope = world, .kind = .one_of, .items = &.{ "new", "waxing", "full", "waning" }, .role = .game },
} };

/// A store that counts what is written to it, over riverrun's default store.
const Counted = struct {
    memory: facts.Memory,
    writes: [8]u32 = @splat(0),
    /// A fact it refuses, as a store out of memory does.
    refuses: ?facts.FactId = null,

    fn init() !Counted {
        return .{ .memory = try .init(gpa, schema) };
    }

    fn deinit(c: *Counted) void {
        c.memory.deinit();
    }

    fn store(c: *Counted) facts.Store {
        return .{ .ptr = c, .vtable = &vtable };
    }

    fn int(c: *const Counted, f: facts.FactId) i64 {
        return c.memory.get(f).int;
    }

    fn of(c: *const Counted, f: facts.FactId) u16 {
        return c.memory.get(f).one_of;
    }

    const vtable: facts.Store.VTable = .{
        .get = struct {
            fn f(ptr: *anyopaque, fact: facts.FactId) facts.Value {
                const c: *Counted = @ptrCast(@alignCast(ptr)); // safe: made by `store` from a *Counted
                return c.memory.get(fact);
            }
        }.f,
        .set = struct {
            fn f(ptr: *anyopaque, fact: facts.FactId, v: facts.Value) facts.SetError!void {
                const c: *Counted = @ptrCast(@alignCast(ptr)); // safe: made by `store` from a *Counted
                if (c.refuses) |r| if (r.eql(fact)) return error.OutOfMemory;
                c.writes[fact.raw()] += 1;
                return c.memory.set(fact, v);
            }
        }.f,
        .changes = struct {
            fn f(ptr: *anyopaque) *const facts.Changes {
                const c: *Counted = @ptrCast(@alignCast(ptr)); // safe: made by `store` from a *Counted
                return &c.memory.changes;
            }
        }.f,
        // tide keeps no fact per thing; these pass through to the memory store unchanged
        .getKey = struct {
            fn f(ptr: *anyopaque, fact: facts.FactId, key: facts.Key) facts.Value {
                const c: *Counted = @ptrCast(@alignCast(ptr)); // safe: made by `store` from a *Counted
                return c.memory.store().getKey(fact, key);
            }
        }.f,
        .setKey = struct {
            fn f(ptr: *anyopaque, fact: facts.FactId, key: facts.Key, v: facts.Value) facts.SetError!void {
                const c: *Counted = @ptrCast(@alignCast(ptr)); // safe: made by `store` from a *Counted
                return c.memory.store().setKey(fact, key, v);
            }
        }.f,
        .keyStamp = struct {
            fn f(ptr: *anyopaque, fact: facts.FactId, key: facts.Key) u64 {
                const c: *Counted = @ptrCast(@alignCast(ptr)); // safe: made by `store` from a *Counted
                return c.memory.store().keyStamp(fact, key);
            }
        }.f,
        .bounds = struct {
            fn f(ptr: *anyopaque, fact: facts.FactId) ?facts.Bounds {
                const c: *Counted = @ptrCast(@alignCast(ptr)); // safe: made by `store` from a *Counted
                return c.memory.store().bounds(fact);
            }
        }.f,
    };
};

/// Persona's week: four slots a day, the week a cycle, a year of real months.
const persona: Tide.CalendarDecl = .{
    .clock = .fromRaw(0),
    .decl = calendar.persona,
    .binding = .{ .counts = &.{ null, day }, .places = &.{slot}, .cycles = &.{weekday} },
};

const clock: Tide.ClockId = .fromRaw(0);
const year: Tide.CalendarId = .fromRaw(0);

test "a day spent by actions at rate zero: slots pass, the day rolls over, days_left counts down" {
    var s = try Counted.init();
    defer s.deinit();
    // the fifth day's morning is the deadline
    const deadline: u64 = 5 * 4;
    var t = try Tide.init(gpa, .{
        .clocks = &.{.{ .name = "world", .fact = time, .rate = .zero }},
        .calendars = &.{persona},
        .derived = &.{.{ .fact = days_left, .what = .{ .until = .{ .clock = clock, .at = deadline, .per = .{ .unit = .{ .calendar = year, .unit = 1 } } } } }},
        .store = s.store(),
    });
    defer t.deinit();
    try t.sync();
    try expect.equal(@as(i64, 5), s.int(days_left));
    var buf: [4]Tide.Due = undefined;
    // real time passes and the world does not move
    _ = try t.elapse(clock, 1_000_000, &buf);
    try expect.equal(@as(i64, 0), s.int(time));
    // three actions spend the morning, noon and afternoon
    for (0..3) |_| _ = try t.advance(clock, 1, &buf);
    try expect.equal(@as(u16, 3), s.of(slot));
    try expect.equal(@as(i64, 5), s.int(days_left));
    const day_writes = s.writes[day.raw()];
    // the evening's action rolls the day over, and the countdown follows
    _ = try t.advance(clock, 1, &buf);
    try expect.equal(@as(u16, 0), s.of(slot));
    try expect.equal(@as(i64, 1), s.int(day));
    try expect.equal(@as(u16, 1), s.of(weekday));
    try expect.equal(@as(i64, 4), s.int(days_left));
    try expect.equal(day_writes + 1, s.writes[day.raw()]);
    // an action within the day writes the slot and nothing that did not change
    const left_writes = s.writes[days_left.raw()];
    _ = try t.advance(clock, 1, &buf);
    try expect.equal(day_writes + 1, s.writes[day.raw()]);
    try expect.equal(left_writes, s.writes[days_left.raw()]);
    // past the deadline it stays at zero
    _ = try t.advance(clock, 40, &buf);
    try expect.equal(@as(i64, 0), s.int(days_left));
}

test "two clocks at rates the host changes, exact, and drift crossing its year at exactly the right step" {
    var s = try Counted.init();
    defer s.deinit();
    // ticks are seconds; a year of them
    const year_s: u64 = 365 * 24 * 3600;
    const earth: Tide.ClockId = .fromRaw(0);
    const vessel: Tide.ClockId = .fromRaw(1);
    var t = try Tide.init(gpa, .{
        .clocks = &.{ .{ .name = "earth", .fact = time }, .{ .name = "ship", .fact = ship } },
        .derived = &.{.{ .fact = drift, .what = .{ .drift = .{ .a = earth, .b = vessel, .per = year_s } } }},
        .store = s.store(),
    });
    defer t.deinit();
    var buf: [1]Tide.Due = undefined;
    // near light's speed the ship's clock runs slow: 3 seconds aboard for every 5 at home
    try t.setRate(vessel, .{ .ticks = 3, .per = 5 });
    // a tenth of a year a step, each in ten elapses
    const step = year_s / 10;
    var steps: u64 = 0;
    while (s.int(drift) == 0) : (steps += 1) {
        for (0..10) |_| {
            _ = try t.elapse(earth, step / 10, &buf);
            _ = try t.elapse(vessel, step / 10, &buf);
        }
    }
    // the ship loses two fifths of each year, a whole one in two and a half: the 25th step crosses it
    try expect.equal(@as(u64, 25), steps);
    try expect.equal(@as(u64, 25 * step), t.now(earth));
    try expect.equal(@as(u64, 25 * step * 3 / 5), t.now(vessel));
    // the host slows the ship to a crawl, then stops it; earth runs on
    try t.setRate(vessel, .{ .ticks = 1, .per = 10 });
    _ = try t.elapse(earth, year_s, &buf);
    _ = try t.elapse(vessel, year_s, &buf);
    try t.pause(vessel, true);
    _ = try t.elapse(earth, year_s, &buf);
    _ = try t.elapse(vessel, year_s, &buf);
    try expect.equal(@as(u64, 25 * step * 3 / 5 + year_s / 10), t.now(vessel));
    const want = @divTrunc(@as(i128, t.now(earth)) - t.now(vessel), year_s);
    try expect.equal(@as(i64, @intCast(want)), s.int(drift));
}

test "drift counts whole spans apart, ahead and behind alike" {
    var t = try Tide.init(gpa, .{ .clocks = &.{ .{ .name = "earth" }, .{ .name = "ship" } } });
    defer t.deinit();
    const ship_behind: Tide.Derived = .{ .fact = drift, .what = .{ .drift = .{ .a = .fromRaw(1), .b = .fromRaw(0), .per = 100 } } };
    const earth_ahead: Tide.Derived = .{ .fact = drift, .what = .{ .drift = .{ .a = .fromRaw(0), .b = .fromRaw(1), .per = 100 } } };
    var buf: [1]Tide.Due = undefined;
    for ([_]u64{ 1, 98, 1, 99, 1 }, [_]i64{ 0, 0, 1, 1, 2 }) |ticks, apart| {
        _ = try t.advance(clock, ticks, &buf);
        try expect.equal(apart, t.derive(earth_ahead));
        try expect.equal(-apart, t.derive(ship_behind));
    }
}

test "a week skipped: each occurrence comes due once, in order, or once for all under `once`" {
    var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world" }}, .calendars = &.{persona} });
    defer t.deinit();
    const cal = t.calendar(year);
    const sunday_evening = [_]calendar.Want{ .{ .what = .{ .cycle = 0 }, .value = 6 }, .{ .what = .{ .place = 0 }, .value = 3 } };
    const first = try cal.next(0, &sunday_evening);
    // the market every evening, the church every Sunday evening, a letter on the third day's noon,
    // and the market again for a host that only wants to know it happened
    _ = try t.every(clock, .{ .first = 3, .every = .{ .ticks = 4 } }, 1);
    _ = try t.every(clock, .{ .first = first, .every = .{ .units = .{ .calendar = 0, .unit = 1, .n = 7 } } }, 2);
    _ = try t.at(clock, 2 * 4 + 1, 3);
    _ = try t.every(clock, .{ .first = 3, .every = .{ .ticks = 4 }, .policy = .once }, 4);
    var buf: [32]Tide.Due = undefined;
    const got = try t.advance(clock, 7 * 4, &buf);
    try expect.equal(@as(?u64, null), got.left);
    var keys: [32]u64 = undefined;
    var ats: [32]u64 = undefined;
    for (got.due, 0..) |d, i| {
        keys[i] = d.key;
        ats[i] = d.at;
    }
    // by tick, then by when each was scheduled; the coalesced market once, at its first, standing for seven
    try expect.equalSlices(u64, &.{ 1, 4, 1, 3, 1, 1, 1, 1, 1, 2 }, keys[0..got.due.len]);
    try expect.equalSlices(u64, &.{ 3, 3, 7, 9, 11, 15, 19, 23, 27, 27 }, ats[0..got.due.len]);
    try expect.equal(@as(u64, 7), got.due[1].count);
    for (got.due) |d| if (d.key != 4) try expect.equal(@as(u64, 1), d.count);
}

test "a full buffer stops the clock where it is, and the rest comes due on the next advance" {
    var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world" }} });
    defer t.deinit();
    _ = try t.every(clock, .{ .first = 10, .every = .{ .ticks = 10 }, .times = 5 }, 7);
    var buf: [2]Tide.Due = undefined;
    const a = try t.advance(clock, 100, &buf);
    try expect.equal(@as(usize, 2), a.due.len);
    try expect.equal(@as(u64, 30), t.now(clock));
    try expect.equal(@as(?u64, 70), a.left);
    const b = try t.advance(clock, a.left.?, &buf);
    try expect.equal(@as(u64, 30), b.due[0].at);
    const c = try t.advance(clock, b.left.?, &buf);
    try expect.equal(@as(usize, 1), c.due.len);
    try expect.equal(@as(u64, 50), c.due[0].at);
    try expect.equal(@as(?u64, null), c.left);
    try expect.equal(@as(u64, 100), t.now(clock));
}

test "a buffer that fills at the tick the clock was going to says more is due there" {
    var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world" }} });
    defer t.deinit();
    for (0..3) |i| _ = try t.at(clock, 10, i);
    var buf: [2]Tide.Due = undefined;
    const a = try t.advance(clock, 10, &buf);
    try expect.equal(@as(usize, 2), a.due.len);
    try expect.equal(@as(u64, 10), t.now(clock));
    try expect.equal(@as(?u64, 0), a.left);
    const b = try t.advance(clock, a.left.?, &buf);
    try expect.equal(@as(usize, 1), b.due.len);
    try expect.equal(@as(u64, 2), b.due[0].key);
    try expect.equal(@as(?u64, null), b.left);
    // so does an advance of no ticks over what was due already; a buffer filled by the last of it leaves nothing
    for (0..4) |i| _ = try t.at(clock, 4, i);
    const c = try t.advance(clock, 0, &buf);
    try expect.equal(@as(?u64, 0), c.left);
    const d = try t.advance(clock, c.left.?, &buf);
    try expect.equal(@as(usize, 2), d.due.len);
    try expect.equal(@as(?u64, null), d.left);
}

test "what came due is returned beside a fact the store refused, and the next advance writes what was not" {
    var s = try Counted.init();
    defer s.deinit();
    var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world", .fact = time }}, .calendars = &.{persona}, .store = s.store() });
    defer t.deinit();
    try t.sync();
    _ = try t.at(clock, 5, 1);
    _ = try t.at(clock, 6, 2);
    _ = try t.at(clock, 9, 3);
    var buf: [1]Tide.Due = undefined;
    // the buffer fills at Tuesday's afternoon, whose slot is written and whose weekday is refused
    s.refuses = weekday;
    const a = try t.advance(clock, 8, &buf);
    try expect.equal(error.OutOfMemory, a.unwritten.?);
    try expect.equal(@as(usize, 1), a.due.len);
    try expect.equal(@as(u64, 1), a.due[0].key);
    try expect.equal(@as(?u64, 2), a.left);
    try expect.equal(@as(u16, 2), s.of(slot));
    try expect.equal(@as(u16, 0), s.of(weekday));
    // on to Wednesday's morning, a slot written before Tuesday's afternoon was: it is written over the afternoon
    s.refuses = null;
    const b = try t.advance(clock, a.left.?, &buf);
    try std.testing.expect(b.unwritten == null);
    try expect.equal(@as(u64, 2), b.due[0].key);
    try expect.equal(@as(?u64, null), b.left);
    try expect.equal(@as(u16, 0), s.of(slot));
    try expect.equal(@as(u16, 2), s.of(weekday));
    // the clock's own fact, where the advance goes its whole way; no ticks more write it
    s.refuses = time;
    const c = try t.advance(clock, 1, &buf);
    try expect.equal(error.OutOfMemory, c.unwritten.?);
    try expect.equal(@as(u64, 3), c.due[0].key);
    try expect.equal(@as(u64, 9), t.now(clock));
    try expect.equal(@as(i64, 8), s.int(time));
    s.refuses = null;
    try std.testing.expect((try t.advance(clock, 0, &buf)).unwritten == null);
    try expect.equal(@as(i64, 9), s.int(time));
    try expect.equal(@as(u16, 1), s.of(slot));
}

test "two calendars on one clock: a moon beside the week" {
    var s = try Counted.init();
    defer s.deinit();
    const lunar: Tide.CalendarDecl = .{ .clock = clock, .decl = .{
        .name = "moon",
        .units = &.{ .{ .name = "slot", .size = .{ .fixed = 1 } }, .{ .name = "day", .size = .{ .fixed = 4 } } },
        .cycles = &.{.{ .name = "phase", .unit = 1, .length = 4, .names = &.{ "new", "waxing", "full", "waning" }, .offset = 2 }},
    }, .binding = .{ .cycles = &.{moon} } };
    var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world", .fact = time }}, .calendars = &.{ persona, lunar }, .store = s.store() });
    defer t.deinit();
    try t.sync();
    try expect.equal(@as(u16, 2), s.of(moon));
    var buf: [1]Tide.Due = undefined;
    _ = try t.advance(clock, 4 * 3, &buf);
    try expect.equal(@as(u16, 1), s.of(moon));
    try expect.equal(@as(u16, 3), s.of(weekday));
}

// Elapses `elapsed` on `t`, going on until nothing is left; how many came due.
fn catchUp(t: *Tide, elapsed: u64, buf: []Tide.Due) !usize {
    var a = try t.elapse(clock, elapsed, buf);
    var n = a.due.len;
    while (a.left) |left| {
        a = try t.advance(clock, left, buf);
        n += a.due.len;
    }
    return n;
}

test "catching up on an absence is the same however the time is handed over" {
    const minute: Tide.ClockDecl = .{ .name = "world", .rate = .{ .ticks = 1, .per = 60 } };
    var whole = try Tide.init(gpa, .{ .clocks = &.{minute} });
    defer whole.deinit();
    var pieces = try Tide.init(gpa, .{ .clocks = &.{minute} });
    defer pieces.deinit();
    for ([_]*Tide{ &whole, &pieces }) |t| _ = try t.every(clock, .{ .first = 0, .every = .{ .ticks = 60 } }, 1);
    // three days away, in seconds, at a minute a tick: handed over at once, and in odd pieces, a small buffer each
    var buf: [5]Tide.Due = undefined;
    var away: u64 = 3 * 24 * 3600;
    const n_whole = try catchUp(&whole, away, &buf);
    var n_pieces: usize = 0;
    while (away > 0) {
        const piece = @min(away, 7919);
        away -= piece;
        n_pieces += try catchUp(&pieces, piece, &buf);
    }
    try expect.equal(@as(u64, 3 * 24 * 60), whole.now(clock));
    try expect.equal(whole.now(clock), pieces.now(clock));
    try expect.equal(@as(usize, 3 * 24 + 1), n_whole);
    try expect.equal(n_whole, n_pieces);
}

test "an elapse refused leaves the clock's fraction of a tick as it was" {
    var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world", .rate = .{ .ticks = 1, .per = 2 } }} });
    defer t.deinit();
    var buf: [1]Tide.Due = undefined;
    _ = try t.advance(clock, 10, &buf);
    // past what the clock counts, and an odd number of half ticks
    try expect.failure(error.ClockOverflow, t.elapse(clock, std.math.maxInt(u64), &buf));
    try expect.equal(@as(u64, 10), t.now(clock));
    _ = try t.elapse(clock, 1, &buf);
    try expect.equal(@as(u64, 10), t.now(clock));
    try expect.failure(error.ClockOverflow, t.elapse(clock, std.math.maxInt(u64), &buf));
    _ = try t.elapse(clock, 1, &buf);
    try expect.equal(@as(u64, 11), t.now(clock));
}

test "a restore to an earlier moment replays what comes due exactly as the first time" {
    var s = try Counted.init();
    defer s.deinit();
    var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world", .fact = time, .rate = .{ .ticks = 2, .per = 3 } }}, .calendars = &.{persona}, .store = s.store() });
    defer t.deinit();
    _ = try t.every(clock, .{ .first = 3, .every = .{ .units = .{ .calendar = 0, .unit = 1, .n = 1 } }, .times = 20 }, 1);
    _ = try t.at(clock, 50, 2);
    var buf: [64]Tide.Due = undefined;
    _ = try t.elapse(clock, 13, &buf);
    const saved = try snapshot.write(&t, gpa);
    defer gpa.free(saved);
    const before = t.now(clock);
    var first: [64]Tide.Due = undefined;
    const a = try t.elapse(clock, 200, &buf);
    @memcpy(first[0..a.due.len], a.due);
    const after = t.now(clock);
    try std.testing.expect(after > before and a.due.len > 0);
    const report = try snapshot.restore(&t, saved);
    try expect.equal(snapshot.Report{}, report);
    try expect.equal(before, t.now(clock));
    try expect.equal(@as(i64, @intCast(before)), s.int(time));
    const b = try t.elapse(clock, 200, &buf);
    try expect.equal(after, t.now(clock));
    try expect.equal(a.due.len, b.due.len);
    for (first[0..a.due.len], b.due) |x, y| {
        try expect.equal(x.key, y.key);
        try expect.equal(x.at, y.at);
        try expect.equal(x.count, y.count);
    }
}

test "a restore whose facts the store refused reports it, and is at the saved moment" {
    var s = try Counted.init();
    defer s.deinit();
    var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world", .fact = time }}, .calendars = &.{persona}, .store = s.store() });
    defer t.deinit();
    _ = try t.at(clock, 5, 1);
    var buf: [4]Tide.Due = undefined;
    _ = try t.advance(clock, 2, &buf);
    const saved = try snapshot.write(&t, gpa);
    defer gpa.free(saved);
    _ = try t.advance(clock, 8, &buf);
    s.refuses = day;
    try expect.equal(snapshot.Report{ .unwritten = error.OutOfMemory }, try snapshot.restore(&t, saved));
    try expect.equal(@as(u64, 2), t.now(clock));
    try expect.equal(@as(i64, 2), s.int(day));
    s.refuses = null;
    try t.sync();
    try expect.equal(@as(i64, 0), s.int(day));
    try expect.equal(@as(u16, 2), s.of(slot));
    try expect.equal(@as(usize, 1), (try t.advance(clock, 3, &buf)).due.len);
}

test "a restore matches clocks by name and reports what no longer fits" {
    var a = try Tide.init(gpa, .{ .clocks = &.{ .{ .name = "world" }, .{ .name = "dream" } }, .calendars = &.{persona} });
    defer a.deinit();
    _ = try a.at(.fromRaw(1), 9, 1);
    _ = try a.every(clock, .{ .first = 3, .every = .{ .units = .{ .calendar = 0, .unit = 1, .n = 1 } } }, 2);
    _ = try a.at(clock, 4, 3);
    const saved = try snapshot.write(&a, gpa);
    defer gpa.free(saved);
    var b = try Tide.init(gpa, .{ .clocks = &.{ .{ .name = "waking" }, .{ .name = "world" } } });
    defer b.deinit();
    const report = try snapshot.restore(&b, saved);
    try expect.equal(snapshot.Report{ .dropped_clocks = 1, .missing_clocks = 1, .dropped_schedules = 2 }, report);
    var buf: [4]Tide.Due = undefined;
    const got = try b.advance(.fromRaw(1), 10, &buf);
    try expect.equal(@as(usize, 1), got.due.len);
    try expect.equal(@as(u64, 3), got.due[0].key);
}

/// The second Tuesday of every month, and its last evening.
const club: Tide.PatternDecl = .{ .name = "club", .pattern = .{ .places = .{ .calendar = 0, .of = .{ .unit = 2 }, .sets = &.{
    &.{ .{ .what = .{ .cycle = 0 }, .value = 1 }, .{ .what = .{ .nth = .{ .cycle = 0, .of = 2 } }, .value = 2 } },
    &.{ .{ .what = .{ .place = 1 }, .value = 30 }, .{ .what = .{ .place = 0 }, .value = 3 } },
} } } };

test "a pattern comes due as it falls, stands for what a jump passed, and is saved where it was" {
    const letters: Tide.PatternDecl = .{ .name = "letters", .pattern = .{ .ticks = &.{ 5, 40, 41 } } };
    var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world" }}, .calendars = &.{persona}, .patterns = &.{ letters, club } });
    defer t.deinit();
    _ = try t.every(clock, .{ .first = 0, .every = .{ .pattern = 1 }, .times = 6 }, 1);
    _ = try t.every(clock, .{ .first = 0, .every = .{ .pattern = 0 }, .policy = .once }, 2);
    var buf: [8]Tide.Due = undefined;
    // January's second Tuesday is day 8, its last evening day 30's
    const january = try t.advance(clock, 31 * 4, &buf);
    try expect.equal(@as(usize, 3), january.due.len);
    for (january.due, [_]u64{ 5, 32, 30 * 4 + 3 }, [_]u64{ 3, 1, 1 }) |d, at, count| {
        try expect.equal(at, d.at);
        try expect.equal(count, d.count);
    }
    const saved = try snapshot.write(&t, gpa);
    defer gpa.free(saved);
    // a tide whose patterns stand in another order has them by name
    var since = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world" }}, .calendars = &.{persona}, .patterns = &.{club} });
    defer since.deinit();
    try expect.equal(snapshot.Report{}, try snapshot.restore(&since, saved));
    for ([_]*Tide{ &t, &since }) |x| {
        // February's Tuesday is day 43 and its end day 58, March's 71 and 89; six times, and no more
        const rest = try x.advance(clock, 200 * 4, &buf);
        try expect.equal(@as(usize, 4), rest.due.len);
        for (rest.due, [_]u64{ 43 * 4, 58 * 4 + 3, 71 * 4, 89 * 4 + 3 }) |d, at| try expect.equal(at, d.at);
    }
    // and one that has it no more drops what followed it
    var without = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world" }}, .calendars = &.{persona} });
    defer without.deinit();
    try expect.equal(snapshot.Report{ .dropped_schedules = 1 }, try snapshot.restore(&without, saved));
}

test "a recurrence ends by the tick it is to, restored too, and one that ends before it begins is refused" {
    var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world" }}, .calendars = &.{persona}, .room = 1 });
    defer t.deinit();
    // Mondays, until the third
    const mondays: Tide.Recurrence = .{ .first = 0, .every = .{ .units = .{ .calendar = 0, .unit = 1, .n = 7 } }, .until = 56 };
    _ = try t.every(clock, mondays, 1);
    var buf: [4]Tide.Due = undefined;
    try expect.equal(@as(usize, 1), (try t.advance(clock, 10, &buf)).due.len);
    const saved = try snapshot.write(&t, gpa);
    defer gpa.free(saved);
    for (0..2) |_| {
        const rest = try t.advance(clock, 1000, &buf);
        try expect.equal(@as(usize, 2), rest.due.len);
        try expect.equal(@as(u64, 56), rest.due[1].at);
        // over, it gave its room back
        try std.testing.expect(t.cancel(try t.at(clock, 5000, 2)));
        try expect.equal(snapshot.Report{}, try snapshot.restore(&t, saved));
    }
    var late = mondays;
    late.first = 60;
    try std.testing.expect(t.cancelKey(1) == 1);
    try expect.failure(error.BadRecurrence, t.every(clock, late, 1));
}

test "a pattern that cannot be followed is refused as the tide is made, one that never comes as it is scheduled" {
    const clocks: []const Tide.ClockDecl = &.{ .{ .name = "world" }, .{ .name = "sea" } };
    var none = club;
    none.pattern = .{ .ticks = &.{} };
    var elsewhere = club;
    elsewhere.pattern.places.calendar = 1;
    var still = club;
    still.pattern.places.n = 0;
    try expect.failure(error.BadPattern, Tide.init(gpa, .{ .clocks = clocks, .calendars = &.{persona}, .patterns = &.{none} }));
    try expect.failure(error.BadPattern, Tide.init(gpa, .{ .clocks = clocks, .calendars = &.{persona}, .patterns = &.{still} }));
    try expect.failure(error.UnknownCalendar, Tide.init(gpa, .{ .clocks = clocks, .calendars = &.{persona}, .patterns = &.{elsewhere} }));
    try expect.failure(error.DuplicateName, Tide.init(gpa, .{ .clocks = clocks, .calendars = &.{persona}, .patterns = &.{ club, club } }));
    const sixth: Tide.PatternDecl = .{ .name = "sixth", .pattern = .{ .places = .{ .calendar = 0, .of = .{ .unit = 2 }, .sets = &.{&.{
        .{ .what = .{ .cycle = 0 }, .value = 1 }, .{ .what = .{ .nth = .{ .cycle = 0, .of = 2 } }, .value = 6 },
    }} } } };
    var t = try Tide.init(gpa, .{ .clocks = clocks, .calendars = &.{persona}, .patterns = &.{ club, sixth } });
    defer t.deinit();
    try expect.failure(error.BadRecurrence, t.every(clock, .{ .first = 0, .every = .{ .pattern = 1 } }, 1));
    try expect.failure(error.BadRecurrence, t.every(clock, .{ .first = 0, .every = .{ .pattern = 2 } }, 1));
    // its calendar reads another clock
    try expect.failure(error.BadRecurrence, t.every(.fromRaw(1), .{ .first = 0, .every = .{ .pattern = 0 } }, 1));
}

test "every bound is a named error, and a refused snapshot changes nothing" {
    var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world" }}, .room = 2 });
    defer t.deinit();
    _ = try t.at(clock, 5, 1);
    _ = try t.after(clock, 6, 2);
    try expect.failure(error.NoRoom, t.at(clock, 7, 3));
    try expect.failure(error.BadRecurrence, t.every(clock, .{ .first = 0, .every = .{ .ticks = 0 } }, 4));
    try expect.failure(error.BadRecurrence, t.every(clock, .{ .first = 0, .every = .{ .units = .{ .calendar = 0, .unit = 0, .n = 1 } } }, 4));
    var buf: [4]Tide.Due = undefined;
    try expect.failure(error.ClockOverflow, t.advance(clock, Tide.max_tick + 1, &buf));
    try expect.failure(error.UnknownClock, t.advance(.fromRaw(3), 1, &buf));
    try expect.failure(error.BadRate, t.setRate(clock, .{ .ticks = 1, .per = 0 }));
    try expect.failure(error.DuplicateName, Tide.init(gpa, .{ .clocks = &.{ .{ .name = "a" }, .{ .name = "a" } } }));
    const long: [facts.max_name + 1]u8 = @splat('a');
    try expect.failure(error.NameTooLong, Tide.init(gpa, .{ .clocks = &.{.{ .name = &long }} }));
    const saved = try snapshot.write(&t, gpa);
    defer gpa.free(saved);
    try expect.failure(error.BadSnapshot, snapshot.restore(&t, saved[0 .. saved.len - 1]));
    try expect.failure(error.BadSnapshot, snapshot.restore(&t, "TIDESNAP"));
    const got = try t.advance(clock, 10, &buf);
    try expect.equal(@as(usize, 2), got.due.len);
    try expect.equal(@as(u64, 10), t.now(clock));
}

test "a snapshot whose orders no tide gave is refused, and changes nothing" {
    var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world" }} });
    defer t.deinit();
    _ = try t.at(clock, 5, 1);
    const saved = try snapshot.write(&t, gpa);
    defer gpa.free(saved);
    var buf: [4]Tide.Due = undefined;
    _ = try t.advance(clock, 3, &buf);
    // the bytes end with next_order:u64 slots:u32, and the one slot's clock:u16 paused:u8 whose:u8 key:u64 order:u64
    // kind:u8 at:u64
    const slot_order = saved.len - 17;
    const next_order = saved.len - 41;
    for ([_]usize{ slot_order, next_order }) |field| {
        const changed = try gpa.dupe(u8, saved);
        defer gpa.free(changed);
        @memset(changed[field..][0..8], 0xFF);
        try expect.failure(error.BadSnapshot, snapshot.restore(&t, changed));
        try expect.equal(@as(u64, 3), t.now(clock));
    }
    // the schedule held is still due, and the snapshot as it was written still restores
    try expect.equal(@as(usize, 1), (try t.advance(clock, 2, &buf)).due.len);
    try expect.equal(snapshot.Report{}, try snapshot.restore(&t, saved));
    _ = try t.at(clock, 5, 2);
    const got = try t.advance(clock, 5, &buf);
    try expect.equal(@as(usize, 2), got.due.len);
    try expect.equal(@as(u64, 1), got.due[0].key);
}

test "a tide refused at any step, or out of memory, frees what it had made" {
    const flat: Tide.CalendarDecl = .{ .clock = clock, .decl = .{ .name = "flat", .units = &.{.{ .name = "day", .size = .{ .fixed = 0 } }} } };
    try expect.failure(error.EmptySize, Tide.init(gpa, .{ .clocks = &.{.{ .name = "world" }}, .calendars = &.{flat} }));
    try expect.failure(error.EmptySize, Tide.init(gpa, .{ .clocks = &.{.{ .name = "world" }}, .calendars = &.{ persona, flat } }));
    try std.testing.checkAllAllocationFailures(gpa, struct {
        fn made(a: std.mem.Allocator) !void {
            const tides: Tide.CalendarDecl = .{ .clock = .fromRaw(1), .decl = .{ .name = "tides", .units = &.{.{ .name = "turn", .size = .{ .cycle = &.{ 6, 7 } } }} } };
            var t = try Tide.init(a, .{ .clocks = &.{ .{ .name = "world" }, .{ .name = "sea" } }, .calendars = &.{ persona, tides }, .patterns = &.{club}, .room = 4 });
            t.deinit();
        }
    }.made, .{});
}

test "a restore that memory runs out for leaves the tide as it was and frees what it read" {
    const options: Tide.Options = .{ .clocks = &.{.{ .name = "world" }}, .calendars = &.{persona}, .patterns = &.{club}, .room = 4 };
    var t = try Tide.init(gpa, options);
    defer t.deinit();
    _ = try t.every(clock, .{ .first = 0, .every = .{ .pattern = 0 } }, 1);
    const paused = try t.every(clock, .{ .first = 0, .every = .{ .units = .{ .calendar = 0, .unit = 1, .n = 1 } }, .until = 90 }, 2);
    try std.testing.expect(t.pauseSchedule(paused, true));
    var buf: [4]Tide.Due = undefined;
    _ = try t.advance(clock, 40, &buf);
    const saved = try snapshot.write(&t, gpa);
    defer gpa.free(saved);
    try std.testing.checkAllAllocationFailures(gpa, struct {
        fn restored(a: std.mem.Allocator, made: Tide.Options, bytes: []const u8) !void {
            var into = try Tide.init(a, made);
            defer into.deinit();
            const report = snapshot.restore(&into, bytes) catch |e| {
                try expect.equal(@as(u64, 0), into.now(clock));
                return e;
            };
            try expect.equal(snapshot.Report{}, report);
            try expect.equal(@as(u64, 40), into.now(clock));
        }
    }.restored, .{ options, saved });
}

test "cancelled schedules never come due, and their room is taken again" {
    var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world" }}, .room = 1 });
    defer t.deinit();
    for (0..100) |i| {
        const tok = try t.at(clock, 5, i);
        try std.testing.expect(t.cancel(tok));
        try std.testing.expect(!t.cancel(tok));
    }
    _ = try t.at(clock, 5, 7);
    try expect.equal(@as(u32, 1), t.cancelKey(7));
    var buf: [4]Tide.Due = undefined;
    try expect.equal(@as(usize, 0), (try t.advance(clock, 10, &buf)).due.len);
}

test "a schedule paused is passed by, saved so, and goes on from the tick it is resumed at" {
    var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world" }}, .room = 3 });
    defer t.deinit();
    const third: Tide.Recurrence = .{ .first = 3, .every = .{ .ticks = 3 }, .times = 3 };
    const meeting = try t.every(clock, third, 1);
    const other = try t.every(clock, third, 2);
    _ = try t.at(clock, 8, 3);
    var buf: [8]Tide.Due = undefined;
    try expect.equal(@as(usize, 2), (try t.advance(clock, 4, &buf)).due.len);
    // paused and resumed with no time between, nothing changed: twice is once
    for ([_]bool{ true, true, false, false }) |paused| try std.testing.expect(t.pauseSchedule(meeting, paused));
    try std.testing.expect(t.pauseSchedule(meeting, true));
    try expect.equal(@as(u32, 1), t.pauseKey(3, true));
    // the other's at 6 and 9 come, and the clock is at 11
    const alone = try t.advance(clock, 7, &buf);
    try expect.equal(@as(usize, 2), alone.due.len);
    for (alone.due) |d| try expect.equal(@as(u64, 2), d.key);
    try std.testing.expect(!t.pauseSchedule(other, true));
    const saved = try snapshot.write(&t, gpa);
    defer gpa.free(saved);
    // as it stands, and from the save, whose tokens are its own: 12 and 15 are the meeting's second and third
    for (0..2) |_| {
        try expect.equal(@as(usize, 0), (try t.advance(clock, 0, &buf)).due.len);
        try expect.equal(@as(u32, 1), t.pauseKey(1, false));
        try expect.equal(@as(u32, 1), t.pauseKey(3, false));
        // the instant was at 8, so it is over
        try expect.equal(@as(u32, 0), t.cancelKey(3));
        const rest = try t.advance(clock, 100, &buf);
        try expect.equal(@as(usize, 2), rest.due.len);
        for (rest.due, [_]u64{ 12, 15 }) |d, at| try expect.equal(at, d.at);
        try expect.equal(snapshot.Report{}, try snapshot.restore(&t, saved));
    }
    // one paused is cancelled as any is, and its room is taken again
    try expect.equal(@as(u32, 1), t.cancelKey(1));
    try expect.equal(@as(u32, 1), t.cancelKey(3));
    for (0..3) |i| _ = try t.at(clock, 50, i);
    try expect.failure(error.NoRoom, t.at(clock, 50, 4));
    try expect.equal(@as(usize, 3), (try t.advance(clock, 100, &buf)).due.len);
}

test "one that comes at the tick it is resumed comes due, and one that ended meanwhile is over" {
    var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world" }}, .room = 2 });
    defer t.deinit();
    const meeting = try t.every(clock, .{ .first = 0, .every = .{ .ticks = 5 } }, 1);
    const season = try t.every(clock, .{ .first = 0, .every = .{ .ticks = 5 }, .until = 9 }, 2);
    for ([_]Tide.Token{ meeting, season }) |token| try std.testing.expect(t.pauseSchedule(token, true));
    var buf: [4]Tide.Due = undefined;
    _ = try t.advance(clock, 10, &buf);
    for ([_]Tide.Token{ meeting, season }) |token| try std.testing.expect(t.pauseSchedule(token, false));
    try std.testing.expect(!t.cancel(season));
    const got = try t.advance(clock, 0, &buf);
    try expect.equal(@as(usize, 1), got.due.len);
    try expect.equal(@as(u64, 10), got.due[0].at);
}

test "what comes next is what then comes due, in its order, and asking moves nothing" {
    var t = try Tide.init(gpa, .{ .clocks = &.{ .{ .name = "world" }, .{ .name = "sea" } }, .calendars = &.{persona}, .patterns = &.{club} });
    defer t.deinit();
    const threes = try t.every(clock, .{ .first = 3, .every = .{ .ticks = 3 }, .times = 4 }, 1);
    _ = try t.at(clock, 6, 2);
    _ = try t.every(clock, .{ .first = 0, .every = .{ .units = .{ .calendar = 0, .unit = 1, .n = 1 } }, .until = 8, .policy = .once }, 3);
    _ = try t.every(clock, .{ .first = 0, .every = .{ .pattern = 0 } }, 4);
    const held = try t.at(clock, 1, 5);
    _ = try t.at(.fromRaw(1), 1, 6);
    try std.testing.expect(t.pauseSchedule(held, true));
    var room: [16]Tide.Due = undefined;
    // by hand: the threes and the days that meet at a tick come as they were scheduled
    const ats = [_]u64{ 0, 3, 4, 6, 6, 8, 9, 12, 32, 123 };
    const keys = [_]u64{ 3, 1, 3, 1, 2, 3, 1, 1, 4, 4 };
    for ([_]usize{ 0, 1, 5, ats.len }) |n| {
        const coming = t.coming(clock, room[0..n]);
        try expect.equal(n, coming.len);
        for (coming, ats[0..n], keys[0..n]) |d, at, key| {
            try expect.equal(at, d.at);
            try expect.equal(key, d.key);
            try expect.equal(@as(u64, 1), d.count);
        }
    }
    try expect.equal(@as(?u64, 3), t.next(threes));
    try expect.equal(@as(?u64, 0), t.nextKey(3));
    // paused, it does not come; nor what was never scheduled
    try std.testing.expect(t.next(held) == null);
    try std.testing.expect(t.nextKey(5) == null and t.nextKey(9) == null);
    try expect.equal(@as(u64, 0), t.now(clock));
    // a tick at a time, that is what comes due
    var i: usize = 0;
    var due: [4]Tide.Due = undefined;
    var ticks: u64 = 0;
    while (i < ats.len) : (ticks = 1) for ((try t.advance(clock, ticks, &due)).due) |d| {
        try expect.equal(ats[i], d.at);
        try expect.equal(keys[i], d.key);
        i += 1;
    };
    try std.testing.expect(t.next(threes) == null);
    // fewer to come than there is room for
    try expect.equal(@as(usize, 1), t.coming(.fromRaw(1), &room).len);
}

test "the same advances give the same due, every time" {
    var runs: [2][32]u64 = undefined;
    for (&runs) |*run| {
        var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world", .rate = .{ .ticks = 5, .per = 7 } }}, .calendars = &.{persona} });
        defer t.deinit();
        _ = try t.every(clock, .{ .first = 1, .every = .{ .ticks = 3 } }, 1);
        _ = try t.every(clock, .{ .first = 1, .every = .{ .ticks = 3 } }, 2);
        _ = try t.every(clock, .{ .first = 2, .every = .{ .units = .{ .calendar = 0, .unit = 1, .n = 1 } }, .policy = .once }, 3);
        var buf: [32]Tide.Due = undefined;
        var n: usize = 0;
        for ([_]u64{ 3, 11, 0, 29, 2 }) |e| for ((try t.elapse(clock, e, buf[0 .. 32 - n])).due) |d| {
            run[n] = d.key * 1000 + d.at;
            n += 1;
        };
        @memset(run[n..], 0);
    }
    try expect.equalSlices(u64, &runs[0], &runs[1]);
}

test "any bytes restore or are refused, and a refusal changes nothing" {
    const shakedown = @import("shakedown");
    try shakedown.check(std.testing.allocator, {}, struct {
        fn one(_: void, case: *shakedown.Case) anyerror!void {
            var input: [512]u8 = undefined;
            const bytes = shakedown.gen.bytesInto(case.source, &input);
            var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world" }}, .calendars = &.{persona}, .room = 8 });
            defer t.deinit();
            _ = try t.at(clock, 5, 1);
            _ = snapshot.restore(&t, bytes) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => {
                    try expect.equal(@as(u64, 0), t.now(clock));
                    return;
                },
            };
            var buf: [16]Tide.Due = undefined;
            var left: ?u64 = 100;
            while (left) |ticks| left = (try t.advance(clock, ticks, &buf)).left;
        }
    }.one, .{});
}

const dream: Tide.ClockId = .fromRaw(1);
const post: Tide.PatternDecl = .{ .name = "letters", .pattern = .{ .ticks = &.{ 5, 40, 241 } } };

/// A tide with a schedule of every kind, one of them the story's and one paused, part of the way along.
fn everySchedule() !Tide {
    var t = try Tide.init(gpa, .{ .clocks = &.{ .{ .name = "world" }, .{ .name = "dream" } }, .calendars = &.{persona}, .patterns = &.{ post, club } });
    errdefer t.deinit();
    t.declared = &.{.{ .name = "market", .key = 7, .clock = clock, .what = .{ .instant = 400 } }};
    const market = try t.at(clock, 400, 7);
    t.slots[market.slot].declared = 0;
    _ = try t.at(dream, 900, 1);
    _ = try t.every(clock, .{ .first = 3, .every = .{ .ticks = 5 }, .times = 200 }, 2);
    _ = try t.every(clock, .{ .first = 1, .every = .{ .units = .{ .calendar = 0, .unit = 1, .n = 9 } }, .until = 5000, .policy = .once }, 3);
    _ = try t.every(clock, .{ .first = 0, .every = .{ .pattern = 0 } }, 4);
    _ = try t.every(clock, .{ .first = 0, .every = .{ .pattern = 1 } }, 5);
    try expect.equal(@as(u32, 1), t.pauseKey(1, true));
    try t.setRate(dream, .{ .ticks = 2, .per = 3 });
    var buf: [64]Tide.Due = undefined;
    _ = try t.elapse(dream, 10, &buf);
    try t.pause(dream, true);
    _ = try t.advance(clock, 130, &buf);
    return t;
}

test "a snapshot is written as 0.3.0 wrote it, and what 0.3.0 wrote is restored" {
    const written = @embedFile("testdata/snapshot-0.3.0.bin");
    var t = try everySchedule();
    defer t.deinit();
    const saved = try snapshot.write(&t, gpa);
    defer gpa.free(saved);
    try expect.equalSlices(u8, written, saved);
    var buf: [128]Tide.Due = undefined;
    var first: [128]Tide.Due = undefined;
    const due = (try t.advance(clock, 300, &first)).due;
    try std.testing.expect(due.len > 0);
    try expect.equal(snapshot.Report{}, try snapshot.restore(&t, written));
    try expect.equal(@as(u64, 130), t.now(clock));
    try expect.equal(@as(u64, 6), t.now(dream));
    const again = try snapshot.write(&t, gpa);
    defer gpa.free(again);
    try expect.equalSlices(u8, written, again);
    // what was to come comes as it did
    const got = (try t.advance(clock, 300, &buf)).due;
    try expect.equal(due.len, got.len);
    for (due, got) |x, y| {
        try expect.equal(x.key, y.key);
        try expect.equal(x.at, y.at);
        try expect.equal(x.count, y.count);
    }
}

test "a snapshot's count the bytes could not hold is refused before memory is reserved for it" {
    var t = try Tide.init(gpa, .{ .clocks = &.{.{ .name = "world" }} });
    defer t.deinit();
    var none: std.testing.FailingAllocator = .init(gpa, .{ .fail_index = 0 });
    t.gpa = none.allocator();
    defer t.gpa = gpa;
    const head = snapshot.magic ++ "\x03\x00";
    // the clocks, the calendars, the patterns, the declared and the schedules
    for ([_][]const u8{
        head ++ "\x20\x00",
        head ++ "\x00\x00" ++ "\x10\x00",
        head ++ "\x00\x00" ++ "\x00\x00" ++ "\xff\xff\xff\xff",
        head ++ "\x00\x00" ++ "\x00\x00" ++ "\x00\x00\x00\x00" ++ "\xff\xff\xff\xff",
        head ++ "\x00\x00" ++ "\x00\x00" ++ "\x00\x00\x00\x00" ++ "\x00\x00\x00\x00" ++ "\x01\x00\x00\x00\x00\x00\x00\x00" ++ "\xff\xff\xff\xff",
    }) |bytes| try expect.failure(error.BadSnapshot, snapshot.restore(&t, bytes));
}
