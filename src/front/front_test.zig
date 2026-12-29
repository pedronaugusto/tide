//! A calendar written in `.river`, checked and compiled with tide registered
//! as a game's vocabulary registers it, loaded and advanced: what a game's
//! build and its run do with tide.

const std = @import("std");
const expect = @import("shakedown").expect;
const riverrun = @import("riverrun-compiler");
const runtime = @import("riverrun");
const tide = @import("tide");
const vocabulary = @import("vocabulary.zig");
const running = @import("running.zig").running;
const shakedown = @import("shakedown");
const tools = @import("riverrun-tools");

const gpa = std.testing.allocator;
const check = riverrun.check;

/// A vocabulary with tide registered and nothing of a game's own.
const Vocabulary = struct {
    pub const options: check.Options = .{};
    pub const packages: []const riverrun.Package = &.{vocabulary.package};
};
const joined = riverrun.join(Vocabulary);

/// A school year as Persona keeps one: four slots a day, a seven-day week, a deadline, and a friend who asks on
/// Sunday evenings.
pub const school = @embedFile("testdata/school.river");

pub const Built = struct {
    arena: std.heap.ArenaAllocator,
    diags: riverrun.syntax.Diagnostics,
    /// The story's one file, as read.
    tree: ?*const riverrun.syntax.ast.File = null,
    checked: ?check.Checked = null,
    compiled: ?riverrun.compile.Compiled = null,

    pub fn deinit(b: *Built) void {
        if (b.compiled) |*c| c.deinit(gpa);
        if (b.checked) |*c| c.deinit();
        b.diags.deinit(gpa);
        b.arena.deinit();
    }

    /// Where a diagnostic is, as a line and a column.
    pub fn at(b: *const Built, d: riverrun.syntax.source.Diagnostic) riverrun.syntax.Place {
        return b.tree.?.place(d.span);
    }

    /// An error with this message, at this place.
    fn has(b: *const Built, line: u32, col: u32, message: []const u8) !void {
        for (b.diags.list.items) |d| if (d.severity == .err and b.at(d).line == line and b.at(d).col == col and std.mem.eql(u8, d.message, message)) return;
        for (b.diags.list.items) |d| std.debug.print("{d}:{d}: {s}\n", .{ b.at(d).line, b.at(d).col, d.message });
        return error.TestMissingDiagnostic;
    }

    /// The one error there is, which must be this one.
    fn only(b: *const Built, line: u32, col: u32, message: []const u8) !void {
        if (b.diags.errors() != 1) for (b.diags.list.items) |d| std.debug.print("{d}:{d}: {s}\n", .{ b.at(d).line, b.at(d).col, d.message });
        try expect.equal(@as(usize, 1), b.diags.errors());
        for (b.diags.list.items) |d| if (d.severity == .err) {
            try std.testing.expectEqualStrings(message, d.message);
            try expect.equal(line, b.at(d).line);
            try expect.equal(col, b.at(d).col);
        };
        try std.testing.expect(b.compiled == null);
    }
};

/// Reads, checks (riverrun's checker, tide's within it) and, when nothing is wrong, compiles `text`.
pub fn build(text: []const u8) !Built {
    var b: Built = .{ .arena = .init(gpa), .diags = .{} };
    errdefer b.deinit();
    const tree = try b.arena.allocator().create(riverrun.syntax.ast.File);
    tree.* = try riverrun.syntax.parse(b.arena.allocator(), gpa, &b.diags, 0, "school.river", text);
    b.tree = tree;
    b.checked = try check.run(gpa, &b.diags, tree[0..1], joined.options);
    if (b.diags.errors() == 0) b.compiled = try riverrun.compile.run(gpa, &b.diags, &b.checked.?, .{ .passes = joined.passes });
    return b;
}

/// The vocabulary tide's development compiles its stories with (tools/vocabulary.zig): the game's `phone` key, with
/// tide registered.
const StoryVocabulary = struct {
    const schema: check.Schema = .{ .keys = &.{.{ .name = "phone", .on = .{ .section = true } }} };
    pub const options: check.Options = .{ .schema = &schema };
    pub const packages: []const riverrun.Package = &.{vocabulary.package};
};
const story_vocabulary = riverrun.join(StoryVocabulary);

fn replaced(text: []const u8, from: []const u8, to: []const u8) ![]u8 {
    try std.testing.expect(std.mem.find(u8, text, from) != null);
    return std.mem.replaceOwned(u8, gpa, text, from, to);
}

test "a calendar in the story is compiled, loaded and kept: Sunday evening comes, and Ryuji asks" {
    var b = try build(school);
    defer b.deinit();
    for (b.diags.list.items) |d| if (d.severity == .err) std.debug.print("{d}:{d}: {s}\n", .{ b.at(d).line, b.at(d).col, d.message });
    try expect.equal(@as(usize, 0), b.diags.errors());
    const s: runtime.story.Story = try .init(b.compiled.?.graph, .{});
    const words: runtime.story.Strings = try .init(b.compiled.?.words, .{});
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var memory: runtime.facts.Memory = try .init(gpa, try s.schema(arena.allocator()));
    defer memory.deinit();
    var t = try tide.fromStory(gpa, &s, memory.store(), .{});
    defer t.deinit();
    try t.sync();
    const turn = t.clockNamed("turn").?;
    // the calendar's own facts, in the scope it names
    const weekday = s.factNamed("weekday").?;
    const slot = s.factNamed("slot").?;
    const days_left = s.factNamed("days_left").?;
    try std.testing.expectEqualStrings("time", s.scope(s.fact(weekday).scope));
    try expect.equal(@as(u16, 0), memory.get(weekday).one_of);
    try expect.equal(@as(i64, 34), memory.get(days_left).int);

    // six days and three slots: Sunday evening, the schedule's first occurrence
    var due: [8]tide.Due = undefined;
    const a = try t.advance(turn, 26, &due);
    try expect.equal(@as(usize, 0), a.due.len);
    const b2 = try t.advance(turn, 1, &due);
    try expect.equal(@as(usize, 1), b2.due.len);
    try expect.equal(@as(u64, s.sectionNamed("ramen").?.raw()), b2.due[0].key);
    try expect.equal(@as(u16, 6), memory.get(weekday).one_of);
    try expect.equal(@as(u16, 3), memory.get(slot).one_of);
    // the deadline counts the days begun before it: from day 6 to day 34
    try expect.equal(@as(i64, 28), memory.get(days_left).int);

    // what the schedule's section says, now that its condition holds
    var session: runtime.run.Session = try .init(gpa, &s, &words, memory.store(), &runtime.run.Host.none, .{});
    defer session.deinit();
    const flow: runtime.run.FlowId = .fromRaw(0);
    try session.start(flow, s.sectionNamed("ramen").?);
    try std.testing.expectEqualStrings("yo. ramen?", (try session.next(flow)).line.text);

    // a week on, it comes due again; five times in all
    var total: usize = 1;
    for (0..6) |_| total += (try t.advance(turn, 28, &due)).due.len;
    try expect.equal(@as(usize, 5), total);
}

