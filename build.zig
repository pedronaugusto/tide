const std = @import("std");
const riverrun = @import("riverrun");
const zon = @import("build.zig.zon");

/// What a host that depends on tide builds: the `tide` module, on riverrun's runtime. tide's compiler side,
/// `tide-compiler`, is `compiler`'s to make, on first ask, so a game that only keeps time never fetches riverrun's
/// compiler. The tests and the gate are `dev`'s.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    _ = b.addModule("tide", .{
        .root_source_file = b.path("src/tide.zig"),
        .target = target,
        .optimize = optimize,
        .imports = imports(b, target, optimize),
    });
}

/// tide's compiler side, `tide-compiler`, of the tide instance `dep`: what a story's vocabulary registers,
/// `tide.package` (the `calendar` kind, the schedule's tags, tide's check and the pass that writes its block), on
/// the riverrun compiler of the riverrun instance tide's own build stands on. Made on the first ask and kept with
/// the instance; null until riverrun's compiler is fetched. A story's build asks it of tide asked by
/// `riverrun.building(b)`, and hands it to `riverrun.addStory` as `tide-compiler`.
pub fn compiler(dep: *std.Build.Dependency) ?*std.Build.Module {
    const d = dep.builder;
    if (d.modules.get("tide-compiler")) |m| return m;
    const runtime = dep.module("tide");
    const target = runtime.resolved_target.?;
    const optimize = runtime.optimize.?;
    const river = d.dependency("riverrun", .{ .target = target, .optimize = optimize });
    return d.addModule("tide-compiler", .{
        .root_source_file = d.path("src/front.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "riverrun-compiler", .module = riverrun.compiler(river) orelse return null },
            .{ .name = "riverrun", .module = river.module("riverrun") },
            .{ .name = "tide", .module = runtime },
        },
    });
}

/// tide's development: its tests under preflight's gate, the compiler side's beside the runtime's, and a school
/// year compiled through `addStory` with tide registered, as a game's build compiles one. Run through bay.
pub fn dev(b: *std.Build, tools: type) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const test_filter = b.option([]const u8, "test-filter", "Select tests by name");
    const package = b.dependency("tide", .{ .target = target, .optimize = optimize });
    const filters: []const []const u8 = if (test_filter) |filter| &.{filter} else &.{};
    const test_step = b.step("test", "Run the tests");
    const runtime_tests = b.addTest(.{ .name = "tide-tests", .filters = filters, .root_module = package.module("tide") });
    // The block's properties: shakedown, in the development graph alone.
    runtime_tests.root_module.addImport("shakedown", b.dependency("shakedown", .{ .target = target, .optimize = optimize }).module("shakedown"));
    test_step.dependOn(&b.addRunArtifact(runtime_tests).step);
    const front_tests = b.addTest(.{ .name = "tide-compiler-tests", .filters = filters, .root_module = compiler(package) orelse return });
    // The whole compiler's property: riverrun's tools put a story through all of it, fuzzed by shakedown.
    front_tests.root_module.addImport("shakedown", b.dependency("shakedown", .{ .target = target, .optimize = optimize }).module("shakedown"));
    front_tests.root_module.addImport("riverrun-tools", riverrun.tools(package.builder.dependency("riverrun", .{ .target = target, .optimize = optimize })) orelse return);
    test_step.dependOn(&b.addRunArtifact(front_tests).step);
    const story_tests = storyTests(b, package, filters) orelse return;
    // The story tests assert through shakedown.expect, in the development graph alone.
    story_tests.root_module.addImport("shakedown", b.dependency("shakedown", .{ .target = target, .optimize = optimize }).module("shakedown"));
    test_step.dependOn(&b.addRunArtifact(story_tests).step);
    // riverrun for the tests' target: what holds the documents to their stories is a test like the others.
    const told = b.dependency("riverrun", .{ .target = target, .optimize = optimize });
    docs(b, told, test_step) orelse return;
    manualTests(b, told, test_step) orelse return;
    test_step.dependOn(usageTest(b, package));
    test_step.dependOn(gameTest(b, package));
    pinnedTest(b, package, test_step);
    tools.preflight.addCi(b, package.builder, .{ .tests = test_step });
}

/// The stories tide's documentation shows: each checked by `riverrun check` with the game's vocabulary of tide's
/// development, and every story the documents show rows of one of them.
const documented = struct {
    const stories = [_][]const u8{"src/front/testdata/school.river"};
    const documents = [_][]const u8{ "docs/design.md", "src/front/written.zig", "src/front/vocabulary.zig", "README.md" };
};

