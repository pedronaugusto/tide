# tide in a game

For the programmer. This guide goes through a small whole game, [docs/game](game): a landing where a ferry leaves
every evening. `zig build run` there plays it. What a writer does with time is
[the manual's chapter](manual/11-time.md).

## Add it

tide stands on riverrun, each at this release:

```text
bay add https://github.com/pedronaugusto/riverrun
bay add https://github.com/pedronaugusto/tide
```

Without [bay](https://github.com/pedronaugusto/bay):

```text
zig fetch --save "git+https://github.com/pedronaugusto/riverrun#v0.3.1"
zig fetch --save "git+https://github.com/pedronaugusto/tide#v0.3.0"
```

The story stands on riverrun too, and it must be the same one: two different ones are refused when the game is built.

The vocabulary lists what the story may use:

```zig
const riverrun = @import("riverrun-compiler");
const tide = @import("tide-compiler");
```

```zig
pub const packages: []const riverrun.Package = &.{tide.package};
```

The build compiles the story with tide's compiler side, `tide-compiler`, asked for by `riverrun.building(b)`:

```zig
const river = b.dependency("riverrun", riverrun.building(b));
const time = @import("tide").compiler(b.dependency("tide", riverrun.building(b))) orelse return;
const story = riverrun.addStory(b, river, .{
    .files = &.{b.path("story/main.river")},
    .vocabulary = b.path("src/vocabulary.zig"),
    .packages = &.{.{ .name = "tide-compiler", .module = time }},
});
b.installArtifact(story.program);
```

The game imports the runtime, `tide`, beside `riverrun` and the compiled story:

```zig
.imports = &.{
    .{ .name = "riverrun", .module = b.dependency("riverrun", .{ .target = target, .optimize = optimize }).module("riverrun") },
    .{ .name = "tide", .module = b.dependency("tide", .{ .target = target, .optimize = optimize }).module("tide") },
    .{ .name = "story", .module = story.module },
},
```

`story.program` is `riverrun`, with this vocabulary: `zig-out/bin/riverrun play story/main.river` plays the story
without the game.

## Load the time

`tide.fromStory` reads the calendars and the schedules the story declares. `sync` writes the calendar's facts, so the
story can read them before the clock first moves.

```zig
// the calendar and the schedules the story declares, at hour 0
var time = try tide.fromStory(init.gpa, &story, facts.store(), .{});
defer time.deinit();
try time.sync();
const hour = time.clockNamed("hour").?;
```

## Move the clock

The game moves the clock, never the story. `advance` moves it by ticks, keeps the calendar's facts, and gives what
came due on the way, in order. When there is more than the buffer holds, `left` says how far the clock still has to go.

```zig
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
```

What the story scheduled carries its section as `key`, so the game tells that section. A clock that follows real time
is moved by `elapse`, at the rate `setRate` gives. `coming` gives what will come due next, for a calendar on the screen,
and moves nothing.

## Schedule a scene

The story schedules with its tags. The game schedules with `at`, `after` and `every`, and gives the key:

```zig
// a scene the game schedules itself, five hours from now: its key is the section to tell
_ = try time.after(hour, 5, story.sectionNamed("fog").?.raw());
```

Each returns a token, which `cancel` takes back. `pauseSchedule` holds one back and lets it go on: what falls while it
is paused never comes due. `cancelKey` and `pauseKey` do the same by the key, for the scenes the story schedules.

## Save

`tide.snapshot.write` keeps every clock and everything scheduled. `restore` puts them back and writes the calendar's
facts. The rest of the facts are riverrun's to save, with `facts.snapshot`; restore those first.

```zig
const saved = try tide.snapshot.write(&time, init.gpa);
defer init.gpa.free(saved);
```

```zig
// back to the first evening: the clock, what is scheduled, and the calendar's facts
_ = try tide.snapshot.restore(&time, saved);
```

`restore` returns a report of what the save had and the story no longer has.

## What it prints

```text
Hour 5. Fog comes down the river, and the far bank is gone.
Hour 18. Last ferry over! Last one tonight!
Hour 42. Last ferry over! Last one tonight!
Back at hour 18, on day 0.
```

Quests beside time are cairn's. [Its game](https://github.com/pedronaugusto/cairn/tree/main/docs/game) has both.
