# Changelog

All notable changes are documented here, following Keep a Changelog 1.1.0.

## [Unreleased]

## [0.3.1] - 2027-01-02

### Changed

- Pins riverrun 0.3.1; developed on preflight 0.29.0.

### Fixed

- A count in a compiled story's block, or of a snapshot's clocks or calendars, that the bytes after it could not hold is
  refused (`Malformed`, `BadSnapshot`) before memory is reserved for it.

## [0.3.0] - 2026-12-29

### Breaking

- A save's time is written in a new form, version 3 (`snapshot.version`): `snapshot.restore` refuses one that 0.2.3
  wrote, with `BadSnapshot`, and leaves the tide as it was: the clocks and schedules of such a save are not read. Its
  facts are saved apart, and are not refused by this.
- The block is version 2 (`block.version`): a story is compiled again.
- In a story, a comma in `at` stands between two times: `[at sunday, evening]` is `[at sunday evening]`. `until` and
  `since` take one time.
- `[every month] [at friday]` comes on the first Friday of every month, where it came on the first one's date.
- `until` is a tag of tide's (`keys`, `package`), so a vocabulary that has one of its own by that name renames it.
- A cycle leaves out units: `calendar.Calendar.outside`, `calendar.Cycle.outside` and `block.Cycle.outside`, each with a
  default. `calendar.Moment.cycles` holds a cycle's length on a unit it leaves out. `calendar.Error` has `BadOutside`
  and `TooManyOutside`.
- `calendar.Want.what` has a member `nth`, `schedule.Every` one `pattern`, and `schedule.Refused` has `NeverComes` and
  `EndsFirst`: a `switch` that lists them all names it.
- `Tide.Error` has `BadPattern` and `TooManyPatterns`, and with those of `calendar.Error` so have `snapshot.Error`,
  `LoadError` and what gives them: `Calendar.init` (`calendar.Calendar.init`), `Tide.init`, `Tide.setRate`,
  `Tide.pause`, `Tide.at`, `Tide.after`, `Tide.every`, `Tide.take`, `Tide.advance`, `Tide.elapse`, `fromStory` and
  `snapshot.restore`.
- `Tide.Recurrence.occurrence` (`Recurrence.occurrence`, `schedule.Recurrence.occurrence`) is
  `Tide.Recurrence.numbered`, which gives a `schedule.Occurrence`. `Tide.Recurrence.upTo` (`Recurrence.upTo`,
  `schedule.Recurrence.upTo`) takes the occurrence to count from and how many at the most, and gives how many passed
  and the next. `schedule.firstDue` is `schedule.begin`, which gives the recurrence at its first occurrence. These and
  `schedule.valid` take a `schedule.With`, the calendar and the pattern, where they took a calendar.
- A recurrence may end: `schedule.Recurrence.until` and `block.Schedule.until`, with a default.
  `block.Schedule.every` is a `block.Every`.
- `Tide.calendarFor` is `Tide.with`, and `Tide.take` takes no tick. `Tide.Slot.what` and `Tide.Declared.what` are a
  `schedule.What`. `Tide` has a field more, `Tide.patterns`, without a default: `Tide.init` makes it.
  `Tide.Slot.paused` and `Tide.Options.patterns` are new with a default.

### Added

- Feast days outside the week: a cycle leaves out the units its `outside` names, `[outside midwinter, midsummer]` in a
  story, and goes on after them. Its fact is `outside` there.
- Patterns (`tide.Pattern`): a schedule at several places in each round, `[every week] [at tuesday noon, friday]`; at
  the nth of a cycle's places in a longer unit, `[every month] [at second tuesday]`, `[at last friday]`; or at a list of
  times, `[at day 3, day 9 evening]`. The game's own follow one by `Options.patterns` and `schedule.Every.pattern`.
- A recurrence ends at a tick, `schedule.Recurrence.until`; in a story `[every day] [at evening] [until day 30]`, which
  takes in the whole of the time it names. One that ends before it begins is refused.
- One schedule is paused and resumed, `Tide.pauseSchedule` and `Tide.pauseKey`: what falls meanwhile never comes due. A
  snapshot keeps it paused, and a play has `:pause SCENE` and `:resume SCENE`.
