const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const truffe_mod = b.addModule("truffe", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    truffe_mod.addAnonymousImport("package", .{ .root_source_file = b.path("build.zig.zon") });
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

    const check_step = b.step("check", "Compile the CLI, WebAssembly receiver, tools and tests");
    check_step.dependOn(&mod_tests.step);
    check_step.dependOn(&exe_tests.step);

    const wasm_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const wasm_optimize = if (b.user_input_options.contains("optimize") or b.graph.release_mode != .off) optimize else .small;
    const wasm_core = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = wasm_target,
        .optimize = wasm_optimize,
    });
    wasm_core.addAnonymousImport("package", .{ .root_source_file = b.path("build.zig.zon") });
    const wasm = b.addExecutable(.{
        .name = "truffe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/wasm.zig"),
            .target = wasm_target,
            .optimize = wasm_optimize,
            .imports = &.{.{ .name = "truffe", .module = wasm_core }},
        }),
    });
    wasm.rdynamic = true;
    wasm.entry = .disabled;
    b.step("wasm", "Install the freestanding WebAssembly receiver").dependOn(&b.addInstallArtifact(wasm, .{}).step);

    const wasm_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/wasm.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "truffe", .module = truffe_mod }},
    }) });
    check_step.dependOn(&wasm.step);
    check_step.dependOn(&wasm_tests.step);

    const sampler = b.createModule(.{
        .root_source_file = b.path("tools/sample_ssb.zig"),
        .imports = &.{.{ .name = "truffe", .module = truffe_mod }},
    });
    const convert_mod = b.createModule(.{
        .root_source_file = b.path("tools/convert_capture.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "truffe", .module = truffe_mod }},
    });
    convert_mod.addAnonymousImport("sdr", .{
        .root_source_file = b.path("tests/sdr.zig"),
        .imports = &.{
            .{ .name = "truffe", .module = truffe_mod },
            .{ .name = "sample_ssb", .module = sampler },
        },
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
    real_world_tests.root_module.addImport("sample_ssb", sampler);
    check_step.dependOn(&convert_tests.step);
    check_step.dependOn(&real_world_tests.step);

    const capture_mod = b.createModule(.{
        .root_source_file = b.path("tools/capture_sdr.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "truffe", .module = truffe_mod }},
    });
    const capture_exe = b.addExecutable(.{ .name = "capture_sdr", .root_module = capture_mod });
    const capture_tests = b.addTest(.{ .root_module = capture_mod });
    check_step.dependOn(&capture_exe.step);
    check_step.dependOn(&capture_tests.step);
    const capture = b.addRunArtifact(capture_exe);
    capture.stdio = .inherit;
    capture.addPassthruArgs();
    b.step("capture", "Capture receive-only I/Q from stdin or a seeded simulator").dependOn(&capture.step);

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
    const study_tests = b.addTest(.{ .root_module = study.root_module });
    check_step.dependOn(&study_tests.step);
    const eval = b.addRunArtifact(study);
    eval.addPassthruArgs();
    b.step("eval", "Measure blind detection on seeded 5 ms captures").dependOn(&eval.step);
    const eval_long = b.addRunArtifact(study);
    eval_long.addArgs(&.{ "--profile", "20ms" });
    b.step("eval:20ms", "Measure blind detection on seeded 20 ms captures").dependOn(&eval_long.step);

    const eval_case_c = b.addRunArtifact(study);
    eval_case_c.addArgs(&.{ "--profile", "30khz" });
    b.step("eval:30khz", "Measure blind detection on 20 ms Case C captures").dependOn(&eval_case_c.step);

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
    run_bench.addPassthruArgs();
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
    verify.has_side_effects = true;
    verify.setCwd(b.path("."));
    verify.addArg("--check");
    b.step("fixtures:check", "Check independent fixtures without writing").dependOn(&verify.step);

    const cli_options = b.addOptions();
    cli_options.addOptionPath("truffe_exe", exe.getEmittedBin());
    cli_options.addOptionPath("capture_exe", capture_exe.getEmittedBin());
    cli_options.addOptionPath("convert_exe", converter.getEmittedBin());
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
    test_step.dependOn(&wasm.step);
    test_step.dependOn(&b.addRunArtifact(wasm_tests).step);
    test_step.dependOn(&b.addRunArtifact(study_tests).step);
    test_step.dependOn(&run_exe_tests.step);
    test_step.dependOn(&b.addRunArtifact(convert_tests).step);
    test_step.dependOn(&b.addRunArtifact(capture_tests).step);
    test_step.dependOn(&b.addRunArtifact(real_world_tests).step);

    const plots_mod = b.createModule(.{
        .root_source_file = b.path("tools/generate_plots.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "truffe", .module = truffe_mod }},
    });
    plots_mod.addAnonymousImport("snapshot", .{ .root_source_file = b.path("docs/plots/benchmark_snapshot.zon") });
    plots_mod.addAnonymousImport("telemetry", .{
        .root_source_file = b.path("src/tui/telemetry.zig"),
        .imports = &.{.{ .name = "truffe", .module = truffe_mod }},
    });
    const plots = b.addExecutable(.{ .name = "generate_plots", .root_module = plots_mod });
    check_step.dependOn(&plots.step);

    const write_plots = b.addRunArtifact(plots);
    write_plots.setCwd(b.path("."));
    write_plots.has_side_effects = true;
    b.step("plots", "Regenerate the release plots").dependOn(&write_plots.step);

    const check_plots = b.addRunArtifact(plots);
    check_plots.setCwd(b.path("."));
    check_plots.addArg("--check");
    check_plots.has_side_effects = true;
    b.step("plots:check", "Check the release plots without writing").dependOn(&check_plots.step);

    const enable_tui = b.option(bool, "tui", "Build and check the optional terminal UI") orelse false;
    const tui_step = b.step("tui", "Install truffe-tui");
    const demo_step = b.step("demo", "Explore the offline NR receiver");

    // Resolving a lazy package during configuration would fetch it even for headless steps.
    if (!enable_tui) {
        const bin_name = if (target.result.os.tag == .windows) "truffe-tui.exe" else "truffe-tui";
        const triple = if (!target.query.isNative())
            target.query.zigTriple(b.graph.arena) catch @panic("out of memory")
        else
            null;
        const cpu = target.query.serializeCpuAlloc(b.graph.arena) catch @panic("out of memory");

        const tui_forward = b.addRunFile(.zig_exe);
        tui_forward.has_side_effects = true;
        tui_forward.addArgs(&.{ "build", "tui", "-Dtui=true", b.fmt("-Doptimize={t}", .{optimize}), b.fmt("-Dcpu={s}", .{cpu}) });
        if (triple) |t| tui_forward.addArg(b.fmt("-Dtarget={s}", .{t}));
        tui_forward.addArg("--prefix");
        const staged = tui_forward.addOutputDirectoryArg("tui-prefix");
        tui_step.dependOn(&b.addInstallBinFile(staged.path(b, b.fmt("bin/{s}", .{bin_name})), bin_name).step);

        const demo_forward = b.addRunFile(.zig_exe);
        demo_forward.addArgs(&.{ "build", "demo", "-Dtui=true", b.fmt("-Doptimize={t}", .{optimize}), b.fmt("-Dcpu={s}", .{cpu}) });
        if (triple) |t| demo_forward.addArg(b.fmt("-Dtarget={s}", .{t}));
        demo_forward.addArg("--");
        demo_forward.addPassthruArgs();
        demo_step.dependOn(&demo_forward.step);
        return;
    }

    const vaxis = b.lazyDependency("vaxis", .{ .target = target, .optimize = optimize }) orelse return;
    const tui_mod = b.createModule(.{
        .root_source_file = b.path("src/tui/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "truffe", .module = truffe_mod },
            .{ .name = "vaxis", .module = vaxis.module("vaxis") },
        },
    });
    const tui = b.addExecutable(.{ .name = "truffe-tui", .root_module = tui_mod });
    tui_step.dependOn(&b.addInstallArtifact(tui, .{}).step);
    const demo = b.addRunArtifact(tui);
    demo.addPassthruArgs();
    demo_step.dependOn(&demo.step);

    const tui_tests = b.addTest(.{ .root_module = tui_mod });
    check_step.dependOn(&tui.step);
    check_step.dependOn(&tui_tests.step);
    test_step.dependOn(&b.addRunArtifact(tui_tests).step);
}
