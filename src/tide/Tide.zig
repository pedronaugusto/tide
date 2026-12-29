//! A game's time: its clocks, the calendars that read them, what is
//! scheduled on them, and the facts they keep current.
//!
//! The host moves a clock, by ticks (`advance`) or by its own elapsed time at
//! the clock's rate (`elapse`); no clock goes back. What came due on the way
//! is returned in time order, into the host's buffer, and the clock, its
//! calendars' places and the derived facts are written through the store,
//! each only when it changed. Rewinding is not a clock's: a host goes back by
//! restoring a saved moment, which rebuilds every schedule exactly as it was.

const std = @import("std");
const aegis = @import("aegis");
const facts = @import("riverrun").facts;
const rate_ = @import("rate.zig");
const calendar_ = @import("calendar.zig");
const queue_ = @import("queue.zig");
const schedule = @import("schedule.zig");
const pattern_ = @import("pattern.zig");

const Tide = @This();
const Calendar = calendar_.Calendar;
const Queue = queue_.Queue;
const FactId = facts.FactId;
pub const Rate = rate_.Rate;
pub const Recurrence = schedule.Recurrence;

pub const max_clocks = 32;
pub const max_calendars = 16;
pub const max_derived = 256;
pub const max_patterns = 1 << 16;
/// The most schedules tide holds at once.
pub const max_room = 1 << 20;
/// The furthest a clock counts: a clock fact is a riverrun int.
pub const max_tick = schedule.max_tick;

/// Which clock of a `Tide`: its place among those it was made with, from 0.
pub const ClockId = aegis.id.Id(enum { clock }, u8);
/// Which calendar of a `Tide`: its place among those it was made with, from 0.
pub const CalendarId = aegis.id.Id(enum { calendar }, u8);

pub const Error = error{
    OutOfMemory,
    TooManyClocks,
    TooManyCalendars,
    TooManyDerived,
    TooManyPatterns,
    RoomTooLarge,
    EmptyName,
    /// A clock's, a calendar's or a pattern's name of more than riverrun's `facts.max_name` bytes, which a snapshot
    /// keeps it by.
    NameTooLong,
    DuplicateName,
    UnknownClock,
    UnknownCalendar,
    /// A rate of zero `per`.
    BadRate,
    /// Facts named for a calendar's units or cycles it does not have.
    BadBinding,
    /// A recurrence with no step, a unit its calendar lacks, a calendar of another clock, a pattern that never comes,
    /// or an end before its first.
    BadRecurrence,
    /// A pattern of a round or a place its calendar lacks, with nothing in it, or whose ticks are not in order.
    BadPattern,
    /// A derived fact over a unit its calendar lacks, or a per of zero.
    BadDerived,
    /// Past `max_tick`.
    ClockOverflow,
    /// Every schedule's room is taken.
    NoRoom,
} || calendar_.Error || facts.SetError;

pub const ClockDecl = struct {
    name: []const u8,
    /// The `(clock)` fact it keeps: null for a clock only the host reads.
    fact: ?FactId = null,
    rate: Rate = .one,
};

/// The facts a calendar keeps, by unit and by cycle; a null or a missing one is kept by none.
pub const Binding = struct {
    /// Each unit's count since the calendar's zero: `day`.
    counts: []const ?FactId = &.{},
    /// Each unit's place in the next, a `one of` where the unit names its places: `slot`.
    places: []const ?FactId = &.{},
    /// Each cycle's place, a `one of` where it names them: `weekday`. A cycle that leaves units out has one value more,
    /// its last, for those.
    cycles: []const ?FactId = &.{},
};

pub const CalendarDecl = struct {
    clock: ClockId,
    decl: calendar_.Decl,
    binding: Binding = .{},
};

/// A pattern schedules may follow, by its name, which a snapshot keeps it by.
pub const PatternDecl = struct { name: []const u8, pattern: pattern_.Pattern };

/// What a derived fact is counted in: ticks, or a calendar's unit, counted by the units begun between.
pub const Per = union(enum) {
    ticks: u64,
    unit: struct { calendar: CalendarId, unit: u8 },
};

