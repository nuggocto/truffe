const std = @import("std");
const builtin = @import("builtin");
const paths = @import("paths");
const nr = @import("truffe");
const manifest = nr.manifest;
const testing = std.testing;
const io = testing.io;
const Args = []const []const u8;

const Cli = struct {
    tmp: testing.TmpDir,
    memory: std.heap.ArenaAllocator = .init(testing.allocator),

    fn deinit(self: *Cli) void {
        self.tmp.cleanup();
        self.memory.deinit();
    }

    fn print(self: *Cli, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(self.memory.allocator(), fmt, args);
    }

    fn run(self: *Cli, args: Args, exit: u8) ![]const u8 {
        return self.runTool(paths.truffe_exe, args, exit);
    }

    fn runTool(self: *Cli, exe: []const u8, args: Args, exit: u8) ![]const u8 {
        const arena = self.memory.allocator();
        const argv = try arena.alloc([]const u8, args.len + 1);
        argv[0] = try std.Io.Dir.cwd().realPathFileAlloc(io, exe, arena);
        @memcpy(argv[1..], args);
        const result = try std.process.run(arena, io, .{
            .argv = argv,
            .cwd = .{ .dir = self.tmp.dir },
            .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(5) } },
        });
        errdefer std.debug.print("{s} {s}\n{s}\n", .{ exe, std.mem.join(arena, " ", args) catch args[0], result.stderr });
        try testing.expectEqual(std.process.Child.Term{ .exited = exit }, result.term);
        try testing.expectEqualStrings("", if (exit == 0) result.stderr else result.stdout);
        return if (exit == 0) result.stdout else result.stderr;
    }

    fn fails(self: *Cli, args: Args, message: []const u8) !void {
        const diagnostic = try self.run(args, 1);
        if (std.mem.find(u8, diagnostic, message) == null) {
            std.debug.print("Expected {s}, got {s}\n", .{ message, diagnostic });
            return error.UnexpectedDiagnostic;
        }
    }

    fn report(self: *Cli, comptime T: type, args: Args) !T {
        return std.json.parseFromSliceLeaky(T, self.memory.allocator(), try self.run(args, 0), .{});
    }

    fn write(self: *Cli, path: []const u8, bytes: []const u8) !void {
        try self.tmp.dir.writeFile(io, .{ .sub_path = path, .data = bytes });
    }

    fn json(self: *Cli, path: []const u8, value: anytype) !void {
        try self.write(path, try std.json.Stringify.valueAlloc(self.memory.allocator(), value, .{}));
    }

    fn read(self: *Cli, path: []const u8) ![]u8 {
        return self.tmp.dir.readFileAlloc(io, path, self.memory.allocator(), .limited(128 * 1024));
    }

    fn fixture(self: *Cli, name: []const u8, file: []const u8) ![]const u8 {
        const path = try self.print("{s}/independent/{s}/{s}", .{ paths.fixtures_dir, name, file });
        return std.Io.Dir.cwd().realPathFileAlloc(io, path, self.memory.allocator());
    }

    fn compare(self: *Cli, truth: []const u8, detection: manifest.DetectionReport, expected: nr.compare.CompareReport) !void {
        try self.json("detection.json", detection);
        const result = try self.report(nr.compare.CompareReport, &.{ "compare", truth, "detection.json" });
        try testing.expectEqual(expected, result);
    }
};

fn component(bytes: []const u8, i: usize) f64 {
    return @as(f32, @bitCast(std.mem.readInt(u32, bytes[4 * i ..][0..4], .little)));
}

