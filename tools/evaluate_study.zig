const std = @import("std");
const builtin = @import("builtin");
const nr = @import("truffe");
const detector = nr.pss_detector;
const gen = nr.generator;
const schema = nr.manifest.schema_version;
const Writer = std.Io.Writer;

const Profile = enum { @"5ms", @"20ms" };
const cfos = [_]f64{ -7500, -3750, -1250, 0, 1250, 3750, 7500 };
const snrs = [_]f64{ -10, -8, -6, -4, -2, 0, 3, 6, 10 };
const repeats = 3;

const Study = struct {
    samples: []nr.Complex,
    correlator: *const detector.FftCorrelator,
    workspace: *detector.Workspace,
    fallback_windows: usize = 0,
    candidates: [detector.max_candidates]detector.Candidate = undefined,

    fn run(self: *Study, waveform: gen.Waveform) !detector.SearchResult {
        try gen.generate(waveform, self.samples);
        const result = detector.search(self.samples, self.correlator, self.workspace, &self.candidates);
        self.fallback_windows += result.fallback_windows;
        return result;
    }

    fn trialKind(
        self: *Study,
        seed: u64,
        snr: ?f64,
        cfo: f64,
        taps: []const gen.Tap,
        kind: enum { pss, ssb },
    ) !Trial {
        var prng = std.Random.DefaultPrng.init(seed + 10_000);
        const rng = prng.random();
        const pci = rng.uintLessThan(u16, nr.pci_count);
        const burst: gen.Burst = .{
            .pss_useful_start = rng.intRangeAtMost(usize, 36, self.samples.len - 2156 - 44),
            .gain = nr.Complex.expI(rng.float(f64) * 2 * std.math.pi).scale(0.5),
            .n_id_1 = pci / 3,
            .n_id_2 = @intCast(pci % 3),
            .impairments = .{ .seed = seed, .snr_db = snr, .cfo_hz = cfo, .taps = taps },
        };
        const waveform: gen.Waveform = switch (kind) {
            .pss => .{ .pss = burst },
            .ssb => .{ .ssb = burst },
        };
        const result = try self.run(waveform);
        return .{
            .max_score = result.max_score,
            .truth = .{ .schema_version = schema, .sample_count = self.samples.len, .expected = .{
                .sample_index = burst.pss_useful_start,
                .n_id_1 = if (kind == .ssb) burst.n_id_1 else null,
                .n_id_2 = burst.n_id_2,
                .pci = if (kind == .ssb) pci else null,
                .cfo_hz = cfo,
            } },
            .detection = .{ .schema_version = schema, .sample_count = self.samples.len, .candidates = result.candidates },
        };
    }

    fn trial(self: *Study, seed: u64, snr: ?f64, cfo: f64, taps: []const gen.Tap) !Trial {
        return self.trialKind(seed, snr, cfo, taps, .ssb);
    }
};

const Trial = struct {
    max_score: f64,
    truth: nr.manifest.TruthManifest,
    detection: nr.manifest.DetectionReport,
};

fn median(values: []f64) f64 {
    std.mem.sortUnstable(f64, values, {}, std.sort.asc(f64));
    const i = values.len / 2;
    return (values[i] + values[(values.len - 1) / 2]) / 2;
}

fn noiseStudy(study: *Study, w: *Writer, first: u64, comptime n: usize) !void {
    var scores: [n]f64 = undefined;
    var alarms: usize = 0;
    for (&scores, first..) |*score, seed| {
        const result = try study.run(.{ .noise = .{ .seed = seed } });
        score.* = result.max_score;
        const report = try nr.compare.evaluate(.{ .schema_version = schema, .sample_count = study.samples.len, .expected = null }, .{
            .schema_version = schema,
            .sample_count = study.samples.len,
            .candidates = result.candidates,
        });
        alarms += report.false_alarms;
    }
    const mid = median(&scores);
    try w.print("noise seeds {d}..{d} max_score min/median/max {d:.6} {d:.6} {d:.6} FA/capture {d:.4}\n", .{
        first, first + n - 1, scores[0], mid, scores[n - 1], @as(f64, @floatFromInt(alarms)) / n,
    });
    try w.flush();
    if (alarms != 0) return error.NoiseFalseAlarm;
}