/// A year of two months of three days with a feast day after each, outside the week of four days.
const harptos =
    \\facts:
    \\  turn: int   (clock)
    \\== harptos (calendar)
    \\  [clock turn]
    \\= day
    \\  [size 1] [place date] [count day]
    \\= month
    \\  [size 3, 1, 3, 1] [place month] [names hammer, midwinter, mirtul, greengrass]
    \\= year
    \\  [size 4]
    \\= week
    \\  [cycle day] [place weekday] [names mon, tue, wed, thu] [outside midwinter, month greengrass]
    \\== fair
    \\  [at outside]
    \\{ weekday = outside } No work today.
    \\-> end
    \\
;

test "a feast day is no day of the week: the story reads it as `outside`, and the week goes on after it" {
    var b = try build(harptos);
    defer b.deinit();
    for (b.diags.list.items) |d| if (d.severity == .err) std.debug.print("{d}:{d}: {s}\n", .{ b.at(d).line, b.at(d).col, d.message });
    try expect.equal(@as(usize, 0), b.diags.errors());
    const s: runtime.story.Story = try .init(b.compiled.?.graph, .{});
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var memory: runtime.facts.Memory = try .init(gpa, try s.schema(arena.allocator()));
    defer memory.deinit();
    var t = try tide.fromStory(gpa, &s, memory.store(), .{});
    defer t.deinit();
    try t.sync();
    const weekday = s.factNamed("weekday").?;
    const turn = t.clockNamed("turn").?;
    var due: [2]tide.Due = undefined;
    // three days of Hammer, Midwinter, and Mirtul on the Thursday
    for ([_]u16{ 0, 1, 2, 4, 3, 0, 1, 4, 2 }, 0..) |place, day| {
        try expect.equal(place, memory.get(weekday).one_of);
        const moved = try t.advance(turn, 1, &due);
        try expect.equal(@as(usize, if (day == 2) 1 else 0), moved.due.len);
    }
}

test "what a week leaves out is refused where it is written, unless its places are days or longer" {
    const cases = .{
        .{ "[outside midwinter, month greengrass]", "[outside midwinter, feast]", 12, 78, "`feast` is not a place or a count of `harptos`" },
        .{ "[outside midwinter, month greengrass]", "[outside day 3]", 12, 67, "what a cycle leaves out is said by places of the unit it goes round or a coarser one: `day 3` is not" },
        .{ "[outside midwinter, month greengrass]", "[outside mon]", 12, 67, "what a cycle leaves out is said by places of the unit it goes round or a coarser one: `mon` is not" },
        .{ "[outside midwinter, month greengrass]", "[outside date 7]", 3, 4, "the calendar does not hold together: what a cycle leaves out never comes, or is all there is" },
        .{ "[count day]", "[count day] [outside midwinter]", 6, 38, "`outside` is a cycle's: what it does not count" },
        .{ "tue, wed, thu]", "tue, wed, outside]", 12, 63, "`outside` is named twice in one type" },
    };
    inline for (cases) |c| {
        const text = try replaced(harptos, c[0], c[1]);
        defer gpa.free(text);
        var b = try build(text);
        defer b.deinit();
        try b.has(c[2], c[3], c[4]);
        try std.testing.expect(b.compiled == null);
    }
}

/// A year of real months that begins on a Monday, and a meeting with these tags.
fn civil(tags: []const u8) ![]u8 {
    return std.mem.concat(gpa, u8, &.{
        \\facts:
        \\  turn: int   (clock)
        \\== civil (calendar)
        \\  [clock turn]
        \\= slot
        \\  [size 1] [place slot] [names morning, noon, afternoon, evening]
        \\= day
        \\  [size 4] [place date] [count day]
        \\= month
        \\  [size 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31] [place month] [names january, february, march, april, may, june, july, august, september, october, november, december]
        \\= year
        \\  [size 12]
        \\= week
        \\  [cycle day] [place weekday] [names monday, tuesday, wednesday, thursday, friday, saturday, sunday]
        \\== meeting
        \\  
        ,
        tags,
        "\n-> end\n",
    });
}

// When the meeting of `civil(tags)` first comes due, as many times as `want` has, and no more where it has fewer than
// four.
fn expectDue(tags: []const u8, want: []const u64) !void {
    const text = try civil(tags);
    defer gpa.free(text);
    var b = try build(text);
    defer b.deinit();
    for (b.diags.list.items) |d| if (d.severity == .err) std.debug.print("{s}: {d}:{d}: {s}\n", .{ tags, b.at(d).line, b.at(d).col, d.message });
    try expect.equal(@as(usize, 0), b.diags.errors());
    const s: runtime.story.Story = try .init(b.compiled.?.graph, .{});
    var t = try tide.fromStory(gpa, &s, null, .{});
    defer t.deinit();
    var due: [4]tide.Due = undefined;
    // ten years, or until there are four
    const got = (try t.advance(t.clockNamed("turn").?, 3650 * 4, &due)).due;
    var ats: [4]u64 = undefined;
    for (got, ats[0..got.len]) |d, *at| at.* = d.at;
    try expect.equalSlices(u64, want, ats[0..got.len]);
}

