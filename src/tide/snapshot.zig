//! A saved moment of tide: every clock's tick, rate, pause and carried
//! fraction, and every schedule with its order, whether it is paused, and a
//! recurrence's next occurrence. A clock's tick is a riverrun fact too; the snapshot keeps it
//! as well, so tide alone restores a moment exactly, and a restore writes
//! the facts back from it.
//!
//! Clocks, calendars and patterns are matched by name, and a schedule the story
//! declares by the name of the section that carries it, so a save survives a
//! game that adds or renames one, and what no longer matches is reported, not
//! guessed. A schedule the game made keeps the key the game gave it.
//! A restore may go back in time: it replaces every schedule with the saved
//! ones, so what follows comes due exactly as it did the first time. A
//! refused snapshot changes nothing.
//!
//!     "TIDESNAP" version:u16
//!     clocks:u16   { name now:u64 ticks:u32 per:u32 carry:u64 paused:u8 }
//!     calendars:u16 { name }
//!     patterns:u32 { name }
//!     declared:u32 { name }
//!     next_order:u64
//!     slots:u32    { clock:u16 paused:u8 whose order:u64 kind:u8 instant | recurrence }
//!     whose      = 0 key:u64 | 1 declared:u64
//!     instant    = at:u64
//!     recurrence = first:u64 every times:end until:end policy:u8 next:u64 made:u64
//!     every      = 0 step:u64 | 1 calendar:u16 unit:u8 n:u64 | 2 pattern:u16 due:u64
//!     end        = has:u8 n:u64
//!     name       = len:u16 bytes
//!
//! The declared are the story's schedules, those that will come due no more
//! among them, which is how a restore tells one that is spent from one the
//! saved story did not have. A pattern's next occurrence is saved as its tick,
//! for only the pattern it was could work it out. Every slot's order is below next_order, and
//! next_order at most max_order. Little-endian throughout.

const std = @import("std");
const facts = @import("riverrun").facts;
const Tide = @import("Tide.zig");
const schedule = @import("schedule.zig");
const queue = @import("queue.zig");

pub const magic = "TIDESNAP";
pub const version: u16 = 3;
/// The furthest a saved tide's orders go: it has as many again to give before a u64 runs out.
const max_order: u64 = std.math.maxInt(i64);

pub const Error = error{
    OutOfMemory,
    /// Not a tide snapshot, of another version, cut short, or holding what no snapshot holds.
    BadSnapshot,
    /// More schedules than this tide has room for.
    NoRoom,
} || Tide.Error;

/// What a restore could not match.
pub const Report = struct {
    /// Clocks saved that this tide no longer has; their schedules are dropped.
    dropped_clocks: u32 = 0,
    /// Clocks this tide has that the save did not: they keep their tick.
    missing_clocks: u32 = 0,
    /// Schedules on a dropped clock, in a calendar's units that no longer fit, by a pattern that is gone, or of a
    /// section the story schedules no more.
    dropped_schedules: u32 = 0,
    /// Schedules this tide's story declares that the saved one did not, or whose saved form it dropped. What they
    /// declare from the saved moment on comes due.
    missing_schedules: u32 = 0,
    /// Why the store refused a fact, null when every fact was written. Tide is at the saved moment all the same;
    /// `Tide.sync` writes its facts again.
    unwritten: ?facts.SetError = null,
};

