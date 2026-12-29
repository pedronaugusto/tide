//! A compiled story's time, loaded: tide's block read, checked against the
//! story it came with, and turned into the declarations `Tide.init` takes,
//! with each schedule the story declared taken. The names (clocks', units',
//! places') are the story's own, read from it, so nothing is said twice.

const std = @import("std");
const riverrun = @import("riverrun");
const block = @import("block.zig");
const calendar = @import("calendar.zig");
const schedule = @import("schedule.zig");
const Tide = @import("Tide.zig");

const story = riverrun.story;
const facts = riverrun.facts;

/// How much `fromStory` leaves room for beyond what the story declares.
pub const Options = struct {
    /// How many schedules the game may hold at once on top of the story's own, which always have their room.
    /// `RoomTooLarge` where the two together are past `Tide.max_room`.
    room: u32 = 1024,
};

/// What `fromStory` can fail with.
pub const Error = Tide.Error || block.Error || error{
    /// The story has no tide block: nothing in it declares time.
    NoTime,
    /// The block is of another version than this tide reads.
    WrongVersion,
    /// The block names a fact or a section the story does not have, or a fact of the wrong kind.
    NotThisStory,
};

/// The time `s` declares, its facts written through `store`. The tide frees on `deinit` what it made of the block; the
/// names are the story's own, so the bytes `s` was made from outlive the tide.
pub fn fromStory(gpa: std.mem.Allocator, s: *const story.Story, store: ?facts.Store, options: Options) Error!Tide {
    const found = s.block(block.name) orelse return error.NoTime;
    if (found.version != block.version) return error.WrongVersion;
    const arena = try gpa.create(std.heap.ArenaAllocator);
    arena.* = .init(gpa);
    var owned = true;
    defer if (owned) {
        arena.deinit();
        gpa.destroy(arena);
    };
    const a = arena.allocator();
    const plan = try block.read(a, found.bytes);
    const own: u32 = @intCast(plan.schedules.len); // safe: the block holds at most max_schedules
    var t: Tide = try .init(gpa, .{
        .clocks = try clocks(a, s, plan),
        .calendars = try calendars(a, s, plan),
        .derived = try derived(a, s, plan),
        .patterns = try patterns(a, s, plan),
        .room = std.math.add(u32, own, options.room) catch return error.RoomTooLarge,
        .store = store,
    });
    t.owned = arena;
    owned = false;
    errdefer t.deinit();
    const declared = try a.alloc(Tide.Declared, plan.schedules.len);
    var followed: u16 = 0;
    for (declared, plan.schedules, 0..) |*d, p, i| {
        if (p.section >= s.len(.sections) or p.clock >= t.clocks.len) return error.NotThisStory;
        const clock: Tide.ClockId = .fromRaw(p.clock);
        const token = if (p.every) |e| blk: {
            const every: schedule.Every = switch (e) {
                .ticks => |n| .{ .ticks = n },
                .units => |u| .{ .units = .{ .calendar = u.calendar, .unit = u.unit, .n = u.n } },
                .pattern => .{ .pattern = followed },
            };
            if (e == .pattern) followed +|= 1;
            break :blk try t.every(clock, .{ .first = p.first, .every = every, .times = p.times, .until = p.until, .policy = p.policy }, p.section);
        } else try t.at(clock, p.first, p.section);
        const slot = &t.slots[token.slot];
        slot.declared = @intCast(i); // safe: the block holds at most max_schedules
        d.* = .{ .name = s.section(.fromRaw(p.section)).name, .key = p.section, .clock = clock, .what = slot.what };
    }
    t.declared = declared;
    return t;
}

// The patterns the schedules follow, in the schedules' order, each by the name of the section that carries it.
fn patterns(a: std.mem.Allocator, s: *const story.Story, plan: block.Plan) Error![]const Tide.PatternDecl {
    var out: std.ArrayList(Tide.PatternDecl) = .empty;
    for (plan.schedules) |p| {
        const every = p.every orelse continue;
        if (every != .pattern) continue;
        if (p.section >= s.len(.sections)) return error.NotThisStory;
        try out.append(a, .{ .name = s.section(.fromRaw(p.section)).name, .pattern = every.pattern });
    }
    return out.items;
}

const Want = enum {
    int,
    /// A place: a `one of` where it has names, an int where its places are numbers.
    place,
};

