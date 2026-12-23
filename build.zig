const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const truffe_mod = b.addModule("truffe", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    truffe_mod.addAnonymousImport("sync_vectors", .{ .root_source_file = b.path("fixtures/reference/sync_vectors.json") });

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "truffe", .module = truffe_mod },
        },
    });

    const exe = b.addExecutable(.{
        .name = "truffe",
        .root_module = exe_mod,
    });

    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    const run_step = b.step("run", "Run the truffe CLI");
    run_step.dependOn(&run_cmd.step);

    // Separate artifact without installArtifact lets Zig skip binary emission during `check`.
    const exe_check = b.addExecutable(.{
        .name = "truffe",
        .root_module = exe_mod,
    });

    const mod_tests = b.addTest(.{
        .root_module = truffe_mod,
    });

    const exe_tests = b.addTest(.{
        .root_module = exe_mod,
    });

    const check_step = b.step("check", "Compile executable and tests without emitting binaries");
    check_step.dependOn(&exe_check.step);
    check_step.dependOn(&mod_tests.step);
    check_step.dependOn(&exe_tests.step);

    const run_mod_tests = b.addRunArtifact(mod_tests);
    const run_exe_tests = b.addRunArtifact(exe_tests);

    const verify_fixtures = b.addSystemCommand(&.{"python3"});
    verify_fixtures.addFileArg(b.path("scripts/generate_independent_fixtures.py"));
    verify_fixtures.addArg("--check");

    const cli_tests = b.addSystemCommand(&.{"python3"});
    cli_tests.addFileArg(b.path("scripts/test_cli.py"));
    cli_tests.addArtifactArg(exe);

    const test_step = b.step("test", "Run unit and CLI tests and verify independent fixtures");
    test_step.dependOn(&verify_fixtures.step);
    test_step.dependOn(&cli_tests.step);
    test_step.dependOn(&run_mod_tests.step);
    test_step.dependOn(&run_exe_tests.step);
}