/// A tick of a clock, and what a span to or from it is counted in.
pub const Mark = struct { clock: ClockId, at: u64, per: Per };

/// Time arithmetic the story's language leaves out, kept as an int fact.
pub const Derived = struct {
    fact: FactId,
    what: union(enum) {
        /// How much is left until the clock reaches `at`, never below zero: `days_left` until the fifth of May.
        until: Mark,
        /// How much has passed since the clock reached `at`, zero before.
        since: Mark,
        /// How far clock `a` has run past clock `b`, in whole `per`s, negative when behind: 0 until a whole one either
        /// way.
        drift: struct { a: ClockId, b: ClockId, per: u64 },
    },
};

/// What a tide is made of. It is read where it is, never copied: every name, list and binding here, down to a
/// calendar's sizes, a unit's names and a pattern's places, outlives the tide.
pub const Options = struct {
    clocks: []const ClockDecl,
    calendars: []const CalendarDecl = &.{},
    derived: []const Derived = &.{},
    /// What a recurrence may follow where one step does not say it: `Every.pattern`, by its place here.
    patterns: []const PatternDecl = &.{},
    /// How many schedules may be held at once.
    room: u32 = 1024,
    /// Where the clocks', calendars' and derived facts are written; null writes none.
    store: ?facts.Store = null,
};

/// A schedule, as `at`, `after` and `every` give it.
pub const Token = struct { slot: u32, generation: u32 };

/// A schedule the story declares, as `fromStory` read it.
pub const Declared = struct {
    /// The section that carries it, by its name: what a snapshot knows the schedule by, for the key is the compiled
    /// story's and another build of the story numbers its sections anew.
    name: []const u8,
    /// The section's id in this story.
    key: u64,
    clock: ClockId,
    /// As declared, a recurrence at its first occurrence.
    what: schedule.What,
};

/// What came due.
pub const Due = struct {
    /// The host's, given when it was scheduled; the section's id, for a schedule the story declares.
    key: u64,
    token: Token,
    clock: ClockId,
    /// When it came due: for several occurrences come due as one, the first.
    at: u64,
    /// How many occurrences it stands for: one, or more under `.once`.
    count: u64,
};

pub const Advanced = struct {
    due: []const Due,
    /// Null when the clock went its whole way and everything due by then is in `due`. Otherwise the buffer filled and
    /// more is due: advance by this many ticks to go on, 0 where the clock is there already.
    left: ?u64,
    /// Why the store refused a fact, null when every fact that changed was written. The clock has moved and `due` is
    /// what came due all the same; that fact and those after it keep what they held until the clock's next advance,
    /// by 0 ticks too, or `sync` writes them.
    unwritten: ?facts.SetError = null,
};

pub const Clock = struct {
    name: []const u8,
    fact: ?FactId,
    now: u64 = 0,
    meter: rate_.Meter,
    queue: Queue,
    /// What its fact was last written as.
    written: ?u64 = null,
};

pub const Bound = struct {
    clock: ClockId,
    calendar: Calendar,
    binding: Binding,
    /// What was last written, to write only what changes.
    last: ?calendar_.Moment = null,
};

pub const Slot = struct {
    live: bool = false,
    generation: u32 = 0,
    key: u64 = 0,
    clock: ClockId = .fromRaw(0),
    order: u64 = 0,
    what: schedule.What = .{ .instant = 0 },
    /// Which of the story's schedules it is, by its place in `declared`; null for one the game made.
    declared: ?u32 = null,
    /// Held out of its clock's queue until it is resumed.
    paused: bool = false,
};

gpa: std.mem.Allocator,
store: ?facts.Store,
clocks: []Clock,
calendars: []Bound,
derived: []const Derived,
/// What each derived fact was last written as.
derived_last: []?i64,
patterns: []const PatternDecl,
slots: []Slot,
/// Each slot's place in its clock's queue.
places: []u32,
/// Slots free, the next taken from the end.
free: []u32,
free_len: u32,
/// The order the next schedule takes, so equal ticks come due as they were scheduled.
next_order: u64 = 0,
/// The schedules the story declares, come due and cancelled ones too; none for a tide made without a story.
declared: []const Declared = &.{},
/// What `fromStory` read the declarations into, freed with the tide.
owned: ?*std.heap.ArenaAllocator = null,