test "a schedule comes at several places in each round, and at the nth of a week's days in a month" {
    // a day is four ticks; February begins on day 31, March on 59, April on 90, May on 120
    try expectDue("[every week] [at tuesday noon, friday]", &.{ 1 * 4 + 1, 4 * 4, 8 * 4 + 1, 11 * 4 });
    try expectDue("[every day] [at evening, morning]", &.{ 0, 3, 4, 7 });
    try expectDue("[every month] [at second tuesday evening]", &.{ 8 * 4 + 3, 43 * 4 + 3, 71 * 4 + 3, 99 * 4 + 3 });
    try expectDue("[every month] [at last friday]", &.{ 25 * 4, 53 * 4, 88 * 4, 116 * 4 });
    // in the month it names: the thirteenth, the twelfth, the eleventh and the tenth of May, a day earlier each year
    try expectDue("[every year] [at second sunday may]", &.{ 132 * 4, 496 * 4, 860 * 4, 1224 * 4 });
    // the first Monday of each, not the same date again
    try expectDue("[every month] [at monday]", &.{ 0, 35 * 4, 63 * 4, 91 * 4 });
    // a list of days, two of them one
    try expectDue("[at day 9 evening, day 3, date 3]", &.{ 3 * 4, 9 * 4 + 3 });
    // from day 4 on, a Friday
    try expectDue("[every week] [at day 4 wednesday, monday]", &.{ 7 * 4, 9 * 4, 14 * 4, 16 * 4 });
    // from June's second Tuesday, day 162, and not from the Friday before it
    try expectDue("[every week] [at second tuesday june, friday]", &.{ 162 * 4, 165 * 4, 169 * 4, 172 * 4 });
    // every other month from January, the thirty-first where there is one
    try expectDue("[every month] [interval 2] [at date 30 noon, first monday]", &.{ 0, 30 * 4 + 1, 63 * 4, 89 * 4 + 1 });
    try expectDue("[every day] [at day 3 noon] [times 3]", &.{ 13, 17, 21 });
    try expectDue("[every week] [at tuesday, friday] [times 3]", &.{ 1 * 4, 4 * 4, 8 * 4 });
}

test "a schedule comes until the time it names is over" {
    try expectDue("[every day] [at evening] [until day 2]", &.{ 3, 7, 11 });
    try expectDue("[every day] [at evening] [until day 2 noon]", &.{ 3, 7 });
    try expectDue("[every week] [at monday] [until day 14 morning]", &.{ 0, 28, 56 });
    // the whole of March, whose last day is day 89
    try expectDue("[every month] [at date 30] [until march]", &.{ 30 * 4, 58 * 4, 89 * 4 });
    try expectDue("[every month] [at last friday] [until day 60]", &.{ 25 * 4, 53 * 4 });
    try expectDue("[at day 3, day 9] [until day 5]", &.{3 * 4});
    try expectDue("[every day] [until day 9] [times 2]", &.{ 0, 4 });
}

test "a time of several is refused where it is written, and a schedule that never comes at its scene" {
    const cases = .{
        .{ "[at second tuesday]", 16, 7, "`second tuesday` of what? Name a longer unit's place beside it, or come `every` one" },
        .{ "[every week] [at second tuesday]", 16, 20, "`second tuesday` of what? Name a longer unit's place beside it, or come `every` one" },
        .{ "[every month] [at second]", 16, 21, "`second` counts the place after it, and there is none" },
        .{ "[every month] [at second noon]", 16, 21, "`second` counts a cycle's places, as `second sunday` does: `noon` is not one" },
        .{ "[every week] [at tuesday, fryday]", 16, 29, "`fryday` is not a place or a count of `civil`" },
        .{ "[every week] [at tuesday, day 3]", 16, 29, "of several times the first alone says when they begin: `day 3` does too" },
        .{ "[at tuesday, date 40]", 16, 16, "the calendar has no such time" },
        .{ "[every month] [at friday, date 40]", 16, 29, "the calendar has no such time" },
        .{ "[every month] [at first monday date 8]", 15, 4, "this schedule never comes due: the calendar has no such time" },
        .{ "[every day] [at day 9 noon] [until day 5]", 15, 4, "this schedule ends before it first comes due: its `until` is too early" },
        .{ "[every week] [until day 40 fryday]", 16, 23, "`fryday` is not a place or a count of `civil`" },
        .{ "[at day 3] [until day 5]", 16, 15, "`until` ends a schedule that comes again, and this one comes once" },
        .{ "[every week] [interval 0] [at tuesday, friday]", 15, 4, "a schedule's step moves time: give `interval` at least 1" },
    };
    inline for (cases) |c| {
        const text = try civil(c[0]);
        defer gpa.free(text);
        var b = try build(text);
        defer b.deinit();
        try b.only(c[1], c[2], c[3]);
    }
}

test "a week with a feast day in it comes every week by its days, not every so many" {
    const text = try replaced(harptos, "[at outside]", "[every week] [at tue]");
    defer gpa.free(text);
    var b = try build(text);
    defer b.deinit();
    try expect.equal(@as(usize, 0), b.diags.errors());
    const s: runtime.story.Story = try .init(b.compiled.?.graph, .{});
    var t = try tide.fromStory(gpa, &s, null, .{});
    defer t.deinit();
    var due: [3]tide.Due = undefined;
    // mon tue wed, a feast, thu mon tue, a feast, wed thu mon, a feast, tue
    for (t.coming(t.clockNamed("turn").?, &due), [_]u64{ 1, 6, 12 }) |d, at| try expect.equal(at, d.at);
    const got = try t.advance(t.clockNamed("turn").?, 13, &due);
    try expect.equal(@as(usize, 3), got.due.len);
    for (got.due, [_]u64{ 1, 6, 12 }) |d, at| try expect.equal(at, d.at);
}

test "a scene that comes otherwise in the story built since is taken as it is declared now" {
    const old = try civil("[every week] [at tuesday, friday]");
    defer gpa.free(old);
    const new = try civil("[every day] [at noon]");
    defer gpa.free(new);
    var b1 = try build(old);
    defer b1.deinit();
    const s1: runtime.story.Story = try .init(b1.compiled.?.graph, .{});
    var t1 = try tide.fromStory(gpa, &s1, null, .{});
    defer t1.deinit();
    var due: [2]tide.Due = undefined;
    _ = try t1.advance(t1.clockNamed("turn").?, 10, &due);
    const saved = try tide.snapshot.write(&t1, gpa);
    defer gpa.free(saved);
    var b2 = try build(new);
    defer b2.deinit();
    const s2: runtime.story.Story = try .init(b2.compiled.?.graph, .{});
    var t2 = try tide.fromStory(gpa, &s2, null, .{});
    defer t2.deinit();
    try expect.equal(tide.snapshot.Report{ .dropped_schedules = 1, .missing_schedules = 1 }, try tide.snapshot.restore(&t2, saved));
    const got = try t2.advance(t2.clockNamed("turn").?, 4, &due);
    try expect.equal(@as(usize, 1), got.due.len);
    try expect.equal(@as(u64, 13), got.due[0].at);
}

