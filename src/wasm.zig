//! One synchronous receiver per module instance. Each run replaces the previous JSON.
const std = @import("std");
const nr = @import("truffe");
const detector = nr.pss_detector;

const max_samples = 16_384;
const noise_only = std.math.maxInt(u32);
const buckets = 128;

var templates: nr.nr_sync.PssTemplates = undefined;
var correlator: detector.FftCorrelator = undefined;
var workspace: detector.Workspace = undefined;
var samples: [max_samples]nr.Complex = undefined;
var cf32_buf: [max_samples * nr.iq.pair_bytes]u8 = undefined;
var json_buf: [32 * 1024]u8 = undefined;
var candidates: [detector.max_candidates]detector.Candidate = undefined;
var initialized = false;

export fn truffe_init() void {
    if (initialized) return;
    templates.init();
    correlator.init(&templates);
    initialized = true;
}

export fn truffe_max_samples() usize {
    return max_samples;
}

export fn truffe_cf32_ptr() [*]u8 {
    return &cf32_buf;
}

export fn truffe_json_ptr() [*]const u8 {
    return &json_buf;
}

fn selectProfile(code: u32) ?nr.Profile {
    return switch (code) {
        0 => nr.Profile.fr1_15khz_case_a,
        1 => nr.Profile.fr1_30khz_case_c,
        else => null,
    };
}

export fn truffe_run_synthetic(
    profile_code: u32,
    sample_count: usize,
    start_index: usize,
    pci: u32,
    cfo_hz: f64,
    snr_db: f64,
    has_snr: u32,
    multipath_mode: u32,
    equalize: u32,
    sfn: i32,
    seed: u64,
) usize {
    const profile = selectProfile(profile_code) orelse return 0;
    if (sample_count < profile.fft_size or sample_count > max_samples) return 0;
    if (pci >= nr.pci_count and pci != noise_only) return 0;
    if (has_snr > 1 or equalize > 1 or sfn < -1 or sfn > 1023) return 0;
    if (!std.math.isFinite(cfo_hz) or (has_snr == 1 and !std.math.isFinite(snr_db))) return 0;

    const taps: []const nr.generator.Tap = switch (multipath_mode) {
        0 => &.{},
        1 => &nr.generator.mild,
        2 => &nr.generator.dense6,
        3 => &nr.generator.dense8,
        else => return 0,
    };
    const waveform: nr.generator.Waveform = if (pci == noise_only)
        .{ .noise = .{ .seed = seed } }
    else
        .{ .ssb = .{
            .profile = profile,
            .pss_useful_start = start_index,
            .n_id_1 = @intCast(pci / 3),
            .n_id_2 = @intCast(pci % 3),
            .gain = .{ .re = 0.5, .im = 0.25 },
            .impairments = .{
                .cfo_hz = cfo_hz,
                .snr_db = if (has_snr == 1) snr_db else null,
                .taps = taps,
                .seed = seed,
            },
            .mib = if (sfn == -1) null else .{
                .sfn = @intCast(sfn),
                .k_ssb = if (profile_code == 0) 10 else 22,
                .subcarrier_spacing_common = @intCast(profile_code),
                .pdcch_config_sib1 = if (profile_code == 0) 16 else 164,
            },
        } };

    const capture = samples[0..sample_count];
    const bytes = cf32_buf[0 .. sample_count * nr.iq.pair_bytes];
    nr.generator.generate(waveform, capture) catch return 0;
    nr.iq.encode(capture, bytes) catch return 0;
    return receive(profile, bytes, equalize == 1) catch 0;
}

export fn truffe_run_cf32(profile_code: u32, byte_len: usize, equalize: u32) usize {
    const profile = selectProfile(profile_code) orelse return 0;
    if (byte_len < profile.fft_size * nr.iq.pair_bytes or byte_len > cf32_buf.len or equalize > 1) return 0;
    return receive(profile, cf32_buf[0..byte_len], equalize == 1) catch 0;
}

