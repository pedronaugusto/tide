# tide

tide keeps a game's time: its clocks, its calendars and what is scheduled, as riverrun facts.

- Clocks the host advances, by ticks or by its own elapsed time at a rate (a ratio of integers, exact, with pause
  and rate zero for clocks only actions move). No clock runs backwards.
- Calendars declared as data: nested units of fixed or repeating sizes, named places, and cycles such as a week or
  a moon, with feast days a week does not count; several on one clock. Their counts and places are written as facts only
  when they change.
- Derived facts: time until or since a tick, and the drift between two clocks, in ticks or a calendar's units.
- Instants and recurrences on a heap per clock, due in a fixed order: every so many ticks or units, at several places
  in each week, the second Tuesday or the last Friday of a month, a list of days; a number of times, until a date or for
  ever, and any one paused. A jump's missed occurrences come due each or once, by the schedule's policy, and what comes
  next is told without moving a clock; nothing allocates after setup.
- Snapshots that restore a moment exactly, an earlier one included, matched by name.
- Calendars and schedules written in a story's `.river` files, registered with a story's build as one package,
  `tide.package`: the `calendar` kind of section, which declares the facts it keeps, and the schedule tags, judged
  and checked inside riverrun's checker, compiled into tide's block and loaded with `tide.fromStory`.
  The compiler side is the `tide-compiler` module, from `compiler(dep)` in tide's `build.zig`, on the one riverrun
  a story's build stands on.
- Played without the game by `riverrun play`, as the game keeps time: a clock the player moves (`:wait`) is moved
  by tide, the calendar's facts follow it, and each schedule that comes due on the way is told and its scene
  played.

A programmer starts with the guide, [docs/guide.md](docs/guide.md). A writer learns time from riverrun's manual,
whose chapter on it is tide's: [docs/manual/11-time.md](docs/manual/11-time.md). The design is
[docs/design.md](docs/design.md).

## Install

Requires Zig 0.17.1. tide stands on riverrun, each at this release:

```sh
bay add https://github.com/pedronaugusto/riverrun
bay add https://github.com/pedronaugusto/tide
```

Without [bay](https://github.com/pedronaugusto/bay):

```sh
zig fetch --save "git+https://github.com/pedronaugusto/riverrun#v0.3.1"
zig fetch --save "git+https://github.com/pedronaugusto/tide#v0.3.0"
```

The runtime is the `tide` module, on aegis and riverrun. A story's build that writes calendars and schedules in its
`.river` files lists `tide.package` in its vocabulary and hands `tide.compiler(dep)` to riverrun's `addStory` as the
`tide-compiler` package, both on the riverrun the build stands on.

## Usage

```zig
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
```

It prints:

```text
day 0, hour 18: the last ferry
day 1, hour 18: the last ferry
next on day 2, hour 18
```

A story can declare the calendar and the schedules itself, and have a scene told as it comes due. [docs/game](docs/game)
is a small whole game that does, with its build and its vocabulary: `zig build run` there plays it.

## Scope

tide owns game time. It reads no wall clock (the host passes elapsed time in), renders nothing and has no event
bus; a clock moves only when the host advances it, and never backwards.

## Testing

`bay test` runs the unit suite: clocks, rates, calendars, schedules and snapshots; the `.river` front end on stories
compiled through riverrun's `addStory`; properties of the compiled block (a plan written reads back as itself,
and any bytes read to a plan or are refused, a block whole or not at all); and the manual's chapter, its stories
checked and every run it shows pinned (`bay dev manual-test` alone).

## Stability

tide is 0.x and tracks Zig 0.17.x. A breaking change comes only in a minor release
(0.1 to 0.2), with a CHANGELOG entry saying what changed and what to write instead; a
patch release never breaks.

## Licence

MIT. See [LICENSE](LICENSE).
