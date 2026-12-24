const std = @import("std");
const nr = @import("root.zig");
const Complex = nr.Complex;
const profile = nr.Profile.fr1_15khz_case_a;
const cp = profile.cpLenForSlotSymbol(profile.ssb_first_symbol_in_slot);

pub const Tap = struct { delay: usize, gain: Complex };

pub const Impairments = struct {
    cfo_hz: f64 = 0,
    snr_db: ?f64 = null,
    seed: u64 = 0,
    taps: []const Tap = &.{},

    fn apply(self: Impairments, sample_rate_hz: u32, samples: []Complex, gain: Complex, beta_pss: f64) !void {
        if (!std.math.isFinite(self.cfo_hz)) return error.InvalidCfo;
        if (self.taps.len != 0) try applyMultipath(samples, self.taps);

        if (self.cfo_hz != 0) {
            const rate: f64 = @floatFromInt(sample_rate_hz);
            const step = 2 * std.math.pi * @rem(self.cfo_hz, rate) / rate;
            for (samples, 0..) |*x, i| x.* = x.mul(Complex.expI(step * @as(f64, @floatFromInt(i))));
        }

        if (self.snr_db) |snr| {
            if (!std.math.isFinite(snr)) return error.InvalidSnr;
            // Reference the clean useful PSS so padding and channel delays don't change the noise floor.
            const power = gain.magSq() * beta_pss * beta_pss * nr.pss_len / (profile.fft_size * profile.fft_size);
            if (!std.math.isFinite(power) or power <= 0) return error.InvalidSnr;
            const sigma = @sqrt(power * std.math.pow(f64, 10, -snr / 10) / 2);
            if (!std.math.isFinite(sigma)) return error.InvalidSnr;
            addNoise(samples, sigma, self.seed);
        }
    }
};

fn applyMultipath(samples: []Complex, taps: []const Tap) !void {
    var power: f64 = 0;
    for (taps) |tap| power += tap.gain.magSq();
    if (!std.math.isFinite(power) or power <= 0) return error.InvalidTaps;
    const scale = 1 / @sqrt(power);

    // Walking backwards keeps every causal input, including delay zero, intact until its last use.
    var n = samples.len;
    while (n > 0) {
        n -= 1;
        var sum: Complex = .{};
        for (taps) |tap| {
            if (n >= tap.delay) sum = sum.add(tap.gain.scale(scale).mul(samples[n - tap.delay]));
        }
        samples[n] = sum;
    }
}

fn addNoise(samples: []Complex, sigma: f64, seed: u64) void {
    var prng = std.Random.DefaultPrng.init(seed);
    const rng = prng.random();
    for (samples) |*x| x.* = x.add(.{ .re = sigma * rng.floatNorm(f64), .im = sigma * rng.floatNorm(f64) });
}

pub const Burst = struct {
    profile: nr.Profile = nr.Profile.fr1_15khz_case_a,
    pss_useful_start: usize,
    n_id_2: u8,
    n_id_1: u16 = 42,
    gain: Complex,
    beta_pss: f64 = 1,
    impairments: Impairments = .{},

    fn write(self: Burst, samples: []Complex, kind: std.meta.Tag(Waveform)) !void {
        const start = self.pss_useful_start;
        const stride = cp + profile.fft_size;
        const required = switch (kind) {
            .pss => profile.fft_size,
            .pss_sss => profile.sssLookaheadSamples(),
            .ssb => nr.ssb_symbol_count * stride - cp,
            else => unreachable,
        };
        if (start < cp or start > samples.len or samples.len - start < required)
            return error.IncompletePssBurst;
        if (!std.math.isFinite(self.gain.re) or !std.math.isFinite(self.gain.im))
            return error.NonFiniteSample;
        if (self.beta_pss != 1 and self.beta_pss != std.math.sqrt2) return error.InvalidPssScale;

        const pss = samples[start..][0..profile.fft_size];
        try nr.nr_sync.pssSymbol(self.n_id_2, pss);
        applyGainAndPrefix(samples, start, self.gain.scale(self.beta_pss));
        if (kind == .pss) return;

        var sequence: nr.nr_sync.Sequence = undefined;
        try nr.nr_sync.sss(self.n_id_1, self.n_id_2, &sequence);
        const sss_start = start + profile.sssUsefulOffsetSamples();
        for (sequence, 0..) |sign, n|
            samples[sss_start + nr.nr_sync.syncBin(n)].re = @floatFromInt(sign);

        if (kind == .ssb) {
            const pci = try nr.computePci(self.n_id_1, self.n_id_2);
            // First SSB in half-frame zero. An all-zero coded bit stream leaves the scrambler bits.
            var data = Gold.init(pci);
            var dmrs = Gold.init(2048 * (@as(u31, pci) / 4 + 1) + 64 + pci % 4);
            for (1..nr.ssb_symbol_count) |l| {
                const bins = samples[start + l * stride ..][0..profile.fft_size];
                for (0..nr.ssb_subcarrier_count) |k| {
                    if (l == 2 and k >= 48 and k < 192) continue;
                    bins[nr.nr_sync.ssbBin(k)] = if (k % 4 == pci % 4) dmrs.qpsk() else data.qpsk();
                }
            }
        }

        for (1..nr.ssb_symbol_count) |l| {
            if (kind == .pss_sss and l != 2) continue;
            const offset = start + l * stride;
            nr.fft.Plan(profile.fft_size).transformInPlace(samples[offset..][0..profile.fft_size], .inverse);
            applyGainAndPrefix(samples, offset, self.gain);
        }
    }
};