test "all independent captures, generated waveforms including prefixes, and blind detection" {
    const Case = struct {
        name: []const u8,
        kind: []const u8 = "pss",
        start: usize,
        count: usize,
        re: f64,
        im: f64,
        nid2: u8,
        pci: ?u16 = null,
        beta: []const u8 = "1",
        cfo_hz: f64 = 0,
        case_c: bool = false,
    };
    for ([_]Case{
        .{ .name = "nid2_0_idx36", .start = 36, .count = 548, .re = 0, .im = -0.75, .nid2 = 0 },
        .{ .name = "nid2_1_idx4096", .start = 4096, .count = 8192, .re = 0.5, .im = 0.25, .nid2 = 1 },
        .{ .name = "nid2_2_idx719", .start = 719, .count = 1536, .re = -0.375, .im = 0.625, .nid2 = 2 },
        .{ .name = "pci127_pss_sss_idx4096", .kind = "pss_sss", .start = 4096, .count = 8192, .re = 0.5, .im = 0.25, .nid2 = 1, .pci = 127 },
        .{ .name = "pci127_ssb_idx4096", .kind = "ssb", .start = 4096, .count = 8192, .re = 0.5, .im = 0.25, .nid2 = 1, .pci = 127 },
        .{ .name = "pci0_ssb_idx584", .kind = "ssb", .start = 584, .count = 3072, .re = 0, .im = -0.75, .nid2 = 0, .pci = 0, .beta = "sqrt2" },
        .{ .name = "pci502_ssb_idx400", .kind = "ssb", .start = 400, .count = 3072, .re = 0.6, .im = -0.3, .nid2 = 1, .pci = 502, .beta = "sqrt2" },
        .{ .name = "pci1007_ssb_idx1132", .kind = "ssb", .start = 1132, .count = 4096, .re = -0.375, .im = 0.625, .nid2 = 2, .pci = 1007 },
        .{ .name = "pci127_ssb_cfo_pos3750_idx4096", .kind = "ssb", .start = 4096, .count = 8192, .re = 0.5, .im = 0.25, .nid2 = 1, .pci = 127, .cfo_hz = 3750 },
        .{ .name = "pci502_ssb_cfo_neg7500_idx400", .kind = "ssb", .start = 400, .count = 3072, .re = 0.6, .im = -0.3, .nid2 = 1, .pci = 502, .beta = "sqrt2", .cfo_hz = -7500 },
        .{ .name = "pci127_30khz_ssb_idx4096", .kind = "ssb", .start = 4096, .count = 8192, .re = 0.5, .im = 0.25, .nid2 = 1, .pci = 127, .case_c = true },
        .{ .name = "pci793_30khz_ssb_cfo_pos7500_idx4096", .kind = "ssb", .start = 4096, .count = 8192, .re = 0.5, .im = 0.25, .nid2 = 1, .pci = 793, .case_c = true, .cfo_hz = 7500 },
        .{ .name = "pci502_30khz_ssb_cfo_neg15000_idx400", .kind = "ssb", .start = 400, .count = 4096, .re = 0.6, .im = -0.3, .nid2 = 1, .pci = 502, .beta = "sqrt2", .case_c = true, .cfo_hz = -15000 },
    }) |case| {
        var cli: Cli = .{ .tmp = testing.tmpDir(.{}) };
        defer cli.deinit();
        errdefer std.debug.print("Fixture {s}\n", .{case.name});
        const capture = try cli.fixture(case.name, "capture.json");
        const inspection = try cli.report(manifest.Inspection, &.{ "inspect", capture });
        const profile = if (case.case_c) nr.Profile.fr1_30khz_case_c else nr.Profile.fr1_15khz_case_a;
        try testing.expectEqualStrings(profile.name, inspection.profile);
        try testing.expectEqual(profile.sample_rate_hz, inspection.sample_rate_hz);
        try testing.expectEqual(case.count, inspection.sample_count);
        try testing.expect(inspection.energy > 0);

        const report = try cli.report(manifest.DetectionReport, &.{ "detect", capture });
        try testing.expectEqual(3, report.schema_version);
        try testing.expectEqual(1, report.candidates.len);
        const peak = report.candidates[0];
        try testing.expectEqual(case.nid2, peak.n_id_2);
        try testing.expectEqual(case.start, peak.sample_index);
        try testing.expect(@abs(peak.cfo_hz - case.cfo_hz) < 2);
        try testing.expect(@abs(peak.coarse_cfo_hz - case.cfo_hz) <= @as(f64, if (case.case_c) 2500 else 1250));
        if (case.cfo_hz == peak.coarse_cfo_hz) {
            try testing.expectApproxEqAbs(1, peak.score, 1e-12);
        } else try testing.expect(peak.score > 0.97);
        try testing.expect(peak.competing_nid2 != case.nid2);
        try testing.expect(peak.competing_nid2_score < 0.05);
        try testing.expectEqual(case.pci, peak.pci);
        if (case.pci) |pci| {
            try testing.expectEqual(.candidate_pci, peak.status);
            try testing.expectEqual(pci / 3, peak.n_id_1.?);
            try testing.expectApproxEqAbs(1, peak.sss_score.?, 1e-8);
            try testing.expect(peak.competing_nid1_score.? <= 0.02);
        } else {
            if (case.count == 8192) {
                try testing.expectEqual(.pss_only, peak.status);
            } else try testing.expectEqual(.incomplete_window, peak.status);
            try testing.expectEqual(null, peak.sss_score);
        }
        const matched: nr.compare.CompareReport = .{
            .matches = 1,
            .timing_error_samples = 0,
            .cfo_error_hz = peak.cfo_hz - case.cfo_hz,
        };
        try cli.compare(try cli.fixture(case.name, "truth.json"), report, matched);

        const args = [_][]const u8{
            "generate",   "out",                                            "--kind",    case.kind,
            "--profile",  if (case.case_c) "30khz" else "15khz",            "--samples", try cli.print("{d}", .{case.count}),
            "--start",    try cli.print("{d}", .{case.start}),              "--n-id-2",  try cli.print("{d}", .{case.nid2}),
            "--gain-re",  try cli.print("{d}", .{case.re}),                 "--gain-im", try cli.print("{d}", .{case.im}),
            "--beta-pss", case.beta,                                        "--cfo-hz",  try cli.print("{d}", .{case.cfo_hz}),
            "--n-id-1",   try cli.print("{d}", .{(case.pci orelse 0) / 3}),
        };
        const generated = try cli.report(manifest.CaptureManifest, args[0..if (case.pci == null) args.len - 2 else args.len]);
        try generated.validate();
        try testing.expectEqualStrings(profile.name, generated.profile);
        try testing.expectEqual(case.count, generated.sample_count);
        try testing.expectEqualStrings("samples.cf32", generated.iq_file);
        try cli.compare("out/truth.json", report, matched);

        const expected = try cli.read(try cli.fixture(case.name, "samples.cf32"));
        const actual = try cli.read("out/samples.cf32");
        try testing.expectEqual(expected.len, actual.len);
        for (0..actual.len / 4) |i| try testing.expectApproxEqAbs(component(expected, i), component(actual, i), 1e-9);
        try cli.tmp.dir.deleteFile(io, "out/truth.json");
        const blind = try cli.report(manifest.DetectionReport, &.{ "detect", "out/capture.json" });
        try testing.expectEqual(case.start, blind.candidates[0].sample_index);
        try testing.expectEqual(case.pci, blind.candidates[0].pci);
    }
}