fn calibrationSssStudy(study: *Study, w: *Writer, first_pss: u64, first_ssb: u64) !void {
    const n = cfos.len * repeats;

    // PSS-only bursts with AWGN exercise the SSS detector on pure noise in the SSS symbol.
    var pss_only_scores: [n]f64 = undefined;
    var pss_only_margins: [n]f64 = undefined;
    var pss_only_hits: usize = 0;
    var invented_pci: usize = 0;
    var seed = first_pss;
    var idx: usize = 0;
    for (cfos) |hz| {
        for (0..repeats) |_| {
            const t = try study.trialKind(seed, 3, hz, &.{}, .pss);
            seed += 1;
            const rep = try nr.compare.evaluateWithTolerance(t.truth, t.detection, 2);
            pss_only_hits += rep.matches;
            invented_pci += rep.false_alarms;
            if (t.detection.candidates.len != 1) return error.UnexpectedCandidateCount;
            const c = t.detection.candidates[0];
            const sss_start = c.sample_index + nr.Profile.fr1_15khz_case_a.sssUsefulOffsetSamples();
            const raw = detector.scoreSss(study.samples[sss_start..][0..512], c.n_id_2, c.cfo_hz) orelse return error.MissingSss;
            pss_only_scores[idx] = raw.best.score;
            pss_only_margins[idx] = raw.best.score / raw.second.score;
            idx += 1;
        }
    }
    const med_noise_sss = median(&pss_only_scores);
    const med_noise_margin = median(&pss_only_margins);
    try w.print("cal pss_only seeds {d}..{d} snr=3 hits={d}/{d} invented_pci={d} sss_noise med/max {d:.4}/{d:.4} margin med/max {d:.2}/{d:.2}\n", .{
        first_pss, seed - 1, pss_only_hits, n, invented_pci, med_noise_sss, pss_only_scores[n - 1], med_noise_margin, pss_only_margins[n - 1],
    });
    if (invented_pci != 0) return error.CalibrationInventedPci;

    // Positive calibration SSBs at -6 and -4 dB verify PSS and SSS margins separately from held-out seeds.
    seed = first_ssb;
    for ([_]f64{ -6, -4 }) |snr| {
        var pss_scores: [n]f64 = undefined;
        var sss_scores: [n]f64 = undefined;
        var sss_margins: [n]f64 = undefined;
        var hits: usize = 0;
        var wrong: usize = 0;
        var scored: usize = 0;
        idx = 0;
        for (cfos) |hz| {
            for (0..repeats) |_| {
                const t = try study.trial(seed, snr, hz, &.{});
                seed += 1;
                const rep = try nr.compare.evaluateWithTolerance(t.truth, t.detection, 2);
                hits += rep.matches;
                wrong += rep.wrong_pci;
                pss_scores[idx] = t.max_score;
                idx += 1;
                if (t.detection.candidates.len == 1) {
                    const c = t.detection.candidates[0];
                    if (c.sss_score) |score| {
                        sss_scores[scored] = score;
                        sss_margins[scored] = score / c.competing_nid1_score.?;
                        scored += 1;
                    }
                }
            }
        }
        const med_pss = median(&pss_scores);
        const med_sss = median(sss_scores[0..scored]);
        const med_margin = median(sss_margins[0..scored]);
        try w.print("cal ssb seeds {d}..{d} snr={d} hits={d}/{d} wrong={d} pss min/med {d:.4}/{d:.4} sss min/med {d:.4}/{d:.4} sss_margin min/med {d:.2}/{d:.2}\n", .{
            seed - n, seed - 1, snr, hits, n, wrong, pss_scores[0], med_pss, sss_scores[0], med_sss, sss_margins[0], med_margin,
        });
    }
    try w.flush();
}

const Errors = struct {
    count_seen: usize = 0,
    sum_sq: f64 = 0,
    max: f64 = 0,

    fn add(self: *Errors, value: f64) void {
        self.count_seen += 1;
        self.sum_sq += value * value;
        self.max = @max(self.max, @abs(value));
    }

    fn rmse(self: Errors) ?f64 {
        if (self.count_seen == 0) return null;
        return @sqrt(self.sum_sq / @as(f64, @floatFromInt(self.count_seen)));
    }
};