const Report = struct {
    version: []const u8 = nr.version,
    profile: []const u8,
    sample_rate_hz: u32,
    sample_count: usize,
    duration_ms: f64,
    equalize: bool,
    max_score: f64 = 0,
    windows: usize,
    trace: struct {
        scores: [buckets]f64 = @splat(0),
        indices: [buckets]usize = @splat(0),
    } = .{},
    candidates: []const detector.Candidate = &.{},
    coarse_grid: [detector.coarse_cfo_grid.len]f64 = @splat(0),
    cfo_trace: ?detector.CfoTrace = null,
    sss_spectrum: ?[nr.n_id_1_count]f64 = null,
    mib: ?nr.manifest.DecodeRow = null,

    pub fn score(self: *Report, index: usize, value: f64) void {
        const bucket = index * buckets / self.windows;
        if (value > self.trace.scores[bucket]) {
            self.trace.scores[bucket] = value;
            self.trace.indices[bucket] = index;
        }
    }

    fn diagnose(self: *Report, profile: nr.Profile, capture: []const nr.Complex) void {
        if (self.candidates.len == 0) return;
        const top = self.candidates[0];
        if (top.status == .ambiguous_pss) return;

        const burst = capture[top.sample_index..];
        const pss = burst[0..nr.nr_sync.fft_size];
        const peak = detector.scoreWindow(&templates, pss, top.sample_index) orelse return;
        if (!detector.scoreWindowCoarseGrid(&templates, pss, top.n_id_2, &self.coarse_grid)) return;
        self.cfo_trace = detector.traceCfoWithProfile(profile, pss, &templates, peak);
        if (burst.len < profile.sssLookaheadSamples()) return;

        const sss = burst[profile.sssUsefulOffsetSamples()..][0..nr.nr_sync.fft_size];
        var spectrum: [nr.n_id_1_count]f64 = undefined;
        const scores = if (self.equalize)
            detector.scoreSssEqualizedSpectrum(pss, sss, top.n_id_2, top.cfo_hz, profile, &spectrum)
        else
            detector.scoreSssSpectrumWithProfile(profile, sss, top.n_id_2, top.cfo_hz, &spectrum);
        if (scores != null) self.sss_spectrum = spectrum;
    }
};

fn receive(profile: nr.Profile, bytes: []const u8, equalize: bool) !usize {
    const capture = samples[0 .. bytes.len / nr.iq.pair_bytes];
    try nr.iq.decode(bytes, capture);
    truffe_init();

    var report: Report = .{
        .profile = profile.name,
        .sample_rate_hz = profile.sample_rate_hz,
        .sample_count = capture.len,
        .duration_ms = @as(f64, @floatFromInt(capture.len)) * 1000 / @as(f64, @floatFromInt(profile.sample_rate_hz)),
        .equalize = equalize,
        .windows = detector.windowCount(capture.len),
    };
    const result = correlator.searchWithOptionsAndObserver(profile, capture, &workspace, &candidates, .{
        .equalize_sss = equalize,
    }, &report);
    report.max_score = result.max_score;
    report.candidates = result.candidates;
    report.diagnose(profile, capture);

    for (result.candidates) |candidate| {
        if (candidate.status != .candidate_pci) continue;
        const burst = capture[candidate.sample_index..];
        if (burst.len < nr.pbch.lookahead) continue;
        const decoded = try nr.pbch.decodeSsb(burst, candidate.pci.?, candidate.cfo_hz, profile, nr.pbch.LMax.forProfile(profile));
        report.mib = nr.manifest.DecodeRow.init(candidate, decoded);
        break;
    }

    var writer = std.Io.Writer.fixed(&json_buf);
    try std.json.Stringify.value(&report, .{}, &writer);
    return writer.end;
}

const testing = std.testing;

fn parseReport(len: usize) !std.json.Parsed(Report) {
    try testing.expect(len > 0 and len <= json_buf.len);
    return std.json.parseFromSlice(Report, testing.allocator, truffe_json_ptr()[0..len], .{ .allocate = .alloc_always });
}