test "a cycle stands above or below the unit it goes round, and the calendar is the same" {
    const week = "= week\n  [cycle day] [place weekday] [names monday, tuesday, wednesday, thursday, friday, saturday, sunday]\n";
    const without = try replaced(school, week, "");
    defer gpa.free(without);
    const text = try replaced(without, "= day\n", week ++ "= day\n");
    defer gpa.free(text);
    var b = try build(text);
    defer b.deinit();
    try expect.equal(@as(usize, 0), b.diags.errors());
    const s: runtime.story.Story = try .init(b.compiled.?.graph, .{});
    var t = try tide.fromStory(gpa, &s, null, .{});
    defer t.deinit();
    try std.testing.expect(t.calendarNamed("school") != null);
    var due: [8]tide.Due = undefined;
    const a = try t.advance(t.clockNamed("turn").?, 27, &due);
    try expect.equal(@as(usize, 1), a.due.len);
    try expect.equal(@as(u64, s.sectionNamed("ramen").?.raw()), a.due[0].key);
    try expect.equal(@as(u64, 27), a.due[0].at);
}

test "a story that starts in the middle of a day finds its times from there" {
    const started = try replaced(school, "[clock turn]", "[clock turn] [start 2]");
    defer gpa.free(started);
    const text = try replaced(started, "[at sunday evening]", "[at sunday]");
    defer gpa.free(text);
    var b = try build(text);
    defer b.deinit();
    try expect.equal(@as(usize, 0), b.diags.errors());
    const s: runtime.story.Story = try .init(b.compiled.?.graph, .{});
    var t = try tide.fromStory(gpa, &s, null, .{});
    defer t.deinit();
    var due: [8]tide.Due = undefined;
    const a = try t.advance(t.clockNamed("turn").?, 27, &due);
    try expect.equal(@as(usize, 1), a.due.len);
    try expect.equal(@as(u64, 6 * 4 - 2), a.due[0].at);
}

test "a time in the day a clock starts in is found from where that day begins" {
    const started = try replaced(school, "[clock turn]", "[clock turn] [start 2]");
    defer gpa.free(started);
    // tick 0 is day 0's afternoon: its evening is the next, the day itself is the clock's first tick
    const found = [_]struct { []const u8, u64 }{ .{ "[at day 0 evening]", 1 }, .{ "[at day 0 afternoon]", 0 }, .{ "[at day 0]", 0 }, .{ "[at day 0 sunday morning]", 6 * 4 - 2 }, .{ "[at day 1 morning]", 2 } };
    for (found) |f| {
        const text = try replaced(started, "[every week] [at sunday evening] [times 5]", f[0]);
        defer gpa.free(text);
        var b = try build(text);
        defer b.deinit();
        try expect.equal(@as(usize, 0), b.diags.errors());
        const s: runtime.story.Story = try .init(b.compiled.?.graph, .{});
        var t = try tide.fromStory(gpa, &s, null, .{});
        defer t.deinit();
        var due: [2]tide.Due = undefined;
        const a = try t.advance(t.clockNamed("turn").?, 100, &due);
        try expect.equal(@as(usize, 1), a.due.len);
        try expect.equal(f[1], a.due[0].at);
    }
    // its morning was over before the clock started
    const over = try replaced(started, "[every week] [at sunday evening] [times 5]", "[at day 0 morning]");
    defer gpa.free(over);
    var b = try build(over);
    defer b.deinit();
    try b.only(20, 4, "this time is before the clock starts");
}

test "a time misnamed is refused by tide's judge, where its value is written" {
    const cases = .{
        .{ "at sunday evening", "at sundy evening", 20, 20, "`sundy` is not a place or a count of `school`" },
        .{ "at sunday evening", "at weekday evening", 20, 20, "`weekday` is one of monday, tuesday, wednesday, thursday, friday, saturday, sunday: `evening` is not one" },
        .{ "until day 34", "until day", 17, 10, "`day` takes its count: `day 34`" },
        .{ "[every week]", "[every fortnight]", 20, 10, "`fortnight` is not a unit or a cycle of this calendar" },
        .{ "[cycle day]", "[cycle month]", 15, 10, "`month` is not a unit of this calendar" },
        .{ "[clock turn]", "[clock day]", 9, 10, "`day` is not a `(clock)` fact" },
    };
    inline for (cases) |c| {
        const text = try replaced(school, c[0], c[1]);
        defer gpa.free(text);
        var b = try build(text);
        defer b.deinit();
        try b.only(c[2], c[3], c[4]);
    }
}

test "a tag that takes a whole number is refused any other, where its value is written" {
    const cases = .{
        .{ "[times 5]", "[times 2.5]", 20, 43, "`times` takes a whole number, 0 or more: `2.5` is not one" },
        .{ "[times 5]", "[times -1]", 20, 43, "`times` takes a whole number, 0 or more: `-1` is not one" },
        .{ "[times 5]", "[times 5] [interval 1.5]", 20, 56, "`interval` takes a whole number, 0 or more: `1.5` is not one" },
        .{ "[cycle day]", "[cycle day] [offset -1]", 15, 23, "`offset` takes a whole number, 0 or more: `-1` is not one" },
        .{ "[clock turn]", "[clock turn] [start 2.5]", 9, 23, "`start` takes a whole number, 0 or more: `2.5` is not one" },
        .{ "[size 4]", "[size 4.5]", 13, 9, "`size` takes a whole number, 0 or more: `4.5` is not one" },
    };
    inline for (cases) |c| {
        const text = try replaced(school, c[0], c[1]);
        defer gpa.free(text);
        var b = try build(text);
        defer b.deinit();
        try b.only(c[2], c[3], c[4]);
    }
}

test "what only the whole calendar shows is said by tide's check, at its place" {
    const cases = .{
        .{ "[size 4]", "[size 5]", 8, 4, "the calendar does not hold together: a unit's names are not one for each of its places in the next unit, or a cycle's for each of its length" },
        .{ "[cycle day] [place", "[cycle day] [offset 9] [place", 8, 4, "the calendar does not hold together: a cycle is of length zero, or starts past its end" },
        .{ "[cycle day] [place", "[cycle day] [offset 4294967296] [place", 8, 4, "the calendar does not hold together: a cycle is of length zero, or starts past its end" },
        .{ "[size 4]", "[size 4294967296, 4]", 12, 3, "a size in a unit's list is at most 4294967295: `4294967296` is more" },
        .{ "[cycle day] [place", "[cycle day] [length 4294967296] [place", 14, 3, "a cycle's `length` is at most 4294967295: `4294967296` is more" },
        .{ "[until day 34] [per day]", "[per day]", 16, 3, "a calendar's part is a unit (`size`), a cycle (`cycle`) or a time fact it keeps (`until`, `since`, `drift`)" },
    };
    inline for (cases) |c| {
        const text = try replaced(school, c[0], c[1]);
        defer gpa.free(text);
        var b = try build(text);
        defer b.deinit();
        try b.only(c[2], c[3], c[4]);
    }
}