fn sweep(study: *Study, w: *Writer, first: u64) !void {
    const n = cfos.len * repeats;
    var seed = first;
    try w.print("SSB seeds {d}..{d}, tolerance 2 samples, {d} trials per CFO (Hz):", .{ seed, seed + snrs.len * n - 1, repeats });
    for (cfos) |hz| try w.print(" {d}", .{hz});
    try w.writeAll("\nSNR hits rate% miss wrong FA/cap ambiguous |dt|mean max CFO_RMSE max CP_RMSE hits_by_CFO\n");
    for (snrs) |snr| {
        var hits: [cfos.len]usize = @splat(0);
        var misses: usize = 0;
        var wrong: usize = 0;
        var alarms: usize = 0;
        var ambiguous: usize = 0;
        var sum_dt: usize = 0;
        var max_dt: usize = 0;
        var split: Errors = .{};
        var cp: Errors = .{};
        for (cfos, &hits) |hz, *hit| {
            for (0..repeats) |_| {
                const trial = try study.trial(seed, snr, hz, &.{});
                seed += 1;
                const report = try nr.compare.evaluateWithTolerance(trial.truth, trial.detection, 2);
                misses += report.misses;
                wrong += report.wrong_pci;
                alarms += report.false_alarms;
                ambiguous += report.ambiguous;
                const dt = report.timing_error_samples orelse continue;
                hit.* += 1;
                sum_dt += @abs(dt);
                max_dt = @max(max_dt, @abs(dt));
                split.add(report.cfo_error_hz.?);
                for (trial.detection.candidates) |c| {
                    if (c.sample_index != @as(isize, @intCast(trial.truth.expected.?.sample_index)) + dt) continue;
                    if (detector.estimateCpCfo(study.samples, c.sample_index, c.coarse_cfo_hz)) |estimate|
                        cp.add(estimate - hz);
                }
            }
        }
        const matched: f64 = @floatFromInt(n - misses);
        try w.print("{d} {d}/{d} {d:.1} {d} {d} {d:.4} {d} ", .{
            snr, n - misses, n, matched * 100 / n, misses, wrong, @as(f64, @floatFromInt(alarms)) / n, ambiguous,
        });
        if (matched > 0) {
            try w.print("{d:.3} {d} {?d:.2} {d:.2} {?d:.2}", .{
                @as(f64, @floatFromInt(sum_dt)) / matched, max_dt, split.rmse(), split.max, cp.rmse(),
            });
        } else try w.writeAll("- - - - -");
        for (hits) |hit| try w.print(" {d}", .{hit});
        try w.writeByte('\n');
        try w.flush();
    }
}

fn tap(delay: usize, re: f64, im: f64) gen.Tap {
    return .{ .delay = delay, .gain = .{ .re = re, .im = im } };
}

fn equalTaps(comptime delays: []const usize) [delays.len]gen.Tap {
    var taps: [delays.len]gen.Tap = undefined;
    for (delays, &taps) |d, *t| t.* = tap(d, 1, 0);
    return taps;
}

const channels = [_]struct { name: []const u8, taps: []const gen.Tap }{
    .{ .name = "flat", .taps = &.{tap(0, 1, 0)} },
    .{ .name = "mild", .taps = &.{ tap(0, 1, 0), tap(3, 0, 0.4) } },
    .{ .name = "selective", .taps = &.{ tap(0, 1, 0), tap(6, 0.8, 0) } },
    .{ .name = "equal", .taps = &equalTaps(&.{ 0, 8 }) },
    .{ .name = "near-CP", .taps = &.{
        tap(0, 0.7, 0),
        .{ .delay = 12, .gain = nr.Complex.expI(1.2).scale(0.5) },
        .{ .delay = 28, .gain = nr.Complex.expI(-0.8).scale(0.5) },
    } },
    .{ .name = "beyond-CP", .taps = &.{ tap(0, 0.75, 0), tap(44, 0, 0.66) } },
    .{ .name = "dense6", .taps = &equalTaps(&.{ 0, 5, 11, 17, 23, 30 }) },
    .{ .name = "dense8", .taps = &equalTaps(&.{ 0, 4, 9, 14, 19, 24, 29, 35 }) },
};

