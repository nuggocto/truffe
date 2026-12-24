//! FR1 PBCH, TS 38.211 sections 7.3.3 and 7.4.1.4, TS 38.212 section 7.1.
const std = @import("std");
const nr = @import("root.zig");
const sync = nr.nr_sync;
const Complex = nr.Complex;
const polar = @import("pbch_polar.zig");

const fft_size = nr.Profile.fr1_15khz_case_a.fft_size;
const stride = fft_size + nr.Profile.fr1_15khz_case_a.cp_len_short_samples;
pub const lookahead = 3 * stride + fft_size;

pub const LMax = enum(u8) {
    four = 4,
    eight = 8,

    pub fn forProfile(profile: nr.Profile) LMax {
        return if (profile.subcarrier_spacing_hz == 15000) .four else .eight;
    }
};

/// Single-bit enumerations retain their TS 38.331 wire values.
pub const Mib = struct {
    sfn: u10,
    ssb_index: u3 = 0,
    half_frame: u1 = 0,
    k_ssb: u5 = 0,
    subcarrier_spacing_common: u1 = 0,
    dmrs_type_a_position: u1 = 0,
    pdcch_config_sib1: u8 = 0,
    cell_barred: u1 = 1,
    intra_freq_reselection: u1 = 0,
    spare: u1 = 0,

    pub fn dmrsIndex(self: Mib, l_max: LMax) !u3 {
        if (self.ssb_index >= @backingInt(l_max)) return error.InvalidSsbIndex;
        return if (l_max == .four) self.ssb_index + 4 * @as(u3, self.half_frame) else self.ssb_index;
    }
};

// Table 7.1.1-1 consumes SFN, half-frame, extra bits, then the remaining MIB fields.
// Listing them least significant first makes bit 31 the first input to G on every host.
const InterleaverInput = packed struct(u32) {
    spare: u1,
    intra_freq_reselection: u1,
    cell_barred: u1,
    pdcch_config_sib1: u8,
    dmrs_type_a_position: u1,
    k_low: u4,
    subcarrier_spacing_common: u1,
    choice: u1 = 0,
    reserved: u2 = 0,
    k_high: u1,
    half_frame: u1,
    sfn: u10,
};

const g = [32]u8{ 16, 23, 18, 17, 8, 30, 10, 6, 24, 7, 0, 5, 3, 2, 1, 4, 9, 11, 12, 13, 14, 15, 19, 20, 21, 22, 25, 26, 27, 28, 29, 31 };

fn scramblePayload(bits: *polar.Payload, pci: u16) void {
    var gold = sync.Gold.init(pci);
    const v = 2 * @as(usize, bits[6]) + bits[24];
    gold.skip(29 * v);
    for (bits, 0..) |*bit, i| {
        if (i != 0 and i != 6 and i != 24) bit.* ^= gold.next();
    }
}

fn payload(mib: Mib, pci: u16) polar.Payload {
    const input: InterleaverInput = .{
        .sfn = mib.sfn,
        .half_frame = mib.half_frame,
        .k_high = @truncate(mib.k_ssb >> 4),
        .subcarrier_spacing_common = mib.subcarrier_spacing_common,
        .k_low = @truncate(mib.k_ssb),
        .dmrs_type_a_position = mib.dmrs_type_a_position,
        .pdcch_config_sib1 = mib.pdcch_config_sib1,
        .cell_barred = mib.cell_barred,
        .intra_freq_reselection = mib.intra_freq_reselection,
        .spare = mib.spare,
    };
    const word: u32 = @bitCast(input);
    var bits: polar.Payload = undefined;
    for (g, 0..) |pos, i| bits[pos] = @truncate(word >> @intCast(31 - i));
    scramblePayload(&bits, pci);
    return bits;
}

fn unpack(scrambled: polar.Payload, pci: u16, index: u3, l_max: LMax) ?Mib {
    var bits = scrambled;
    scramblePayload(&bits, pci);
    var word: u32 = 0;
    for (g) |pos| word = (word << 1) | bits[pos];
    const input: InterleaverInput = @bitCast(word);
    if (input.choice != 0 or input.reserved != 0) return null;
    const mib: Mib = .{
        .sfn = input.sfn,
        .ssb_index = ssbIndex(index, l_max),
        .half_frame = input.half_frame,
        .k_ssb = (@as(u5, input.k_high) << 4) | input.k_low,
        .subcarrier_spacing_common = input.subcarrier_spacing_common,
        .dmrs_type_a_position = input.dmrs_type_a_position,
        .pdcch_config_sib1 = input.pdcch_config_sib1,
        .cell_barred = input.cell_barred,
        .intra_freq_reselection = input.intra_freq_reselection,
        .spare = input.spare,
    };
    if ((mib.dmrsIndex(l_max) catch return null) != index) return null;
    return mib;
}