- What comes next, with no clock moved: `Tide.coming`, the next things due on a clock in their order, `Tide.next` and
  `Tide.nextKey`, when one schedule next comes. A play has `:next`.
- `Calendar.nextOf`, `momentOf`, `repeats`, `down` and `sizeOf`, in the calendar's own ticks.

### Changed

- `Calendar.next` goes from place to place it wants instead of unit by unit, and says at once that a time never comes,
  where it looked through a million units first.
- A step of a calendar's units keeps every place in them: noon on the thirty-first is noon on a shorter month's last
  day, where it was that day's last tick, and the first of March is that in a leap year too.
- A schedule of the story's that a save cannot be matched to in its new form comes due as the story declares it now,
  where it was dropped.
- Pins aegis 0.7.0 and riverrun 0.3.0.

## [0.2.3] - 2026-12-27

### Changed

- Pins riverrun 0.2.3.

## [0.2.2] - 2026-12-27

### Added

- `docs/game`, a small whole game that keeps its time with tide, and [docs/guide.md](docs/guide.md), which goes
  through it: add tide, move the clock, schedule a scene, save.
- The README has a Usage, a short program.
- The package carries the stories of the manual's time chapter (`docs/manual/stories`, `docs/manual/mistakes`), and
  its build the runs the chapter shows, `manual_runs`, for a package that adds to riverrun's program.

### Changed

- Pins riverrun 0.2.2.
- The README's fetch lines name the release, and the release of riverrun it stands on.
- The manual's time chapter opens with what puts tide in a game.
- Every name a module exports has a doc comment.

## [0.2.1] - 2026-12-25

### Changed

- Pins riverrun 0.2.1.

### Fixed

- tide compiles for 32-bit targets, WebAssembly among them, where the riverrun 0.2.0 it pinned stopped at an alignment error.

## [0.2.0] - 2026-12-25

### Breaking

- `advance` and `elapse` give what came due when the store refuses a fact: `Advanced.unwritten` is why, null when every
  fact was written, where the call returned the error alone. An error is given before the clock moves. Read
  `unwritten` where the error was caught; the clock's next advance, or `sync`, writes what was not.
- `Tide.Advanced.left` is null when everything due has come, and otherwise the ticks still to go, 0 where the clock is
  there and more is due at that tick. A host loops on `while (a.left) |left|`, where `while (a.left > 0)` stopped short
  of what a full buffer left at the last tick.
- `tide.snapshot.version` is 2: a snapshot names the story's schedules by their sections, and one saved by 0.1 is
  `BadSnapshot`.
- `snapshot.restore` tells a fact the store refuses in `Report.unwritten`, tide at the saved moment, where it returned
  the error alone. An error is given before anything changes.
- `sync` returns `facts.SetError`, the store's errors alone.
- `LoadOptions.room` is how many schedules the game holds on top of the story's own, where it counted the story's among
  them: give `fromStory` the game's number alone. A story loads with any number of schedules the compiler takes, in
  `riverrun play` too.
- `Tide.Error` holds `NameTooLong`, and with it `LoadError`, `snapshot.Error` and what these calls return: `Tide.init`,
  `Tide.advance`, `Tide.elapse`, `Tide.after`, `Tide.at`, `Tide.every`, `Tide.pause`, `Tide.setRate` and `Tide.take`.
  A `switch` over every error needs a prong for it. `Tide.sync` returns none of them any more, as said above.
- The checker's tags in `tide-compiler`'s `keys` that take a number (`size`, `start`, `length`, `offset`, `interval`,
  `times`) take a whole one, 0 or more: a story that wrote `[start 1.5]` is refused where it is written.

### Added

- `tide.snapshot.Report.missing_schedules`: the schedules a patched story declares that the saved one did not. They
  come due as declared, from the saved moment on.
- `Tide.declared`, the schedules the story declares, and `Tide.Declared`.

### Changed

- Pins aegis 0.6.0 and riverrun 0.2.0.

### Fixed