test "both profiles recover the encoded MIB and report the blind timing and CFO evidence" {
    truffe_init();
    truffe_init();
    try testing.expectEqual(16_384, truffe_max_samples());

    for (nr.Profile.supported, 0..) |profile, i| {
        const code: u32 = @intCast(i);
        const pci: u16 = if (i == 0) 127 else 793;
        const cfo: f64 = if (i == 0) 3750 else -12500;
        const sfn: u10 = if (i == 0) 642 else 750;
        const parsed = try parseReport(truffe_run_synthetic(code, 8192, 4096, pci, cfo, 0, 0, 0, 0, sfn, 42));
        defer parsed.deinit();
        const r = parsed.value;
        try testing.expectEqualStrings(nr.version, r.version);
        try testing.expectEqualStrings(profile.name, r.profile);
        try testing.expectEqual(profile.sample_rate_hz, r.sample_rate_hz);
        try testing.expectEqual(8192, r.sample_count);
        try testing.expectEqual(7681, r.windows);
        try testing.expectApproxEqAbs(@as(f64, if (i == 0) 16 else 8) / 15, r.duration_ms, 1e-12);
        try testing.expectEqual(1, r.candidates.len);

        const c = r.candidates[0];
        try testing.expectEqual(.candidate_pci, c.status);
        try testing.expectEqual(pci, c.pci);
        try testing.expectEqual(4096, c.sample_index);
        try testing.expectApproxEqAbs(cfo, c.cfo_hz, 0.01);
        try testing.expectEqual(c.cfo_hz, r.cfo_trace.?.final_hz);
        try testing.expectEqual(c.score, std.mem.max(f64, &r.coarse_grid));
        try testing.expectEqual(c.sss_score.?, r.sss_spectrum.?[pci / 3]);
        const best = std.mem.findMax(f64, &r.trace.scores);
        try testing.expectEqual(r.max_score, r.trace.scores[best]);
        try testing.expectEqual(c.sample_index, r.trace.indices[best]);

        const mib = r.mib.?;
        try testing.expect(mib.crc_ok and mib.dmrs_score > 0 and mib.dmrs_margin > 0);
        try testing.expectEqual(sfn, mib.sfn);
        try testing.expectEqual(0, mib.ssb_index);
        try testing.expectEqual(0, mib.half_frame);
        try testing.expectEqual(@as(u1, @intCast(code)), mib.subcarrier_spacing_common);
        try testing.expectEqual(@as(u5, if (i == 0) 10 else 22), mib.k_ssb);
        try testing.expectEqual(@as(u8, if (i == 0) 16 else 164), mib.pdcch_config_sib1);
        try testing.expectEqual(1, mib.cell_barred);
    }
}

test "equalization improves dense6 and dense8 SSS scores without changing PSS evidence" {
    for ([_]u32{ 2, 3 }) |mode| {
        const plain = try parseReport(truffe_run_synthetic(0, 4096, nr.nr_sync.fft_size, 127, 0, 0, 0, mode, 0, -1, 42));
        defer plain.deinit();
        const equalized = try parseReport(truffe_run_cf32(0, 4096 * 8, 1));
        defer equalized.deinit();

        try testing.expect(!plain.value.equalize and equalized.value.equalize);
        try testing.expectEqualDeep(plain.value.trace, equalized.value.trace);
        const a = plain.value.candidates[0];
        const b = equalized.value.candidates[0];
        try testing.expectEqual(127, a.pci);
        try testing.expectEqual(a.pci, b.pci);
        try testing.expectEqual(a.sss_score.?, plain.value.sss_spectrum.?[42]);
        try testing.expectEqual(b.sss_score.?, equalized.value.sss_spectrum.?[42]);
        try testing.expect(b.sss_score.? > a.sss_score.?);
    }
}

test "seeded noisy SSB replays byte for byte as cf32, with partial blocks gated by lookahead" {
    const start = nr.nr_sync.fft_size;
    const len = truffe_run_synthetic(0, max_samples, start, 1007, 0, 20, 1, 1, 1, 1023, 10);
    const parsed = try parseReport(len);
    defer parsed.deinit();
    try testing.expectEqual(1023, parsed.value.mib.?.sfn);
    const expected = try testing.allocator.dupe(u8, truffe_json_ptr()[0..len]);
    defer testing.allocator.free(expected);
    try testing.expectEqual(len, truffe_run_cf32(0, cf32_buf.len, 1));
    try testing.expectEqualStrings(expected, truffe_json_ptr()[0..len]);

    const short = try parseReport(truffe_run_cf32(0, (start + nr.pbch.lookahead - 1) * nr.iq.pair_bytes, 1));
    defer short.deinit();
    try testing.expectEqual(1007, short.value.candidates[0].pci);
    try testing.expectEqual(null, short.value.mib);
    const pss = try parseReport(truffe_run_cf32(0, (start + nr.nr_sync.fft_size) * nr.iq.pair_bytes, 1));
    defer pss.deinit();
    try testing.expectEqual(.incomplete_window, pss.value.candidates[0].status);
    try testing.expectEqual(null, pss.value.sss_spectrum);
}