test "a calendar with no unit is refused in words" {
    var b = try build("facts (time):\n  turn:  int   (clock)\n== school (calendar)\n  [clock turn] [scope time]\n== ramen\n-> end\n");
    defer b.deinit();
    try b.only(3, 4, "the calendar does not hold together: it has no unit, a part with a `size`");
}

test "a calendar of more parts than one holds is refused, whatever a time names of them" {
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    const w = &text.writer;
    try w.writeAll("facts (time):\n  turn:  int   (clock)\n== school (calendar)\n  [clock turn] [scope time]\n");
    const parts = tide.calendar.max_units + tide.calendar.max_cycles + 1;
    for (0..parts) |i| try w.print("= unit{d}\n  [size 1] [place at{d}] [names place{d}]\n", .{ i, i, i });
    try w.writeAll("== ramen\n  [at");
    for (0..parts) |i| try w.print(" place{d}", .{i});
    try w.writeAll("]\n-> end\n");
    var b = try build(text.written());
    defer b.deinit();
    try b.has(5 + 2 * tide.calendar.max_units, 3, "a calendar holds at most 8 units");
    try std.testing.expect(b.compiled == null);
}

test "a fact the calendar keeps is never the story's too" {
    const text = try replaced(school, "  turn:  int   (clock)", "  turn:  int   (clock)\n  weekday: int   (game)");
    defer gpa.free(text);
    var b = try build(text);
    defer b.deinit();
    try std.testing.expectEqualStrings("`weekday` is declared twice: first at school.river:7:3, then by the calendar `school`", b.diags.list.items[0].message);
    try expect.equal(@as(u32, 16), b.at(b.diags.list.items[0]).line);
    // at the fact's name in `[place weekday]`, where the calendar declares it
    try expect.equal(@as(u32, 22), b.at(b.diags.list.items[0]).col);
}

test "a schedule tide's runtime would refuse is refused by the checker, by the runtime's own rule" {
    const cases = .{
        .{ "[times 5]", "[times 0]", 19, 4, "`times 0` never comes due: give at least 1, or leave `times` out for ever" },
        .{ "[times 5]", "[times 5] [interval 0]", 19, 4, "a schedule's step moves time: give `interval` at least 1" },
        .{ "[times 5]", "[times 5] [interval 18446744073709551615]", 19, 4, "this schedule's step is past what a clock counts" },
        .{ "[every week] [at sunday evening] [times 5]", "[at day 3000000000000000000]", 19, 4, "this schedule first comes due past what a clock counts" },
    };
    inline for (cases) |c| {
        const text = try replaced(school, c[0], c[1]);
        defer gpa.free(text);
        var b = try build(text);
        defer b.deinit();
        try b.only(c[2], c[3], c[4]);
    }
}

/// A story that declares `count` clocks, on `gpa`.
fn clocks(count: usize) ![]u8 {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(gpa);
    try text.appendSlice(gpa, "facts:\n");
    for (0..count) |i| try text.print(gpa, "  c{d}: int   (clock)\n", .{i});
    try text.appendSlice(gpa, "== a\n-> end\n");
    return text.toOwnedSlice(gpa);
}

test "a story holds as many clocks as tide keeps, and one more is refused where it is declared" {
    const most = try clocks(tide.block.max_clocks);
    defer gpa.free(most);
    var b = try build(most);
    defer b.deinit();
    try expect.equal(@as(usize, 0), b.diags.errors());
    const s: runtime.story.Story = try .init(b.compiled.?.graph, .{});
    var t = try tide.fromStory(gpa, &s, null, .{});
    defer t.deinit();
    try expect.equal(@as(usize, tide.block.max_clocks), t.clocks.len);
    const more = try clocks(tide.block.max_clocks + 1);
    defer gpa.free(more);
    var over = try build(more);
    defer over.deinit();
    try over.only(2 + tide.block.max_clocks, 3, "a story holds at most 32 clocks");
}

/// A story's facts whose store refuses every write once `refuses` is set, as one out of memory does.
const Refusing = struct {
    memory: runtime.facts.Memory,
    vtable: runtime.facts.Store.VTable = undefined,
    refuses: bool = false,

    fn store(r: *Refusing) runtime.facts.Store {
        const held = r.memory.store();
        r.vtable = held.vtable.*;
        r.vtable.set = set;
        return .{ .ptr = held.ptr, .vtable = &r.vtable };
    }

    fn set(ptr: *anyopaque, fact: runtime.facts.FactId, v: runtime.facts.Value) runtime.facts.SetError!void {
        const memory: *runtime.facts.Memory = @ptrCast(@alignCast(ptr)); // safe: made by `store` from the memory's own
        const r: *Refusing = @fieldParentPtr("memory", memory);
        if (r.refuses) return error.OutOfMemory;
        return memory.set(fact, v);
    }
};

test "a story's own schedules have their room, and the game's comes on top" {
    const text = try std.mem.concat(gpa, u8, &.{ school, "\n== exam\n  [at day 3]\n-> end\n" });
    defer gpa.free(text);
    var b = try build(text);
    defer b.deinit();
    try expect.equal(@as(usize, 0), b.diags.errors());
    const s: runtime.story.Story = try .init(b.compiled.?.graph, .{});
    var alone = try tide.fromStory(gpa, &s, null, .{ .room = 0 });
    defer alone.deinit();
    try expect.failure(error.NoRoom, alone.at(alone.clockNamed("turn").?, 1, 1 << 32));
    var t = try tide.fromStory(gpa, &s, null, .{ .room = 1 });
    defer t.deinit();
    const turn = t.clockNamed("turn").?;
    // a key past any section's id is the game's
    _ = try t.at(turn, 1, 1 << 32);
    try expect.failure(error.NoRoom, t.at(turn, 1, 1 << 32));
    var due: [8]tide.Due = undefined;
    const a = try t.advance(turn, 27, &due);
    try expect.equal(@as(usize, 3), a.due.len);
    try expect.equal(@as(u64, 1 << 32), a.due[0].key);
    try expect.equal(@as(u64, s.sectionNamed("exam").?.raw()), a.due[1].key);
    try expect.equal(@as(u64, s.sectionNamed("ramen").?.raw()), a.due[2].key);
    // the two together are held to what tide holds
    for ([_]u32{ tide.Tide.max_room, std.math.maxInt(u32) }) |room| try expect.failure(error.RoomTooLarge, tide.fromStory(gpa, &s, null, .{ .room = room }));
}