test "silence, impulse and tones inside and outside the band produce no candidates" {
    const Case = struct { args: Args, energy: f64, phase: ?f64 = null };
    for ([_]Case{
        .{ .args = &.{"silence"}, .energy = 0 },
        .{ .args = &.{ "impulse", "--start", "512" }, .energy = 1 },
        .{ .args = &.{ "tone", "--tone-bin", "-64" }, .energy = 1024, .phase = -std.math.pi / 4.0 },
        .{ .args = &.{ "tone", "--tone-bin", "0" }, .energy = 1024, .phase = 0 },
        .{ .args = &.{ "tone", "--tone-bin", "185" }, .energy = 1024, .phase = 185 * std.math.pi / 256.0 },
        .{ .args = &.{ "tone", "--tone-bin", "9223372036854775807" }, .energy = 1024, .phase = -std.math.pi / 256.0 },
    }) |case| {
        var cli: Cli = .{ .tmp = testing.tmpDir(.{}) };
        defer cli.deinit();
        const args = try std.mem.concat(cli.memory.allocator(), []const u8, &.{
            &.{ "generate", "out", "--samples", "1024", "--kind" }, case.args,
        });
        _ = try cli.report(manifest.CaptureManifest, args);
        const info = try cli.report(manifest.Inspection, &.{ "inspect", "out/capture.json" });
        try testing.expectApproxEqAbs(case.energy, info.energy, 1e-4);
        const data = try cli.read("out/samples.cf32");
        if (case.energy == 1) {
            try testing.expectEqual(1, component(data, 1024));
            try testing.expectEqual(0, component(data, 1025));
        }
        if (case.phase) |phase|
            try testing.expectApproxEqAbs(phase, std.math.atan2(component(data, 3), component(data, 2)), 1e-7);
        const report = try cli.report(manifest.DetectionReport, &.{ "detect", "out/capture.json" });
        try testing.expectEqual(0, report.candidates.len);
        try cli.compare("out/truth.json", report, .{});
    }
}

fn rejectedByBoth(cli: *Cli, message: []const u8) !void {
    for ([_][]const u8{ "inspect", "detect" }) |cmd| try cli.fails(&.{ cmd, "capture.json" }, message);
}

test "reject unsupported capture headers, truth fields and unsafe I/Q paths" {
    var cli: Cli = .{ .tmp = testing.tmpDir(.{}) };
    defer cli.deinit();
    const base = manifest.CaptureManifest.init(2);
    try cli.write("samples.cf32", &@as([16]u8, @splat(0)));
    const full = try cli.tmp.dir.realPathFileAlloc(io, "samples.cf32", cli.memory.allocator());
    inline for (.{
        .{ "schema_version", 1, "UnsupportedSchema" },
        .{ "profile", "other", "UnsupportedProfile" },
        .{ "profile", "30khz", "UnsupportedProfile" },
        .{ "profile", nr.Profile.fr1_30khz_case_c.name, "UnsupportedSampleRate" },
        .{ "sample_format", "ci32_le", "UnsupportedSampleFormat" },
        .{ "sample_rate_hz", 15360000, "UnsupportedSampleRate" },
        .{ "sample_count", 1, "SampleCountMismatch" },
        .{ "iq_file", "../samples.cf32", "InvalidIqFile" },
        .{ "iq_file", full, "InvalidIqFile" },
    }) |case| {
        var bad = base;
        @field(bad, case[0]) = case[1];
        try cli.json("capture.json", bad);
        try rejectedByBoth(&cli, case[2]);
    }
    const clean = try std.json.Stringify.valueAlloc(cli.memory.allocator(), base, .{});
    try cli.write("capture.json", try cli.print("{{\"expected\":null,{s}", .{clean[1..]}));
    try rejectedByBoth(&cli, "UnknownField");
}

test "I/Q file length, non-finite components, symlink, FIFO and JSON size boundaries" {
    var cli: Cli = .{ .tmp = testing.tmpDir(.{}) };
    defer cli.deinit();
    const dir = cli.tmp.dir;
    const iq = "samples.cf32";
    try cli.json("capture.json", manifest.CaptureManifest.init(2));
    var samples: [16]u8 = @splat(0);
    try cli.write(iq, samples[0..8]);
    try rejectedByBoth(&cli, "SampleCountMismatch");
    try cli.write(iq, samples[0..15]);
    try rejectedByBoth(&cli, "TruncatedSamplePair");
    std.mem.writeInt(u32, samples[12..], @bitCast(std.math.nan(f32)), .little);
    try cli.write(iq, &samples);
    try rejectedByBoth(&cli, "NonFiniteSample");
    @memset(&samples, 0);
    std.mem.writeInt(u32, samples[0..4], @bitCast(std.math.inf(f32)), .little);
    try cli.write(iq, &samples);
    try rejectedByBoth(&cli, "NonFiniteSample");

    {
        const file = try dir.createFile(io, iq, .{});
        defer file.close(io);
        try file.setLength(io, 16 * 1024 * 1024 + 8);
    }
    try rejectedByBoth(&cli, "CaptureTooLarge");
    try dir.deleteFile(io, iq);
    try dir.symLink(io, "capture.json", iq, .{});
    try rejectedByBoth(&cli, "NotRegularFile");
    try dir.deleteFile(io, iq);
    if (builtin.os.tag == .linux) {
        const linux = std.os.linux;
        try testing.expectEqual(0, linux.mknodat(dir.handle, iq, linux.S.IFIFO | 0o600, 0));
        try rejectedByBoth(&cli, "NotRegularFile");
        try dir.deleteFile(io, iq);
    }

    @memset(&samples, 0);
    try cli.write(iq, &samples);
    var padded: [65537]u8 = @splat(' ');
    const clean = try cli.read("capture.json");
    @memcpy(padded[0..clean.len], clean);
    try cli.write("capture.json", padded[0..65536]);
    const info = try cli.report(manifest.Inspection, &.{ "inspect", "capture.json" });
    try testing.expectEqual(2, info.sample_count);
    try cli.write("capture.json", &padded);
    try rejectedByBoth(&cli, "StreamTooLong");
}

