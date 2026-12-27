//! Two days at the landing: the game moves its clock on, tells each scene
//! that comes due, schedules one of its own, and goes back to an evening it
//! saved.

const std = @import("std");
const riverrun = @import("riverrun");
const tide = @import("tide");
const compiled = @import("story");

pub fn main(init: std.process.Init) !void {
    var buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    const out = &stdout.interface;

    const story: riverrun.story.Story = try .init(compiled.graph, .{});
    const words: riverrun.story.Strings = try .init(compiled.words, .{});
    var facts: riverrun.facts.Memory = try .init(init.gpa, try story.schema(init.arena.allocator()));
    defer facts.deinit();
    var session: riverrun.run.Session = try .init(init.gpa, &story, &words, facts.store(), &riverrun.run.Host.none, .{});
    defer session.deinit();

    // the calendar and the schedules the story declares, at hour 0
    var time = try tide.fromStory(init.gpa, &story, facts.store(), .{});
    defer time.deinit();
    try time.sync();
    const hour = time.clockNamed("hour").?;

    // a scene the game schedules itself, five hours from now: its key is the section to tell
    _ = try time.after(hour, 5, story.sectionNamed("fog").?.raw());

    try move(&time, hour, 18, &session, out);
    const saved = try tide.snapshot.write(&time, init.gpa);
    defer init.gpa.free(saved);
    try move(&time, hour, 24, &session, out);

    // back to the first evening: the clock, what is scheduled, and the calendar's facts
    _ = try tide.snapshot.restore(&time, saved);
    try out.print("Back at hour {d}, on day {d}.\n", .{ time.now(hour), facts.get(story.factNamed("day").?).int });
    try out.flush();
}

/// Moves the clock on, telling each scene that came due on the way.
fn move(time: *tide.Tide, clock: tide.ClockId, ticks: u64, session: *riverrun.run.Session, out: *std.Io.Writer) !void {
    var room: [8]tide.Due = undefined;
    var moved = try time.advance(clock, ticks, &room);
    while (true) {
        if (moved.unwritten) |refused| return refused;
        for (moved.due) |due| {
            try out.print("Hour {d}. ", .{due.at});
            try tell(session, .fromRaw(@intCast(due.key)), out); // safe: every key here is a section's
        }
        moved = try time.advance(clock, moved.left orelse return, &room);
    }
}

/// Says a scene, to its end.
fn tell(session: *riverrun.run.Session, scene: riverrun.story.SectionId, out: *std.Io.Writer) !void {
    try session.start(.fromRaw(0), scene);
    while (true) switch (try session.next(.fromRaw(0))) {
        .line => |line| try out.print("{s}\n", .{line.text}),
        .effects => |effects| for (effects) |effect| {
            _ = try riverrun.facts.apply(session.store, effect);
        },
        .end => return,
        .choices, .action => return error.NotOfThisStory, // its scenes offer none
    };
}