- A snapshot restored under a patched story brings each of the story's schedules back for the scene that carries it,
  by the scene's name, where it kept the section ids of the story it was saved from. One whose scene is gone, or
  schedules nothing any more, is counted in `Report.dropped_schedules`.
- A clock a little behind another has a `drift` of 0 until it is a whole span behind, as one ahead has: it read -1
  from the first tick.
- A clock's or a calendar's name longer than a name in riverrun, 256 bytes, is `NameTooLong` from `Tide.init`, where a
  snapshot could not have kept one past 65,535.
- `elapse` that returns an error leaves the clock's fraction of a tick as it was, so the same time handed over again
  is not counted in part twice.
- A calendar's facts written in part, the store refusing one, are all written the next time, one back at an earlier
  value among them.
- `riverrun play` tells the scenes that came due before it stops on a fact that is not written.
- `:wait` past what a clock counts is refused, and the play goes on, as for a clock tide does not keep; the play
  stopped.
- `Tide.init` that refuses a calendar, or runs out of memory, frees what it had made and returns the error.
- A calendar's cycle may stand above the unit it goes round: the calendar and its schedules are kept the same.
- A story's unit may have as many sizes as a calendar takes, 4,800, a four-hundred-year cycle of months: the block
  holds them all.
- `Calendar.next` finds the first tick at or after `from` where every place holds, `from` itself in the middle of a
  unit among them, and from tick 0 where the calendar's `start` falls inside a unit: `[start 2]` with `[at sunday]`.
- A time in the day a clock starts in, `[start 2]` with `[at day 0 evening]`, is found, where the checker refused the
  day as before the calendar's start; one over before the clock starts, `[at day 0 morning]`, is refused as that.
- A time that names the places of more units or cycles than a calendar holds is told as one it does not know, beside
  the calendar's own error, where the checker crashed.
- A size in a unit's list, or a cycle's `length`, past 4,294,967,295 is told as too large, where it was told as zero;
  a calendar with no unit, or more names than it takes, is told in words.
- A snapshot whose orders no tide gave, a slot's not below the next, or the next past what a tide counts, is
  `BadSnapshot`, and changes nothing.
- A recurrence in a calendar's units whose next occurrence no count holds comes due no more.
- A story that declares more than 32 `(clock)` facts is refused by the checker, at the first past them.
- A schedule whose step is past what a clock counts is refused where it is written.
- A schedule of one time past what a clock counts is refused by the checker, as a recurrence's first is.

## [0.1.1] - 2026-12-20

### Changed

- Pins riverrun 0.1.1 and aegis 0.5.1.
- Development on preflight 0.23.1, the workflow generated for it; `site` in ci/preflight.json says what the package
  is in a release's `site.json`.

## [0.1.0] - 2026-12-20

### Added

- Clocks the host advances, by ticks or by elapsed time at an exact rate, with pause and rate zero; no clock runs
  backwards.
- Calendars declared as data: nested units of fixed or repeating sizes, named places and cycles, several on one
  clock, written as facts only when they change.
- Derived facts: time until or since a tick, and the drift between two clocks.
- Instants and recurrences on a heap per clock, due in a fixed order; a jump's missed occurrences come due each or
  once, by the schedule's policy; nothing allocates after setup.
- Snapshots that restore a moment exactly.
- Scheduled scenes in a story, cancelled by the game with `:cancel` in `riverrun play`; the checker refuses a
  schedule by the runtime's own rule (`times 0`, an `interval` of 0, a first time past what a clock counts).
- The manual's chapter on time, [docs/manual/11-time.md](docs/manual/11-time.md), every block held by the test step.

### Changed

- Pins aegis 0.5.0 and riverrun 0.1.0, and requires Zig 0.17.1 (`minimum_zig_version`), the
  family's Zig; development on preflight 0.21.1 and shakedown 0.8.0, with the release tier's Linux legs laid out by
  their measured seconds (`legs_seconds` in ci/workflow.json).
- preflight is a development dependency alone, where `.dependencies` listed it too: a game that depends on tide
  no longer fetches preflight and its tools.
- The properties over any bytes, the block read and a saved state restored, run under shakedown's `check`, where
  they ran on `std.testing.fuzz`: a failure shrinks to a tape that replays it.
