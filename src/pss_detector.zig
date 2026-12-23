const std = @import("std");
const nr = @import("root.zig");
const Complex = nr.Complex;
const PssTemplates = nr.nr_sync.PssTemplates;
const Symbol = nr.nr_sync.Symbol;
const profile = nr.Profile.fr1_15khz_case_a;
const size = profile.fft_size;
pub const coarse_cfo_grid = nr.nr_sync.coarse_cfo_grid;

pub const max_candidates = 8;
pub const suppression_radius = size;
pub const min_window_energy: f64 = 1e-12;
pub const min_score: f64 = 0.15;
pub const min_nid2_margin: f64 = 2.0;
pub const min_sss_energy: f64 = 5.12e-10;
pub const min_sss_score: f64 = 0.15;
pub const min_sss_margin: f64 = 2.0;

pub const Candidate = struct {
    sample_index: usize,
    coarse_cfo_hz: f64,
    cfo_hz: f64,
    n_id_2: u8,
    score: f64,
    competing_nid2: u8,
    competing_nid2_score: f64,
    n_id_1: ?u16,
    pci: ?u16,
    sss_score: ?f64,
    competing_nid1: ?u16,
    competing_nid1_score: ?f64,
    status: enum { candidate_pci, pss_only, incomplete_window, ambiguous_pss, ambiguous_sss },

    fn fromPeak(peak: Peak, window: *const Symbol, templates: *const PssTemplates) Candidate {
        return .{
            .sample_index = peak.sample_index,
            .coarse_cfo_hz = coarse_cfo_grid[peak.cfo_idx],
            .cfo_hz = estimateCfo(window, templates, peak),
            .n_id_2 = peak.n_id_2,
            .score = peak.score,
            .competing_nid2 = peak.competing_nid2,
            .competing_nid2_score = peak.competing_nid2_score,
            .n_id_1 = null,
            .pci = null,
            .sss_score = null,
            .competing_nid1 = null,
            .competing_nid1_score = null,
            .status = if (peak.score >= min_nid2_margin * peak.competing_nid2_score) .pss_only else .ambiguous_pss,
        };
    }
};

fn phaseOffset(product: Complex, spacing: usize) ?f64 {
    if ((product.re == 0 and product.im == 0) or
        !std.math.isFinite(product.re) or !std.math.isFinite(product.im)) return null;
    return std.math.atan2(product.im, product.re) * profile.sample_rate_hz /
        (2 * std.math.pi * @as(f64, @floatFromInt(spacing)));
}

fn splitOffset(window: *const Symbol, reference: *const Symbol) ?f64 {
    const half = size / 2;
    var first: Complex = .{};
    var last: Complex = .{};
    for (0..half) |k| {
        first = first.add(window[k].mul(reference[k]));
        last = last.add(window[k + half].mul(reference[k + half]));
    }
    return phaseOffset(last.mulConj(first), half);
}

fn derotate(symbol: *Symbol, window: *const Symbol, hz: f64) void {
    for (symbol, window, 0..) |*y, x, k| y.* = x.mul(nr.nr_sync.correction(hz, k));
}

fn estimateCfo(window: *const Symbol, templates: *const PssTemplates, peak: Peak) f64 {
    const coarse = coarse_cfo_grid[peak.cfo_idx];
    const rotated = &templates.rotated_conjugates[peak.cfo_idx][peak.n_id_2];
    const first = coarse + (splitOffset(window, rotated) orelse return coarse);

    // Uneven PSS power shifts the effective center of each half. A second pass reduces this bias.
    var corrected: Symbol = undefined;
    derotate(&corrected, window, first);
    const refined = first + (splitOffset(&corrected, &templates.conjugates[peak.n_id_2]) orelse return coarse);
    return if (@abs(refined - coarse) <= profile.subcarrier_spacing_hz) refined else coarse;
}

/// Estimate from the prefix and its repeated tail, unwrapping around the coarse hypothesis.
pub fn estimateCpCfo(samples: []const Complex, sample_index: usize, coarse: f64) ?f64 {
    const cp = profile.cpLenForSlotSymbol(profile.ssb_first_symbol_in_slot);
    if (sample_index < cp or sample_index >= windowCount(samples.len)) return null;
    const start = sample_index - cp;
    var product: Complex = .{};
    for (0..cp) |k| product = product.add(samples[start + k].mulConj(samples[start + size + k]));
    const residual = product.mul(nr.nr_sync.correction(-coarse, size));
    return coarse - (phaseOffset(residual, size) orelse return null);
}