fn ssbIndex(index: u3, l_max: LMax) u3 {
    return if (l_max == .four) index % 4 else index;
}

fn channelGold(pci: u16, ssb_index: u3) sync.Gold {
    var gold = sync.Gold.init(pci);
    gold.skip(polar.e * @as(usize, ssb_index));
    return gold;
}

pub fn dmrsGold(pci: u16, index: u3) sync.Gold {
    const i = @as(u31, index) + 1;
    return sync.Gold.init(2048 * i * (@as(u31, pci) / 4 + 1) + 64 * i + pci % 4);
}

/// A null MIB preserves the original teaching waveform's all-zero coded stream.
pub fn encode(pci: u16, mib: ?Mib, l_max: LMax) ![polar.e]u1 {
    if (pci >= nr.pci_count) return error.InvalidCellId;
    var bits: [polar.e]u1 = @splat(0);
    if (mib) |m| {
        _ = try m.dmrsIndex(l_max);
        bits = polar.encode(payload(m, pci));
    }
    var gold = channelGold(pci, if (mib) |m| m.ssb_index else 0);
    for (&bits) |*bit| bit.* ^= gold.next();
    return bits;
}

const Span = struct { symbol: usize, first: usize, end: usize };
const spans = [_]Span{
    .{ .symbol = 1, .first = 0, .end = 240 },
    .{ .symbol = 2, .first = 0, .end = 48 },
    .{ .symbol = 2, .first = 192, .end = 240 },
    .{ .symbol = 3, .first = 0, .end = 240 },
};

/// Write only PBCH and its pilots into the generator's frequency-domain symbols.
pub fn mapSymbols(samples: []Complex, pci: u16, mib: ?Mib, l_max: LMax) !void {
    if (samples.len < lookahead) return error.IncompleteSsb;
    const bits = try encode(pci, mib, l_max);
    var dmrs = dmrsGold(pci, if (mib) |m| try m.dmrsIndex(l_max) else 0);
    var bit: usize = 0;
    for (spans) |span| {
        const bins = samples[span.symbol * stride ..][0..fft_size];
        for (span.first..span.end) |k| {
            const y = &bins[sync.ssbBin(k)];
            if (k % 4 == pci % 4) {
                y.* = dmrs.qpsk();
            } else {
                y.* = sync.modulate(bits[bit], bits[bit + 1]);
                bit += 2;
            }
        }
    }
}

const Grid = [3][nr.ssb_subcarrier_count]Complex;
const Pilots = [144]Complex;

fn estimatePilots(grid: *const Grid, pci: u16, index: u3) Pilots {
    var gold = dmrsGold(pci, index);
    var pilots: Pilots = undefined;
    var j: usize = 0;
    for (spans) |span| {
        var k: usize = span.first + pci % 4;
        while (k < span.end) : (k += 4) {
            pilots[j] = grid[span.symbol - 1][k].mulConj(gold.qpsk());
            j += 1;
        }
    }
    return pilots;
}

const Hypothesis = struct {
    index: u3,
    score: f64,
};

fn differentialScore(pilots: *const Pilots) f64 {
    var sum: Complex = .{};
    var energy: f64 = 0;
    // Do not correlate across symbol boundaries. Each symbol can have its own common phase.
    for ([_]usize{ 0, 84 }) |offset| {
        const h = pilots[offset..][0..60];
        for (h, 0..) |x, i| {
            if (i != 0) sum = sum.add(x.mulConj(h[i - 1]));
            energy += x.magSq();
        }
    }
    return if (energy > 0) sum.mag() / energy else 0;
}

fn rankDmrs(grid: *const Grid, pci: u16) [2]Hypothesis {
    var top: [2]Hypothesis = @splat(.{ .index = 0, .score = -1 });
    for (0..8) |i| {
        const pilots = estimatePilots(grid, pci, @intCast(i));
        const candidate: Hypothesis = .{ .index = @intCast(i), .score = differentialScore(&pilots) };
        if (candidate.score > top[0].score) {
            top[1] = top[0];
            top[0] = candidate;
        } else if (candidate.score > top[1].score) {
            top[1] = candidate;
        }
    }
    return top;
}

fn interpolate(h: []const Complex, k: usize, offset: usize) Complex {
    const distance = k -| offset;
    const left = distance / 4;
    if (left + 1 >= h.len) return h[h.len - 1];
    const weight = @as(f64, @floatFromInt(distance % 4)) / 4;
    return h[left].scale(1 - weight).add(h[left + 1].scale(weight));
}