fn applyGainAndPrefix(samples: []Complex, start: usize, gain: Complex) void {
    const symbol = samples[start..][0..profile.fft_size];
    for (symbol) |*x| x.* = x.mul(gain);
    @memcpy(samples[start - cp .. start], symbol[symbol.len - cp ..]);
}

const Gold = struct {
    x1: u31 = 1,
    x2: u31,

    fn init(seed: u31) Gold {
        var g: Gold = .{ .x2 = seed };
        for (0..1600) |_| _ = g.next();
        return g;
    }

    fn next(self: *Gold) u1 {
        const a = self.x1;
        const b = self.x2;
        self.x1 = (a >> 1) | ((a ^ (a >> 3)) << 30);
        self.x2 = (b >> 1) | ((b ^ (b >> 1) ^ (b >> 2) ^ (b >> 3)) << 30);
        return @truncate(a ^ b);
    }

    fn qpsk(self: *Gold) Complex {
        const level = 1.0 / std.math.sqrt2;
        const re: f64 = if (self.next() == 0) level else -level;
        const im: f64 = if (self.next() == 0) level else -level;
        return .{ .re = re, .im = im };
    }
};

pub const Waveform = union(enum) {
    pss: Burst,
    pss_sss: Burst,
    ssb: Burst,
    silence,
    impulse: usize,
    tone: isize,
    noise: struct { rms: f64 = 1, seed: u64 = 0 },
};

/// The impulse index is in samples. The tone frequency is a signed DFT bin.
pub fn generate(waveform: Waveform, samples: []Complex) !void {
    @memset(samples, .{});
    switch (waveform) {
        .silence => {},
        .impulse => |index| {
            if (index >= samples.len) return error.ImpulseOutOfRange;
            samples[index].re = 1;
        },
        .tone => |bin| {
            // Wrap in integer arithmetic so extreme signed bins do not lose low bits in f64.
            const wrapped = nr.dft.signedBinToIndex(bin, profile.fft_size);
            const step = 2 * std.math.pi / @as(f64, @floatFromInt(profile.fft_size));
            for (samples, 0..) |*x, i| {
                const phase_bin = (wrapped * (i % profile.fft_size)) % profile.fft_size;
                x.* = Complex.expI(step * @as(f64, @floatFromInt(phase_bin)));
            }
        },
        .noise => |noise| {
            if (!std.math.isFinite(noise.rms) or noise.rms <= 0) return error.InvalidNoiseRms;
            addNoise(samples, noise.rms / std.math.sqrt2, noise.seed);
        },
        .pss, .pss_sss, .ssb => |burst| {
            try burst.write(samples, std.meta.activeTag(waveform));
            try burst.impairments.apply(burst.profile.sample_rate_hz, samples, burst.gain, burst.beta_pss);
        },
    }
}

test "burst needs room for both the cyclic prefix and the useful symbol" {
    var samples: [548]Complex = undefined;
    for ([_]usize{ 35, 37, std.math.maxInt(usize) }) |start| {
        try std.testing.expectError(error.IncompletePssBurst, generate(.{ .pss = .{
            .pss_useful_start = start,
            .n_id_2 = 1,
            .gain = .{ .re = 1 },
        } }, &samples));
    }
}

test "large signed tone bins alias accurately modulo the FFT size" {
    var large: [8]Complex = undefined;
    var reference: [8]Complex = undefined;

    try generate(.{ .tone = std.math.maxInt(isize) }, &large);
    try generate(.{ .tone = -1 }, &reference);
    for (large, reference) |got, want| {
        try std.testing.expectApproxEqAbs(want.re, got.re, 1e-12);
        try std.testing.expectApproxEqAbs(want.im, got.im, 1e-12);
    }

    try generate(.{ .tone = std.math.minInt(isize) }, &large);
    try generate(.{ .tone = 0 }, &reference);
    for (large, reference) |got, want| {
        try std.testing.expectApproxEqAbs(want.re, got.re, 1e-12);
        try std.testing.expectApproxEqAbs(want.im, got.im, 1e-12);
    }
}

