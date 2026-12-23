const std = @import("std");
const nr = @import("root.zig");
const Complex = nr.Complex;
const profile = nr.Profile.fr1_15khz_case_a;
const cp = profile.cpLenForSlotSymbol(profile.ssb_first_symbol_in_slot);

pub const Waveform = union(enum) {
    pss: struct { pss_useful_start: usize, n_id_2: u8, gain: Complex },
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
        .pss => |burst| {
            const start = burst.pss_useful_start;
            if (start < cp or start > samples.len or samples.len - start < profile.fft_size)
                return error.IncompletePssBurst;
            if (!std.math.isFinite(burst.gain.re) or !std.math.isFinite(burst.gain.im))
                return error.NonFiniteSample;

            const symbol = samples[start..][0..profile.fft_size];
            try nr.nr_sync.pssSymbol(burst.n_id_2, symbol);
            for (symbol) |*x| x.* = x.mul(burst.gain);
            @memcpy(samples[start - cp .. start], symbol[symbol.len - cp ..]);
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