pub const SssHypothesis = struct { id: u16, score: f64 };
pub const SssScores = struct {
    best: SssHypothesis,
    second: SssHypothesis,

    pub fn accepted(self: SssScores) bool {
        return self.best.score >= min_sss_score and self.best.score >= min_sss_margin * self.second.score;
    }
};

/// Score a useful SSS window before the score and margin gates. The caller supplies PSS identity.
pub fn scoreSss(window: *const Symbol, n_id_2: u8, cfo_hz: f64) ?SssScores {
    if (n_id_2 >= nr.n_id_2_count) return null;
    var symbol: Symbol = undefined;
    derotate(&symbol, window, cfo_hz);
    nr.fft.Plan(size).transformInPlace(&symbol, .forward);

    var band: [nr.sss_len]Complex = undefined;
    var energy: f64 = 0;
    for (&band, 0..) |*y, n| {
        y.* = symbol[nr.nr_sync.syncBin(n)];
        energy += y.magSq();
    }
    if (!std.math.isFinite(energy) or energy < min_sss_energy) return null;

    var best: SssHypothesis = .{ .id = 0, .score = -1 };
    var second = best;

    // Each group shares x0. Ascending IDs and strict comparisons favor smaller IDs on ties.
    for (0..3) |group| {
        const first: u16 = @intCast(group * 112);
        const m0 = nr.nr_sync.sssM0(first, n_id_2);
        var y0: [nr.sss_len]Complex = undefined;
        for (&y0, band, 0..) |*out, y, n|
            out.* = y.scale(@floatFromInt(nr.nr_sync.sss_x0[(n + m0) % nr.sss_len]));

        for (0..112) |m1| {
            var sum: Complex = .{};
            for (y0, 0..) |y, n| {
                const sign = nr.nr_sync.sss_x1[(n + m1) % nr.sss_len];
                sum = if (sign > 0) sum.add(y) else sum.sub(y);
            }
            const normalized = sum.magSq() / (energy * nr.sss_len);
            if (!std.math.isFinite(normalized)) return null;
            const current: SssHypothesis = .{ .id = first + @as(u16, @intCast(m1)), .score = @min(1.0, normalized) };
            if (current.score > best.score) {
                second = best;
                best = current;
            } else if (current.score > second.score) {
                second = current;
            }
        }
    }

    return .{ .best = best, .second = second };
}

fn identify(candidate: *Candidate, samples: []const Complex) void {
    if (candidate.status == .ambiguous_pss) return;
    const burst = samples[candidate.sample_index..];
    if (burst.len < profile.sssLookaheadSamples()) {
        candidate.status = .incomplete_window;
        return;
    }

    const window = burst[profile.sssUsefulOffsetSamples()..][0..size];
    const scores = scoreSss(window, candidate.n_id_2, candidate.cfo_hz) orelse return;
    const best = scores.best;
    const second = scores.second;
    if (best.score < min_sss_score) return;
    candidate.sss_score = best.score;
    candidate.competing_nid1 = second.id;
    candidate.competing_nid1_score = second.score;
    if (!scores.accepted()) {
        candidate.status = .ambiguous_sss;
        return;
    }
    candidate.status = .candidate_pci;
    candidate.n_id_1 = best.id;
    candidate.pci = nr.computePci(best.id, candidate.n_id_2) catch unreachable;
}

pub const Peak = struct {
    sample_index: usize,
    cfo_idx: u8,
    n_id_2: u8,
    score: f64,
    competing_nid2: u8,
    competing_nid2_score: f64,

    fn better(_: void, a: Peak, b: Peak) bool {
        if (a.score != b.score) return a.score > b.score;
        if (a.sample_index != b.sample_index) return a.sample_index < b.sample_index;
        return a.n_id_2 < b.n_id_2;
    }
};

pub fn windowCount(sample_count: usize) usize {
    return sample_count -| (size - 1);
}