test "a save of a story's time is of the story as it is built since: its schedules are its sections', by name" {
    const outing = "\n== outing\n  [at day 2 noon]\n-> end\n";
    const saved_as = try std.mem.concat(gpa, u8, &.{ school, outing, "\n== fair\n  [at day 10 noon]\n-> end\n" });
    defer gpa.free(saved_as);
    // built anew: `fair` is gone, and two scenes stand before `ramen`, so every scene's id is another
    const gained = "== rooftop\n  [every week] [at saturday noon]\n-> end\n\n== exam\n  [at day 1 noon]\n-> end\n\n== ramen";
    const patched = try replaced(school, "== ramen", gained);
    defer gpa.free(patched);
    const built_since = try std.mem.concat(gpa, u8, &.{ patched, outing });
    defer gpa.free(built_since);

    var b1 = try build(saved_as);
    defer b1.deinit();
    try expect.equal(@as(usize, 0), b1.diags.errors());
    const s1: runtime.story.Story = try .init(b1.compiled.?.graph, .{});
    var t1 = try tide.fromStory(gpa, &s1, null, .{});
    defer t1.deinit();
    const turn = t1.clockNamed("turn").?;
    var due: [8]tide.Due = undefined;
    // Tuesday's afternoon: the game has cancelled one of the story's and made one of its own
    try expect.equal(@as(usize, 0), (try t1.advance(turn, 6, &due)).due.len);
    try expect.equal(@as(u32, 1), t1.cancelKey(s1.sectionNamed("outing").?.raw()));
    _ = try t1.at(turn, 8, 1 << 32);
    const saved = try tide.snapshot.write(&t1, gpa);
    defer gpa.free(saved);
    try expect.equal(tide.snapshot.Report{}, try tide.snapshot.restore(&t1, saved));

    var b2 = try build(built_since);
    defer b2.deinit();
    try expect.equal(@as(usize, 0), b2.diags.errors());
    const s2: runtime.story.Story = try .init(b2.compiled.?.graph, .{});
    const ramen = s2.sectionNamed("ramen").?.raw();
    try std.testing.expect(ramen != s1.sectionNamed("ramen").?.raw());
    var t2 = try tide.fromStory(gpa, &s2, null, .{});
    defer t2.deinit();
    const report = try tide.snapshot.restore(&t2, saved);
    try expect.equal(tide.snapshot.Report{ .dropped_schedules = 1, .missing_schedules = 2 }, report);
    // the game's by its key, the story's by the scenes they are now; what was cancelled stays so, and a scene the
    // story gained comes due from the saved moment on, not for a time already past
    const got = try t2.advance(turn, 24, &due);
    try expect.equal(@as(?u64, null), got.left);
    try expect.equal(@as(usize, 3), got.due.len);
    for (got.due, [_]u64{ 1 << 32, s2.sectionNamed("rooftop").?.raw(), ramen }, [_]u64{ 8, 21, 27 }) |d, key, at| {
        try expect.equal(key, d.key);
        try expect.equal(at, d.at);
    }
    // saved from the story as it is now, nothing is missing
    const again = try tide.snapshot.write(&t2, gpa);
    defer gpa.free(again);
    try expect.equal(tide.snapshot.Report{}, try tide.snapshot.restore(&t2, again));
    try expect.equal(@as(usize, 2), (try t2.advance(turn, 28, &due)).due.len);
}

// What the play's command `name` told of the story's one scheduled scene, or why it was refused.
fn commanded(state: *anyopaque, a: std.mem.Allocator, name: []const u8) ![]const u8 {
    var told: riverrun.Running.Told = .{ .arena = a };
    for (running.commands) |c| if (std.mem.eql(u8, c.name, name)) {
        try expect.equal(@as(usize, 1), (try c.forms(state, a)).len);
        c.run(state, 0, &.{}, &told) catch |e| return if (e == error.Refused) told.refused.? else e;
        const news = told.news.items[0];
        return a.print("{s} {s}: {s}", .{ news.what, news.name, if (news.words.len > 0) news.words[0] else "" });
    };
    return error.TestNoSuchCommand;
}

test "a play holds a scene back and lets it go on, and refuses what does not fit" {
    const text = try replaced(school, "[every week] [at sunday evening] [times 5]", "[at day 3 noon]");
    defer gpa.free(text);
    var b = try build(text);
    defer b.deinit();
    const s: runtime.story.Story = try .init(b.compiled.?.graph, .{});
    const words: runtime.story.Strings = try .init(b.compiled.?.words, .{});
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var memory: runtime.facts.Memory = try .init(gpa, try s.schema(a));
    defer memory.deinit();
    const owners: [runtime.facts.max_scopes]u64 = @splat(0);
    var told: riverrun.Running.Told = .{ .arena = a };
    const state = (try running.start(gpa, .{
        .story = &s,
        .words = &words,
        .store = memory.store(),
        .host = &runtime.run.Host.none,
        .owners = &owners,
        .stand_in = undefined, // tide asks the play for no thing of the game's
    }, &told)).?;
    defer running.stop(gpa, state);
    const turn = s.factNamed("turn").?;
    try std.testing.expectEqualStrings("next ramen: at turn 13", try commanded(state, a, "next"));
    try std.testing.expectEqualStrings("`ramen` is not paused", try commanded(state, a, "resume"));
    try std.testing.expectEqualStrings("paused ramen: ", try commanded(state, a, "pause"));
    try std.testing.expectEqualStrings("`ramen` is paused already", try commanded(state, a, "pause"));
    try std.testing.expectEqualStrings("nothing more comes due: every scene on the calendar has come for the last time, was cancelled or is paused", try commanded(state, a, "next"));
    try std.testing.expectEqualStrings("resumed ramen: next at turn 13", try commanded(state, a, "resume"));
    try std.testing.expectEqualStrings("paused ramen: ", try commanded(state, a, "pause"));
    try std.testing.expect(try running.advance.?(state, turn, 14, &told));
    try expect.equal(@as(usize, 0), told.news.items.len);
    try std.testing.expectEqualStrings("resumed ramen: what it had left passed while it was paused: it comes due no more", try commanded(state, a, "resume"));
    try std.testing.expectEqualStrings("`ramen` is on the calendar no more: it came due for the last time, or was cancelled", try commanded(state, a, "pause"));
}