/// A tide at tick 0 of every clock, its facts not written until a clock is advanced or `sync` is called. What `options`
/// points at outlives it.
pub fn init(gpa: std.mem.Allocator, options: Options) Error!Tide {
    try validate(options);
    var t: Tide = .{
        .gpa = gpa,
        .store = options.store,
        .clocks = &.{},
        .calendars = &.{},
        .derived = options.derived,
        .derived_last = &.{},
        .patterns = options.patterns,
        .slots = &.{},
        .places = &.{},
        .free = &.{},
        .free_len = 0,
    };
    errdefer t.deinit();
    // each clock and calendar holds nothing until its own is made, so `deinit` frees what was made and no more
    t.clocks = try gpa.alloc(Clock, options.clocks.len);
    for (t.clocks, options.clocks) |*c, d| c.* = .{ .name = d.name, .fact = d.fact, .meter = .{ .rate = d.rate }, .queue = .{ .items = &.{} } };
    for (t.clocks) |*c| c.queue = try .init(gpa, options.room);
    t.calendars = try gpa.alloc(Bound, options.calendars.len);
    for (t.calendars, options.calendars) |*b, d| b.* = .{ .clock = d.clock, .calendar = .{ .decl = d.decl, .sums = @splat(&.{}) }, .binding = d.binding };
    for (t.calendars, options.calendars) |*b, d| b.calendar = try .init(gpa, d.decl);
    t.derived_last = try gpa.alloc(?i64, options.derived.len);
    @memset(t.derived_last, null);
    try t.validateDerived();
    try t.validatePatterns();
    t.slots = try gpa.alloc(Slot, options.room);
    @memset(t.slots, .{});
    t.places = try gpa.alloc(u32, options.room);
    @memset(t.places, queue_.none);
    t.free = try gpa.alloc(u32, options.room);
    t.freeAll();
    return t;
}

pub fn deinit(t: *Tide) void {
    for (t.clocks) |*c| c.queue.deinit(t.gpa);
    t.gpa.free(t.clocks);
    for (t.calendars) |*b| b.calendar.deinit(t.gpa);
    t.gpa.free(t.calendars);
    t.gpa.free(t.derived_last);
    t.gpa.free(t.slots);
    t.gpa.free(t.places);
    t.gpa.free(t.free);
    if (t.owned) |arena| {
        arena.deinit();
        t.gpa.destroy(arena);
    }
    t.* = undefined;
}

/// Every slot free, the lowest taken first.
pub fn freeAll(t: *Tide) void {
    for (t.free, 0..) |*f, i| f.* = @intCast(t.free.len - 1 - i); // safe: room is at most max_room
    t.free_len = @intCast(t.free.len); // safe: room is at most max_room
}

fn validate(o: Options) Error!void {
    if (o.clocks.len > max_clocks) return error.TooManyClocks;
    if (o.calendars.len > max_calendars) return error.TooManyCalendars;
    if (o.derived.len > max_derived) return error.TooManyDerived;
    if (o.patterns.len > max_patterns) return error.TooManyPatterns;
    if (o.room > max_room) return error.RoomTooLarge;
    for (o.clocks, 0..) |c, i| {
        if (c.name.len == 0) return error.EmptyName;
        if (c.name.len > facts.max_name) return error.NameTooLong;
        if (!c.rate.valid()) return error.BadRate;
        for (o.clocks[0..i]) |p| if (std.mem.eql(u8, p.name, c.name)) return error.DuplicateName;
    }
    for (o.calendars, 0..) |b, i| {
        if (!within(b.clock, o.clocks.len)) return error.UnknownClock;
        if (b.decl.name.len > facts.max_name) return error.NameTooLong;
        if (b.binding.counts.len > b.decl.units.len or b.binding.places.len > b.decl.units.len or b.binding.cycles.len > b.decl.cycles.len) return error.BadBinding;
        for (o.calendars[0..i]) |p| if (std.mem.eql(u8, p.decl.name, b.decl.name)) return error.DuplicateName;
    }
}