test "compare separates missed identities, false alarms and ambiguity" {
    var cli: Cli = .{ .tmp = testing.tmpDir(.{}) };
    defer cli.deinit();
    const pss = try cli.fixture("nid2_1_idx4096", "truth.json");
    const pci = try cli.fixture("pci127_pss_sss_idx4096", "truth.json");
    const pss_result = try cli.report(manifest.DetectionReport, &.{ "detect", try cli.fixture("nid2_1_idx4096", "capture.json") });
    const pci_result = try cli.report(manifest.DetectionReport, &.{ "detect", try cli.fixture("pci127_pss_sss_idx4096", "capture.json") });
    try cli.compare(pss, pci_result, .{ .misses = 1, .false_alarms = 1 });
    try cli.compare(pci, pss_result, .{ .misses = 1 });

    var peak = pss_result.candidates[0];
    const report: manifest.DetectionReport = .{ .schema_version = 3, .sample_count = 8192, .candidates = (&peak)[0..1] };
    peak.sample_index += 1;
    try cli.compare(pss, report, .{ .misses = 1, .false_alarms = 1 });

    var pair = [_]nr.pss_detector.Candidate{ pci_result.candidates[0], pss_result.candidates[0] };
    pair[1].sample_index = 512;
    const pair_report: manifest.DetectionReport = .{ .schema_version = 3, .sample_count = 8192, .candidates = &pair };
    const matched: nr.compare.CompareReport = .{
        .matches = 1,
        .false_alarms = 1,
        .timing_error_samples = 0,
        .cfo_error_hz = pci_result.candidates[0].cfo_hz,
    };
    try cli.compare(pci, pair_report, matched);
    std.mem.swap(nr.pss_detector.Candidate, &pair[0], &pair[1]);
    try cli.compare(pci, pair_report, matched);

    const short_report = try cli.report(manifest.DetectionReport, &.{ "detect", try cli.fixture("nid2_2_idx719", "capture.json") });
    try cli.compare(try cli.fixture("nid2_2_idx719", "truth.json"), short_report, .{
        .matches = 1,
        .timing_error_samples = 0,
        .cfo_error_hz = short_report.candidates[0].cfo_hz,
    });

    peak = pss_result.candidates[0];
    peak.status = .ambiguous_pss;
    peak.competing_nid2_score = 0.9;
    try cli.compare(pss, report, .{ .misses = 1, .ambiguous = 1 });

    peak = pci_result.candidates[0];
    peak.n_id_1 = 43;
    peak.pci = 130;
    try cli.compare(pci, report, .{ .misses = 1, .false_alarms = 1, .wrong_pci = 1 });
    peak.n_id_1 = null;
    peak.pci = null;
    peak.status = .ambiguous_sss;
    peak.sss_score = 0.5;
    peak.competing_nid1_score = 0.46;
    try cli.compare(pci, report, .{ .misses = 1, .ambiguous = 1 });
    try cli.fails(&.{ "compare", try cli.fixture("nid2_2_idx719", "truth.json"), "detection.json" }, "SampleCountMismatch");
}