test "a play is told what came due before it stops on a fact that is not written" {
    var b = try build(school);
    defer b.deinit();
    const s: runtime.story.Story = try .init(b.compiled.?.graph, .{});
    const words: runtime.story.Strings = try .init(b.compiled.?.words, .{});
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var held: Refusing = .{ .memory = try .init(gpa, try s.schema(arena.allocator())) };
    defer held.memory.deinit();
    const owners: [runtime.facts.max_scopes]u64 = @splat(0);
    var told: riverrun.Running.Told = .{ .arena = arena.allocator() };
    const state = (try running.start(gpa, .{
        .story = &s,
        .words = &words,
        .store = held.store(),
        .host = &runtime.run.Host.none,
        .owners = &owners,
        .stand_in = undefined, // tide asks the play for no thing of the game's
    }, &told)).?;
    defer running.stop(gpa, state);
    held.refuses = true;
    try expect.failure(error.Stopped, running.advance.?(state, s.factNamed("turn").?, 27, &told));
    try std.testing.expectEqualStrings("tide could not write the calendar's facts (OutOfMemory)", told.stopped.?);
    try expect.equal(@as(usize, 1), told.news.items.len);
    try std.testing.expectEqualStrings("ramen", told.news.items[0].name);
}

test "a clock tide keeps is moved in a play as far as it counts, a move past that refused and the play going on" {
    var m, var out = try tools.Manuscript.build(gpa, &.{.{ .path = "school.river", .text = school ++
        \\
        \\== a
        \\* Go.
        \\  -> end
        \\
    }}, joined, .development);
    defer m.deinit();
    defer if (out) |*o| o.deinit(gpa);
    const compiled = &(out orelse return error.TestStoryRefused);
    var loaded: tools.walk.Loaded = undefined;
    try loaded.init(gpa, compiled.graph, compiled.words);
    defer loaded.deinit();
    var p: tools.Play = undefined;
    try p.init(gpa, &loaded, .{ .start = loaded.story.sectionNamed("a").?, .running = joined.running });
    defer p.deinit();
    const turn = loaded.story.factNamed("turn").?;
    while (try p.next()) |_| {}
    try p.give(.{ .advance = .{ .clock = turn, .by = 1 } });
    while (try p.next()) |_| {}
    try expect.failure(error.Refused, p.give(.{ .advance = .{ .clock = turn, .by = tide.Tide.max_tick } }));
    try std.testing.expectEqualStrings("`turn` would pass what an int holds", p.refusal);
    try std.testing.expect(p.waitingFor() == .choice);
    try expect.equal(@as(i64, 1), loaded.memory.get(turn).int);
    // and tide moves it on from there
    try p.give(.{ .advance = .{ .clock = turn, .by = 4 } });
    while (try p.next()) |_| {}
    try expect.equal(@as(i64, 5), loaded.memory.get(turn).int);
    try std.testing.expect(p.waitingFor() == .choice);
}

test "a schedule needs a calendar to mean" {
    var none = try build("== bus\n  [at day 3]\n-> end\n");
    defer none.deinit();
    try none.only(1, 4, "a schedule needs a calendar: the story declares none");
}

test "a place without names is a number, kept in an int" {
    var b = try build(
        \\facts:
        \\  minutes: int   (clock)
        \\== clock (calendar)
        \\  [clock minutes]
        \\= hour
        \\  [size 60] [place hour]
        \\= day
        \\  [size 24] [count day]
        \\== late
        \\{ hour >= 22 } It is late.
        \\-> end
    );
    defer b.deinit();
    try expect.equal(@as(usize, 0), b.diags.errors());
    const s: runtime.story.Story = try .init(b.compiled.?.graph, .{});
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var memory: runtime.facts.Memory = try .init(gpa, try s.schema(arena.allocator()));
    defer memory.deinit();
    var t = try tide.fromStory(gpa, &s, memory.store(), .{});
    defer t.deinit();
    var due: [1]tide.Due = undefined;
    _ = try t.advance(t.clockNamed("minutes").?, 23 * 60, &due);
    try expect.equal(@as(i64, 23), memory.get(s.factNamed("hour").?).int);
}

/// A story whose months repeat over `sizes` sizes, on `gpa`.
fn almanac(sizes: usize) ![]u8 {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(gpa);
    try text.appendSlice(gpa, "facts:\n  tick: int   (clock)\n== almanac (calendar)\n  [clock tick]\n= day\n  [size 1] [count day]\n= month\n  [size 2");
    for (1..sizes) |_| try text.appendSlice(gpa, ", 2");
    try text.appendSlice(gpa, "]\n== fair\n  [at day 3]\n-> end\n");
    return text.toOwnedSlice(gpa);
}

test "a unit of as many sizes as a calendar takes is compiled and loaded; one more is refused by the checker" {
    const most = try almanac(tide.calendar.max_sizes);
    defer gpa.free(most);
    var b = try build(most);
    defer b.deinit();
    try expect.equal(@as(usize, 0), b.diags.errors());
    const s: runtime.story.Story = try .init(b.compiled.?.graph, .{});
    var t = try tide.fromStory(gpa, &s, null, .{});
    defer t.deinit();
    try expect.equal(@as(usize, tide.calendar.max_sizes), t.calendar(t.calendarNamed("almanac").?).decl.units[1].size.cycle.len);
    const more = try almanac(tide.calendar.max_sizes + 1);
    defer gpa.free(more);
    var over = try build(more);
    defer over.deinit();
    try over.only(3, 4, "the calendar does not hold together: a unit has more sizes than a calendar takes (4800)");
}

test "a story without its block, or with a damaged one, is refused before anything is kept" {
    var b = try build(school);
    defer b.deinit();
    const graph = b.compiled.?.graph;
    const s: runtime.story.Story = try .init(graph, .{});
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var memory: runtime.facts.Memory = try .init(gpa, try s.schema(arena.allocator()));
    defer memory.deinit();
    // the block read alone: cut short anywhere, it is refused
    const blk = s.block(tide.block.name).?;
    for (0..blk.bytes.len) |n| try expect.failure(error.Malformed, tide.block.read(arena.allocator(), blk.bytes[0..n]));
    // a story that declares no time has no block
    var other = try build("== a\n-> end\n");
    defer other.deinit();
    const without: runtime.story.Story = try .init(other.compiled.?.graph, .{});
    try expect.failure(error.NoTime, tide.fromStory(gpa, &without, null, .{}));
}

