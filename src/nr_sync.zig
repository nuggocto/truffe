const std = @import("std");
const nr = @import("root.zig");
const Complex = nr.Complex;
const dft = nr.dft;
const profile = nr.Profile.fr1_15khz_case_a;
const length = nr.pss_len;
pub const Symbol = [profile.fft_size]Complex;
pub const Sequence = [length]i8;
pub const coarse_cfo_grid = profile.coarseCfoGrid();

pub fn correction(cfo_hz: f64, k: usize) Complex {
    return correctionForProfile(profile, cfo_hz, k);
}

pub fn correctionForProfile(p: nr.Profile, cfo_hz: f64, k: usize) Complex {
    return Complex.expI(-2 * std.math.pi * cfo_hz * @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(p.sample_rate_hz)));
}

fn mSequence(seed: [7]u1, tap: usize) Sequence {
    var bits: [length]u1 = undefined;
    bits[0..7].* = seed;
    for (0..length - 7) |i| bits[i + 7] = bits[i] ^ bits[i + tap];

    var signs: Sequence = undefined;
    for (&signs, bits) |*sign, bit| sign.* = if (bit == 0) 1 else -1;
    return signs;
}

pub fn pss(n_id_2: u8, out: *Sequence) nr.CellIdError!void {
    if (n_id_2 >= nr.n_id_2_count) return error.InvalidCellId;

    const x = mSequence(.{ 0, 1, 1, 0, 1, 1, 1 }, 4);
    for (out, 0..) |*d, n| d.* = x[(n + 43 * n_id_2) % length];
}

pub const sss_x0 = mSequence(.{ 1, 0, 0, 0, 0, 0, 0 }, 4);
pub const sss_x1 = mSequence(.{ 1, 0, 0, 0, 0, 0, 0 }, 1);

pub fn sssM0(n_id_1: u16, n_id_2: u8) usize {
    return 15 * (n_id_1 / 112) + 5 * n_id_2;
}

pub fn sss(n_id_1: u16, n_id_2: u8, out: *Sequence) nr.CellIdError!void {
    _ = try nr.computePci(n_id_1, n_id_2);
    const m0 = sssM0(n_id_1, n_id_2);
    const m1 = n_id_1 % 112;
    for (out, 0..) |*d, n| d.* = sss_x0[(n + m0) % length] * sss_x1[(n + m1) % length];
}

pub fn ssbBin(k: usize) usize {
    return dft.signedBinToIndex(@as(isize, @intCast(k)) - nr.ssb_subcarrier_count / 2, profile.fft_size);
}

pub fn syncBin(n: usize) usize {
    std.debug.assert(n < length);
    return ssbBin(profile.sync_first_ssb_subcarrier + n);
}

pub fn pssSymbol(n_id_2: u8, out: *Symbol) !void {
    var sequence: Sequence = undefined;
    try pss(n_id_2, &sequence);

    @memset(out, .{});
    for (sequence, 0..) |sign, n| out[syncBin(n)].re = @floatFromInt(sign);
    nr.fft.Plan(profile.fft_size).transformInPlace(out, .inverse);
}

pub const PssTemplates = struct {
    symbols: [nr.n_id_2_count]Symbol,
    conjugates: [nr.n_id_2_count]Symbol,
    rotated_conjugates: [coarse_cfo_grid.len][nr.n_id_2_count]Symbol,
    energies: [nr.n_id_2_count]f64,

    pub fn init(self: *PssTemplates) void {
        for (&self.symbols, &self.conjugates, &self.energies, 0..) |*symbol, *conjugates, *energy, id| {
            pssSymbol(@intCast(id), symbol) catch unreachable;
            energy.* = 0;
            for (symbol, conjugates) |x, *c| {
                c.* = x.conj();
                energy.* += x.magSq();
            }
            // Both grids rotate by k / (6 * 512) cycles per sample.
            for (&self.rotated_conjugates, coarse_cfo_grid) |*bank, hz| {
                for (&bank[id], conjugates, 0..) |*r, c, k| r.* = c.mul(correction(hz, k));
            }
        }
    }
};

test "all PSS and selected SSS signs match independent vectors" {
    const Vectors = struct {
        source: []const u8,
        pss: [3]Sequence,
        sss: [3]struct { pci: u16, signs: Sequence },
    };
    const vectors = try std.json.parseFromSlice(Vectors, std.testing.allocator, @embedFile("sync_vectors"), .{});
    defer vectors.deinit();

    var actual: Sequence = undefined;
    for (vectors.value.pss, 0..) |expected, id| {
        try pss(@intCast(id), &actual);
        try std.testing.expectEqualSlices(i8, &expected, &actual);
    }
    for (vectors.value.sss) |expected| {
        try sss(expected.pci / 3, @intCast(expected.pci % 3), &actual);
        try std.testing.expectEqualSlices(i8, &expected.signs, &actual);
    }
    try std.testing.expectError(error.InvalidCellId, pss(3, &actual));
    try std.testing.expectError(error.InvalidCellId, sss(336, 0, &actual));
}

test "PSS balance and periodic autocorrelation" {
    for (0..3) |id| {
        var seq: Sequence = undefined;
        try pss(@intCast(id), &seq);
        try std.testing.expectEqual(63, std.mem.countScalar(i8, &seq, 1));
        for (0..length) |lag| {
            var correlation: i32 = 0;
            for (seq, 0..) |sign, i| correlation += sign * seq[(i + lag) % length];
            try std.testing.expectEqual(@as(i32, if (lag == 0) 127 else -1), correlation);
        }
    }
}

test "SS reference is at DC and templates exclude the cyclic prefix" {
    try std.testing.expectEqual(448, syncBin(0));
    try std.testing.expectEqual(511, syncBin(63));
    try std.testing.expectEqual(0, syncBin(64));
    try std.testing.expectEqual(62, syncBin(126));

    const templates = try std.testing.allocator.create(PssTemplates);
    defer std.testing.allocator.destroy(templates);
    templates.init();
    for (templates.energies) |energy| try std.testing.expectApproxEqAbs(127.0 / 512.0, energy, 1e-13);
}