test "compare rejects inconsistent or incomplete SSS evidence and truth" {
    var cli: Cli = .{ .tmp = testing.tmpDir(.{}) };
    defer cli.deinit();
    const truth = try cli.fixture("pci127_ssb_idx4096", "truth.json");
    const original = try cli.report(manifest.DetectionReport, &.{ "detect", try cli.fixture("pci127_ssb_idx4096", "capture.json") });
    var peak = original.candidates[0];
    const report: manifest.DetectionReport = .{ .schema_version = 3, .sample_count = 8192, .candidates = (&peak)[0..1] };
    inline for (.{
        .{ "coarse_cfo_hz", 1250 },
        .{ "cfo_hz", 30001 },
        .{ "score", 0.149 },
        .{ "pci", null },
        .{ "pci", 128 },
        .{ "n_id_1", 336 },
        .{ "sss_score", null },
        .{ "sss_score", 1.1 },
        .{ "competing_nid1", 42 },
        .{ "competing_nid1", 336 },
        .{ "competing_nid1_score", -0.5 },
        .{ "sss_score", 0.0 },
        .{ "status", .ambiguous_sss },
        .{ "status", .pss_only },
    }) |case| {
        peak = original.candidates[0];
        @field(peak, case[0]) = case[1];
        try cli.json("report.json", report);
        try cli.fails(&.{ "compare", truth, "report.json" }, "InvalidCandidate");
    }
    peak.n_id_1 = null;
    peak.pci = null;
    try cli.json("report.json", report);
    try cli.fails(&.{ "compare", truth, "report.json" }, "InvalidCandidate");
    peak.status = .ambiguous_sss;
    peak.competing_nid1 = null;
    try cli.json("report.json", report);
    try cli.fails(&.{ "compare", truth, "report.json" }, "InvalidCandidate");

    // Threshold, margin, lookahead geometry and non-overlap invariants must hold.
    peak = original.candidates[0];
    peak.sss_score = 0.149;
    peak.competing_nid1_score = 0.01;
    try cli.json("report.json", report);
    try cli.fails(&.{ "compare", truth, "report.json" }, "InvalidCandidate");

    peak = original.candidates[0];
    peak.sss_score = 0.5;
    peak.competing_nid1_score = 0.5;
    try cli.json("report.json", report);
    try cli.fails(&.{ "compare", truth, "report.json" }, "InvalidCandidate");

    peak = original.candidates[0];
    peak.status = .incomplete_window;
    peak.n_id_1 = null;
    peak.pci = null;
    peak.sss_score = null;
    peak.competing_nid1 = null;
    peak.competing_nid1_score = null;
    try cli.json("report.json", report);
    try cli.fails(&.{ "compare", truth, "report.json" }, "InvalidCandidate");

    peak = original.candidates[0];
    peak.sample_index = 8192 - 1000;
    try cli.json("report.json", report);
    try cli.fails(&.{ "compare", truth, "report.json" }, "InvalidCandidate");

    var overlapping = [_]nr.pss_detector.Candidate{ original.candidates[0], original.candidates[0] };
    overlapping[1].sample_index += 100;
    try cli.json("report.json", manifest.DetectionReport{ .schema_version = 3, .sample_count = 8192, .candidates = &overlapping });
    try cli.fails(&.{ "compare", truth, "report.json" }, "InvalidCandidate");

    try cli.json("report.json", original);
    for ([_]manifest.TruthManifest{
        .{ .schema_version = 3, .sample_count = 8192, .expected = .{ .sample_index = 4096, .n_id_2 = 1, .pci = 127 } },
        .{ .schema_version = 3, .sample_count = 8192, .expected = .{ .sample_index = 4096, .n_id_2 = 1, .n_id_1 = 42 } },
        .{ .schema_version = 3, .sample_count = 8192, .expected = .{ .sample_index = 4096, .n_id_2 = 1, .n_id_1 = 42, .pci = 128 } },
        .{ .schema_version = 3, .sample_count = 8192, .expected = .{ .sample_index = 8192 - 1607, .n_id_2 = 1, .n_id_1 = 42, .pci = 127 } },
    }) |invalid| {
        try cli.json("truth.json", invalid);
        try cli.fails(&.{ "compare", "truth.json", "report.json" }, "InvalidTruth");
    }
}

fn column(csv: []const u8, name: []const u8) ![]const u8 {
    var lines = std.mem.tokenizeScalar(u8, csv, '\n');
    var names = std.mem.splitScalar(u8, lines.next() orelse return error.MissingHeader, ',');
    var values = std.mem.splitScalar(u8, lines.next() orelse return error.MissingRow, ',');
    while (names.next()) |header| {
        const value = values.next() orelse return error.MissingColumn;
        if (std.mem.eql(u8, header, name)) return std.mem.trim(u8, value, "\"");
    }
    return error.UnknownColumn;
}

test "CSV columns preserve missing evidence and candidate identities" {
    var cli: Cli = .{ .tmp = testing.tmpDir(.{}) };
    defer cli.deinit();
    const capture = "data/capture.json";
    const generated = try cli.run(&.{ "generate", "data", "--format", "csv" }, 0);
    try testing.expectEqualStrings("samples.cf32", try column(generated, "iq_file"));
    const info = try cli.run(&.{ "inspect", capture, "--format", "csv" }, 0);
    try testing.expectEqualStrings("8192", try column(info, "sample_count"));
    const pss = try cli.run(&.{ "detect", capture, "--format", "csv" }, 0);
    try testing.expectEqualStrings("4096", try column(pss, "sample_index"));
    try testing.expectEqualStrings("0", try column(pss, "coarse_cfo_hz"));
    try testing.expect(@abs(try std.fmt.parseFloat(f64, try column(pss, "cfo_hz"))) < 1);
    for ([_][]const u8{ "n_id_1", "pci", "sss_score", "competing_nid1", "competing_nid1_score" }) |field|
        try testing.expectEqualStrings("", try column(pss, field));
    try testing.expectEqualStrings("pss_only", try column(pss, "status"));
    try cli.write("detection.json", try cli.run(&.{ "detect", capture }, 0));
    const compared = try cli.run(&.{ "compare", "data/truth.json", "detection.json", "--format", "csv" }, 0);
    try testing.expectEqualStrings("1", try column(compared, "matches"));
    try testing.expectEqualStrings("0", try column(compared, "wrong_pci"));
    try testing.expectEqualStrings("0", try column(compared, "timing_error_samples"));
    try testing.expectEqualStrings(try column(pss, "cfo_hz"), try column(compared, "cfo_error_hz"));

    _ = try cli.run(&.{ "generate", "full", "--kind", "ssb" }, 0);
    const full = try cli.run(&.{ "detect", "full/capture.json", "--format", "csv" }, 0);
    try testing.expectEqualStrings("3", try column(full, "schema_version"));
    try testing.expectEqualStrings("42", try column(full, "n_id_1"));
    try testing.expectEqualStrings("127", try column(full, "pci"));
    try testing.expectEqualStrings("candidate_pci", try column(full, "status"));
}