fn validateDerived(t: *const Tide) Error!void {
    for (t.derived) |d| switch (d.what) {
        .until, .since => |w| {
            try t.clockOk(w.clock);
            switch (w.per) {
                .ticks => |p| if (p == 0) return error.BadDerived,
                .unit => |u| {
                    if (!within(u.calendar, t.calendars.len)) return error.UnknownCalendar;
                    const b = t.calendars[u.calendar.raw()];
                    if (!b.clock.eql(w.clock) or u.unit >= b.calendar.decl.units.len) return error.BadDerived;
                },
            }
        },
        .drift => |w| {
            try t.clockOk(w.a);
            try t.clockOk(w.b);
            if (w.per == 0) return error.BadDerived;
        },
    };
}

fn validatePatterns(t: *const Tide) Error!void {
    var names: std.StringHashMapUnmanaged(void) = .empty;
    defer names.deinit(t.gpa);
    for (t.patterns) |*p| {
        if (p.name.len == 0) return error.EmptyName;
        if (p.name.len > facts.max_name) return error.NameTooLong;
        if ((try names.getOrPut(t.gpa, p.name)).found_existing) return error.DuplicateName;
        if (p.pattern == .places and p.pattern.places.calendar >= t.calendars.len) return error.UnknownCalendar;
        if (!pattern_.valid(p.pattern, t.calendarOf(p.pattern))) return error.BadPattern;
    }
}

// The calendar a pattern's places are of, which the tide has; null for a list of ticks.
fn calendarOf(t: *const Tide, p: pattern_.Pattern) ?*const Calendar {
    return if (p == .places) &t.calendars[p.places.calendar].calendar else null;
}

fn clockOk(t: *const Tide, c: ClockId) Error!void {
    if (!within(c, t.clocks.len)) return error.UnknownClock;
}

/// Whether `id` names one of `count` things: it comes before the count, by
/// the id's own order. A count past any id's range holds every id.
fn within(id: anytype, count: usize) bool {
    const limit = std.math.cast(@TypeOf(id.raw()), count) orelse return true;
    return id.compare(.fromRaw(limit)) == .lt;
}

// ---------------------------------------------------------------- reading

pub fn now(t: *const Tide, clock: ClockId) u64 {
    return t.clocks[clock.raw()].now;
}

pub fn calendar(t: *const Tide, id: CalendarId) *const Calendar {
    return &t.calendars[id.raw()].calendar;
}

/// A calendar's reading of its clock now.
pub fn moment(t: *const Tide, id: CalendarId) calendar_.Moment {
    const b = &t.calendars[id.raw()];
    return b.calendar.moment(t.now(b.clock));
}

pub fn clockNamed(t: *const Tide, name: []const u8) ?ClockId {
    for (t.clocks, 0..) |c, i| if (std.mem.eql(u8, c.name, name)) return .fromRaw(@intCast(i)); // safe: max_clocks
    return null;
}

/// The clock that keeps `fact` as its `(clock)` fact, if one does.
pub fn clockOf(t: *const Tide, fact: FactId) ?ClockId {
    for (t.clocks, 0..) |c, i| if (c.fact) |f| if (f.eql(fact)) return .fromRaw(@intCast(i)); // safe: max_clocks
    return null;
}

pub fn calendarNamed(t: *const Tide, name: []const u8) ?CalendarId {
    for (t.calendars, 0..) |b, i| if (std.mem.eql(u8, b.calendar.decl.name, name)) return .fromRaw(@intCast(i)); // safe: max_calendars
    return null;
}

// ---------------------------------------------------------------- rates

