const std = @import("std");
const nr = @import("root.zig");
const Complex = nr.Complex;
const profile = nr.Profile.fr1_15khz_case_a;
const cp = profile.cpLenForSlotSymbol(profile.ssb_first_symbol_in_slot);

pub const Burst = struct {
    pss_useful_start: usize,
    n_id_2: u8,
    n_id_1: u16 = 42,
    gain: Complex,
    beta_pss: f64 = 1,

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
        .pss, .pss_sss, .ssb => |burst| try burst.write(samples, std.meta.activeTag(waveform)),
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