test "help flags, invalid options and leading dashes never create output directories" {
    var cli: Cli = .{ .tmp = testing.tmpDir(.{}) };
    defer cli.deinit();
    for ([_]Args{ &.{"--help"}, &.{ "generate", "--help" }, &.{ "generate", "-h", "--format", "csv" } }) |args|
        try testing.expect(std.mem.find(u8, try cli.run(args, 0), "generate") != null);
    try testing.expectEqualStrings("truffe 1.0.0 (3GPP TS 38.211 / TS 38.213 Release 17 (v17.11.0))\n", try cli.run(&.{"--version"}, 0));
    for ([_]Args{
        &.{"unknown"},
        &.{"detect"},
        &.{ "generate", "-x" },
        &.{ "generate", "bad", "--profile", "60khz" },
        &.{ "inspect", "invalid", "--format", "xml" },
        &.{ "generate", "bad", "--n-id-1", "42" },
        &.{ "generate", "bad", "--beta-pss", "2" },
        &.{ "generate", "bad", "--kind", "silence", "--cfo-hz", "0" },
        &.{ "generate", "bad", "--kind", "noise", "--snr-db", "10" },
        &.{ "generate", "bad", "--kind", "tone", "--tap", "0:1,0" },
        &.{ "generate", "bad", "--tap", "0:1" },
        &.{ "generate", "bad", "--seed", "0" },
        &.{ "generate", "bad", "--noise-rms", "1" },
        &.{ "detect", "bad", "--cfo-hz", "123" },
        &.{ "inspect", "bad", "--snr-db", "5" },
    }) |args| _ = try cli.run(args, 2);
    try cli.fails(&.{ "generate", "bad", "--n-id-2", "3" }, "InvalidCellId");
    try cli.fails(&.{ "generate", "bad", "--kind", "ssb", "--gain-re", "0", "--gain-im", "0", "--snr-db", "0" }, "InvalidSnr");
    try cli.fails(&.{ "generate", "bad", "--kind", "noise", "--noise-rms", "0" }, "InvalidNoiseRms");
    try cli.fails(&.{ "generate", "bad", "--tap", "3:0,0" }, "InvalidTaps");
    try cli.fails(&.{ "generate", "bad", "--kind", "ssb", "--n-id-1", "336" }, "InvalidCellId");
    try cli.fails(&.{ "generate", "bad", "--kind", "ssb", "--start", "36", "--samples", "2191" }, "IncompletePssBurst");
    for ([_][]const u8{ "--help", "-h", "-x", "bad" }) |name|
        try testing.expectError(error.FileNotFound, cli.tmp.dir.access(io, name, .{}));
}

test "noise and impaired SSB replay through files and compare with timing tolerance" {
    var cli: Cli = .{ .tmp = testing.tmpDir(.{}) };
    defer cli.deinit();
    for ([_][]const u8{ "a", "b" }) |dir| {
        _ = try cli.run(&.{ "generate", dir, "--kind", "noise", "--noise-rms", "0.5", "--seed", "36" }, 0);
    }
    try testing.expectEqualSlices(u8, try cli.read("a/samples.cf32"), try cli.read("b/samples.cf32"));
    _ = try cli.run(&.{ "generate", "c", "--kind", "noise", "--noise-rms", "0.5", "--seed", "37" }, 0);
    try testing.expect(!std.mem.eql(u8, try cli.read("a/samples.cf32"), try cli.read("c/samples.cf32")));
    const noise = try cli.report(manifest.Inspection, &.{ "inspect", "a/capture.json" });
    try testing.expectApproxEqAbs(0.25, noise.energy / 8192, 0.02);
    const empty = try cli.report(manifest.DetectionReport, &.{ "detect", "a/capture.json" });
    try testing.expectEqual(0, empty.candidates.len);
    try cli.compare("a/truth.json", empty, .{});

    for ([_][]const u8{ "first", "second" }) |dir| {
        _ = try cli.run(&.{
            "generate", dir,  "--kind", "ssb",   "--cfo-hz", "-3750",   "--snr-db", "10",
            "--seed",   "81", "--tap",  "5:1,0", "--tap",    "8:0,0.2",
        }, 0);
    }
    try testing.expectEqualSlices(u8, try cli.read("first/samples.cf32"), try cli.read("second/samples.cf32"));
    const detected = try cli.report(manifest.DetectionReport, &.{ "detect", "first/capture.json" });
    try testing.expectEqual(1, detected.candidates.len);
    const peak = detected.candidates[0];
    try testing.expectEqual(127, peak.pci.?);
    try testing.expectEqual(4101, peak.sample_index);
    try testing.expect(@abs(peak.cfo_hz + 3750) < 500);
    try cli.compare("first/truth.json", detected, .{ .misses = 1, .false_alarms = 1 });
    const report = try cli.report(nr.compare.CompareReport, &.{
        "compare", "first/truth.json", "detection.json", "--timing-tolerance", "5",
    });
    try testing.expectEqual(nr.compare.CompareReport{
        .matches = 1,
        .timing_error_samples = 5,
        .cfo_error_hz = peak.cfo_hz + 3750,
    }, report);
}