/// A clock's rate from now on: per tick of elapsed time, or `Rate.zero` for a clock moved only by `advance`.
pub fn setRate(t: *Tide, clock: ClockId, rate: Rate) Error!void {
    try t.clockOk(clock);
    if (!rate.valid()) return error.BadRate;
    t.clocks[clock.raw()].meter.set(rate);
}

/// Stops a clock's elapsed time, and starts it again: `advance` moves a paused clock all the same.
pub fn pause(t: *Tide, clock: ClockId, paused: bool) Error!void {
    try t.clockOk(clock);
    t.clocks[clock.raw()].meter.paused = paused;
}

// ---------------------------------------------------------------- scheduling

/// When `clock` reaches `tick`: due on the next advance if it already has.
pub fn at(t: *Tide, clock: ClockId, tick: u64, key: u64) Error!Token {
    try t.clockOk(clock);
    if (tick > max_tick) return error.ClockOverflow;
    return t.take(clock, key, .{ .instant = tick });
}

/// `ticks` from now on `clock`.
pub fn after(t: *Tide, clock: ClockId, ticks: u64, key: u64) Error!Token {
    try t.clockOk(clock);
    return t.at(clock, std.math.add(u64, t.now(clock), ticks) catch return error.ClockOverflow, key);
}

/// A recurrence on `clock`; one in a calendar's units, or by a pattern of its places, is of a calendar of the same
/// clock.
pub fn every(t: *Tide, clock: ClockId, r: Recurrence, key: u64) Error!Token {
    try t.clockOk(clock);
    if (!t.fits(clock, r)) return error.BadRecurrence;
    return t.take(clock, key, .{ .recurrence = schedule.begin(r, t.with(r)) catch return error.BadRecurrence });
}

/// Whether a recurrence on `clock` names a calendar or a pattern this tide has, of that clock.
pub fn fits(t: *const Tide, clock: ClockId, r: Recurrence) bool {
    const id = switch (r.every) {
        .ticks => return true,
        .units => |u| u.calendar,
        .pattern => |i| if (i >= t.patterns.len) return false else switch (t.patterns[i].pattern) {
            .places => |w| w.calendar,
            .ticks => return true,
        },
    };
    return id < t.calendars.len and t.calendars[id].clock.eql(clock);
}

/// What a held recurrence is worked out with. Scheduling (`every`) and restoring check what a recurrence names
/// (`fits`), and calendars and patterns live as long as tide, so they are there.
pub fn with(t: *const Tide, r: Recurrence) schedule.With {
    switch (r.every) {
        .ticks => return .{},
        .units => |u| {
            aegis.assert.invariant(u.calendar < t.calendars.len, "a held recurrence names one of tide's calendars: checked when scheduled or restored");
            return .{ .calendar = &t.calendars[u.calendar].calendar };
        },
        .pattern => |i| {
            aegis.assert.invariant(i < t.patterns.len, "a held recurrence names one of tide's patterns: checked when scheduled or restored");
            return .{ .calendar = t.calendarOf(t.patterns[i].pattern), .pattern = &t.patterns[i].pattern };
        },
    }
}

/// Takes a free slot for a schedule, in the order `next_order` gives.
pub fn take(t: *Tide, clock: ClockId, key: u64, what: schedule.What) Error!Token {
    if (t.free_len == 0) return error.NoRoom;
    t.free_len -= 1;
    const slot = t.free[t.free_len];
    const s = &t.slots[slot];
    s.* = .{ .live = true, .generation = s.generation +% 1, .key = key, .clock = clock, .order = t.next_order, .what = what };
    t.next_order += 1;
    t.clocks[clock.raw()].queue.push(t.places, .{ .at = what.due(), .order = s.order, .slot = slot });
    return .{ .slot = slot, .generation = s.generation };
}

/// Cancels a schedule; false when it already came due for the last time or was cancelled.
pub fn cancel(t: *Tide, token: Token) bool {
    const s = t.held(token) orelse return false;
    if (!s.paused) _ = t.clocks[s.clock.raw()].queue.remove(t.places, t.places[token.slot]);
    t.release(token.slot);
    return true;
}