fn scoreWindow(templates: *const PssTemplates, window: *const Symbol, index: usize) ?Peak {
    // Recomputing energy prevents subtraction drift after a strong signal leaves the window.
    var energy: f64 = 0;
    for (window) |x| energy += x.magSq();
    if (!std.math.isFinite(energy) or energy < min_window_energy) return null;

    // Strict updates in grid order break ties by frequency index, then identity.
    var scores: [nr.n_id_2_count]f64 = @splat(-1);
    var best: u8 = 0;
    var cfo_idx: u8 = 0;
    var best_score: f64 = -1;
    for (&templates.rotated_conjugates, 0..) |*bank, f| {
        for (bank, templates.energies, 0..) |*reference, ref_energy, id| {
            var correlation: Complex = .{};
            for (window, reference) |x, r| correlation = correlation.add(x.mul(r));
            const normalized = correlation.magSq() / (energy * ref_energy);
            if (!std.math.isFinite(normalized)) return null;
            const score = @min(1.0, normalized);
            scores[id] = @max(scores[id], score);
            if (score > best_score) {
                best_score = score;
                best = @intCast(id);
                cfo_idx = @intCast(f);
            }
        }
    }

    var second: u8 = if (best == 0) 1 else 0;
    for (scores, 0..) |score, id| {
        if (id != best and score > scores[second]) second = @intCast(id);
    }

    return .{
        .sample_index = index,
        .cfo_idx = cfo_idx,
        .n_id_2 = best,
        .score = scores[best],
        .competing_nid2 = second,
        .competing_nid2_score = scores[second],
    };
}

fn selectPeaks(peaks: []Peak) []const Peak {
    // A later stronger peak can suppress a middle peak and restore an earlier neighbor.
    std.mem.sortUnstable(Peak, peaks, {}, Peak.better);
    var count: usize = 0;
    next: for (peaks) |peak| {
        for (peaks[0..count]) |chosen| {
            const distance = @max(peak.sample_index, chosen.sample_index) - @min(peak.sample_index, chosen.sample_index);
            if (distance < suppression_radius) continue :next;
        }
        peaks[count] = peak;
        count += 1;
        if (count == max_candidates) break;
    }
    return peaks[0..count];
}

/// Scratch needs one entry per complete window. The returned slice borrows out.
pub fn detect(
    samples: []const Complex,
    templates: *const PssTemplates,
    scratch: []Peak,
    out: *[max_candidates]Candidate,
) ![]const Candidate {
    return (try search(samples, templates, scratch, out)).candidates;
}

pub const SearchResult = struct {
    candidates: []const Candidate,
    max_score: f64,
};

/// Includes the strongest PSS score before thresholding for noise calibration.
pub fn search(
    samples: []const Complex,
    templates: *const PssTemplates,
    scratch: []Peak,
    out: *[max_candidates]Candidate,
) !SearchResult {
    const windows = windowCount(samples.len);
    if (scratch.len < windows) return error.InsufficientScratch;

    var count: usize = 0;
    var max_score: f64 = 0;
    for (0..windows) |index| {
        const peak = scoreWindow(templates, samples[index..][0..size], index) orelse continue;
        max_score = @max(max_score, peak.score);
        if (peak.score < min_score) continue;
        scratch[count] = peak;
        count += 1;
    }
    const selected = selectPeaks(scratch[0..count]);
    for (selected, out[0..selected.len]) |peak, *candidate| {
        candidate.* = Candidate.fromPeak(peak, samples[peak.sample_index..][0..size], templates);
        identify(candidate, samples);
    }
    return .{ .candidates = out[0..selected.len], .max_score = max_score };
}

test "global suppression recovers the first peak of a rising chain and resolves ties" {
    const base: Peak = .{
        .sample_index = 0,
        .cfo_idx = 3,
        .n_id_2 = 1,
        .score = 0.5,
        .competing_nid2 = 2,
        .competing_nid2_score = 0.01,
    };
    var peaks: [12]Peak = @splat(base);
    peaks[1].sample_index = 300;
    peaks[1].score = 0.6;
    peaks[2].sample_index = 512;
    peaks[2].score = 0.7;
    peaks[3].n_id_2 = 0;
    for (peaks[4..], 2..) |*peak, i| peak.sample_index = i * 512;

    const selected = selectPeaks(&peaks);
    try std.testing.expectEqual(8, selected.len);
    try std.testing.expectEqual(512, selected[0].sample_index);
    try std.testing.expectEqual(0, selected[1].sample_index);
    try std.testing.expectEqual(0, selected[1].n_id_2);
    try std.testing.expectEqual(7 * 512, selected[7].sample_index);
}