test "tolerant comparison chooses the nearest correct PCI and resolves equidistant peaks by time" {
    var cli: Cli = .{ .tmp = testing.tmpDir(.{}) };
    defer cli.deinit();
    const capture = try cli.fixture("pci127_ssb_idx4096", "capture.json");
    const detected = try cli.report(manifest.DetectionReport, &.{ "detect", capture });
    var peaks = [3]nr.pss_detector.Candidate{ detected.candidates[0], detected.candidates[0], detected.candidates[0] };
    peaks[0].sample_index = 5000;
    peaks[1].sample_index = 4396;
    peaks[2].sample_index = 3796;
    peaks[2].cfo_hz = -25;
    var truth: manifest.TruthManifest = .{ .schema_version = 3, .sample_count = 8192, .expected = .{
        .sample_index = 4096,
        .n_id_2 = 1,
        .n_id_1 = 42,
        .pci = 127,
        .cfo_hz = 20,
    } };
    const report: manifest.DetectionReport = .{ .schema_version = 3, .sample_count = 8192, .candidates = &peaks };
    const expected: nr.compare.CompareReport = .{ .matches = 1, .false_alarms = 2, .timing_error_samples = -300, .cfo_error_hz = -45 };
    try testing.expectEqual(expected, try nr.compare.evaluateWithTolerance(truth, report, 1000));
    std.mem.reverse(nr.pss_detector.Candidate, &peaks);
    try testing.expectEqual(expected, try nr.compare.evaluateWithTolerance(truth, report, 1000));
    truth.expected.?.cfo_hz = null;
    try testing.expectEqual(null, (try nr.compare.evaluateWithTolerance(truth, report, 1000)).cfo_error_hz);
    truth.expected.?.cfo_hz = std.math.inf(f64);
    try testing.expectError(error.InvalidTruth, truth.validate());
    peaks[0].cfo_hz = std.math.nan(f64);
    try testing.expectError(error.InvalidCandidate, report.validate());
}

test "inspect and detect read a burst across the 64 KiB boundary and reject a non-finite tail" {
    var cli: Cli = .{ .tmp = testing.tmpDir(.{}) };
    defer cli.deinit();
    const arena = cli.memory.allocator();
    const samples = try arena.alloc(nr.Complex, nr.iq.chunk_samples + 300);
    const start = nr.iq.chunk_samples - 212;
    try nr.generator.generate(.{ .pss = .{
        .pss_useful_start = start,
        .n_id_2 = 2,
        .gain = .{ .re = 1 },
    } }, samples);
    const bytes = try arena.alloc(u8, samples.len * nr.iq.pair_bytes);
    try nr.iq.encode(samples, bytes);
    try cli.write("samples.cf32", bytes);
    try cli.json("capture.json", manifest.CaptureManifest.init(samples.len));

    try nr.iq.decode(bytes, samples);
    const info = try cli.report(manifest.Inspection, &.{ "inspect", "capture.json" });
    try testing.expectEqualDeep(manifest.Inspection.inspect(samples), info);
    const report = try cli.report(manifest.DetectionReport, &.{ "detect", "capture.json" });
    try testing.expectEqual(1, report.candidates.len);
    try testing.expectEqual(start, report.candidates[0].sample_index);

    std.mem.writeInt(u32, bytes[bytes.len - 4 ..][0..4], @bitCast(std.math.inf(f32)), .little);
    try cli.write("samples.cf32", bytes);
    try rejectedByBoth(&cli, "NonFiniteSample");
}

test "decode finds the encoded MIB in either profile and equalize keeps detect schema 3" {
    for ([_][]const u8{ "15khz", "30khz" }, [_][]const u8{ "3", "7" }, [_]u3{ 3, 7 }) |profile, index, expected| {
        var cli: Cli = .{ .tmp = testing.tmpDir(.{}) };
        defer cli.deinit();
        _ = try cli.run(&.{
            "generate",    "ssb",   "--kind",       "ssb",     "--profile", profile, "--sfn",    "642",
            "--ssb-index", index,   "--half-frame", "1",       "--k-ssb",   "22",    "--cfo-hz", "1250",
            "--tap",       "0:1,0", "--tap",        "8:0.7,0",
        }, 0);

        const path = "ssb/capture.json";
        const baseline = try cli.report(manifest.DetectionReport, &.{ "detect", path });
        const detection = try cli.report(manifest.DetectionReport, &.{ "detect", path, "--equalize" });
        try testing.expectEqual(3, detection.schema_version);
        try testing.expectEqual(127, detection.candidates[0].pci.?);
        try testing.expect(detection.candidates[0].sss_score.? > baseline.candidates[0].sss_score.?);

        const decoded = try cli.report(manifest.DecodeReport, &.{ "decode", path });
        try testing.expectEqual(1, decoded.candidates.len);
        const row = decoded.candidates[0];
        try testing.expect(row.crc_ok);
        try testing.expectEqual(127, row.pci);
        try testing.expectEqual(4096, row.sample_index);
        try testing.expectEqual(642, row.sfn.?);
        try testing.expectEqual(expected, row.ssb_index.?);
        try testing.expectEqual(1, row.half_frame.?);
        try testing.expectEqual(22, row.k_ssb.?);
        const csv = try cli.run(&.{ "decode", path, "--format", "csv", "--equalize", "--l-max", if (expected == 7) "8" else "4" }, 0);
        try testing.expect(std.mem.find(u8, csv, ",1,642,22,") != null);
        try testing.expect(std.mem.endsWith(u8, csv, ",true\n"));
    }
}