/// The README's program: `usageTest` builds and runs it.
const usage = struct {
    const program = "docs/examples/usage.zig";
    /// What it prints.
    const played = "docs/examples/usage.txt";
};

/// A whole game that keeps its time with tide, as one that fetched tide builds it: `gameTest` builds and runs it, and
/// the guide and the manual's chapter show rows of it.
const game = struct {
    const story = "docs/game/story/main.river";
    const vocabulary = "docs/game/src/vocabulary.zig";
    const sources = [_][]const u8{ "docs/game/build.zig", vocabulary, "docs/game/src/main.zig" };
    /// What it prints.
    const played = "docs/game/played.txt";
};

/// What `riverrun play` writes for the school year under `tools/testdata/school.play`.
const school_played =
    \\== ramen
    \\  [every week] [at sunday evening] [times 5]
    \\-> end
    \\> :facts
    \\  days_left = 34
    \\> :wait 27
    \\! due ramen
    \\  at turn 27
    \\RYUJI: yo. ramen?
    \\-> end
    \\> :facts
    \\  turn = 27
    \\  slot = evening
    \\  day = 6
    \\  weekday = sunday
    \\  days_left = 28
    \\> :wait 28
    \\! due ramen
    \\  at turn 55
    \\RYUJI: yo. ramen?
    \\-> end
    \\
;

/// What `riverrun play` writes for `tools/testdata/cancelled.play`: ramen taken off the calendar.
const cancelled_played =
    \\== ramen
    \\  [every week] [at sunday evening] [times 5]
    \\-> end
    \\> :cancel ramen
    \\! cancelled ramen
    \\> :wait 27
    \\> :cancel ramen
    \\riverrun: error: the input `:cancel ramen`: `ramen` is on the calendar no more: it came due for the last time, or was cancelled
    \\
;

/// What `riverrun play` writes for `tools/testdata/paused.play`: ramen held back over the first Sunday.
const paused_played =
    \\== ramen
    \\  [every week] [at sunday evening] [times 5]
    \\-> end
    \\> :pause ramen
    \\! paused ramen
    \\> :wait 28
    \\> :resume ramen
    \\! resumed ramen
    \\  next at turn 55
    \\> :wait 27
    \\! due ramen
    \\  at turn 55
    \\RYUJI: yo. ramen?
    \\-> end
    \\
;

fn docs(b: *std.Build, told: *std.Build.Dependency, test_step: *std.Build.Step) ?void {
    const package = b.dependency("tide", riverrun.building(b));
    const river = b.dependency("riverrun", riverrun.building(b));
    const program = riverrun.addProgram(b, river, .{
        .vocabulary = package.path("tools/vocabulary.zig"),
        .packages = &.{.{ .name = "tide-compiler", .module = compiler(package) orelse return null }},
    });
    for (documented.stories) |story| test_step.dependOn(&riverrun.addCheck(b, program, &.{package.path(story)}, .{}).step);
    // the school year played as a game plays it, its time kept by tide: the transcript pinned
    const played = b.addRunArtifact(program);
    played.addArgs(&.{ "play", "--script" });
    played.addFileArg2(package.path("tools/testdata/school.play"), .{});
    played.addFileArg2(package.path("src/front/testdata/school.river"), .{});
    played.setStdIn(.{ .bytes = "" });
    played.expectExitCode(0);
    played.expectStdOutEqual(school_played);
    test_step.dependOn(&played.step);
    // the game's other calls into tide, as the play's commands: a scene held back and let go on
    const paused = b.addRunArtifact(program);
    paused.addArgs(&.{ "play", "--script" });
    paused.addFileArg2(package.path("tools/testdata/paused.play"), .{});
    paused.addFileArg2(package.path("src/front/testdata/school.river"), .{});
    paused.setStdIn(.{ .bytes = "" });
    paused.expectExitCode(0);
    paused.expectStdOutEqual(paused_played);
    test_step.dependOn(&paused.step);
    // and one taken off the calendar
    const cancelled = b.addRunArtifact(program);
    cancelled.addArgs(&.{ "play", "--script" });
    cancelled.addFileArg2(package.path("tools/testdata/cancelled.play"), .{});
    cancelled.addFileArg2(package.path("src/front/testdata/school.river"), .{});
    // cancelled again: refused, in words
    cancelled.addArgs(&.{ "--input", ":cancel ramen" });
    cancelled.setStdIn(.{ .bytes = "" });
    cancelled.expectExitCode(1);
    cancelled.expectStdOutEqual(cancelled_played);
    test_step.dependOn(&cancelled.step);
    const excerpts = riverrun.addExcerptsTest(b, told, .{ .package = package.builder, .stories = &documented.stories, .documents = &documented.documents, .sources = &.{usage.program}, .texts = &.{usage.played} }) orelse return null;
    test_step.dependOn(&b.addRunArtifact(excerpts).step);
}