test "AWGN replays and references the useful PSS even with padding and PSS boost" {
    const samples = try std.testing.allocator.alloc(Complex, 38_400);
    defer std.testing.allocator.free(samples);
    const replay = try std.testing.allocator.alloc(Complex, samples.len);
    defer std.testing.allocator.free(replay);

    var burst: Burst = .{
        .pss_useful_start = 4096,
        .n_id_2 = 2,
        .gain = .{ .re = 0.3, .im = -0.4 },
        .beta_pss = std.math.sqrt2,
        .impairments = .{ .seed = 19, .snr_db = -4 },
    };
    try generate(.{ .ssb = burst }, samples);
    try generate(.{ .ssb = burst }, replay);
    try std.testing.expectEqualSlices(Complex, samples, replay);

    burst.impairments = .{};
    try generate(.{ .ssb = burst }, replay);
    var noise_energy: f64 = 0;
    for (samples, replay) |noisy, clean| noise_energy += noisy.sub(clean).magSq();
    var pss_energy: f64 = 0;
    for (replay[4096..][0..512]) |x| pss_energy += x.magSq();
    const snr = 10 * @log10((pss_energy / 512) / (noise_energy / 38_400));
    try std.testing.expectApproxEqAbs(-4, snr, 0.1);
}

test "causal convolution preserves earlier inputs and normalizes complex taps" {
    const input = [_]Complex{ .{ .re = 5 }, .{ .re = 10 }, .{ .re = -5 }, .{} };
    var samples = input;
    try applyMultipath(&samples, &.{
        .{ .delay = 0, .gain = .{ .re = 3 } },
        .{ .delay = 1, .gain = .{ .im = 4 } },
    });
    for (samples, [_]Complex{ .{ .re = 3 }, .{ .re = 6, .im = 4 }, .{ .re = -3, .im = 8 }, .{ .im = -4 } }) |x, want|
        try std.testing.expect(x.sub(want).mag() < 1e-12);

    samples = input;
    try applyMultipath(&samples, &.{
        .{ .delay = 2, .gain = .{ .re = -2 } },
        .{ .delay = 0, .gain = .{ .re = 1 } },
        .{ .delay = 1, .gain = .{ .re = 2 } },
    });
    for (samples, [_]f64{ 5, 20, 5, -30 }) |x, want|
        try std.testing.expectApproxEqAbs(want / 3, x.re, 1e-12);
}

test "positive CFO advances phase from sample zero including the prefix" {
    var clean: [548]Complex = undefined;
    var shifted: [548]Complex = undefined;
    var burst: Burst = .{ .pss_useful_start = 36, .n_id_2 = 0, .gain = .{ .im = 1 } };
    try generate(.{ .pss = burst }, &clean);
    burst.impairments.cfo_hz = 7500;
    try generate(.{ .pss = burst }, &shifted);
    try std.testing.expectEqual(clean[0], shifted[0]);
    try std.testing.expect(shifted[256].sub(clean[256].mul(.{ .im = 1 })).mag() < 1e-14);
    try std.testing.expect(shifted[512].add(clean[512]).mag() < 1e-14);
}

test "invalid noise, channel and frequency values are rejected" {
    var samples: [548]Complex = undefined;
    for ([_]f64{ 0, -1, std.math.inf(f64), std.math.nan(f64) }) |rms|
        try std.testing.expectError(error.InvalidNoiseRms, generate(.{ .noise = .{ .rms = rms } }, &samples));
    var burst: Burst = .{ .pss_useful_start = 36, .n_id_2 = 0, .gain = .{ .re = 1 } };
    burst.impairments.cfo_hz = std.math.nan(f64);
    try std.testing.expectError(error.InvalidCfo, generate(.{ .pss = burst }, &samples));
    burst.impairments = .{ .snr_db = std.math.inf(f64) };
    try std.testing.expectError(error.InvalidSnr, generate(.{ .pss = burst }, &samples));
    burst.gain = .{};
    burst.impairments = .{ .snr_db = 0 };
    try std.testing.expectError(error.InvalidSnr, generate(.{ .pss = burst }, &samples));
    burst.gain = .{ .re = 1 };
    for ([_]f64{ 0, std.math.inf(f64), std.math.nan(f64) }) |im| {
        burst.impairments = .{ .taps = &.{.{ .delay = 0, .gain = .{ .im = im } }} };
        try std.testing.expectError(error.InvalidTaps, generate(.{ .pss = burst }, &samples));
    }
}