test "decode skips short blocks and withholds MIB fields on failure" {
    var cli: Cli = .{ .tmp = testing.tmpDir(.{}) };
    defer cli.deinit();
    _ = try cli.run(&.{ "generate", "short", "--kind", "pss_sss", "--samples", "5704" }, 0);
    const short = try cli.report(manifest.DecodeReport, &.{ "decode", "short/capture.json" });
    try testing.expectEqual(0, short.candidates.len);

    _ = try cli.run(&.{ "generate", "legacy", "--kind", "ssb" }, 0);
    const report = try cli.report(manifest.DecodeReport, &.{ "decode", "legacy/capture.json" });
    try testing.expectEqual(1, report.candidates.len);
    try testing.expect(!report.candidates[0].crc_ok);
    try testing.expectEqual(null, report.candidates[0].sfn);
    _ = try cli.run(&.{ "decode", "legacy/capture.json", "--l-max", "64" }, 2);
    _ = try cli.run(&.{ "generate", "bad", "--kind", "ssb", "--sfn", "1024" }, 2);
    _ = try cli.run(&.{ "generate", "bad", "--kind", "pss", "--sfn", "10" }, 2);
    _ = try cli.run(&.{ "generate", "bad", "--kind", "ssb", "--k-ssb", "2" }, 2);
}

test "quantized ADC streams recover the MIB after mixing and decimation" {
    const Case = struct { args: Args, pci: u16, sfn: u10, count: usize };
    for ([_]Case{
        .{
            .args = &.{
                "rx",          "--simulate", "--format", "cs8",   "--rate-hz", "15360000",
                "--shift-hz",  "-1920000",   "--dc-re",  "0.25",  "--dc-im",   "-0.1",
                "--dc-remove", "--pci",      "127",      "--sfn", "642",       "--duration-ms",
                "5",
            },
            .pci = 127,
            .sfn = 642,
            .count = 38400,
        },
        .{
            .args = &.{
                "rx",        "--simulate", "--profile",     "30khz", "--format", "ci16_le",
                "--rate-hz", "30720000",   "--cfo-hz",      "7500",  "--pci",    "793",
                "--sfn",     "888",        "--duration-ms", "1",
            },
            .pci = 793,
            .sfn = 888,
            .count = 15360,
        },
        .{
            .args = &.{
                "rx",            "--simulate", "--format", "cu8",  "--rate-hz", "23040000",
                "--shift-hz",    "7050000",    "--pci",    "1007", "--sfn",     "1023",
                "--duration-ms", "1",
            },
            .pci = 1007,
            .sfn = 1023,
            .count = 7680,
        },
    }) |case| {
        var cli: Cli = .{ .tmp = testing.tmpDir(.{}) };
        defer cli.deinit();
        const summary = try cli.runTool(paths.capture_exe, case.args, 0);
        try testing.expectEqualStrings(try cli.read("rx/rx_meta.json"), std.mem.trimEnd(u8, summary, "\n"));
        const path = "rx/capture.json";
        const inspection = try cli.report(manifest.Inspection, &.{ "inspect", path });
        try testing.expectEqual(case.count, inspection.sample_count);
        const decoded = try cli.report(manifest.DecodeReport, &.{ "decode", path });
        try testing.expectEqual(1, decoded.candidates.len);
        const row = decoded.candidates[0];
        try testing.expect(row.crc_ok);
        try testing.expectEqual(case.pci, row.pci);
        try testing.expectEqual(case.sfn, row.sfn.?);
        try testing.expectEqual(4096, row.sample_index);
    }
}

test "pipe EOF at a 64 KiB boundary flushes the same centered FIR tail as file conversion" {
    var cli: Cli = .{ .tmp = testing.tmpDir(.{}) };
    defer cli.deinit();
    const arena = cli.memory.allocator();
    const bytes = try arena.alloc(u8, 2 * 64 * 1024);
    var prng = std.Random.DefaultPrng.init(7001);
    prng.random().bytes(bytes);
    try cli.write("raw", bytes);
    const settings = [_][]const u8{ "--format", "ci16_le", "--rate-hz", "23040000", "--shift-hz", "-7050000" };
    _ = try cli.runTool(paths.convert_exe, &(.{ "raw", "file" } ++ settings), 0);

    const exe = try std.Io.Dir.cwd().realPathFileAlloc(io, paths.capture_exe, arena);
    var child = try std.process.spawn(io, .{
        .argv = &(.{ exe, "pipe", "--stdin" } ++ settings),
        .cwd = .{ .dir = cli.tmp.dir },
        .stdin = .pipe,
        .stdout = .ignore,
    });
    defer child.kill(io);
    try child.stdin.?.writeStreamingAll(io, bytes[0..3]);
    try child.stdin.?.writeStreamingAll(io, bytes[3..]);
    child.stdin.?.close(io);
    child.stdin = null;
    try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try child.wait(io));

    try testing.expectEqualSlices(u8, try cli.read("file/samples.cf32"), try cli.read("pipe/samples.cf32"));
    try testing.expectEqualStrings(try cli.read("file/capture.json"), try cli.read("pipe/capture.json"));
}
