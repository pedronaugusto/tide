//! tide's time as riverrun's tools run it when a story is played without
//! its game (`riverrun play`): the story's calendar loaded over the played
//! story's facts, its facts written from the start, and a clock the player
//! moves (`:wait`) moved by tide, so the calendar's facts and the time facts
//! follow it and every schedule that comes due on the way is told, in time
//! order, with the section it carries for the play to tell then.
//!
//! Moving a clock is the play's own `:wait`, since a `(clock)` fact is
//! riverrun's; tide moves it where it keeps it. The game's other calls into
//! tide that change what the story tells are offered as the play's commands:
//! `:cancel SECTION`, the game's `cancelKey`, a scene the story schedules taken
//! off the calendar, so it never comes due again; and `:pause SECTION` and
//! `:resume SECTION`, its `pauseKey`, one held back and let go on. `:next` is
//! its `coming`, as a calendar shown to the player reads it.

const std = @import("std");
const river = @import("riverrun-compiler");
const runtime = @import("riverrun");
const tide = @import("tide");

const facts = runtime.facts;
const story = runtime.story;

/// What `tide.package` runs as a story is played.
pub const running: river.Running = .{ .name = "tide", .start = start, .stop = stop, .advance = advance, .commands = &.{
    .{ .name = "cancel", .object = "scene", .help = "the game takes a scene the story schedules off the calendar: it comes due no more", .forms = scheduled, .run = cancel },
    .{ .name = "pause", .object = "scene", .help = "the game holds back a scene the story schedules: what falls meanwhile never comes due", .forms = scheduled, .run = pause },
    .{ .name = "resume", .object = "scene", .help = "the game lets a scene it paused come due again, from now on", .forms = scheduled, .run = resumed },
    .{ .name = "next", .help = "what comes next on each clock, at the most eight: nothing moves", .forms = alone, .run = coming },
} };

const State = struct { tide: tide.Tide, story: *const story.Story };

// The sections the story schedules, each once, in the order the story's block lists them.
fn scheduled(state: *anyopaque, a: std.mem.Allocator) error{OutOfMemory}![]const river.Running.Form {
    const st: *State = @ptrCast(@alignCast(state));
    const found = st.story.block(tide.block.name) orelse return &.{};
    // the block was read once already, when the time was loaded
    const plan = tide.block.read(a, found.bytes) catch return &.{};
    var out: std.ArrayList(river.Running.Form) = .empty;
    outer: for (plan.schedules) |p| {
        const name = st.story.section(.fromRaw(p.section)).name;
        for (out.items) |f| if (std.mem.eql(u8, f.object, name)) continue :outer;
        try out.append(a, .{ .object = name });
    }
    return out.items;
}

fn cancel(state: *anyopaque, form: usize, _: []const facts.Value, told: *river.Running.Told) error{ OutOfMemory, Refused, Stopped }!void {
    const s = try called(state, form, told);
    _ = s.tide.cancelKey(s.slot.key);
    try told.say(.{ .what = "cancelled", .name = s.name });
}

fn pause(state: *anyopaque, form: usize, _: []const facts.Value, told: *river.Running.Told) error{ OutOfMemory, Refused, Stopped }!void {
    const s = try called(state, form, told);
    if (s.slot.paused) return told.refuse("`{s}` is paused already", .{s.name});
    _ = s.tide.pauseKey(s.slot.key, true);
    try told.say(.{ .what = "paused", .name = s.name });
}

fn resumed(state: *anyopaque, form: usize, _: []const facts.Value, told: *river.Running.Told) error{ OutOfMemory, Refused, Stopped }!void {
    const s = try called(state, form, told);
    if (!s.slot.paused) return told.refuse("`{s}` is not paused", .{s.name});
    _ = s.tide.pauseKey(s.slot.key, false);
    const when = if (s.slot.live)
        try told.arena.print("next at {s} {d}", .{ s.tide.clocks[s.slot.clock.raw()].name, s.slot.what.due() })
    else
        "what it had left passed while it was paused: it comes due no more";
    try told.say(.{ .what = "resumed", .name = s.name, .words = &.{when} });
}