test "noise and silence preserve the pre-threshold trace without a candidate or stale diagnostics" {
    const noise = try parseReport(truffe_run_synthetic(0, 8192, 0, noise_only, 0, 0, 0, 0, 0, -1, 42));
    defer noise.deinit();
    try testing.expectEqual(0, noise.value.candidates.len);
    try testing.expect(noise.value.max_score > 0 and noise.value.max_score < detector.min_score);
    try testing.expectEqual(noise.value.max_score, std.mem.max(f64, &noise.value.trace.scores));
    try testing.expectEqual(null, noise.value.cfo_trace);
    try testing.expectEqual(null, noise.value.sss_spectrum);
    try testing.expectEqual(null, noise.value.mib);

    const symbol_bytes = nr.nr_sync.fft_size * nr.iq.pair_bytes;
    @memset(truffe_cf32_ptr()[0..symbol_bytes], 0);
    const silence = try parseReport(truffe_run_cf32(1, symbol_bytes, 0));
    defer silence.deinit();
    try testing.expectEqual(1, silence.value.windows);
    try testing.expectEqual(0, silence.value.max_score);
    try testing.expectEqual(0, silence.value.candidates.len);
}

test "reject invalid lengths, non-finite I/Q, invalid codes and incomplete synthetic bursts" {
    const symbol_bytes = nr.nr_sync.fft_size * nr.iq.pair_bytes;
    for ([_]usize{ 0, symbol_bytes - nr.iq.pair_bytes, symbol_bytes + 1, cf32_buf.len + nr.iq.pair_bytes, std.math.maxInt(usize) }) |len|
        try testing.expectEqual(0, truffe_run_cf32(0, len, 0));
    try testing.expectEqual(0, truffe_run_cf32(2, 4096, 0));
    try testing.expectEqual(0, truffe_run_cf32(0, 4096, 2));
    @memset(truffe_cf32_ptr()[0..4096], 0);
    for ([_]f32{ std.math.nan(f32), std.math.inf(f32) }) |bad| {
        std.mem.writeInt(u32, truffe_cf32_ptr()[4092..4096], @bitCast(bad), .little);
        try testing.expectEqual(0, truffe_run_cf32(0, 4096, 0));
    }

    for ([_]usize{ nr.nr_sync.fft_size - 1, max_samples + 1 }) |n|
        try testing.expectEqual(0, truffe_run_synthetic(0, n, 0, noise_only, 0, 0, 0, 0, 0, -1, 0));
    for ([_]i32{ -2, 1024 }) |sfn|
        try testing.expectEqual(0, truffe_run_synthetic(0, 4096, 36, 0, 0, 0, 0, 0, 0, sfn, 0));
    for ([_]usize{ 35, 4096 - nr.pbch.lookahead + 1, std.math.maxInt(usize) }) |start|
        try testing.expectEqual(0, truffe_run_synthetic(0, 4096, start, 0, 0, 0, 0, 0, 0, -1, 0));
    try testing.expectEqual(0, truffe_run_synthetic(2, 4096, 36, 0, 0, 0, 0, 0, 0, -1, 0));
    try testing.expectEqual(0, truffe_run_synthetic(0, 4096, 36, 1008, 0, 0, 0, 0, 0, -1, 0));
    try testing.expectEqual(0, truffe_run_synthetic(0, 4096, 36, 0, 0, 0, 2, 0, 0, -1, 0));
    try testing.expectEqual(0, truffe_run_synthetic(0, 4096, 36, 0, 0, 0, 0, 4, 0, -1, 0));
    try testing.expectEqual(0, truffe_run_synthetic(0, 4096, 36, 0, 0, 0, 0, 0, 2, -1, 0));
    try testing.expectEqual(0, truffe_run_synthetic(0, 4096, 36, 0, std.math.nan(f64), 0, 0, 0, 0, -1, 0));
    try testing.expectEqual(0, truffe_run_synthetic(0, 4096, 36, 0, 0, std.math.inf(f64), 1, 0, 0, -1, 0));
    try testing.expectEqual(0, truffe_run_synthetic(0, 8192, 4096, noise_only, std.math.nan(f64), 0, 0, 0, 0, -1, 42));
    try testing.expectEqual(0, truffe_run_synthetic(0, 8192, 4096, noise_only, 0, std.math.inf(f64), 1, 0, 0, -1, 42));
}
