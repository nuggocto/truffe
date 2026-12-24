const std = @import("std");
const nr = @import("root.zig");
const Complex = nr.Complex;
const PssTemplates = nr.nr_sync.PssTemplates;
const Symbol = nr.nr_sync.Symbol;
const default_profile = nr.Profile.fr1_15khz_case_a;
const size = default_profile.fft_size;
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

    fn fromPeak(profile: nr.Profile, peak: Peak, window: *const Symbol, templates: *const PssTemplates) Candidate {
        const trace = traceCfoWithProfile(profile, window, templates, peak);
        return .{
            .sample_index = peak.sample_index,
            .coarse_cfo_hz = trace.coarse_hz,
            .cfo_hz = trace.final_hz,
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

fn phaseOffset(profile: nr.Profile, product: Complex, spacing: usize) ?f64 {
    if ((product.re == 0 and product.im == 0) or
        !std.math.isFinite(product.re) or !std.math.isFinite(product.im)) return null;
    return std.math.atan2(product.im, product.re) * @as(f64, @floatFromInt(profile.sample_rate_hz)) /
        (2 * std.math.pi * @as(f64, @floatFromInt(spacing)));
}

fn splitOffset(profile: nr.Profile, window: *const Symbol, reference: *const Symbol) ?f64 {
    const half = size / 2;
    var first: Complex = .{};
    var last: Complex = .{};
    for (0..half) |k| {
        first = first.add(window[k].mul(reference[k]));
        last = last.add(window[k + half].mul(reference[k + half]));
    }
    return phaseOffset(profile, last.mulConj(first), half);
}

pub fn estimateCfo(window: *const Symbol, templates: *const PssTemplates, peak: Peak) f64 {
    return traceCfo(window, templates, peak).final_hz;
}

pub const CfoTrace = struct {
    coarse_hz: f64,
    first_pass_hz: ?f64 = null,
    second_pass_hz: ?f64 = null,
    final_hz: f64,
};

pub fn traceCfo(window: *const Symbol, templates: *const PssTemplates, peak: Peak) CfoTrace {
    return traceCfoWithProfile(default_profile, window, templates, peak);
}

pub fn traceCfoWithProfile(profile: nr.Profile, window: *const Symbol, templates: *const PssTemplates, peak: Peak) CfoTrace {
    const coarse = profile.coarseCfoGrid()[peak.cfo_idx];
    var trace: CfoTrace = .{ .coarse_hz = coarse, .final_hz = coarse };
    const rotated = &templates.rotated_conjugates[peak.cfo_idx][peak.n_id_2];
    const first = coarse + (splitOffset(profile, window, rotated) orelse return trace);
    trace.first_pass_hz = first;

    // Uneven PSS power shifts the effective center of each half. A second pass reduces this bias.
    var corrected: Symbol = undefined;
    nr.nr_sync.derotate(profile, window, first, &corrected);
    const refined = first + (splitOffset(profile, &corrected, &templates.conjugates[peak.n_id_2]) orelse return trace);
    trace.second_pass_hz = refined;
    if (@abs(refined - coarse) <= @as(f64, @floatFromInt(profile.subcarrier_spacing_hz))) trace.final_hz = refined;
    return trace;
}

/// Estimate from the prefix and its repeated tail, unwrapping around the coarse hypothesis.
pub fn estimateCpCfo(samples: []const Complex, sample_index: usize, coarse: f64) ?f64 {
    return estimateCpCfoWithProfile(default_profile, samples, sample_index, coarse);
}

pub fn estimateCpCfoWithProfile(profile: nr.Profile, samples: []const Complex, sample_index: usize, coarse: f64) ?f64 {
    const cp = profile.cpLenForSlotSymbol(profile.ssb_first_symbol_in_slot);
    if (sample_index < cp or sample_index >= windowCount(samples.len)) return null;
    const start = sample_index - cp;
    var product: Complex = .{};
    for (0..cp) |k| product = product.add(samples[start + k].mulConj(samples[start + size + k]));
    const residual = product.mul(nr.nr_sync.correctionForProfile(profile, -coarse, size));
    return coarse - (phaseOffset(profile, residual, size) orelse return null);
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
    return scoreSssSpectrum(window, n_id_2, cfo_hz, null);
}

/// The spectrum is valid only when the window passes the energy and finiteness checks.
pub fn scoreSssSpectrum(window: *const Symbol, n_id_2: u8, cfo_hz: f64, out_scores: ?*[nr.n_id_1_count]f64) ?SssScores {
    return scoreSssSpectrumWithProfile(default_profile, window, n_id_2, cfo_hz, out_scores);
}

pub fn scoreSssSpectrumWithProfile(profile: nr.Profile, window: *const Symbol, n_id_2: u8, cfo_hz: f64, out_scores: ?*[nr.n_id_1_count]f64) ?SssScores {
    if (n_id_2 >= nr.n_id_2_count) return null;
    const band = syncBand(profile, window, cfo_hz);
    return scoreBand(&band, n_id_2, out_scores);
}

const Band = [nr.sss_len]Complex;

fn syncBand(profile: nr.Profile, window: *const Symbol, cfo_hz: f64) Band {
    var symbol: Symbol = undefined;
    nr.nr_sync.spectrum(profile, window, cfo_hz, &symbol);
    var band: Band = undefined;
    for (&band, 0..) |*y, n| y.* = symbol[nr.nr_sync.syncBin(n)];
    return band;
}

fn bandEnergy(band: *const Band) ?f64 {
    var energy: f64 = 0;
    for (band) |y| energy += y.magSq();
    if (!std.math.isFinite(energy) or energy < min_sss_energy) return null;
    return energy;
}

pub fn scoreSssEqualized(pss_window: []const Complex, sss_window: []const Complex, n_id_2: u8, cfo_hz: f64, profile: nr.Profile) ?SssScores {
    return scoreSssEqualizedSpectrum(pss_window, sss_window, n_id_2, cfo_hz, profile, null);
}

/// ma3_mmse uses the PSS as a pilot. A constant phase shift between symbols cancels in scoreBand.
pub fn scoreSssEqualizedSpectrum(
    pss_window: []const Complex,
    sss_window: []const Complex,
    n_id_2: u8,
    cfo_hz: f64,
    profile: nr.Profile,
    out_scores: ?*[nr.n_id_1_count]f64,
) ?SssScores {
    if (pss_window.len != size or sss_window.len != size) return null;
    var signs: nr.nr_sync.Sequence = undefined;
    nr.nr_sync.pss(n_id_2, &signs) catch return null;
    var raw = syncBand(profile, pss_window[0..size], cfo_hz);
    var band = syncBand(profile, sss_window[0..size], cfo_hz);
    _ = bandEnergy(&raw) orelse return null;
    _ = bandEnergy(&band) orelse return null;

    for (&raw, signs) |*h, sign| h.* = h.scale(@floatFromInt(sign));
    var estimates: Band = undefined;
    for (&estimates, 0..) |*h, n| {
        h.* = raw[n -| 1].add(raw[n]).add(raw[@min(raw.len - 1, n + 1)]).scale(1.0 / 3.0);
    }
    const sigma2 = nr.nr_sync.noiseVariance(&raw, &estimates);
    for (&band, estimates) |*y, h| y.* = y.mulConj(h).scale(1 / (h.magSq() + sigma2));
    return scoreBand(&band, n_id_2, out_scores);
}

fn scoreBand(band: *const Band, n_id_2: u8, out_scores: ?*[nr.n_id_1_count]f64) ?SssScores {
    const energy = bandEnergy(band) orelse return null;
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
            if (out_scores) |scores| scores[current.id] = current.score;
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

pub const SearchOptions = struct {
    equalize_sss: bool = false,
};

fn identify(profile: nr.Profile, candidate: *Candidate, samples: []const Complex, options: SearchOptions) void {
    if (candidate.status == .ambiguous_pss) return;
    const burst = samples[candidate.sample_index..];
    if (burst.len < profile.sssLookaheadSamples()) {
        candidate.status = .incomplete_window;
        return;
    }

    const window = burst[profile.sssUsefulOffsetSamples()..][0..size];
    const scores = (if (options.equalize_sss)
        scoreSssEqualized(burst[0..size], window, candidate.n_id_2, candidate.cfo_hz, profile)
    else
        scoreSssSpectrumWithProfile(profile, window, candidate.n_id_2, candidate.cfo_hz, null)) orelse return;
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

fn directCorrelation(window: *const Symbol, reference: *const Symbol) Complex {
    var correlation: Complex = .{};
    for (window, reference) |x, r| correlation = correlation.add(x.mul(r));
    return correlation;
}

fn windowEnergy(window: *const Symbol) ?f64 {
    // Recomputing energy prevents subtraction drift after a strong signal leaves the window.
    var energy: f64 = 0;
    for (window) |x| energy += x.magSq();
    if (!std.math.isFinite(energy) or energy < min_window_energy) return null;
    return energy;
}

fn directScore(window: *const Symbol, reference: *const Symbol, energy: f64, ref_energy: f64) ?f64 {
    const normalized = directCorrelation(window, reference).magSq() / (energy * ref_energy);
    if (!std.math.isFinite(normalized)) return null;
    return @min(1.0, normalized);
}

/// Scores in coarse_cfo_grid order. Ignore out if the identity or window is invalid.
pub fn scoreWindowCoarseGrid(templates: *const PssTemplates, window: *const Symbol, n_id_2: u8, out: *[coarse_cfo_grid.len]f64) bool {
    if (n_id_2 >= nr.n_id_2_count) return false;
    const energy = windowEnergy(window) orelse return false;
    for (&templates.rotated_conjugates, out) |*bank, *score| {
        score.* = directScore(window, &bank[n_id_2], energy, templates.energies[n_id_2]) orelse return false;
    }
    return true;
}

pub fn scoreWindow(templates: *const PssTemplates, window: *const Symbol, index: usize) ?Peak {
    const energy = windowEnergy(window) orelse return null;

    // Strict updates in grid order break ties by frequency index, then identity.
    var scores: [nr.n_id_2_count]f64 = @splat(-1);
    var best: u8 = 0;
    var cfo_idx: u8 = 0;
    var best_score: f64 = -1;
    for (&templates.rotated_conjugates, 0..) |*bank, f| {
        for (bank, templates.energies, 0..) |*reference, ref_energy, id| {
            const score = directScore(window, reference, energy, ref_energy) orelse return null;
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

fn selectPeaks(comptime T: type, peaks: []T) []const T {
    // A later stronger peak can suppress a middle peak and restore an earlier neighbor.
    std.mem.sortUnstable(T, peaks, {}, T.better);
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
pub fn detectDirect(
    samples: []const Complex,
    templates: *const PssTemplates,
    scratch: []Peak,
    out: *[max_candidates]Candidate,
) ![]const Candidate {
    return (try searchDirect(samples, templates, scratch, out)).candidates;
}

pub const SearchResult = struct {
    candidates: []const Candidate,
    max_score: f64,
    fallback_windows: usize = 0,
};

/// Includes the strongest PSS score before thresholding for noise calibration.
pub fn searchDirect(
    samples: []const Complex,
    templates: *const PssTemplates,
    scratch: []Peak,
    out: *[max_candidates]Candidate,
) !SearchResult {
    return searchDirectWithProfile(default_profile, samples, templates, scratch, out);
}

pub fn searchDirectWithProfile(
    profile: nr.Profile,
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
    const selected = selectPeaks(Peak, scratch[0..count]);
    return .{ .candidates = buildCandidates(profile, samples, templates, selected, out, .{}), .max_score = max_score };
}

pub const fft_block_size = 2048;
pub const fft_valid_step = fft_block_size - size + 1;
pub const max_peak_entries = 8192;
// Each accepted offset covers at most 2R-1 distinct offsets, including itself.
// Seven such neighborhoods cannot cover the entire retained prefix.
pub const exact_retained_peaks = (max_candidates - 1) * (2 * suppression_radius - 1) + 1;
const dynamic_range_fallback_ratio: f64 = 1e-4;
const threshold_guard: f64 = 1e-9;
const tie_guard: f64 = 2 * threshold_guard;
const Block = nr.fft.SplitBlock(fft_block_size);

const PeakEntry = struct {
    score: f64,
    sample_index: usize,

    fn better(_: void, a: PeakEntry, b: PeakEntry) bool {
        if (a.score != b.score) return a.score > b.score;
        return a.sample_index < b.sample_index;
    }
};

fn directPeakScore(templates: *const PssTemplates, samples: []const Complex, index: usize) f64 {
    return if (scoreWindow(templates, samples[index..][0..size], index)) |peak| peak.score else 0;
}

fn selectPeaksExact(
    entries: []PeakEntry,
    samples: []const Complex,
    templates: *const PssTemplates,
    out: *[max_candidates]Peak,
) []const Peak {
    std.mem.sortUnstable(PeakEntry, entries, {}, PeakEntry.better);
    var selected: usize = 0;
    var exact_end: usize = 0;
    var i: usize = 0;
    while (i < entries.len and selected < max_candidates) : (i += 1) {
        if (suppressedBy(out[0..selected], entries[i].sample_index)) continue;

        // If another remaining offset is within FFT roundoff, resolve the tie band directly first.
        const floor = entries[i].score - tie_guard;
        var band_end = i + 1;
        while (band_end < entries.len and (band_end < exact_end or entries[band_end].score >= floor)) : (band_end += 1) {}
        if (band_end > i + 1 and band_end > exact_end) {
            const first_raw = @max(i, exact_end);
            for (entries[first_raw..band_end]) |*entry| {
                entry.score = if (suppressedBy(out[0..selected], entry.sample_index))
                    -1
                else
                    directPeakScore(templates, samples, entry.sample_index);
            }
            exact_end = band_end;
            std.mem.sortUnstable(PeakEntry, entries[i..exact_end], {}, PeakEntry.better);
        }

        if (suppressedBy(out[0..selected], entries[i].sample_index)) continue;
        const index = entries[i].sample_index;
        const peak = scoreWindow(templates, samples[index..][0..size], index) orelse continue;
        if (peak.score < min_score) continue;
        out[selected] = peak;
        selected += 1;
    }
    std.mem.sortUnstable(Peak, out[0..selected], {}, Peak.better);
    return out[0..selected];
}

fn suppressedBy(chosen: []const Peak, sample_index: usize) bool {
    for (chosen) |peak| {
        const distance = @max(sample_index, peak.sample_index) - @min(sample_index, peak.sample_index);
        if (distance < suppression_radius) return true;
    }
    return false;
}

/// Reusable across searches. No initialization or clearing required by the caller.
pub const Workspace = struct {
    x_block: Block,
    y_block: Block,
    win_energy: [fft_valid_step]f64,
    prefix: [size]f64,
    suffix: [size]f64,
    block_max_score: [fft_valid_step]f64 align(64),
    peaks: [max_peak_entries]PeakEntry,

    fn unpack(self: *Workspace, samples: []const Complex) f64 {
        var energy: f64 = 0;
        for (samples, 0..) |x, i| {
            self.x_block.re[i] = x.re;
            self.x_block.im[i] = x.im;
            // A non-finite component always makes this sum non-finite.
            energy += x.magSq();
        }
        @memset(self.x_block.re[samples.len..], 0);
        @memset(self.x_block.im[samples.len..], 0);
        return energy;
    }

    fn windowEnergies(self: *Workspace, samples: []const Complex) void {
        const valid = windowCount(samples.len);
        var base: usize = 0;
        while (base < valid) : (base += size) {
            // A window is a suffix of this chunk plus a prefix of the next.
            // Neither sum carries a strong or invalid sample beyond its last window.
            var sum: f64 = 0;
            var j: usize = size;
            while (j > 0) {
                j -= 1;
                sum += samples[base + j].magSq();
                self.suffix[j] = sum;
            }
            const count = @min(size, valid - base);
            self.prefix[0] = 0;
            for (1..count) |k|
                self.prefix[k] = self.prefix[k - 1] + samples[base + size + k - 1].magSq();
            for (0..count) |k|
                self.win_energy[base + k] = self.suffix[k] + self.prefix[k];
        }
    }

    const Rescore = struct {
        samples: []const Complex,
        templates: *const PssTemplates,
    };

    fn retain(self: *Workspace, count: *usize, entry: PeakEntry, rescore: ?Rescore) void {
        self.peaks[count.*] = entry;
        count.* += 1;
        if (count.* == max_peak_entries) {
            std.mem.sortUnstable(PeakEntry, &self.peaks, {}, PeakEntry.better);
            if (rescore) |ctx| {
                const cutoff = self.peaks[exact_retained_peaks - 1].score;
                if (self.peaks[exact_retained_peaks].score >= cutoff - tie_guard) {
                    // Resolve near-tied entries straddling the retention boundary with exact scores.
                    var start: usize = exact_retained_peaks - 1;
                    while (start > 0 and self.peaks[start - 1].score <= cutoff + tie_guard) : (start -= 1) {}
                    var end: usize = exact_retained_peaks + 1;
                    while (end < max_peak_entries and self.peaks[end].score >= cutoff - tie_guard) : (end += 1) {}
                    for (self.peaks[start..end]) |*item|
                        item.score = directPeakScore(ctx.templates, ctx.samples, item.sample_index);
                    std.mem.sortUnstable(PeakEntry, self.peaks[start..end], {}, PeakEntry.better);
                }
            }
            count.* = exact_retained_peaks;
        }
    }
};

pub const FftCorrelator = FftCorrelatorWithLanes(nr.fft.default_simd_lanes);

pub fn FftCorrelatorWithLanes(comptime lanes: usize) type {
    const Fft = nr.fft.CorrelationPlan(fft_block_size, lanes);
    return struct {
        const Self = @This();
        templates: *const PssTemplates,
        inv_energies: [nr.n_id_2_count]f64,
        spectra: [coarse_cfo_grid.len][nr.n_id_2_count]Block,

        /// The template bank must outlive the correlator and remain unchanged.
        pub fn init(self: *Self, templates: *const PssTemplates) void {
            self.templates = templates;
            for (&self.inv_energies, templates.energies) |*inv, energy| inv.* = 1.0 / energy;
            for (&self.spectra, &templates.rotated_conjugates) |*bank, *references| {
                for (bank, references) |*r, *conjugates| {
                    // The direct bank stores conj(r). The spectral product needs conj(FFT(r)).
                    for (conjugates, 0..) |x, i| {
                        r.re[i] = x.re;
                        r.im[i] = -x.im;
                    }
                    @memset(r.re[size..], 0);
                    @memset(r.im[size..], 0);
                    Fft.prepareReference(r);
                }
            }
        }

        fn scoreBlock(self: *const Self, ws: *Workspace, valid: usize) void {
            @memset(ws.block_max_score[0..valid], 0);
            for (&self.spectra) |*bank| {
                for (bank, self.inv_energies) |*reference, inv_energy| {
                    Fft.correlate(&ws.x_block, reference, &ws.y_block);
                    // Defer window-energy division until after all 21 hypotheses.
                    var i: usize = 0;
                    if (lanes > 1) {
                        const Vec = @Vector(lanes, f64);
                        const scale: Vec = @splat(inv_energy);
                        while (i + lanes <= valid) : (i += lanes) {
                            const re: Vec = ws.y_block.re[i..][0..lanes].*;
                            const im: Vec = ws.y_block.im[i..][0..lanes].*;
                            const cur: Vec = ws.block_max_score[i..][0..lanes].*;
                            ws.block_max_score[i..][0..lanes].* = @max(cur, (re * re + im * im) * scale);
                        }
                    }
                    while (i < valid) : (i += 1) {
                        const re = ws.y_block.re[i];
                        const im = ws.y_block.im[i];
                        ws.block_max_score[i] = @max(ws.block_max_score[i], (re * re + im * im) * inv_energy);
                    }
                }
            }
            for (ws.block_max_score[0..valid], ws.win_energy[0..valid]) |*best, e| {
                if (!std.math.isFinite(e) or e < min_window_energy) {
                    best.* = 0;
                    continue;
                }
                const normalized = best.* / e;
                best.* = if (std.math.isFinite(normalized)) @min(1.0, normalized) else std.math.inf(f64);
            }
        }

        /// Observers receive stage boundaries and optionally the final score at each valid start.
        pub fn searchWithObserver(
            self: *const Self,
            samples: []const Complex,
            ws: *Workspace,
            out: *[max_candidates]Candidate,
            observer: anytype,
        ) SearchResult {
            return self.searchProfileWithObserver(default_profile, samples, ws, out, observer);
        }

        pub fn searchProfileWithObserver(
            self: *const Self,
            profile: nr.Profile,
            samples: []const Complex,
            ws: *Workspace,
            out: *[max_candidates]Candidate,
            observer: anytype,
        ) SearchResult {
            return self.searchWithOptionsAndObserver(profile, samples, ws, out, .{}, observer);
        }

        pub fn searchWithOptionsAndObserver(
            self: *const Self,
            profile: nr.Profile,
            samples: []const Complex,
            ws: *Workspace,
            out: *[max_candidates]Candidate,
            options: SearchOptions,
            observer: anytype,
        ) SearchResult {
            const observe = comptime std.meta.hasMethod(@TypeOf(observer), "lap");
            const trace_scores = comptime std.meta.hasMethod(@TypeOf(observer), "score");
            const windows = windowCount(samples.len);
            var count: usize = 0;
            var result: SearchResult = .{ .candidates = &.{}, .max_score = 0 };
            var offset: usize = 0;
            while (offset < windows) : (offset += fft_valid_step) {
                const valid: usize = @min(fft_valid_step, windows - offset);
                const block = samples[offset..][0 .. valid + size - 1];
                const block_energy = ws.unpack(block);
                const finite = std.math.isFinite(block_energy);
                if (observe) observer.lap(.unpack);
                // Every window in a silent block fails the energy gate.
                if (block_energy == 0) continue;
                if (finite) {
                    ws.windowEnergies(block);
                    if (observe) observer.lap(.energy);
                    Fft.forwardPermuted(&ws.x_block);
                    if (observe) observer.lap(.forward);
                    self.scoreBlock(ws, valid);
                }

                for (0..valid) |i| {
                    const index = offset + i;
                    var direct = !finite;
                    if (finite) {
                        const e = ws.win_energy[i];
                        if (!std.math.isFinite(e)) {
                            direct = true;
                        } else {
                            // Different addition orders can straddle the energy gate too.
                            const near_gate = @abs(e - min_window_energy) <= threshold_guard * min_window_energy;
                            if (e < min_window_energy and !near_gate) continue;
                            direct = near_gate or e < dynamic_range_fallback_ratio * block_energy or
                                !std.math.isFinite(ws.block_max_score[i]) or
                                @abs(ws.block_max_score[i] - min_score) <= threshold_guard;
                        }
                    }

                    const score = if (direct) blk: {
                        result.fallback_windows += 1;
                        const peak = scoreWindow(self.templates, block[i..][0..size], index) orelse continue;
                        break :blk peak.score;
                    } else ws.block_max_score[i];
                    if (trace_scores) observer.score(index, score);
                    result.max_score = @max(result.max_score, score);
                    if (score >= min_score) ws.retain(&count, .{ .sample_index = index, .score = score }, .{
                        .samples = samples,
                        .templates = self.templates,
                    });
                }
                if (observe) observer.lap(.correlate);
            }

            var exact: [max_candidates]Peak = undefined;
            const selected = selectPeaksExact(ws.peaks[0..count], samples, self.templates, &exact);
            if (observe) observer.lap(.select);
            result.candidates = buildCandidates(profile, samples, self.templates, selected, out, options);
            return result;
        }
    };
}

fn buildCandidates(
    profile: nr.Profile,
    samples: []const Complex,
    templates: *const PssTemplates,
    selected: []const Peak,
    out: *[max_candidates]Candidate,
    options: SearchOptions,
) []const Candidate {
    for (selected, out[0..selected.len]) |peak, *candidate| {
        candidate.* = Candidate.fromPeak(profile, peak, samples[peak.sample_index..][0..size], templates);
        identify(profile, candidate, samples, options);
    }
    return out[0..selected.len];
}

/// Returns up to eight candidates borrowing out. Workspace contents are overwritten.
pub fn search(samples: []const Complex, correlator: *const FftCorrelator, workspace: *Workspace, out: *[max_candidates]Candidate) SearchResult {
    return searchWithProfile(default_profile, samples, correlator, workspace, out);
}

pub fn searchWithProfile(profile: nr.Profile, samples: []const Complex, correlator: *const FftCorrelator, workspace: *Workspace, out: *[max_candidates]Candidate) SearchResult {
    return searchWithOptions(profile, samples, correlator, workspace, out, .{});
}

pub fn searchWithOptions(
    profile: nr.Profile,
    samples: []const Complex,
    correlator: *const FftCorrelator,
    workspace: *Workspace,
    out: *[max_candidates]Candidate,
    options: SearchOptions,
) SearchResult {
    return correlator.searchWithOptionsAndObserver(profile, samples, workspace, out, options, {});
}

pub fn detect(samples: []const Complex, correlator: *const FftCorrelator, workspace: *Workspace, out: *[max_candidates]Candidate) []const Candidate {
    return search(samples, correlator, workspace, out).candidates;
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

    const selected = selectPeaks(Peak, &peaks);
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
    const peaks = try detectDirect(&samples, templates, &scratch, &out);
    try std.testing.expectEqual(1, peaks.len);
    try std.testing.expectEqual(.ambiguous_pss, peaks[0].status);
    try std.testing.expectEqual(null, peaks[0].pci);
    try std.testing.expectEqual(null, peaks[0].sss_score);
    try std.testing.expectEqual(3, peaks[0].n_id_2 + peaks[0].competing_nid2);
    try std.testing.expectApproxEqAbs(peaks[0].score, peaks[0].competing_nid2_score, 1e-12);

    for (&samples, templates.symbols[1]) |*x, a| x.* = a.scale(1e-7);
    try std.testing.expectEqual(0, (try detectDirect(&samples, templates, &scratch, &out)).len);
    samples[0].re = std.math.nan(f64);
    try std.testing.expectEqual(0, (try detectDirect(&samples, templates, &scratch, &out)).len);
}

const test_burst: nr.generator.Burst = .{
    .pss_useful_start = 36,
    .n_id_2 = 1,
    .n_id_1 = 42,
    .gain = .{ .re = 0.5, .im = 0.25 },
};

fn detectOne(samples: []const Complex, templates: *const PssTemplates, scratch: []Peak) !Candidate {
    var candidates: [max_candidates]Candidate = undefined;
    const result = try detectDirect(samples, templates, scratch, &candidates);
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
    const receiver = try TestReceiver.create();
    defer std.testing.allocator.destroy(receiver);
    var samples: [36 + 1608]Complex = undefined;
    var out: [max_candidates]Candidate = undefined;
    for (0..nr.pci_count) |pci| {
        var burst = test_burst;
        burst.n_id_1 = @intCast(pci / 3);
        burst.n_id_2 = @intCast(pci % 3);
        try nr.generator.generate(.{ .pss_sss = burst }, &samples);
        const candidates = detect(&samples, &receiver.correlator, &receiver.ws, &out);
        try std.testing.expectEqual(1, candidates.len);
        try expectPci(candidates[0], 36, @intCast(pci));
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
    try std.testing.expectEqual(0, (try detectDirect(&samples, templates, &scratch, &out)).len);

    var taps: [8]nr.generator.Tap = undefined;
    for (&taps, [_]usize{ 0, 4, 9, 14, 19, 24, 29, 35 }) |*tap, delay|
        tap.* = .{ .delay = delay, .gain = .{ .re = 1 } };
    var burst = test_burst;
    burst.impairments = .{ .snr_db = 0, .seed = 70 };
    try nr.generator.generate(.{ .ssb = burst }, &samples);
    try std.testing.expectEqual(127, (try detectOne(&samples, templates, &scratch)).pci.?);
    burst.impairments.taps = &taps;
    try nr.generator.generate(.{ .ssb = burst }, &samples);
    try std.testing.expectEqual(0, (try detectDirect(&samples, templates, &scratch, &out)).len);
}

const TestReceiver = struct {
    templates: PssTemplates,
    correlator: FftCorrelator,
    ws: Workspace,

    fn create() !*TestReceiver {
        const self = try std.testing.allocator.create(TestReceiver);
        self.templates.init();
        self.correlator.init(&self.templates);
        return self;
    }

    fn expectParity(self: *TestReceiver, samples: []const Complex) !usize {
        const scratch = try std.testing.allocator.alloc(Peak, windowCount(samples.len));
        defer std.testing.allocator.free(scratch);
        var expected: [max_candidates]Candidate = undefined;
        var actual: [max_candidates]Candidate = undefined;
        const oracle = try searchDirect(samples, &self.templates, scratch, &expected);
        const result = search(samples, &self.correlator, &self.ws, &actual);
        try std.testing.expectApproxEqAbs(oracle.max_score, result.max_score, 1e-12);
        try std.testing.expectEqualDeep(oracle.candidates, result.candidates);
        return result.fallback_windows;
    }
};

test "one correlator resolves the same samples in each profile's frequency units" {
    const rx = try TestReceiver.create();
    defer std.testing.allocator.destroy(rx);
    var samples: [2192]Complex = undefined;
    var out: [max_candidates]Candidate = undefined;
    var burst = test_burst;
    burst.impairments.cfo_hz = -6250;
    try nr.generator.generate(.{ .ssb = burst }, &samples);

    for (nr.Profile.supported, [_]f64{ -6250, -12500 }) |profile, expected| {
        const result = searchWithProfile(profile, &samples, &rx.correlator, &rx.ws, &out);
        try std.testing.expectEqual(1, result.candidates.len);
        const c = result.candidates[0];
        try std.testing.expectEqual(127, c.pci);
        try std.testing.expectApproxEqAbs(expected, c.cfo_hz, 2);
        const cp = estimateCpCfoWithProfile(profile, &samples, c.sample_index, c.coarse_cfo_hz).?;
        try std.testing.expectApproxEqAbs(expected, cp, 1e-8);
    }
}

test "every valid overlap-save lag, CFO and identity matches direct complex correlation and score" {
    const receiver = try TestReceiver.create();
    defer std.testing.allocator.destroy(receiver);
    const ws = &receiver.ws;
    const templates = &receiver.templates;
    const Fft = nr.fft.CorrelationPlan(fft_block_size, nr.fft.default_simd_lanes);
    var samples: [5000]Complex = undefined;
    try nr.generator.generate(.{ .noise = .{ .seed = 873 } }, &samples);
    for ([_]usize{ 512, 1000, 2048, 5000 }) |length| {
        var offset: usize = 0;
        while (offset < windowCount(length)) : (offset += fft_valid_step) {
            const block = samples[offset..@min(length, offset + fft_block_size)];
            const valid = windowCount(block.len);
            _ = ws.unpack(block);
            ws.windowEnergies(block);
            Fft.forwardPermuted(&ws.x_block);
            var expected_energy: [fft_valid_step]f64 = undefined;
            for (0..valid) |i| {
                var energy: f64 = 0;
                for (block[i..][0..size]) |x| energy += x.magSq();
                expected_energy[i] = energy;
                try std.testing.expectApproxEqRel(energy, ws.win_energy[i], 1e-13);
            }
            for (&receiver.correlator.spectra, 0..) |*bank, f| {
                for (bank, templates.energies, 0..) |*spectrum, ref_energy, id| {
                    Fft.correlate(&ws.x_block, spectrum, &ws.y_block);
                    for (0..valid) |i| {
                        const expected = directCorrelation(block[i..][0..size], &templates.rotated_conjugates[f][id]);
                        const got: Complex = .{ .re = ws.y_block.re[i], .im = ws.y_block.im[i] };
                        try std.testing.expect(got.sub(expected).mag() <= 1e-12);
                        try std.testing.expectApproxEqAbs(expected.magSq() / (expected_energy[i] * ref_energy), got.magSq() / (ws.win_energy[i] * ref_energy), 1e-12);
                    }
                }
            }
        }
        try std.testing.expectEqual(0, try receiver.expectParity(samples[0..length]));
    }
}

test "FFT agrees with direct detection at both block edges, across CFOs, SNRs and negatives" {
    const receiver = try TestReceiver.create();
    defer std.testing.allocator.destroy(receiver);
    var samples: [6500]Complex = undefined;
    var burst = test_burst;
    burst.pss_useful_start = 4096;
    try nr.generator.generate(.{ .ssb = burst }, &samples);
    _ = try receiver.expectParity(&samples);
    for ([_]f64{ -6, 10 }, 0..) |snr, i| {
        burst.pss_useful_start = fft_valid_step - 1 + i;
        burst.impairments = .{ .snr_db = snr, .cfo_hz = -3750, .seed = 118 };
        try nr.generator.generate(.{ .ssb = burst }, samples[0..3800]);
        try std.testing.expectEqual(0, try receiver.expectParity(samples[0..3800]));
    }

    burst = test_burst;
    for (0..nr.n_id_2_count) |id| {
        burst.n_id_2 = @intCast(id);
        for (coarse_cfo_grid) |hz| {
            burst.impairments.cfo_hz = hz;
            try nr.generator.generate(.{ .pss = burst }, samples[0..548]);
            _ = try receiver.expectParity(samples[0..548]);
        }
    }
    for ([_]nr.generator.Waveform{ .silence, .{ .impulse = 512 }, .{ .tone = -64 } }) |waveform| {
        try nr.generator.generate(waveform, samples[0..1000]);
        _ = try receiver.expectParity(samples[0..1000]);
    }
    _ = try receiver.expectParity(samples[0..511]);
}

test "window sums isolate exceptional samples and direct fallback preserves weak PSS peaks" {
    const receiver = try TestReceiver.create();
    defer std.testing.allocator.destroy(receiver);
    var samples: [fft_block_size]Complex = undefined;
    for ([_]f64{ 1e6, 1e30, std.math.nan(f64), std.math.inf(f64) }) |impulse| {
        var burst = test_burst;
        burst.pss_useful_start = 1024;
        burst.gain = .{ .re = if (impulse == 1e6) 1e-3 else 1e-4 };
        try nr.generator.generate(.{ .pss = burst }, &samples);
        samples[600].im = impulse;

        receiver.ws.windowEnergies(&samples);
        for (receiver.ws.win_energy, 0..) |energy, i| {
            var expected: f64 = 0;
            for (samples[i..][0..size]) |x| expected += x.magSq();
            if (std.math.isNan(expected)) {
                try std.testing.expect(std.math.isNan(energy));
            } else if (expected == 0 or std.math.isInf(expected)) {
                try std.testing.expectEqual(expected, energy);
            } else try std.testing.expectApproxEqRel(expected, energy, 1e-13);
        }
        const fallbacks = try receiver.expectParity(&samples);
        if (std.math.isFinite(impulse)) {
            try std.testing.expect(fallbacks > 0 and fallbacks < fft_valid_step);
        } else try std.testing.expectEqual(fft_valid_step, fallbacks);
    }
}

test "bounded selection preserves the eighth peak after seven full suppression neighborhoods" {
    const ws = try std.testing.allocator.create(Workspace);
    defer std.testing.allocator.destroy(ws);
    const full = try std.testing.allocator.alloc(Peak, 13_000);
    defer std.testing.allocator.free(full);
    var count: usize = 0;
    const width = 2 * suppression_radius - 1;
    for (full, 0..) |*peak, i| {
        // Seven rising chains with tied centers outrank every offset outside them.
        const position = i % width;
        const score = if (i < 7 * width)
            0.9 - @as(f64, @floatFromInt(@max(position, 511) - @min(position, 511))) * 0.001
        else
            0.2;
        peak.* = .{ .sample_index = i, .score = score, .cfo_idx = 0, .n_id_2 = 0, .competing_nid2 = 1, .competing_nid2_score = 0 };
        ws.retain(&count, .{ .score = score, .sample_index = i }, null);
    }
    const expected = selectPeaks(Peak, full);
    const actual = selectPeaks(PeakEntry, ws.peaks[0..count]);
    try std.testing.expectEqual(max_candidates, actual.len);
    for (expected, actual) |a, b| {
        try std.testing.expectEqual(a.sample_index, b.sample_index);
        try std.testing.expectEqual(a.score, b.score);
    }
}

test "repeated PSS symbols keep direct score order across blocks" {
    const receiver = try TestReceiver.create();
    defer std.testing.allocator.destroy(receiver);
    var samples: [5000]Complex = @splat(.{});
    for ([_]usize{ 36, 770, 1600, 2488, 3200, 4488 }) |start| {
        for (samples[start..][0..size], receiver.templates.symbols[1], 0..) |*x, r, k|
            x.* = r.mul(nr.nr_sync.correction(-1250, k));
    }
    _ = try receiver.expectParity(&samples);
}

test "direct fallback resolves both sides of the energy and score gates" {
    const receiver = try TestReceiver.create();
    defer std.testing.allocator.destroy(receiver);
    const templates = &receiver.templates;
    var window: Symbol = undefined;
    for ([_]f64{ -1e-11, 1e-11 }) |delta| {
        const gain = @sqrt(min_window_energy * (1 + delta) / templates.energies[1]);
        for (&window, templates.symbols[1]) |*x, r| x.* = r.scale(gain);
        try std.testing.expectEqual(1, try receiver.expectParity(&window));

        // A tone in an unused bin adds energy orthogonal to the zero-CFO PSS.
        const amplitude = @sqrt(templates.energies[1] * (1 / (min_score + delta) - 1) / size);
        try nr.generator.generate(.{ .tone = 200 }, &window);
        for (&window, templates.symbols[1]) |*x, r| x.* = r.add(x.scale(amplitude));
        try std.testing.expectEqual(1, try receiver.expectParity(&window));
    }
}

test "tied competing starts resolve by earlier index and extreme finite scales fall back cleanly" {
    const receiver = try TestReceiver.create();
    defer std.testing.allocator.destroy(receiver);

    // Repeating 508 samples creates an exact score tie at 36 and 544 where only 36 has full SSS lookahead.
    var tied: [1644]Complex = undefined;
    var burst = test_burst;
    burst.n_id_2 = 2;
    burst.gain = .{ .re = 1 };
    try nr.generator.generate(.{ .pss_sss = burst }, &tied);
    for (0..1020) |k| tied[36 + k] = tied[36 + (k % 508)];
    var encoded: [tied.len * nr.iq.pair_bytes]u8 = undefined;
    try nr.iq.encode(&tied, &encoded);
    try nr.iq.decode(&encoded, &tied);
    _ = try receiver.expectParity(&tied);
    var out: [max_candidates]Candidate = undefined;
    const candidates = detect(&tied, &receiver.correlator, &receiver.ws, &out);
    try std.testing.expectEqual(1, candidates.len);
    try std.testing.expectEqual(36, candidates[0].sample_index);
    try std.testing.expectEqual(.candidate_pci, candidates[0].status);
    try std.testing.expectEqual(128, candidates[0].pci.?);

    // Extreme finite f64 inputs that overflow magSq * inv_energy must still recover the direct peak.
    var huge: Symbol = undefined;
    for (&huge, receiver.templates.symbols[0]) |*x, r| x.* = r.scale(2.692098214342373e154);
    const fallbacks = try receiver.expectParity(&huge);
    try std.testing.expectEqual(1, fallbacks);
    const huge_hits = detect(&huge, &receiver.correlator, &receiver.ws, &out);
    try std.testing.expectEqual(1, huge_hits.len);
    try std.testing.expectApproxEqAbs(1, huge_hits[0].score, 1e-12);
}

test "diagnostics preserve search scores through direct fallback and both refinement passes" {
    const rx = try TestReceiver.create();
    defer std.testing.allocator.destroy(rx);
    var samples: [2192]Complex = undefined;
    var burst = test_burst;
    burst.impairments.cfo_hz = 3750;
    try nr.generator.generate(.{ .ssb = burst }, &samples);
    samples[0].re = 1e6;

    const Observer = struct {
        maximum: f64 = 0,
        at_peak: f64 = 0,

        pub fn score(self: *@This(), index: usize, value: f64) void {
            self.maximum = @max(self.maximum, value);
            if (index == test_burst.pss_useful_start) self.at_peak = value;
        }
    };
    var obs: Observer = .{};
    var expected: [max_candidates]Candidate = undefined;
    var actual: [max_candidates]Candidate = undefined;
    const plain = search(&samples, &rx.correlator, &rx.ws, &expected);
    const traced = rx.correlator.searchWithObserver(&samples, &rx.ws, &actual, &obs);
    try std.testing.expectEqualDeep(plain, traced);
    try std.testing.expect(traced.fallback_windows > 0);
    try std.testing.expectEqual(plain.max_score, obs.maximum);

    const window = samples[36..][0..size];
    const peak = scoreWindow(&rx.templates, window, 36).?;
    try std.testing.expectEqual(peak.score, obs.at_peak);
    var grid: [coarse_cfo_grid.len]f64 = undefined;
    try std.testing.expect(scoreWindowCoarseGrid(&rx.templates, window, peak.n_id_2, &grid));
    try std.testing.expectEqual(peak.score, grid[peak.cfo_idx]);
    try std.testing.expectEqual(peak.score, std.mem.max(f64, &grid));

    const cfo = traceCfo(window, &rx.templates, peak);
    try std.testing.expectEqual(estimateCfo(window, &rx.templates, peak), cfo.final_hz);
    try std.testing.expect(cfo.first_pass_hz != null);
    try std.testing.expectEqual(cfo.final_hz, cfo.second_pass_hz.?);
    const sss = samples[36 + default_profile.sssUsefulOffsetSamples() ..][0..size];
    var spectrum: [nr.n_id_1_count]f64 = undefined;
    const scores = scoreSssSpectrum(sss, peak.n_id_2, cfo.final_hz, &spectrum).?;
    try std.testing.expectEqual(scoreSss(sss, peak.n_id_2, cfo.final_hz).?, scores);
    try std.testing.expectEqual(scores.best.score, spectrum[scores.best.id]);
    try std.testing.expectEqual(scores.second.score, spectrum[scores.second.id]);
}

test "ma3_mmse recovers flat AWGN through -6 dB and rejects independent noise windows" {
    var samples: [36 + 2156]Complex = undefined;
    const pss = samples[36..][0..size];
    const sss = samples[36 + 1096 ..][0..size];
    for ([_]f64{ -6, -4, -2, 0, 3, 6, 10 }) |snr| {
        for (coarse_cfo_grid, 0..) |hz, i| {
            var burst = test_burst;
            burst.impairments = .{ .snr_db = snr, .cfo_hz = hz, .seed = 2100 + i };
            try nr.generator.generate(.{ .ssb = burst }, &samples);
            const scores = scoreSssEqualized(pss, sss, burst.n_id_2, hz, default_profile).?;
            try std.testing.expect(scores.accepted());
            try std.testing.expect(scores.best.score > 3 * scores.second.score);
            try std.testing.expectEqual(burst.n_id_1, scores.best.id);
        }
    }
    for (2000..2030) |seed| {
        try nr.generator.generate(.{ .noise = .{ .seed = seed } }, &samples);
        const scores = scoreSssEqualized(pss, sss, 1, 0, default_profile).?;
        try std.testing.expect(!scores.accepted());
    }
}

test "ma3_mmse preserves the whole SSS spectrum under PSS boost and a relative phase jump" {
    var samples: [36 + 2156]Complex = undefined;
    const pss = samples[36..][0..size];
    const sss = samples[36 + 1096 ..][0..size];
    var reference: [nr.n_id_1_count]f64 = undefined;
    var actual: [nr.n_id_1_count]f64 = undefined;
    var burst = test_burst;
    try nr.generator.generate(.{ .ssb = burst }, &samples);
    const scores = scoreSssEqualizedSpectrum(pss, sss, 1, 0, default_profile, &reference).?;
    try std.testing.expectEqual(42, scores.best.id);
    burst.beta_pss = std.math.sqrt2;
    try nr.generator.generate(.{ .ssb = burst }, &samples);
    for (sss) |*x| x.* = x.mul(Complex.expI(2.4));
    _ = scoreSssEqualizedSpectrum(pss, sss, 1, 0, default_profile, &actual).?;
    for (reference, actual) |a, b| try std.testing.expectApproxEqAbs(a, b, 1e-12);
    try std.testing.expectEqual(null, scoreSssEqualized(pss[1..], sss, 1, 0, default_profile));
    @memset(pss, .{});
    try std.testing.expectEqual(null, scoreSssEqualized(pss, sss, 1, 0, default_profile));
}
