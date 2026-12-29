const std = @import("std");
const tide = @import("tide");

pub fn main(init: std.process.Init) !void {
    var buffer: [256]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);

    // a clock that ticks by the hour, and a calendar that reads it in days
    const hour: tide.ClockId = .fromRaw(0);
    const hollin: tide.CalendarId = .fromRaw(0);
    var time: tide.Tide = try .init(init.gpa, .{
        .clocks = &.{.{ .name = "hour" }},
        .calendars = &.{.{ .clock = hour, .decl = .{ .name = "hollin", .units = &.{ .{ .name = "hour", .size = .{ .fixed = 1 } }, .{ .name = "day", .size = .{ .fixed = 24 } } } } }},
    });
    defer time.deinit();

    // the last ferry leaves at six in the evening, every day
    const last_ferry = 1;
    _ = try time.every(hour, .{ .first = 18, .every = .{ .ticks = 24 } }, last_ferry);

    // the game moves its clock on by two days
    var room: [8]tide.Due = undefined;
    for ((try time.advance(hour, 48, &room)).due) |due| {
        const at = time.calendar(hollin).moment(due.at);
        try stdout.interface.print("day {d}, hour {d}: the last ferry\n", .{ at.counts[1], at.places[0] });
    }
    // and says when it next leaves, without moving it
    for (time.coming(hour, room[0..1])) |due| {
        const at = time.calendar(hollin).moment(due.at);
        try stdout.interface.print("next on day {d}, hour {d}\n", .{ at.counts[1], at.places[0] });
    }
    try stdout.interface.flush();
}