fn softBits(grid: *const Grid, pci: u16, index: u3, l_max: LMax, llrs: *[polar.e]f64) bool {
    const pilots = estimatePilots(grid, pci, index);
    const sigma1 = sync.noiseVariance(pilots[0..60], pilots[0..60]);
    const sigma3 = sync.noiseVariance(pilots[84..144], pilots[84..144]);
    const sigma2 = if (sigma1 > 0 and sigma3 > 0) 0.5 * (sigma1 + sigma3) else @max(sigma1, sigma3);
    if (!(sigma2 > 0) or !std.math.isFinite(sigma2)) return false;
    const scale = 2 * std.math.sqrt2 / sigma2;
    var gold = channelGold(pci, ssbIndex(index, l_max));

    var has_evidence = false;
    var pilot: usize = 0;
    var bit: usize = 0;
    for (spans) |span| {
        const width = span.end - span.first;
        const h = pilots[pilot..][0 .. width / 4];
        pilot += h.len;
        for (grid[span.symbol - 1][span.first..span.end], 0..) |y, k| {
            if (k % 4 == pci % 4) continue;
            const z = y.mulConj(interpolate(h, k, pci % 4));
            for ([_]f64{ z.re, z.im }) |x| {
                llrs[bit] = if (gold.next() == 0) scale * x else -scale * x;
                if (!std.math.isFinite(llrs[bit])) return false;
                if (llrs[bit] != 0) has_evidence = true;
                bit += 1;
            }
        }
    }
    // An all-zero LLR vector can otherwise select the all-zero word, which has a valid CRC.
    return has_evidence;
}

pub const Result = struct {
    mib: ?Mib,
    dmrs_score: f64,
    dmrs_margin: f64,
    dmrs_index: u3,
};

/// Samples begin at the useful PSS. A complete block with no valid codeword retains DM-RS evidence.
pub fn decodeSsb(samples: []const Complex, pci: u16, cfo_hz: f64, profile: nr.Profile, l_max: LMax) !Result {
    if (samples.len < lookahead) return error.IncompleteSsb;
    if (pci >= nr.pci_count) return error.InvalidCellId;
    var grid: Grid = undefined;
    for (&grid, 1..) |*row, l| {
        var bins: sync.Symbol = undefined;
        sync.spectrum(profile, samples[l * stride ..][0..fft_size], cfo_hz, &bins);
        for (row, 0..) |*y, k| y.* = bins[sync.ssbBin(k)];
    }

    const top = rankDmrs(&grid, pci);
    var result: Result = .{
        .mib = null,
        .dmrs_score = top[0].score,
        .dmrs_margin = top[0].score - top[1].score,
        .dmrs_index = top[0].index,
    };
    var decoder: polar.Decoder = undefined;
    var llrs: [polar.e]f64 = undefined;
    for (top) |candidate| {
        if (!softBits(&grid, pci, candidate.index, l_max, &llrs)) continue;
        const bits = decoder.decode(&llrs) orelse continue;
        result.mib = unpack(bits, pci, candidate.index, l_max) orelse continue;
        result.dmrs_index = candidate.index;
        result.dmrs_score = candidate.score;
        break;
    }
    return result;
}

test "encoded channel bits match the recorded Golden Sniffer block at sample 79113" {
    const bits = try encode(1007, .{ .sfn = 642, .k_ssb = 10, .pdcch_config_sib1 = 16 }, .four);
    var bytes: [polar.e / 8]u8 = @splat(0);
    for (bits, 0..) |bit, i| bytes[i / 8] = (bytes[i / 8] << 1) | bit;
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(&bytes, &digest, .{});
    try std.testing.expectEqualStrings("d082787a5340692ae57d747b8b6f52155bf78c9fc6baf9c1e4458a5d8bd895de", &std.fmt.bytesToHex(digest, .lower));
}

test "CRC-24C rejects each possible single bit error in the protected word" {
    const bits = payload(.{ .sfn = 642, .k_ssb = 10, .pdcch_config_sib1 = 16 }, 1007);
    var word = polar.withCrc(bits);
    try std.testing.expectEqual(0, polar.crc24c(&word));
    for (&word) |*bit| {
        bit.* ^= 1;
        try std.testing.expect(polar.crc24c(&word) != 0);
        bit.* ^= 1;
    }
}