/// The runs the manual's time chapter shows, for a package that adds to riverrun's program.
pub const manual_runs = [_]riverrun.ShownRun{
    .{ .dir = "docs/manual/stories/11", .args = &.{ "play", "--wait", "6", "-i", ":facts", "-i", "2", "landing.river" }, .output = "morning.transcript" },
    .{ .dir = "docs/manual/stories/11", .args = &.{ "play", "-i", "1", "-i", ":wait 18", "landing.river" }, .output = "bench.transcript" },
    .{ .dir = "docs/manual/stories/11", .args = &.{ "play", "-i", "2", "-i", ":cancel last_ferry", "-i", ":wait 24", "-i", ":cancel last_ferry", "landing.river" }, .output = "cancelled.transcript", .status = 1 },
    .{ .dir = "docs/manual/mistakes/11", .args = &.{ "check", "landing.river" }, .output = "landing.diagnostics", .status = 1 },
    .{ .dir = "docs/manual/stories/11", .args = &.{ "play", "--script", "week.play", "landing.river" }, .output = "week.transcript" },
};

/// The chapter of riverrun's manual that is tide's, time, and the guide for the programmer: the stories they show and
/// the runs of the program (`manual_runs`), with the stories the checker refuses in them, kept as riverrun's manual
/// keeps its chapters (its README, "How this manual is kept"), for the vocabulary of the game in `docs/game`. Every
/// story here checks and prints nothing.
const manual = struct {
    const documents = [_][]const u8{ "docs/manual/11-time.md", "docs/guide.md" };
    const stories = [_][]const u8{ "docs/manual/stories/11/landing.river", game.story };
};

// The manual's stories checked, each printing nothing; its runs pinned; what its chapter shows held to them: in the
// test step, and alone in `manual-test`. `bay manual` installs the program its stories are written for.
fn manualTests(b: *std.Build, told: *std.Build.Dependency, tests: *std.Build.Step) ?void {
    const package = b.dependency("tide", riverrun.building(b));
    const river = b.dependency("riverrun", riverrun.building(b));
    const program = riverrun.addProgram(b, river, .{
        .vocabulary = package.path(game.vocabulary),
        .packages = &.{.{ .name = "tide-compiler", .module = compiler(package) orelse return null }},
    });
    b.step("manual", "The riverrun program the manual's stories are written for, into zig-out/bin").dependOn(&b.addInstallArtifact(program, .{}).step);
    const test_step = b.step("manual-test", "The manual's stories checked, its runs pinned, and what its chapter shows held to them");
    tests.dependOn(test_step);
    for (manual.stories) |story| {
        const clean = riverrun.addCheck(b, program, &.{package.path(story)}, .{});
        clean.expectStdOutEqual("");
        test_step.dependOn(&clean.step);
    }
    riverrun.addShownRuns(b, test_step, program, package.builder, &manual_runs);
    // a story the chapter shows the checker warn about checks too, and a ```river block may show it
    var checked: std.ArrayList([]const u8) = .empty;
    checked.appendSlice(b.allocator, &manual.stories) catch @panic("OOM");
    for (manual_runs) |r| if (r.status == 0 and std.mem.eql(u8, r.args[0], "check")) for (r.args[1..]) |a| {
        if (std.mem.endsWith(u8, a, ".river")) checked.append(b.allocator, b.pathJoin(&.{ r.dir, a })) catch @panic("OOM");
    };
    const excerpts = riverrun.addExcerptsTest(b, told, .{
        .package = package.builder,
        .stories = checked.items,
        .documents = &manual.documents,
        .runs = &manual_runs,
        .sources = &game.sources,
        // the line that fetches tide is the README's, and what the game prints its own run's
        .texts = &.{ "README.md", game.played },
        .every = true,
    }) orelse return null;
    test_step.dependOn(&b.addRunArtifact(excerpts).step);
}

// The README's program built and run; what it prints is pinned.
fn usageTest(b: *std.Build, package: *std.Build.Dependency) *std.Build.Step {
    const runtime = package.module("tide");
    const run = b.addRunArtifact(b.addExecutable(.{ .name = "tide-usage", .root_module = b.createModule(.{
        .root_source_file = package.path(usage.program),
        .target = runtime.resolved_target,
        .optimize = runtime.optimize,
        .imports = &.{.{ .name = "tide", .module = runtime }},
    }) }));
    run.addCheck(.{ .expect_stdout_snapshot = package.path(usage.played) });
    run.expectExitCode(0);
    return &run.step;
}