test "equal competing signals are ambiguous and weak or non-finite windows cannot win" {
    const templates = try std.testing.allocator.create(PssTemplates);
    defer std.testing.allocator.destroy(templates);
    templates.init();
    var samples: Symbol = undefined;
    for (&samples, templates.symbols[1], templates.symbols[2]) |*x, a, b| x.* = a.add(b);
    var out: [max_candidates]Candidate = undefined;
    var scratch: [1]Peak = undefined;
    const peaks = try detect(&samples, templates, &scratch, &out);
    try std.testing.expectEqual(1, peaks.len);
    try std.testing.expectEqual(.ambiguous_pss, peaks[0].status);
    try std.testing.expectEqual(null, peaks[0].pci);
    try std.testing.expectEqual(null, peaks[0].sss_score);
    try std.testing.expectEqual(3, peaks[0].n_id_2 + peaks[0].competing_nid2);
    try std.testing.expectApproxEqAbs(peaks[0].score, peaks[0].competing_nid2_score, 1e-12);

    for (&samples, templates.symbols[1]) |*x, a| x.* = a.scale(1e-7);
    try std.testing.expectEqual(0, (try detect(&samples, templates, &scratch, &out)).len);
    samples[0].re = std.math.nan(f64);
    try std.testing.expectEqual(0, (try detect(&samples, templates, &scratch, &out)).len);
}

const test_burst: nr.generator.Burst = .{
    .pss_useful_start = 36,
    .n_id_2 = 1,
    .n_id_1 = 42,
    .gain = .{ .re = 0.5, .im = 0.25 },
};

fn detectOne(samples: []const Complex, templates: *const PssTemplates, scratch: []Peak) !Candidate {
    var candidates: [max_candidates]Candidate = undefined;
    const result = try detect(samples, templates, scratch, &candidates);
    try std.testing.expectEqual(1, result.len);
    return result[0];
}

fn expectPci(candidate: Candidate, index: usize, pci: u16) !void {
    try std.testing.expectEqual(index, candidate.sample_index);
    try std.testing.expectEqual(.candidate_pci, candidate.status);
    try std.testing.expectEqual(pci, candidate.pci.?);
    try std.testing.expectEqual(pci / 3, candidate.n_id_1.?);
    try std.testing.expectEqual(pci % 3, candidate.n_id_2);
    try std.testing.expectApproxEqAbs(1, candidate.score, 1e-12);
    try std.testing.expectApproxEqAbs(1, candidate.sss_score.?, 1e-12);
    try std.testing.expect(candidate.competing_nid1_score.? <= 0.02);
}

test "PCI 127 survives a relative phase change between PSS and SSS" {
    const templates = try std.testing.allocator.create(PssTemplates);
    defer std.testing.allocator.destroy(templates);
    templates.init();
    var samples: [8192]Complex = undefined;
    const scratch = try std.testing.allocator.alloc(Peak, windowCount(samples.len));
    defer std.testing.allocator.free(scratch);
    var burst = test_burst;
    burst.pss_useful_start = 4096;
    try nr.generator.generate(.{ .pss_sss = burst }, &samples);
    try expectPci(try detectOne(&samples, templates, scratch), 4096, 127);

    const phase = Complex.expI(1.12);
    for (samples[4096 + 1096 ..][0..512]) |*x| x.* = x.mul(phase);
    try expectPci(try detectOne(&samples, templates, scratch), 4096, 127);
}

