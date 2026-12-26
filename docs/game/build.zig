//! The build of a game that keeps its time with tide: the game, its story
//! compiled in, and the `riverrun` program its writers run, with the game's
//! vocabulary.

const std = @import("std");
const riverrun = @import("riverrun");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // the story, compiled with tide in the program that reads it
    const river = b.dependency("riverrun", riverrun.building(b));
    const time = @import("tide").compiler(b.dependency("tide", riverrun.building(b))) orelse return;
    const story = riverrun.addStory(b, river, .{
        .files = &.{b.path("story/main.river")},
        .vocabulary = b.path("src/vocabulary.zig"),
        .packages = &.{.{ .name = "tide-compiler", .module = time }},
    });
    b.installArtifact(story.program);
    b.step("story", "Check the story").dependOn(&story.check.step);

    // the game, which tells it
    const exe = b.addExecutable(.{
        .name = "landing",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "riverrun", .module = b.dependency("riverrun", .{ .target = target, .optimize = optimize }).module("riverrun") },
                .{ .name = "tide", .module = b.dependency("tide", .{ .target = target, .optimize = optimize }).module("tide") },
                .{ .name = "story", .module = story.module },
            },
        }),
    });
    b.installArtifact(exe);
    b.step("run", "Play the game").dependOn(&b.addRunArtifact(exe).step);
}
