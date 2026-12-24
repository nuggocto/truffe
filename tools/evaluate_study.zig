const std = @import("std");
const builtin = @import("builtin");
const nr = @import("truffe");
const detector = nr.pss_detector;
const Writer = std.Io.Writer;

const studies = @import("study.zig");
const Study = studies.Study;
const Profile = studies.Profile;
const cfos = studies.cfos;
const repeats = studies.repeats;
const median = studies.median;

fn printNoise(w: *Writer, row: studies.Noise) !void {
    try w.print("noise seeds {d}..{d} max_score min/median/max {d:.6} {d:.6} {d:.6} FA/capture {d:.4}\n", .{
        row.first, row.first + row.count - 1, row.min, row.median_score, row.max, @as(f64, @floatFromInt(row.alarms)) / @as(f64, @floatFromInt(row.count)),
    });
    try w.flush();
    if (row.alarms != 0) return error.NoiseFalseAlarm;
}

fn calibrationSssStudy(study: *Study, w: *Writer, first_pss: u64, first_ssb: u64) !void {
    const profile = study.profile.waveform();
    const n = cfos.len * repeats;

    // PSS-only bursts with AWGN exercise the SSS detector on pure noise in the SSS symbol.
    var pss_only_scores: [n]f64 = undefined;
    var pss_only_margins: [n]f64 = undefined;
    var pss_only_hits: usize = 0;
    var invented_pci: usize = 0;
    var seed = first_pss;
    var idx: usize = 0;
    for (study.profile.offsets()) |hz| {
        for (0..repeats) |_| {
            const t = try study.trialKind(seed, 3, hz, &.{}, .pss);
            seed += 1;
            const rep = try nr.compare.evaluateWithTolerance(t.truth, t.detection, 2);
            pss_only_hits += rep.matches;
            invented_pci += rep.false_alarms;
            if (t.detection.candidates.len != 1) return error.UnexpectedCandidateCount;
            const c = t.detection.candidates[0];
            const sss_start = c.sample_index + profile.sssUsefulOffsetSamples();
            const window = study.samples[sss_start..][0..nr.nr_sync.fft_size];
            const raw = detector.scoreSssSpectrumWithProfile(profile, window, c.n_id_2, c.cfo_hz, null) orelse return error.MissingSss;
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
        for (study.profile.offsets()) |hz| {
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

fn sweep(study: *Study, w: *Writer) !void {
    const n = studies.trials_per_snr;
    const seed = study.profile.firstSeed();
    try w.print("SSB seeds {d}..{d}, tolerance 2 samples, {d} trials per CFO (Hz):", .{ seed, seed + studies.snrs.len * n - 1, repeats });
    for (study.profile.offsets()) |hz| try w.print(" {d}", .{hz});
    try w.writeAll("\nSNR hits rate% miss wrong FA/cap ambiguous |dt|mean max CFO_RMSE max CP_RMSE hits_by_CFO\n");
    for (0..studies.snrs.len) |index| {
        const row = try studies.sweep(study, index);
        const matched: f64 = @floatFromInt(n - row.misses);
        try w.print("{d} {d}/{d} {d:.1} {d} {d} {d:.4} {d} ", .{
            row.snr, n - row.misses, n, row.rate(), row.misses, row.wrong, @as(f64, @floatFromInt(row.alarms)) / n, row.ambiguous,
        });
        if (matched > 0) {
            try w.print("{d:.3} {d} {?d:.2} {d:.2} {?d:.2}", .{
                @as(f64, @floatFromInt(row.sum_dt)) / matched, row.max_dt, row.split.rmse(), row.split.max, row.cp.rmse(),
            });
        } else try w.writeAll("- - - - -");
        for (row.hits) |hit| try w.print(" {d}", .{hit});
        try w.writeByte('\n');
        try w.flush();
    }
}

fn multipath(study: *Study, w: *Writer) !void {
    try w.writeAll("Multipath paired seeds 3000..3006, one per CFO\nchannel SNR exact window wrong max_PSS dt SSS(n) margin known_sync_score known_sync_hits\n");
    for (studies.channels) |channel| {
        for (studies.multipath_snrs) |snr| {
            const row = try studies.multipath(study, channel, snr);
            try w.print("{s} {?d} {d}/{d} {d}/{d} {d} ", .{ channel.name, snr, row.exact, cfos.len, row.recovered, cfos.len, row.wrong });
            try w.print("{d:.3} ", .{row.primary});
            if (row.earliest <= row.latest) {
                try w.print("{d}..{d} ", .{ row.earliest, row.latest });
            } else try w.writeAll("- ");
            if (row.scored > 0) {
                try w.print("{d:.3}({d}) {d:.2} ", .{ row.secondary.?, row.scored, row.margin.? });
            } else try w.writeAll("- - ");
            try w.print("{d:.3} {d}/{d}\n", .{ row.known, row.known_hits, cfos.len });
            try w.flush();
        }
    }
}

fn compareEqualization(study: *Study, w: *Writer) !void {
    try w.writeAll("Paired seeds 3000..3006, counts out of 7, baseline vs ma3_mmse\nchannel SNR blind_before blind_after known_before known_after wrong_before wrong_after\n");
    for (studies.channels) |channel| {
        for (studies.multipath_snrs) |snr| {
            study.equalize_sss = false;
            const before = try studies.multipath(study, channel, snr);
            study.equalize_sss = true;
            const after = try studies.multipath(study, channel, snr);
            try w.print("{s} {?d} {d} {d} {d} {d} {d} {d}\n", .{
                channel.name, snr, before.recovered, after.recovered, before.known_hits, after.known_hits, before.wrong, after.wrong,
            });
        }
    }
    try w.flush();
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const equalize = args.len == 2 and std.mem.eql(u8, args[1], "--equalize");
    const profile: Profile = if (args.len == 1 or equalize)
        .@"5ms"
    else if (args.len == 3 and std.mem.eql(u8, args[1], "--profile"))
        std.meta.stringToEnum(Profile, args[2]) orelse return error.InvalidProfile
    else
        return error.InvalidArguments;
    var study = try Study.init(arena, profile);
    var buffer: [4096]u8 = undefined;
    var file: std.Io.File.Writer = .init(.stdout(), init.io, &buffer);
    const w = &file.interface;
    if (equalize) return compareEqualization(&study, w);
    try w.print("optimize={s}, {d} samples, PSS {d}/{d}, SSS {d}/{d}\n", .{
        @tagName(builtin.mode), study.samples.len, detector.min_score, detector.min_nid2_margin, detector.min_sss_score, detector.min_sss_margin,
    });
    try w.flush();
    switch (profile) {
        .@"5ms" => {
            try printNoise(w, try studies.noise(&study, 1000, 20));
            try calibrationSssStudy(&study, w, 1100, 1140);
        },
        .@"20ms", .@"30khz" => {
            const base = profile.firstSeed() - 1100;
            try printNoise(w, try studies.noise(&study, base, 50));
            try calibrationSssStudy(&study, w, base + 100, base + 200);
        },
    }
    try printNoise(w, try studies.heldOutNoise(&study));
    try sweep(&study, w);
    if (profile == .@"5ms") try multipath(&study, w);
    try w.print("fallback_windows={d}\n", .{study.fallback_windows});
    try w.flush();
}

test "paired multipath trials isolate SSS recovery from blind PSS losses" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var study = try Study.init(arena.allocator(), .@"5ms");
    for (studies.channels[5..], [_]usize{ 7, 1, 2 }) |channel, baseline| {
        study.equalize_sss = false;
        const before = try studies.multipath(&study, channel, 0);
        study.equalize_sss = true;
        const after = try studies.multipath(&study, channel, 0);
        try std.testing.expectEqual(baseline, before.known_hits);
        try std.testing.expectEqual(7, after.known_hits);
        try std.testing.expectEqual(0, after.wrong);
    }
}