test "any text through riverrun's reader, checker and compiler with tide registered is a story told and its time kept, or diagnostics; never a crash" {
    try shakedown.check(gpa, {}, struct {
        fn one(_: void, case: *shakedown.Case) anyerror!void {
            const gen = shakedown.gen;
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const a = arena.allocator();
            var text: std.ArrayList(u8) = .empty;
            if (gen.intRange(case.source, u8, 0, 3) == 0) {
                // rows of calendar-like pieces in any order
                for (0..gen.intRange(case.source, usize, 1, 24)) |_| {
                    try text.appendSlice(a, gen.oneOf(case.source, []const u8, &pieces));
                    try text.append(a, '\n');
                }
            } else {
                try text.appendSlice(a, school);
                // a scene the walk tells whatever the time: a line with the calendar's count in its words, a choice
                if (gen.boolean(case.source)) try text.appendSlice(a, "== evening\nRYUJI: {days_left} days left.\n* Ramen.\n  -> end\n* Study.\n  -> end\n");
                for (0..gen.intRange(case.source, usize, 1, 6)) |_| try change(case.source, a, &text);
            }
            const Picker = struct {
                fn pick(ctx: ?*anyopaque, open: usize) usize {
                    return gen.intRange(@ptrCast(@alignCast(ctx.?)), usize, 0, open - 1);
                }
            };
            const outcome = try tools.trial.trial(gpa, &.{.{ .path = "school.river", .text = text.items }}, story_vocabulary, .{ .package = time }, .{ .ctx = case.source, .pick = Picker.pick });
            switch (outcome) {
                .refused => {},
                .told => |t| {
                    case.reached("compiled");
                    if (t.lines > 0) case.reached("told a line");
                },
                .fault => |f| {
                    var buffer: [256]u8 = undefined;
                    var w: std.Io.Writer = .fixed(&buffer);
                    tools.trial.describe(f, &w) catch {};
                    std.debug.print("{s}\n{s}\n", .{ w.buffered(), text.items });
                    return error.TestUnexpectedResult;
                },
            }
        }

        const pieces = [_][]const u8{
            "facts (time):",               "  turn:  int   (clock)",        "  mood: one of calm, cross",                     "== school (calendar)",
            "  [clock turn] [scope time]", "= slot",                        "  [size 1] [place slot] [names morning, noon]",  "= day",
            "  [size 4] [count day]",      "= week",                        "  [cycle day] [place weekday] [names mon, tue]", "= days_left",
            "  [until day 34] [per day]",  "== ramen",                      "  [every week] [at tue noon] [times 2]",         "{ weekday = tue and slot + 1 > 0 } Go.",
            "-> end",                      "cast:",                         "  ryuji  \"Ryuji\"",                             "RYUJI: yo. {days_left - 1} days.",
            "  [every day] [at noon]",     "  [length 7] [offset 3]",       "  [until day 1 + 2]",                            "[mood = cross]",
            "",                            "= term",                        "  [cycle week] [count term]",                    "  [phone]",
            "  [at last mon, tue noon]",   "  [every term] [at first tue]", "  [at day 2, day 9]",                            "",
            "  [outside noon]",            "  [at outside]",                "{ weekday = outside } Go.",                      "  [outside slot morning, day 2]",
        };

        // One change to `text`: a byte replaced, cut or added, a row cut, doubled or moved, or the end cut off.
        fn change(s: *shakedown.Source, a: std.mem.Allocator, text: *std.ArrayList(u8)) !void {
            if (text.items.len == 0) return text.appendSlice(a, shakedown.gen.oneOf(s, []const u8, &pieces));
            const at = shakedown.gen.intRange(s, usize, 0, text.items.len - 1);
            const alphabet = "=#{}()[]^<>:,.+-*\" \nabdkmnstwy0137_";
            const byte = alphabet[shakedown.gen.intRange(s, usize, 0, alphabet.len - 1)];
            const start = if (std.mem.findScalarLast(u8, text.items[0..at], '\n')) |nl| nl + 1 else 0;
            const end = if (std.mem.findScalarPos(u8, text.items, at, '\n')) |nl| nl + 1 else text.items.len;
            switch (shakedown.gen.intRange(s, u8, 0, 6)) {
                0 => text.items[at] = byte,
                1 => _ = text.orderedRemove(at),
                2 => try text.insert(a, at, byte),
                3 => text.replaceRangeAssumeCapacity(start, end - start, ""),
                4 => try text.insertSlice(a, start, try a.dupe(u8, text.items[start..end])),
                5 => {
                    const row = try a.dupe(u8, text.items[start..end]);
                    text.replaceRangeAssumeCapacity(start, end - start, "");
                    const to = shakedown.gen.intRange(s, usize, 0, text.items.len);
                    const to_row = if (std.mem.findScalarLast(u8, text.items[0..to], '\n')) |nl| nl + 1 else 0;
                    try text.insertSlice(a, to_row, row);
                },
                else => text.shrinkRetainingCapacity(at),
            }
        }
    }.one, .{
        .cases = 600,
        .seed = 0x71de,
        // the property reaches the compiler and the runtime, not only the reader's refusals
        .reach = &.{ "compiled", "told a line" },
        // `[times 0]` compiled, then refused by the runtime: the checker now holds schedules to the runtime's rule
        .regressions = &.{"1:0:0:258:1e"},
    });
}

/// tide's runtime over a story that compiled and was told: its block loaded and every clock it keeps advanced, as a
/// game advances them. A block tide's pass wrote that its loader refuses is a fault; a story with no calendar, and
/// what advancing names, are the story's.
const time: tools.trial.Package = .{
    .run = struct {
        fn run(_: ?*anyopaque, l: *tools.walk.Loaded) error{ OutOfMemory, Refused }!void {
            var t = tide.fromStory(gpa, &l.story, l.memory.store(), .{}) catch |e| return switch (e) {
                error.OutOfMemory => error.OutOfMemory,
                error.NoTime => {},
                else => error.Refused,
            };
            defer t.deinit();
            t.sync() catch return;
            var due: [8]tide.Due = undefined;
            for (0..t.clocks.len) |i| for (0..4) |_| {
                _ = t.advance(.fromRaw(@intCast(i)), 3, &due) catch return; // safe: below max_clocks
            };
        }
    }.run,
};

test "a time is read against the part that holds the place, where two parts share a name" {
    // two units called `slot`, the first without a place: a place named by its value is the second's
    var b = try build(
        \\facts (time):
        \\  turn:  int   (clock)
        \\== school (calendar)
        \\  [clock turn] [scope time]
        \\= slot
        \\  [size 1]
        \\= slot
        \\  [size 1] [place slot] [names morning, noon]
        \\== ramen
        \\  [every slot] [at noon]
        \\-> end
    );
    defer b.deinit();
    // refused for the name given twice, and for a calendar that does not hold together; never a crash
    try b.has(7, 3, "the part `slot` is declared twice in `school`: first at school.river:5:3");
    try std.testing.expect(b.compiled == null);
}