// The pages that fetch the riverrun tide stands on, held to the release the manifest pins.
fn pinnedTest(b: *std.Build, package: *std.Build.Dependency, test_step: *std.Build.Step) void {
    const version = comptime version: {
        // `riverrun-<version>-<digest>`
        var parts = std.mem.splitScalar(u8, zon.dependencies.riverrun.hash, '-');
        _ = parts.next();
        break :version parts.next().?;
    };
    for ([_][]const u8{ "README.md", "docs/guide.md", "docs/manual/11-time.md" }) |page| {
        const held = b.addCheckFile(package.path(page), .{ .expected_matches = &.{"zig fetch --save \"git+https://github.com/pedronaugusto/riverrun#v" ++ version ++ "\"\n"} });
        held.setName(b.fmt("{s} fetches the riverrun build.zig.zon pins, {s}", .{ page, version }));
        test_step.dependOn(&held.step);
    }
}

// The game in `docs/game` built and played by plain `zig build`, against tide as a fetch brings it: a copy of what its
// manifest's `.paths` lists, and nothing else of this tree. What it prints is pinned.
fn gameTest(b: *std.Build, package: *std.Build.Dependency) *std.Build.Step {
    const files = b.addWriteFiles();
    inline for (zon.paths) |path| {
        const file = comptime std.mem.eql(u8, path, "LICENSE") or std.mem.findScalar(u8, path, '.') != null;
        if (file) _ = files.addCopyFile(package.path(path), path) else _ = files.addCopyDirectory(package.path(path), path, .{});
    }
    for ([_][]const u8{ "docs/game/build.zig", "docs/game/build.zig.zon" }) |path| _ = files.addCopyFile(package.path(path), path);
    for ([_][]const u8{ "docs/game/src", "docs/game/story" }) |path| _ = files.addCopyDirectory(package.path(path), path, .{});
    const run = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "install", "run", "-j2", "--cache-dir" });
    run.setName("the game in docs/game");
    run.setCwd(files.getDirectory().path(b, "docs/game"));
    run.addDirectoryArg2(package.path(".zig-cache/game"), .{});
    run.addArg("--pkg-dir");
    run.addDirectoryArg2(package.path(".zig-cache/game/packages"), .{});
    run.addArg("--prefix");
    run.addDirectoryArg2(package.path(".zig-cache/game/installed"), .{});
    run.addCheck(.{ .expect_stdout_snapshot = package.path(game.played) });
    run.expectExitCode(0);
    return &run.step;
}

// The school year through `addStory`, its compiler and tide's compiler side on one riverrun for the machine doing
// the building, then told by a test on the game's riverrun and tide, which must be one too or it does not compile.
fn storyTests(b: *std.Build, package: *std.Build.Dependency, filters: []const []const u8) ?*std.Build.Step.Compile {
    const side = compiler(b.dependency("tide", riverrun.building(b))) orelse return null;
    const school = riverrun.addStory(b, b.dependency("riverrun", riverrun.building(b)), .{
        .files = &.{package.path("src/front/testdata/school.river")},
        .vocabulary = package.path("tools/vocabulary.zig"),
        .packages = &.{.{ .name = "tide-compiler", .module = side }},
    });
    const runtime = package.module("tide");
    const river = b.dependency("riverrun", .{ .target = runtime.resolved_target.?, .optimize = runtime.optimize.? });
    return b.addTest(.{
        .name = "tide-story-tests",
        .filters = filters,
        .root_module = b.createModule(.{
            .root_source_file = package.path("tools/story_test.zig"),
            .target = runtime.resolved_target,
            .optimize = runtime.optimize,
            .imports = &.{
                .{ .name = "riverrun", .module = river.module("riverrun") },
                .{ .name = "tide", .module = runtime },
                .{ .name = "story", .module = school.module },
            },
        }),
    });
}

fn imports(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.lang.Optimize) []const std.Build.Module.Import {
    const aegis = b.dependency("aegis", .{ .target = target, .optimize = optimize });
    const river = b.dependency("riverrun", .{ .target = target, .optimize = optimize });
    return b.allocator.dupe(std.Build.Module.Import, &.{
        .{ .name = "aegis", .module = aegis.module("aegis") },
        .{ .name = "riverrun", .module = river.module("riverrun") },
    }) catch @panic("OOM");
}