test "all 1008 noiseless PCIs with exactly enough SSS samples" {
    const templates = try std.testing.allocator.create(PssTemplates);
    defer std.testing.allocator.destroy(templates);
    templates.init();
    var samples: [36 + 1608]Complex = undefined;
    var scratch: [windowCount(samples.len)]Peak = undefined;
    for (0..nr.pci_count) |pci| {
        var burst = test_burst;
        burst.n_id_1 = @intCast(pci / 3);
        burst.n_id_2 = @intCast(pci % 3);
        try nr.generator.generate(.{ .pss_sss = burst }, &samples);
        try expectPci(try detectOne(&samples, templates, &scratch), 36, @intCast(pci));
    }
}

test "one sample short, absent, weak, unrelated and non-finite SSS cannot give a PCI" {
    const templates = try std.testing.allocator.create(PssTemplates);
    defer std.testing.allocator.destroy(templates);
    templates.init();
    var samples: [36 + 1608]Complex = undefined;
    var scratch: [windowCount(samples.len)]Peak = undefined;
    try nr.generator.generate(.{ .pss_sss = test_burst }, &samples);
    const short = try detectOne(samples[0 .. 36 + 1607], templates, &scratch);
    try std.testing.expectEqual(.incomplete_window, short.status);
    try std.testing.expectEqual(null, short.pci);

    const symbol = samples[36 + 1096 ..];
    for (symbol) |*x| x.* = x.scale(1e-7);
    try std.testing.expectEqual(.pss_only, (try detectOne(&samples, templates, &scratch)).status);

    try nr.generator.generate(.{ .pss = test_burst }, &samples);
    const missing = try detectOne(&samples, templates, &scratch);
    try std.testing.expectEqual(.pss_only, missing.status);
    try std.testing.expectEqual(null, missing.pci);
    try std.testing.expectEqual(null, missing.sss_score);

    @memset(symbol, .{ .re = 1 });
    try std.testing.expectEqual(.pss_only, (try detectOne(&samples, templates, &scratch)).status);
    symbol[0].re = std.math.nan(f64);
    try std.testing.expectEqual(.pss_only, (try detectOne(&samples, templates, &scratch)).status);
}

test "PBCH sidebands alone in symbol two give no SSS evidence" {
    const templates = try std.testing.allocator.create(PssTemplates);
    defer std.testing.allocator.destroy(templates);
    templates.init();
    var samples: [2192]Complex = undefined;
    var scratch: [windowCount(samples.len)]Peak = undefined;
    try nr.generator.generate(.{ .ssb = test_burst }, &samples);
    const symbol = samples[36 + 1096 ..][0..512];
    nr.fft.Plan(512).transformInPlace(symbol, .forward);
    for (56..183) |k| symbol[nr.nr_sync.ssbBin(k)] = .{};
    var energy: f64 = 0;
    for (symbol) |bin| energy += bin.magSq();
    try std.testing.expectApproxEqAbs(96 * test_burst.gain.magSq(), energy, 1e-12);
    nr.fft.Plan(512).transformInPlace(symbol, .inverse);
    @memcpy(samples[1096..][0..36], symbol[512 - 36 ..]);
    const result = try detectOne(&samples, templates, &scratch);
    try std.testing.expectEqual(.pss_only, result.status);
    try std.testing.expectEqual(null, result.pci);
}

test "competing SSS identities retain evidence without claiming a PCI" {
    const templates = try std.testing.allocator.create(PssTemplates);
    defer std.testing.allocator.destroy(templates);
    templates.init();
    var samples: [36 + 1608]Complex = undefined;
    var other: [samples.len]Complex = undefined;
    var scratch: [windowCount(samples.len)]Peak = undefined;
    var distractor = test_burst;
    distractor.n_id_1 = 335;
    try nr.generator.generate(.{ .pss_sss = distractor }, &other);
    for ([_]f64{ 1.0, 0.8 }) |scale| {
        try nr.generator.generate(.{ .pss_sss = test_burst }, &samples);
        for (samples[1096..], other[1096..]) |*x, y| x.* = x.add(y.scale(scale));
        const result = try detectOne(&samples, templates, &scratch);
        try std.testing.expectEqual(.ambiguous_sss, result.status);
        try std.testing.expectEqual(null, result.n_id_1);
        try std.testing.expectEqual(null, result.pci);
        try std.testing.expect(result.sss_score.? >= min_sss_score);
        try std.testing.expect(result.competing_nid1_score.? > result.sss_score.? / 2);
        if (scale == 0.8) try std.testing.expectEqual(335, result.competing_nid1.?);
    }
}