fn multipath(study: *Study, w: *Writer) !void {
    try w.writeAll("Multipath paired seeds 3000..3006, one per CFO\nchannel SNR exact window wrong max_PSS dt SSS(n) margin known_sync_score known_sync_hits\n");
    for (channels) |channel| {
        const delay = channel.taps[channel.taps.len - 1].delay;
        for ([_]?f64{ null, 10, 0 }) |snr| {
            var exact: usize = 0;
            var recovered: usize = 0;
            var wrong: usize = 0;
            var earliest: isize = std.math.maxInt(isize);
            var latest: isize = std.math.minInt(isize);
            var primary: [cfos.len]f64 = undefined;
            var known: [cfos.len]f64 = undefined;
            var known_hits: usize = 0;
            var secondary: [cfos.len]f64 = undefined;
            var margins: [cfos.len]f64 = undefined;
            var s: usize = 0;
            for (cfos, &primary, &known, 3000..) |hz, *pss, *sss, seed| {
                const trial = try study.trial(seed, snr, hz, channel.taps);
                exact += (try nr.compare.evaluate(trial.truth, trial.detection)).matches;
                const report = try nr.compare.evaluateWithTolerance(trial.truth, trial.detection, delay);
                recovered += report.matches;
                wrong += report.wrong_pci;
                pss.* = trial.max_score;
                // Isolate SSS loss even when the blind search never clears the PSS threshold.
                const expected = trial.truth.expected.?;
                const start = expected.sample_index + nr.Profile.fr1_15khz_case_a.sssUsefulOffsetSamples();
                const scores = detector.scoreSss(study.samples[start..][0..512], expected.n_id_2, hz) orelse return error.MissingSss;
                sss.* = scores.best.score;
                if (scores.accepted() and scores.best.id == expected.n_id_1) known_hits += 1;
                for (trial.detection.candidates) |c| {
                    const dt = @as(isize, @intCast(c.sample_index)) - @as(isize, @intCast(expected.sample_index));
                    if (@abs(dt) > 48) continue;
                    earliest = @min(earliest, dt);
                    latest = @max(latest, dt);
                    if (c.sss_score) |score| {
                        secondary[s] = score;
                        margins[s] = score / c.competing_nid1_score.?;
                        s += 1;
                    }
                }
            }
            try w.print("{s} {?d} {d}/{d} {d}/{d} {d} ", .{ channel.name, snr, exact, cfos.len, recovered, cfos.len, wrong });
            try w.print("{d:.3} ", .{median(&primary)});
            if (earliest <= latest) {
                try w.print("{d}..{d} ", .{ earliest, latest });
            } else try w.writeAll("- ");
            if (s > 0) {
                try w.print("{d:.3}({d}) {d:.2} ", .{ median(secondary[0..s]), s, median(margins[0..s]) });
            } else try w.writeAll("- - ");
            try w.print("{d:.3} {d}/{d}\n", .{ median(&known), known_hits, cfos.len });
            try w.flush();
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const profile: Profile = if (args.len == 1)
        .@"5ms"
    else if (args.len == 3 and std.mem.eql(u8, args[1], "--profile"))
        std.meta.stringToEnum(Profile, args[2]) orelse return error.InvalidProfile
    else
        return error.InvalidArguments;
    const count: usize = if (profile == .@"5ms") 38_400 else 153_600;

    const templates = try arena.create(nr.nr_sync.PssTemplates);
    templates.init();
    const correlator = try arena.create(detector.FftCorrelator);
    correlator.init(templates);
    var study: Study = .{
        .correlator = correlator,
        .samples = try arena.alloc(nr.Complex, count),
        .workspace = try arena.create(detector.Workspace),
    };
    var buffer: [4096]u8 = undefined;
    var file: std.Io.File.Writer = .init(.stdout(), init.io, &buffer);
    const w = &file.interface;
    try w.print("optimize={s}, {d} samples, PSS {d}/{d}, SSS {d}/{d}\n", .{
        @tagName(builtin.mode), count, detector.min_score, detector.min_nid2_margin, detector.min_sss_score, detector.min_sss_margin,
    });
    try w.flush();
    switch (profile) {
        .@"5ms" => {
            try noiseStudy(&study, w, 1000, 20);
            try calibrationSssStudy(&study, w, 1100, 1140);
            try noiseStudy(&study, w, 2000, 30);
            try sweep(&study, w, 2100);
            try multipath(&study, w);
        },
        .@"20ms" => {
            try noiseStudy(&study, w, 20_000, 50);
            try calibrationSssStudy(&study, w, 20_100, 20_200);
            try noiseStudy(&study, w, 21_000, 100);
            try sweep(&study, w, 21_100);
        },
    }
    try w.print("fallback_windows={d}\n", .{study.fallback_windows});
    try w.flush();
}