// The slot a token's schedule has, null once it came due for the last time or was cancelled.
fn held(t: *const Tide, token: Token) ?*Slot {
    if (token.slot >= t.slots.len) return null;
    const s = &t.slots[token.slot];
    return if (s.live and s.generation == token.generation) s else null;
}

/// Cancels every schedule the host gave `key`; how many.
pub fn cancelKey(t: *Tide, key: u64) u32 {
    var n: u32 = 0;
    for (t.slots, 0..) |s, i| if (s.live and s.key == key) {
        n += @intFromBool(t.cancel(.{ .slot = @intCast(i), .generation = s.generation })); // safe: room is at most max_room
    };
    return n;
}

/// Pauses one schedule, or resumes it; false when it already came due for the last time or was cancelled.
///
/// What falls while it is paused never comes due, and is none of a recurrence's `times`. Resumed, a recurrence goes on
/// with the first occurrence it has from the clock's tick on. An instant the clock has passed is over then, as a
/// recurrence that ended meanwhile is, and its room is free.
pub fn pauseSchedule(t: *Tide, token: Token, paused: bool) bool {
    const s = t.held(token) orelse return false;
    if (s.paused == paused) return true;
    const c = &t.clocks[s.clock.raw()];
    if (paused) {
        _ = c.queue.remove(t.places, t.places[token.slot]);
        s.paused = true;
        return true;
    }
    if (s.what.due() < c.now) switch (s.what) {
        .instant => {
            t.release(token.slot);
            return true;
        },
        .recurrence => |*course| course.next = course.r.upTo(course.next, c.now - 1, std.math.maxInt(u64), t.with(course.r)).next orelse {
            t.release(token.slot);
            return true;
        },
    };
    s.paused = false;
    c.queue.push(t.places, .{ .at = s.what.due(), .order = s.order, .slot = token.slot });
    return true;
}

/// Pauses or resumes every schedule the host gave `key`, each as `pauseSchedule` does; how many there are.
pub fn pauseKey(t: *Tide, key: u64, paused: bool) u32 {
    var n: u32 = 0;
    for (t.slots, 0..) |s, i| if (s.live and s.key == key) {
        n += @intFromBool(t.pauseSchedule(.{ .slot = @intCast(i), .generation = s.generation }, paused)); // safe: room is at most max_room
    };
    return n;
}

// ---------------------------------------------------------------- what comes next

/// When a schedule next comes due; null where it comes no more or is paused.
pub fn next(t: *const Tide, token: Token) ?u64 {
    const s = t.held(token) orelse return null;
    return if (s.paused) null else s.what.due();
}

/// When the first of the schedules the host gave `key` next comes due; null where none does.
pub fn nextKey(t: *const Tide, key: u64) ?u64 {
    var first: ?u64 = null;
    for (t.slots) |s| if (s.live and !s.paused and s.key == key) {
        first = @min(first orelse s.what.due(), s.what.due());
    };
    return first;
}

/// The next things to come due on `clock`, as many as `out` holds or as there are, in the order they will: each
/// occurrence of a recurrence is one, whatever its policy. Nothing moves and nothing is written.
pub fn coming(t: *const Tide, clock: ClockId, out: []Due) []const Due {
    const q = &t.clocks[clock.raw()].queue;
    var n: usize = 0;
    for (q.items[0..q.len]) |e| {
        const s = &t.slots[e.slot];
        var due: Due = .{ .key = s.key, .token = .{ .slot = e.slot, .generation = s.generation }, .clock = clock, .at = e.at, .count = 1 };
        var what = s.what;
        // one that falls after all of a full `out` ends its schedule's: those after it fall later still
        while (t.placed(out, &n, due)) switch (what) {
            .instant => break,
            .recurrence => |*course| {
                course.made += 1;
                if (course.left() == 0) break;
                course.next = course.r.after(course.next, t.with(course.r)) orelse break;
                due.at = course.next.at;
            },
        };
    }
    return out[0..n];
}