pub fn write(t: *const Tide, gpa: std.mem.Allocator) error{OutOfMemory}![]u8 {
    // the schedules in the order they were scheduled, so a restore queues them alike
    var live: std.ArrayList(u32) = .empty;
    defer live.deinit(gpa);
    for (t.slots, 0..) |s, i| if (s.live) try live.append(gpa, @intCast(i)); // safe: room is at most max_room
    std.mem.sort(u32, live.items, t, struct {
        fn before(tide: *const Tide, a: u32, b: u32) bool {
            return tide.slots[a].order < tide.slots[b].order;
        }
    }.before);
    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    writeAll(t, &out.writer, live.items) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

fn writeAll(t: *const Tide, w: *std.Io.Writer, live: []const u32) std.Io.Writer.Error!void {
    try w.writeAll(magic);
    try w.writeInt(u16, version, .little);
    try w.writeInt(u16, @intCast(t.clocks.len), .little); // safe: max_clocks
    for (t.clocks) |c| {
        try name(w, c.name);
        try w.writeInt(u64, c.now, .little);
        try w.writeInt(u32, c.meter.rate.ticks, .little);
        try w.writeInt(u32, c.meter.rate.per, .little);
        try w.writeInt(u64, c.meter.carry, .little);
        try w.writeByte(@intFromBool(c.meter.paused));
    }
    try w.writeInt(u16, @intCast(t.calendars.len), .little); // safe: max_calendars
    for (t.calendars) |b| try name(w, b.calendar.decl.name);
    try w.writeInt(u32, @intCast(t.patterns.len), .little); // safe: max_patterns
    for (t.patterns) |p| try name(w, p.name);
    try w.writeInt(u32, @intCast(t.declared.len), .little); // safe: at most the block's max_schedules
    for (t.declared) |d| try name(w, d.name);
    try w.writeInt(u64, t.next_order, .little);
    try w.writeInt(u32, @intCast(live.len), .little); // safe: room is at most max_room
    for (live) |i| try slot(w, t.slots[i]);
}

fn name(w: *std.Io.Writer, s: []const u8) std.Io.Writer.Error!void {
    try w.writeInt(u16, @intCast(s.len), .little); // safe: at most facts.max_name, held by Tide.init and by the story's reader
    try w.writeAll(s);
}

fn slot(w: *std.Io.Writer, s: Tide.Slot) std.Io.Writer.Error!void {
    try w.writeInt(u16, s.clock.raw(), .little);
    try w.writeByte(@intFromBool(s.paused));
    try w.writeByte(@intFromBool(s.declared != null));
    try w.writeInt(u64, s.declared orelse s.key, .little);
    try w.writeInt(u64, s.order, .little);
    switch (s.what) {
        .instant => |at| {
            try w.writeByte(0);
            try w.writeInt(u64, at, .little);
        },
        .recurrence => |rec| {
            try w.writeByte(1);
            try w.writeInt(u64, rec.r.first, .little);
            switch (rec.r.every) {
                .ticks => |p| {
                    try w.writeByte(0);
                    try w.writeInt(u64, p, .little);
                },
                .units => |u| {
                    try w.writeByte(1);
                    try w.writeInt(u16, u.calendar, .little);
                    try w.writeByte(u.unit);
                    try w.writeInt(u64, u.n, .little);
                },
                .pattern => |i| {
                    try w.writeByte(2);
                    try w.writeInt(u16, i, .little);
                    try w.writeInt(u64, rec.next.at, .little);
                },
            }
            for ([_]?u64{ rec.r.times, rec.r.until }) |end| {
                try w.writeByte(@intFromBool(end != null));
                try w.writeInt(u64, end orelse 0, .little);
            }
            try w.writeByte(@backingInt(rec.r.policy));
            try w.writeInt(u64, rec.next.k, .little);
            try w.writeInt(u64, rec.made, .little);
        },
    }
}

// ---------------------------------------------------------------- reading

const SavedClock = struct { name: []const u8, now: u64, meter: @import("rate.zig").Meter };

/// The game's key, or the schedule of the story's by its place in the saved declared.
const Whose = union(enum) { game: u64, story: u32 };

const SavedSlot = struct { clock: u16, paused: bool, whose: Whose, order: u64, what: schedule.What };

const Saved = struct {
    clocks: []SavedClock,
    calendars: [][]const u8,
    patterns: [][]const u8,
    declared: [][]const u8,
    next_order: u64,
    slots: []SavedSlot,

    fn deinit(s: *Saved, gpa: std.mem.Allocator) void {
        gpa.free(s.clocks);
        gpa.free(s.calendars);
        gpa.free(s.patterns);
        gpa.free(s.declared);
        gpa.free(s.slots);
    }
};

/// Puts tide back at the saved moment, and writes its facts from it. An error is given before anything changes: a
/// fact the store refuses is told in the report.
pub fn restore(t: *Tide, bytes: []const u8) Error!Report {
    var r: Reader = .{ .bytes = bytes };
    var saved = try read(t, &r);
    defer saved.deinit(t.gpa);
    if (r.at != bytes.len) return error.BadSnapshot;
    var resolved = try resolve(t, saved);
    defer resolved.slots.deinit(t.gpa);
    if (resolved.slots.items.len > t.slots.len) return error.NoRoom;
    return apply(t, saved, resolved);
}

// The fewest bytes a name and a slot take, so a count no bytes could hold is refused before anything is made for it.
const name_bytes = 2;
const slot_bytes = 29;

fn read(t: *const Tide, r: *Reader) Error!Saved {
    if (!std.mem.eql(u8, try r.take(magic.len), magic)) return error.BadSnapshot;
    if (try r.int(u16) != version) return error.BadSnapshot;
    const n_clocks = try r.int(u16);
    if (n_clocks > Tide.max_clocks) return error.BadSnapshot;
    const clocks = try t.gpa.alloc(SavedClock, n_clocks);
    errdefer t.gpa.free(clocks);
    for (clocks) |*c| {
        c.name = try r.name();
        c.now = try r.int(u64);
        const ticks = try r.int(u32);
        const per = try r.int(u32);
        const carry = try r.int(u64);
        const paused = try r.int(u8);
        if (c.now > Tide.max_tick or per == 0 or carry >= per or paused > 1) return error.BadSnapshot;
        c.meter = .{ .rate = .{ .ticks = ticks, .per = per }, .carry = carry, .paused = paused == 1 };
    }
    const n_calendars = try r.int(u16);
    if (n_calendars > Tide.max_calendars) return error.BadSnapshot;
    const calendars = try t.gpa.alloc([]const u8, n_calendars);
    errdefer t.gpa.free(calendars);
    for (calendars) |*c| c.* = try r.name();
    const patterns = try t.gpa.alloc([]const u8, try r.count(name_bytes));
    errdefer t.gpa.free(patterns);
    for (patterns) |*p| p.* = try r.name();
    const declared = try t.gpa.alloc([]const u8, try r.count(name_bytes));
    errdefer t.gpa.free(declared);
    for (declared) |*d| d.* = try r.name();
    const next_order = try r.int(u64);
    if (next_order > max_order) return error.BadSnapshot;
    const slots = try t.gpa.alloc(SavedSlot, try r.count(slot_bytes));
    errdefer t.gpa.free(slots);
    const held_by: Counts = .{ .clocks = n_clocks, .calendars = n_calendars, .patterns = patterns.len, .declared = declared.len };
    for (slots) |*s| s.* = try readSlot(r, held_by, next_order);
    return .{ .clocks = clocks, .calendars = calendars, .patterns = patterns, .declared = declared, .next_order = next_order, .slots = slots };
}

// How many of each a slot may name.
const Counts = struct { clocks: usize, calendars: usize, patterns: usize, declared: usize };

fn readSlot(r: *Reader, of: Counts, next_order: u64) Error!SavedSlot {
    const clock = try r.int(u16);
    if (clock >= of.clocks) return error.BadSnapshot;
    const paused = try r.int(u8);
    const of_story = try r.int(u8);
    if (paused > 1 or of_story > 1) return error.BadSnapshot;
    const key = try r.int(u64);
    if (of_story == 1 and key >= of.declared) return error.BadSnapshot;
    const whose: Whose = if (of_story == 1) .{ .story = @intCast(key) } else .{ .game = key }; // safe: below a u32 count
    const order = try r.int(u64);
    if (order >= next_order) return error.BadSnapshot;
    switch (try r.int(u8)) {
        0 => {
            const at = try r.int(u64);
            if (at > Tide.max_tick) return error.BadSnapshot;
            return .{ .clock = clock, .paused = paused == 1, .whose = whose, .order = order, .what = .{ .instant = at } };
        },
        1 => {
            const first = try r.int(u64);
            var due: u64 = 0;
            const every: schedule.Every = switch (try r.int(u8)) {
                0 => .{ .ticks = try r.int(u64) },
                1 => .{ .units = .{ .calendar = std.math.cast(u8, try r.int(u16)) orelse return error.BadSnapshot, .unit = try r.int(u8), .n = try r.int(u64) } },
                2 => blk: {
                    const pattern = try r.int(u16);
                    due = try r.int(u64);
                    if (pattern >= of.patterns or due > Tide.max_tick) return error.BadSnapshot;
                    break :blk .{ .pattern = pattern };
                },
                else => return error.BadSnapshot,
            };
            if (every == .units and every.units.calendar >= of.calendars) return error.BadSnapshot;
            const times = try r.end();
            const until = try r.end();
            const policy = try r.int(u8);
            const next = try r.int(u64);
            const made = try r.int(u64);
            if (first > Tide.max_tick or policy > 1) return error.BadSnapshot;
            if (times) |n| if (made >= n) return error.BadSnapshot;
            if (until) |last| if (due > last) return error.BadSnapshot;
            const rec: schedule.Recurrence = .{ .first = first, .every = every, .times = times, .until = until, .policy = @fromBackingInt(@intCast(policy)) };
            return .{ .clock = clock, .paused = paused == 1, .whose = whose, .order = order, .what = .{ .recurrence = .{ .r = rec, .next = .{ .k = next, .at = due }, .made = made } } };
        },
        else => return error.BadSnapshot,
    }
}

// A schedule this tide takes.
const Held = struct { clock: Tide.ClockId, paused: bool = false, key: u64, declared: ?u32, order: u64, what: schedule.What };

// The tide's by their names, each by its place.
const ByName = std.StringHashMapUnmanaged(u32);

// What a snapshot is to this tide: the clocks it has of the saved, the schedules it takes and what matched nothing.
const Resolved = struct {
    clocks: [Tide.max_clocks]?Tide.ClockId = @splat(null),
    slots: std.ArrayList(Held) = .empty,
    next_order: u64,
    report: Report = .{},
};

// Matches the saved with this tide by name, changing nothing.
fn resolve(t: *const Tide, saved: Saved) error{OutOfMemory}!Resolved {
    var out: Resolved = .{ .next_order = saved.next_order };
    errdefer out.slots.deinit(t.gpa);
    const report = &out.report;
    for (saved.clocks, 0..) |c, i| {
        out.clocks[i] = t.clockNamed(c.name);
        if (out.clocks[i] == null) report.dropped_clocks += 1;
    }
    for (t.clocks) |c| {
        var found = false;
        for (saved.clocks) |sc| found = found or std.mem.eql(u8, sc.name, c.name);
        if (!found) report.missing_clocks += 1;
    }
    // the story's schedules by their section's name, each with whether the saved story declared it
    var by_name: ByName = .empty;
    defer by_name.deinit(t.gpa);
    var patterns: ByName = .empty;
    defer patterns.deinit(t.gpa);
    for (t.patterns, 0..) |p, i| try patterns.put(t.gpa, p.name, @intCast(i)); // safe: at most max_patterns
    for (t.declared, 0..) |d, i| try by_name.put(t.gpa, d.name, @intCast(i)); // safe: at most the block's max_schedules
    const known = try t.gpa.alloc(bool, t.declared.len);
    defer t.gpa.free(known);
    @memset(known, false);
    for (saved.declared) |n| if (by_name.get(n)) |i| {
        known[i] = true;
    };
    for (saved.slots) |s| try out.slots.append(t.gpa, held(t, saved, &out.clocks, &by_name, &patterns, s) orelse {
        report.dropped_schedules += 1;
        // a section that still schedules, but not so that what was saved fits it, is taken as the story declares it now
        if (s.whose == .story) if (by_name.get(saved.declared[s.whose.story])) |i| {
            known[i] = false;
        };
        continue;
    });
    // what the story gained since, after what was saved: what is over by then is over
    for (t.declared, known, 0..) |d, was, i| if (!was) {
        report.missing_schedules += 1;
        const what = from(t, d.what, nowOf(t, saved, d.clock)) orelse continue;
        try out.slots.append(t.gpa, .{ .clock = d.clock, .key = d.key, .declared = @intCast(i), .order = out.next_order, .what = what }); // safe: as above
        out.next_order += 1;
    };
    return out;
}

// A saved schedule in this tide; null where its clock, its calendar's unit, its pattern or its section is gone.
fn held(t: *const Tide, saved: Saved, clocks: []const ?Tide.ClockId, by_name: *const ByName, patterns: *const ByName, s: SavedSlot) ?Held {
    const clock = clocks[s.clock] orelse return null;
    const what = remap(t, s.what, saved, patterns, clock) orelse return null;
    const declared: ?u32 = switch (s.whose) {
        .game => null,
        .story => |i| by_name.get(saved.declared[i]) orelse return null,
    };
    const key = if (declared) |i| t.declared[i].key else s.whose.game;
    return .{ .clock = clock, .paused = s.paused, .key = key, .declared = declared, .order = s.order, .what = what };
}

// Where `clock` is once the saved moment is back: a clock the save does not have keeps its tick.
fn nowOf(t: *const Tide, saved: Saved, clock: Tide.ClockId) u64 {
    const c = t.clocks[clock.raw()];
    for (saved.clocks) |sc| if (std.mem.eql(u8, sc.name, c.name)) return sc.now;
    return c.now;
}

// What a declared schedule still has to come from tick `now` on, null where nothing.
fn from(t: *const Tide, what: schedule.What, now: u64) ?schedule.What {
    if (what.due() >= now) return what;
    if (what == .instant) return null;
    var course = what.recurrence;
    const passed = course.r.upTo(course.next, now - 1, course.left(), t.with(course.r));
    course.made += passed.count;
    if (course.left() == 0) return null;
    course.next = passed.next orelse return null;
    return .{ .recurrence = course };
}

// Replaces tide's clocks' state and every schedule with the resolved, for which there is room, then writes the facts.
fn apply(t: *Tide, saved: Saved, resolved: Resolved) Error!Report {
    var report = resolved.report;
    for (saved.clocks, 0..) |c, i| if (resolved.clocks[i]) |id| {
        const clock = &t.clocks[id.raw()];
        clock.now = c.now;
        clock.meter = c.meter;
    };
    for (t.clocks) |*c| {
        c.queue.len = 0;
        c.written = null;
    }
    @memset(t.places, queue.none);
    for (t.slots) |*s| s.live = false;
    t.freeAll();
    for (resolved.slots.items) |s| {
        // taken in the order it had, so equal ticks come due as they did
        t.next_order = s.order;
        const token = try t.take(s.clock, s.key, s.what);
        t.slots[token.slot].declared = s.declared;
        if (s.paused) _ = t.pauseSchedule(token, true);
    }
    t.next_order = resolved.next_order;
    for (t.calendars) |*b| b.last = null;
    @memset(t.derived_last, null);
    t.sync() catch |e| {
        report.unwritten = e;
    };
    return report;
}

// A saved schedule with the calendar or the pattern it names, by name, in this tide, and its next occurrence worked
// out; null when it no longer fits.
fn remap(t: *const Tide, what: schedule.What, saved: Saved, patterns: *const ByName, clock: Tide.ClockId) ?schedule.What {
    if (what == .instant) return what;
    var course = what.recurrence;
    switch (course.r.every) {
        .ticks => {},
        .units => |*u| u.calendar = (t.calendarNamed(saved.calendars[u.calendar]) orelse return null).raw(),
        .pattern => |*i| i.* = @intCast(patterns.get(saved.patterns[i.*]) orelse return null), // safe: below max_patterns
    }
    if (!t.fits(clock, course.r)) return null;
    const with = t.with(course.r);
    if (!schedule.valid(course.r, with)) return null;
    // a pattern's comes due when it was to, and goes on as the pattern is now
    if (course.r.every != .pattern) course.next = course.r.numbered(course.next.k, with) orelse return null;
    return .{ .recurrence = course };
}

const Reader = struct {
    bytes: []const u8,
    at: usize = 0,

    fn take(r: *Reader, n: usize) Error![]const u8 {
        if (r.bytes.len - r.at < n) return error.BadSnapshot;
        const out = r.bytes[r.at..][0..n];
        r.at += n;
        return out;
    }

    fn int(r: *Reader, comptime T: type) Error!T {
        const b = try r.take(@sizeOf(T));
        return std.mem.readInt(T, b[0..@sizeOf(T)], .little);
    }

    // How many times or until when, null for no end.
    fn end(r: *Reader) Error!?u64 {
        const is = try r.int(u8);
        const n = try r.int(u64);
        if (is > 1) return error.BadSnapshot;
        return if (is == 1) n else null;
    }

    // A count of records of at least `each` bytes, no more than the bytes left could hold.
    fn count(r: *Reader, each: usize) Error!usize {
        const n = try r.int(u32);
        if (n > (r.bytes.len - r.at) / each) return error.BadSnapshot;
        return n;
    }

    fn name(r: *Reader) Error![]const u8 {
        const n = try r.int(u16);
        return r.take(n);
    }
};