fn expectRoundTrip(profile: nr.Profile, pci: u16, mib: Mib, impairments: nr.generator.Impairments) !void {
    var samples: [36 + lookahead]Complex = undefined;
    try nr.generator.generate(.{ .ssb = .{
        .profile = profile,
        .pss_useful_start = 36,
        .n_id_1 = pci / 3,
        .n_id_2 = @intCast(pci % 3),
        .gain = .{ .re = 0.4, .im = -0.8 },
        .mib = mib,
        .impairments = impairments,
    } }, &samples);

    const l_max = LMax.forProfile(profile);
    const result = try decodeSsb(samples[36..], pci, impairments.cfo_hz, profile, l_max);
    try std.testing.expectEqual(mib, result.mib orelse return error.MissingMib);
    try std.testing.expectEqual(try mib.dmrsIndex(l_max), result.dmrs_index);
}

test "all eight DM-RS hypotheses, both FR1 profiles, and all four payload scrambling offsets" {
    for (nr.Profile.supported) |profile| {
        const l_max = LMax.forProfile(profile);
        for (0..8) |i| {
            const index: u3 = @intCast(i);
            try expectRoundTrip(profile, @intCast(1000 + i), .{
                .sfn = @intCast(1008 + 2 * i + 1),
                .ssb_index = ssbIndex(index, l_max),
                .half_frame = @intFromBool(i >= 4),
                .k_ssb = @intCast(i + 16),
                .subcarrier_spacing_common = 1,
                .dmrs_type_a_position = 1,
                .pdcch_config_sib1 = 164,
                .cell_barred = 0,
                .intra_freq_reselection = 1,
            }, .{ .cfo_hz = -3750 });
        }
    }
}

test "PBCH survives AWGN and dense channels at -4 dB with known timing and CFO" {
    const mib: Mib = .{ .sfn = 750, .k_ssb = 22, .ssb_index = 5, .pdcch_config_sib1 = 164 };
    for ([_][]const usize{ &.{}, &.{ 0, 5, 11, 17, 23, 30 }, &.{ 0, 4, 9, 14, 19, 24, 29, 35 } }) |delays| {
        var taps: [8]nr.generator.Tap = undefined;
        for (taps[0..delays.len], delays) |*tap, d| tap.* = .{ .delay = d, .gain = .{ .re = 1 } };
        for (0..7) |seed| {
            try expectRoundTrip(nr.Profile.fr1_30khz_case_c, 793, mib, .{
                .cfo_hz = 2500,
                .snr_db = -4,
                .seed = seed,
                .taps = taps[0..delays.len],
            });
        }
    }
}

test "CRC selects a surviving list path under the runner-up DM-RS hypothesis" {
    try expectRoundTrip(nr.Profile.fr1_30khz_case_c, 793, .{
        .sfn = 750,
        .k_ssb = 22,
        .ssb_index = 5,
        .pdcch_config_sib1 = 164,
    }, .{ .seed = 114, .snr_db = -11, .cfo_hz = 2500 });
}

test "partial blocks, inconsistent half frames, invalid indices and noise cannot supply a MIB" {
    const profile = nr.Profile.fr1_15khz_case_a;
    var samples: [lookahead]Complex = undefined;
    try std.testing.expectError(error.IncompleteSsb, decodeSsb(samples[1..], 127, 0, profile, .four));
    try std.testing.expectError(error.InvalidSsbIndex, encode(127, .{ .sfn = 0, .ssb_index = 4 }, .four));
    const bits = payload(.{ .sfn = 1, .half_frame = 1 }, 127);
    try std.testing.expectEqual(null, unpack(bits, 127, 0, .four));
    try std.testing.expect(unpack(bits, 127, 0, .eight) != null);
    try nr.generator.generate(.{ .noise = .{ .seed = 42 } }, &samples);
    try std.testing.expectEqual(null, (try decodeSsb(&samples, 127, 0, profile, .four)).mib);

    // Flipping either TS 38.212 reserved bit (a[30] or a[31] -> g[12]=3, g[13]=2) must fail unpack.
    for ([_]usize{ g[12], g[13] }) |pos| {
        var bad = bits;
        bad[pos] ^= 1;
        try std.testing.expectEqual(null, unpack(bad, 127, 0, .eight));
        try std.testing.expectEqual(null, unpack(bad, 127, 4, .four));
    }

    // Erasing symbol 1 must still decode via symbol 3 pilot noise estimation and repetition combining.
    const mib: Mib = .{ .sfn = 642, .ssb_index = 2, .half_frame = 1, .k_ssb = 22 };
    var erased: [4096 + lookahead]Complex = undefined;
    try nr.generator.generate(.{ .ssb = .{
        .profile = profile,
        .pss_useful_start = 4096,
        .n_id_1 = 42,
        .n_id_2 = 1,
        .gain = .{ .re = 1 },
        .mib = mib,
    } }, &erased);
    @memset(erased[4096 + stride ..][0..fft_size], .{});
    const decoded = try decodeSsb(erased[4096..], 127, 0, profile, .four);
    try std.testing.expectEqual(mib, decoded.mib.?);
}
