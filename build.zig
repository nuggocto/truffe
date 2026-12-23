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

    const mod_tests = b.addTest(.{
        .root_module = truffe_mod,
    });

    const exe_tests = b.addTest(.{
        .root_module = exe_mod,
    });

    const check_step = b.step("check", "Compile the CLI, tools and tests");
    check_step.dependOn(&mod_tests.step);
    check_step.dependOn(&exe_tests.step);

    const convert_mod = b.createModule(.{
        .root_source_file = b.path("tools/convert_capture.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "truffe", .module = truffe_mod }},
    });
    convert_mod.addAnonymousImport("sdr", .{
        .root_source_file = b.path("tests/sdr.zig"),
        .imports = &.{.{ .name = "truffe", .module = truffe_mod }},
    });
    const converter = b.addExecutable(.{ .name = "convert_capture", .root_module = convert_mod });
    check_step.dependOn(&converter.step);
    const convert = b.addRunArtifact(converter);
    convert.addPassthruArgs();
    b.step("convert", "Convert raw SDR samples to a Truffe capture").dependOn(&convert.step);

    const convert_tests = b.addTest(.{ .root_module = convert_mod });
    const real_world_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tests/real_world_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "truffe", .module = truffe_mod }},
    }) });
    check_step.dependOn(&convert_tests.step);
    check_step.dependOn(&real_world_tests.step);

    const study = b.addExecutable(.{
        .name = "evaluate_study",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/evaluate_study.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "truffe", .module = truffe_mod }},
        }),
    });
    check_step.dependOn(&study.step);
    const eval = b.addRunArtifact(study);
    eval.addPassthruArgs();
    b.step("eval", "Measure blind detection on seeded 5 ms captures").dependOn(&eval.step);
    const eval_long = b.addRunArtifact(study);
    eval_long.addArgs(&.{ "--profile", "20ms" });
    b.step("eval:20ms", "Measure blind detection on seeded 20 ms captures").dependOn(&eval_long.step);

    const bench = b.addExecutable(.{
        .name = "bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/bench.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "truffe", .module = truffe_mod }},
        }),
    });
    check_step.dependOn(&bench.step);
    const run_bench = b.addRunArtifact(bench);
    b.step("bench", "Profile direct and FFT detection on 20 ms captures").dependOn(&run_bench.step);

    const run_mod_tests = b.addRunArtifact(mod_tests);
    const run_exe_tests = b.addRunArtifact(exe_tests);

    const fixture_tool = b.addExecutable(.{
        .name = "generate_independent_fixtures",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/generate_independent_fixtures.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    check_step.dependOn(&fixture_tool.step);

    const regenerate = b.addRunArtifact(fixture_tool);
    regenerate.setCwd(b.path("."));
    b.step("fixtures", "Regenerate independent fixtures").dependOn(&regenerate.step);

    const verify = b.addRunArtifact(fixture_tool);
    verify.setCwd(b.path("."));
    verify.addArg("--check");
    b.step("fixtures:check", "Check independent fixtures without writing").dependOn(&verify.step);

    const cli_options = b.addOptions();
    cli_options.addOptionPath("truffe_exe", exe.getEmittedBin());
    cli_options.addOptionPathDirectory("fixtures_dir", b.path("fixtures"));
    const cli_mod = b.createModule(.{
        .root_source_file = b.path("tests/cli_test.zig"),
        .target = target,
        .optimize = optimize,
    });
    cli_mod.addOptions("paths", cli_options);
    cli_mod.addImport("truffe", truffe_mod);
    const cli_tests = b.addTest(.{ .root_module = cli_mod });
    // The CLI test options already depend on the emitted executable.
    check_step.dependOn(&cli_tests.step);

    const run_cli_tests = b.addRunArtifact(cli_tests);
    // CLI tests read nested files under fixtures/ at runtime, so avoid stale cache hits.
    run_cli_tests.has_side_effects = true;
    run_cli_tests.step.dependOn(&verify.step);

    const test_step = b.step("test", "Run unit and CLI tests and verify independent fixtures");
    test_step.dependOn(&verify.step);
    test_step.dependOn(&run_cli_tests.step);
    test_step.dependOn(&run_mod_tests.step);
    test_step.dependOn(&run_exe_tests.step);
    test_step.dependOn(&b.addRunArtifact(convert_tests).step);
    test_step.dependOn(&b.addRunArtifact(real_world_tests).step);
}
