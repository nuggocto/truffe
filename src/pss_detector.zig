const std = @import("std");
const nr = @import("root.zig");
const Complex = nr.Complex;
const PssTemplates = nr.nr_sync.PssTemplates;
const Symbol = nr.nr_sync.Symbol;
const size = nr.Profile.fr1_15khz_case_a.fft_size;

pub const max_candidates = 8;
pub const suppression_radius = size;
pub const min_window_energy: f64 = 1e-12;
pub const min_score: f64 = 0.25;
pub const min_nid2_margin: f64 = 2.0;

pub const Candidate = struct {
    sample_index: usize,
    n_id_2: u8,
    score: f64,
    competing_nid2: u8,
    competing_nid2_score: f64,
    status: enum { pss_only, ambiguous },

    fn better(_: void, a: Candidate, b: Candidate) bool {
        if (a.score != b.score) return a.score > b.score;
        if (a.sample_index != b.sample_index) return a.sample_index < b.sample_index;
        return a.n_id_2 < b.n_id_2;
    }
};

pub fn windowCount(sample_count: usize) usize {
    return sample_count -| (size - 1);
}

fn scoreWindow(templates: *const PssTemplates, window: *const Symbol, index: usize) ?Candidate {
    // Recomputing energy prevents subtraction drift after a strong signal leaves the window.
    var energy: f64 = 0;
    for (window) |x| energy += x.magSq();
    if (!std.math.isFinite(energy) or energy < min_window_energy) return null;

    var scores: [nr.n_id_2_count]f64 = undefined;
    for (&templates.conjugates, templates.energies, &scores) |*reference, ref_energy, *score| {
        var correlation: Complex = .{};
        for (window, reference) |x, r| correlation = correlation.add(x.mul(r));
        const normalized = correlation.magSq() / (energy * ref_energy);
        if (!std.math.isFinite(normalized)) return null;
        score.* = @min(1.0, normalized);
    }

    var best: u8 = 0;
    var second: u8 = 1;
    if (scores[1] > scores[0]) std.mem.swap(u8, &best, &second);
    if (scores[2] > scores[best]) {
        second = best;
        best = 2;
    } else if (scores[2] > scores[second]) {
        second = 2;
    }
    if (scores[best] < min_score) return null;

    return .{
        .sample_index = index,
        .n_id_2 = best,
        .score = scores[best],
        .competing_nid2 = second,
        .competing_nid2_score = scores[second],
        .status = if (scores[best] >= min_nid2_margin * scores[second]) .pss_only else .ambiguous,
    };
}

fn selectPeaks(peaks: []Candidate, out: *[max_candidates]Candidate) []const Candidate {
    // A later stronger peak can suppress a middle peak and restore an earlier neighbor.
    std.mem.sortUnstable(Candidate, peaks, {}, Candidate.better);
    var count: usize = 0;
    next: for (peaks) |peak| {
        for (out[0..count]) |chosen| {
            const distance = @max(peak.sample_index, chosen.sample_index) - @min(peak.sample_index, chosen.sample_index);
            if (distance < suppression_radius) continue :next;
        }
        out[count] = peak;
        count += 1;
        if (count == out.len) break;
    }
    return out[0..count];
}

/// Scratch needs one entry per complete window. The returned slice borrows out.
pub fn detect(
    samples: []const Complex,
    templates: *const PssTemplates,
    scratch: []Candidate,
    out: *[max_candidates]Candidate,
) ![]const Candidate {
    const windows = windowCount(samples.len);
    if (scratch.len < windows) return error.InsufficientScratch;

    var count: usize = 0;
    for (0..windows) |index| {
        const peak = scoreWindow(templates, samples[index..][0..size], index) orelse continue;
        scratch[count] = peak;
        count += 1;
    }
    return selectPeaks(scratch[0..count], out);
}

test "global suppression recovers the first peak of a rising chain and resolves ties" {
    const base: Candidate = .{
        .sample_index = 0,
        .n_id_2 = 1,
        .score = 0.5,
        .competing_nid2 = 2,
        .competing_nid2_score = 0.01,
        .status = .pss_only,
    };
    var peaks: [12]Candidate = @splat(base);
    peaks[1].sample_index = 300;
    peaks[1].score = 0.6;
    peaks[2].sample_index = 512;
    peaks[2].score = 0.7;
    peaks[3].n_id_2 = 0;
    for (peaks[4..], 2..) |*peak, i| peak.sample_index = i * 512;

    var out: [max_candidates]Candidate = undefined;
    const selected = selectPeaks(&peaks, &out);
    try std.testing.expectEqual(8, selected.len);
    try std.testing.expectEqual(512, selected[0].sample_index);
    try std.testing.expectEqual(0, selected[1].sample_index);
    try std.testing.expectEqual(0, selected[1].n_id_2);
    try std.testing.expectEqual(7 * 512, selected[7].sample_index);
}

test "equal competing signals are ambiguous and weak or non-finite windows cannot win" {
    var templates: PssTemplates = undefined;
    templates.init();
    var samples: Symbol = undefined;
    for (&samples, templates.symbols[1], templates.symbols[2]) |*x, a, b| x.* = a.add(b);
    var out: [max_candidates]Candidate = undefined;
    var scratch: [1]Candidate = undefined;
    const peaks = try detect(&samples, &templates, &scratch, &out);
    try std.testing.expectEqual(1, peaks.len);
    try std.testing.expectEqual(.ambiguous, peaks[0].status);
    try std.testing.expectEqual(3, peaks[0].n_id_2 + peaks[0].competing_nid2);
    try std.testing.expectApproxEqAbs(peaks[0].score, peaks[0].competing_nid2_score, 1e-12);

    for (&samples, templates.symbols[1]) |*x, a| x.* = a.scale(1e-7);
    try std.testing.expectEqual(0, (try detect(&samples, &templates, &scratch, &out)).len);
    samples[0].re = std.math.nan(f64);
    try std.testing.expectEqual(0, (try detect(&samples, &templates, &scratch, &out)).len);
}