// Puts `due` in its place among the first `n` of `out`, the last falling off a full one; false where its place is past
// the end.
fn placed(t: *const Tide, out: []Due, n: *usize, due: Due) bool {
    var i = n.*;
    while (i > 0 and t.sooner(due, out[i - 1])) i -= 1;
    if (i == out.len) return false;
    if (n.* < out.len) n.* += 1;
    std.mem.copyBackwards(Due, out[i + 1 .. n.*], out[i .. n.* - 1]);
    out[i] = due;
    return true;
}

// Whether `a` comes due before `b`: by tick, then as they were scheduled.
fn sooner(t: *const Tide, a: Due, b: Due) bool {
    return a.at < b.at or (a.at == b.at and t.slots[a.token.slot].order < t.slots[b.token.slot].order);
}

fn release(t: *Tide, slot: u32) void {
    t.slots[slot].live = false;
    t.free[t.free_len] = slot;
    t.free_len += 1;
}

// ---------------------------------------------------------------- moving time

/// Moves `clock` on by `ticks`, returning what came due on the way in time order. If `out` fills with more due, the
/// clock stops where it is and `left` says how far it still has to go: a host goes on until it is null, with an `out`
/// of one place at least.
///
///     var a = try t.advance(clock, ticks, &buf);
///     while (true) {
///         for (a.due) |d| play(d);
///         a = try t.advance(clock, a.left orelse break, &buf);
///     }
///
/// An error is given before anything moves: a fact the store refuses is told in `unwritten`, beside what came due.
pub fn advance(t: *Tide, clock: ClockId, ticks: u64, out: []Due) Error!Advanced {
    try t.clockOk(clock);
    const c = &t.clocks[clock.raw()];
    const target = std.math.add(u64, c.now, ticks) catch return error.ClockOverflow;
    if (target > max_tick) return error.ClockOverflow;
    var n: usize = 0;
    while (c.queue.peek()) |e| {
        if (e.at > target) break;
        if (n == out.len) {
            c.now = @max(c.now, e.at);
            return .{ .due = out[0..n], .left = target - c.now, .unwritten = t.refusal(clock) };
        }
        c.now = @max(c.now, e.at);
        out[n] = t.pop(clock, target);
        n += 1;
    }
    c.now = target;
    return .{ .due = out[0..n], .left = null, .unwritten = t.refusal(clock) };
}

// Writes the facts that changed with `clock`, and gives why the store refused one, if it did.
fn refusal(t: *Tide, clock: ClockId) ?facts.SetError {
    t.write(clock, false) catch |e| return e;
    return null;
}

/// Moves `clock` on by the host's elapsed time, at its rate. The fraction of a tick left over is kept for the next
/// call, and is as it was where an error is given.
pub fn elapse(t: *Tide, clock: ClockId, elapsed: u64, out: []Due) Error!Advanced {
    try t.clockOk(clock);
    var meter = t.clocks[clock.raw()].meter;
    const moved = try t.advance(clock, meter.convert(elapsed), out);
    t.clocks[clock.raw()].meter = meter;
    return moved;
}

// Takes the first entry off the clock's queue as what came due, and queues a recurrence's next occurrence.
fn pop(t: *Tide, clock: ClockId, target: u64) Due {
    const q = &t.clocks[clock.raw()].queue;
    const e = q.remove(t.places, 0);
    const s = &t.slots[e.slot];
    const due: Due = .{ .key = s.key, .token = .{ .slot = e.slot, .generation = s.generation }, .clock = clock, .at = e.at, .count = 1 };
    switch (s.what) {
        .instant => {
            t.release(e.slot);
            return due;
        },
        .recurrence => |*course| {
            const reckoned = t.with(course.r);
            const passed: Recurrence.Passed = if (course.r.policy == .once)
                course.r.upTo(course.next, target, course.left(), reckoned)
            else
                .{ .count = 1, .next = course.r.after(course.next, reckoned) };
            course.made += passed.count;
            var d = due;
            d.count = passed.count;
            const following = if (course.left() == 0) null else passed.next;
            if (following) |f| {
                course.next = f;
                q.push(t.places, .{ .at = f.at, .order = e.order, .slot = e.slot });
            } else t.release(e.slot);
            return d;
        },
    }
}