// A command of nothing named.
fn alone(_: *anyopaque, _: std.mem.Allocator) error{OutOfMemory}![]const river.Running.Form {
    return &.{.{}};
}

fn coming(state: *anyopaque, _: usize, _: []const facts.Value, told: *river.Running.Told) error{ OutOfMemory, Refused, Stopped }!void {
    const st: *State = @ptrCast(@alignCast(state));
    var none = true;
    for (st.tide.clocks, 0..) |c, i| {
        var room: [8]tide.Due = undefined;
        for (st.tide.coming(.fromRaw(@intCast(i)), &room)) |d| { // safe: max_clocks
            none = false;
            const when = try told.arena.print("at {s} {d}", .{ c.name, d.at });
            // safe: a play's schedules are the story's, whose keys are its sections
            try told.say(.{ .what = "next", .name = st.story.section(.fromRaw(@intCast(d.key))).name, .words = &.{when} });
        }
    }
    if (none) return told.refuse("nothing more comes due: every scene on the calendar has come for the last time, was cancelled or is paused", .{});
}

// A scene a command names, and the schedule that carries it.
const Called = struct { tide: *tide.Tide, name: []const u8, slot: *const tide.Tide.Slot };

// The scene of a command's form, refused where tide holds no schedule of it any more.
fn called(state: *anyopaque, form: usize, told: *river.Running.Told) error{ OutOfMemory, Refused }!Called {
    const st: *State = @ptrCast(@alignCast(state));
    const name = (try scheduled(state, told.arena))[form].object;
    const key = st.story.sectionNamed(name).?.raw();
    // a section's tags are one schedule, and a play makes none of its own
    for (st.tide.slots) |*s| if (s.live and s.key == key) return .{ .tide = &st.tide, .name = name, .slot = s };
    return told.refuse("`{s}` is on the calendar no more: it came due for the last time, or was cancelled", .{name});
}

fn start(gpa: std.mem.Allocator, game: river.Running.Game, told: *river.Running.Told) error{ OutOfMemory, Stopped }!?*anyopaque {
    if (game.story.block(tide.block.name) == null) return null;
    const st = try gpa.create(State);
    errdefer gpa.destroy(st);
    st.* = .{ .story = game.story, .tide = tide.fromStory(gpa, game.story, game.store, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return told.stop("tide could not load the story's time ({t}): this is tide's fault, not the story's", .{e}),
    } };
    errdefer st.tide.deinit();
    st.tide.sync() catch |e| return told.stop("tide could not write the calendar's facts ({t})", .{e});
    return st;
}

fn stop(gpa: std.mem.Allocator, state: *anyopaque) void {
    const st: *State = @ptrCast(@alignCast(state));
    st.tide.deinit();
    gpa.destroy(st);
}

// A clock tide keeps, moved on as far as the player says, and what came due on the way told, each with its section.
fn advance(state: *anyopaque, clock: facts.FactId, by: u64, told: *river.Running.Told) error{ OutOfMemory, Stopped }!bool {
    const st: *State = @ptrCast(@alignCast(state));
    const c = st.tide.clockOf(clock) orelse return false;
    const name = st.story.fact(clock).name;
    var due: [64]tide.Due = undefined;
    var left = by;
    while (true) {
        const moved = st.tide.advance(c, left, &due) catch |e| return told.stop("`{s}` could not move on {d} ({t})", .{ name, left, e });
        for (moved.due) |d| {
            const section: story.SectionId = .fromRaw(std.math.cast(u32, d.key) orelse return told.stop("a schedule came due for no section of the story", .{}));
            const when = if (d.count > 1)
                try told.arena.print("{d} times from {s} {d}, told as one", .{ d.count, name, d.at })
            else
                try told.arena.print("at {s} {d}", .{ name, d.at });
            try told.say(.{ .what = "due", .name = st.story.section(section).name, .words = &.{when}, .section = section });
        }
        if (moved.unwritten) |e| return told.stop("tide could not write the calendar's facts ({t})", .{e});
        left = moved.left orelse return true;
    }
}