fn factOf(s: *const story.Story, raw: u16, want: Want) Error!facts.FactId {
    if (raw >= s.len(.facts)) return error.NotThisStory;
    const id: facts.FactId = .fromRaw(raw);
    const d = s.fact(id);
    const ok = switch (want) {
        .int => d.kind == .int,
        .place => d.kind == .int or (d.kind == .one_of and d.enumeration != null),
    };
    if (!ok) return error.NotThisStory;
    return id;
}

fn optional(s: *const story.Story, raw: u16, want: Want) Error!?facts.FactId {
    if (raw == block.none16) return null;
    return try factOf(s, raw, want);
}

// The values of a `one of`, which name a unit's or a cycle's places; none where the places are numbers.
fn names(a: std.mem.Allocator, s: *const story.Story, place: ?facts.FactId) Error![]const []const u8 {
    const id = place orelse return &.{};
    if (s.fact(id).kind == .int) return &.{};
    const r = s.items(s.fact(id).enumeration.?);
    const out = try a.alloc([]const u8, r.len);
    for (out, 0..) |*n, k| n.* = s.item(r.start + @as(u32, @intCast(k))); // safe: an enumeration's few values
    return out;
}

fn clocks(a: std.mem.Allocator, s: *const story.Story, plan: block.Plan) Error![]const Tide.ClockDecl {
    const out = try a.alloc(Tide.ClockDecl, plan.clocks.len);
    for (out, plan.clocks) |*c, raw| {
        const id = try factOf(s, raw, .int);
        c.* = .{ .name = s.fact(id).name, .fact = id };
    }
    return out;
}

fn calendars(a: std.mem.Allocator, s: *const story.Story, plan: block.Plan) Error![]const Tide.CalendarDecl {
    const out = try a.alloc(Tide.CalendarDecl, plan.calendars.len);
    for (out, plan.calendars) |*c, p| {
        if (p.section >= s.len(.sections)) return error.NotThisStory;
        const units = try a.alloc(calendar.Unit, p.units.len);
        const counts = try a.alloc(?facts.FactId, p.units.len);
        const places = try a.alloc(?facts.FactId, p.units.len);
        for (units, counts, places, p.units) |*u, *count, *place, pu| {
            place.* = try optional(s, pu.place, .place);
            count.* = try optional(s, pu.count, .int);
            u.* = .{ .name = pu.name, .size = switch (pu.size) {
                .fixed => |n| .{ .fixed = n },
                .cycle => |sizes| .{ .cycle = sizes },
            }, .names = try names(a, s, place.*) };
        }
        const cycles = try a.alloc(calendar.Cycle, p.cycles.len);
        const cycle_places = try a.alloc(?facts.FactId, p.cycles.len);
        for (cycles, cycle_places, p.cycles) |*y, *place, py| {
            place.* = try optional(s, py.place, .place);
            const named = try names(a, s, place.*);
            // the last value is where the cycle does not count
            const own = if (py.outside.len > 0) named[0..named.len -| 1] else named;
            if (named.len > 0 and own.len == 0) return error.NotThisStory;
            y.* = .{ .name = py.name, .unit = py.unit, .length = py.length, .offset = py.offset, .names = own, .outside = py.outside };
        }
        c.* = .{
            .clock = .fromRaw(p.clock),
            .decl = .{ .name = s.section(.fromRaw(p.section)).name, .units = units, .cycles = cycles, .start = p.start },
            .binding = .{ .counts = counts, .places = places, .cycles = cycle_places },
        };
    }
    return out;
}

fn per(p: block.Per) Tide.Per {
    return switch (p) {
        .ticks => |n| .{ .ticks = n },
        .unit => |u| .{ .unit = .{ .calendar = .fromRaw(u.calendar), .unit = u.unit } },
    };
}

fn derived(a: std.mem.Allocator, s: *const story.Story, plan: block.Plan) Error![]const Tide.Derived {
    const out = try a.alloc(Tide.Derived, plan.derived.len);
    for (out, plan.derived) |*d, p| {
        const fact = try factOf(s, p.fact, .int);
        d.* = .{ .fact = fact, .what = switch (p.what) {
            .until => |m| .{ .until = .{ .clock = .fromRaw(m.clock), .at = m.at, .per = per(m.per) } },
            .since => |m| .{ .since = .{ .clock = .fromRaw(m.clock), .at = m.at, .per = per(m.per) } },
            .drift => |m| .{ .drift = .{ .a = .fromRaw(m.a), .b = .fromRaw(m.b), .per = m.per } },
        } };
    }
    return out;
}