// ---------------------------------------------------------------- facts

/// Writes every fact tide keeps, whether it changed or not: after the host loads, or makes a new store. It stops at
/// the first the store refuses: called again, it writes them all.
pub fn sync(t: *Tide) facts.SetError!void {
    for (t.clocks, 0..) |_, i| try t.write(.fromRaw(@intCast(i)), true); // safe: max_clocks
}

// The facts that read `clock`: the clock's own, its calendars', and the derived facts over it.
fn write(t: *Tide, clock: ClockId, force: bool) facts.SetError!void {
    const store = t.store orelse return;
    const c = &t.clocks[clock.raw()];
    if (c.fact) |f| if (force or c.written != c.now) {
        try store.set(f, .{ .int = @intCast(c.now) }); // safe: below max_tick
        c.written = c.now;
    };
    for (t.calendars) |*b| if (b.clock.eql(clock)) try writeCalendar(store, b, c.now, force);
    for (t.derived, t.derived_last) |d, *last| {
        if (!reads(d, clock)) continue;
        const v = t.derive(d);
        if (!force and last.* != null and last.*.? == v) continue;
        try store.set(d.fact, .{ .int = v });
        last.* = v;
    }
}

fn writeCalendar(store: facts.Store, b: *Bound, tick: u64, force: bool) facts.SetError!void {
    // written in part, its facts hold no one moment, so the next write compares with none and writes each
    errdefer b.last = null;
    const m = b.calendar.moment(tick);
    const old = b.last;
    const decl = b.calendar.decl;
    for (b.binding.counts, 0..) |f, i| if (f) |id| {
        if (force or old == null or old.?.counts[i] != m.counts[i]) try store.set(id, .{ .int = @intCast(@min(m.counts[i], max_tick)) }); // safe: clamped
    };
    for (b.binding.places, 0..) |f, i| if (f) |id| {
        if (force or old == null or old.?.places[i] != m.places[i]) try store.set(id, place(decl.units[i].names.len, m.places[i]));
    };
    for (b.binding.cycles, 0..) |f, j| if (f) |id| {
        if (force or old == null or old.?.cycles[j] != m.cycles[j]) try store.set(id, place(decl.cycles[j].names.len, m.cycles[j]));
    };
    b.last = m;
}

// A place: a `one of` where it has names, a number where it has none. Where a cycle does not count is one past its
// last.
fn place(names: usize, v: u64) facts.Value {
    if (names > 0) return .{ .one_of = @intCast(v) }; // safe: at most names, which are at most max_names
    return .{ .int = @intCast(@min(v, max_tick)) }; // safe: clamped
}

fn reads(d: Derived, clock: ClockId) bool {
    return switch (d.what) {
        .until, .since => |w| w.clock.eql(clock),
        .drift => |w| w.a.eql(clock) or w.b.eql(clock),
    };
}

/// A derived fact's value now.
pub fn derive(t: *const Tide, d: Derived) i64 {
    return switch (d.what) {
        .until => |w| t.between(w.per, t.now(w.clock), w.at),
        .since => |w| t.between(w.per, w.at, t.now(w.clock)),
        .drift => |w| blk: {
            const a: i128 = t.now(w.a);
            const b: i128 = t.now(w.b);
            break :blk @intCast(@divTrunc(a - b, w.per)); // safe: both at most max_tick
        },
    };
}

// How many `per`s from `from` to `to`, zero when `to` is earlier: whole ticks counted, or units begun.
fn between(t: *const Tide, per: Per, from: u64, to: u64) i64 {
    if (to <= from) return 0;
    const n = switch (per) {
        .ticks => |p| (to - from) / p,
        .unit => |u| blk: {
            const cal = t.calendar(u.calendar);
            break :blk cal.moment(to).counts[u.unit] - cal.moment(from).counts[u.unit];
        },
    };
    return @intCast(@min(n, max_tick)); // safe: clamped
}

test {
    _ = @import("tide_test.zig");
}