test "split-half and prefix CFO estimates cover both grid edges and midway offsets for every PSS" {
    const templates = try std.testing.allocator.create(PssTemplates);
    defer std.testing.allocator.destroy(templates);
    templates.init();
    var samples: [2192]Complex = undefined;
    var scratch: [windowCount(samples.len)]Peak = undefined;
    var burst = test_burst;
    for (0..nr.n_id_2_count) |id| {
        burst.n_id_2 = @intCast(id);
        for ([_]f64{ -7500, -3750, -1250, 0, 1250, 3750, 5000, 7500 }) |hz| {
            burst.impairments.cfo_hz = hz;
            try nr.generator.generate(.{ .ssb = burst }, &samples);
            const candidate = try detectOne(&samples, templates, &scratch);
            try std.testing.expectEqual(.candidate_pci, candidate.status);
            try std.testing.expectEqual(burst.pss_useful_start, candidate.sample_index);
            try std.testing.expectEqual(try nr.computePci(42, burst.n_id_2), candidate.pci.?);
            try std.testing.expect(@abs(candidate.coarse_cfo_hz - hz) <= 1250);
            try std.testing.expect(@abs(candidate.cfo_hz - hz) < 1);
            const cp_hz = estimateCpCfo(&samples, candidate.sample_index, candidate.coarse_cfo_hz).?;
            try std.testing.expectApproxEqAbs(hz, cp_hz, 1e-8);
        }
    }
    try std.testing.expectEqual(null, estimateCpCfo(&samples, 35, 0));
    try std.testing.expectEqual(null, estimateCpCfo(&samples, samples.len - 511, 0));
}

test "equal competing identities at opposite grid edges remain ambiguous" {
    const templates = try std.testing.allocator.create(PssTemplates);
    defer std.testing.allocator.destroy(templates);
    templates.init();
    var a: [548]Complex = undefined;
    var b: [548]Complex = undefined;
    var burst = test_burst;
    burst.impairments.cfo_hz = -7500;
    try nr.generator.generate(.{ .pss = burst }, &a);
    burst.n_id_2 = 2;
    burst.impairments.cfo_hz = 7500;
    try nr.generator.generate(.{ .pss = burst }, &b);
    for (&a, b) |*x, y| x.* = x.add(y);

    var scratch: [windowCount(a.len)]Peak = undefined;
    const candidate = try detectOne(&a, templates, &scratch);
    try std.testing.expectEqual(.ambiguous_pss, candidate.status);
    try std.testing.expectEqual(null, candidate.pci);
    try std.testing.expectEqual(3, candidate.n_id_2 + candidate.competing_nid2);
    try std.testing.expectApproxEqAbs(candidate.score, candidate.competing_nid2_score, 1e-12);
}

test "noise alone and dense equal taps at zero dB do not invent a PCI" {
    const templates = try std.testing.allocator.create(PssTemplates);
    defer std.testing.allocator.destroy(templates);
    templates.init();
    var samples: [2304]Complex = undefined;
    var scratch: [windowCount(samples.len)]Peak = undefined;
    var out: [max_candidates]Candidate = undefined;
    try nr.generator.generate(.{ .noise = .{ .seed = 70 } }, &samples);
    try std.testing.expectEqual(0, (try detect(&samples, templates, &scratch, &out)).len);

    var taps: [8]nr.generator.Tap = undefined;
    for (&taps, [_]usize{ 0, 4, 9, 14, 19, 24, 29, 35 }) |*tap, delay|
        tap.* = .{ .delay = delay, .gain = .{ .re = 1 } };
    var burst = test_burst;
    burst.impairments = .{ .snr_db = 0, .seed = 70 };
    try nr.generator.generate(.{ .ssb = burst }, &samples);
    try std.testing.expectEqual(127, (try detectOne(&samples, templates, &scratch)).pci.?);
    burst.impairments.taps = &taps;
    try nr.generator.generate(.{ .ssb = burst }, &samples);
    try std.testing.expectEqual(0, (try detect(&samples, templates, &scratch, &out)).len);
}
