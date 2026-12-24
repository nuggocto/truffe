//! Core definitions and signal-processing entry points for Truffe,
//! an offline 5G NR synchronization-signal receiver.

const std = @import("std");

pub const Complex = @import("complex.zig").Complex;
pub const dft = @import("dft.zig");
pub const fft = @import("fft.zig");
pub const nr_sync = @import("nr_sync.zig");
pub const iq = @import("iq.zig");
pub const capture_io = @import("capture_io.zig");
pub const pbch = @import("pbch.zig");
pub const generator = @import("generator.zig");
pub const pss_detector = @import("pss_detector.zig");
pub const manifest = @import("manifest.zig");
pub const compare = @import("compare.zig");

pub const version = @import("package").version;
pub const spec_edition = "3GPP TS 38.211 / TS 38.213 Release 17 (v17.11.0)";

/// Maximum raw I/Q file size accepted by the loader (16 MiB).
pub const max_iq_bytes: usize = 16 * 1024 * 1024;

pub const pss_len: usize = 127;
pub const sss_len: usize = 127;
pub const ssb_subcarrier_count: usize = 240;
pub const ssb_symbol_count: usize = 4;

pub const n_id_2_count: u8 = 3;
pub const n_id_1_count: u16 = 336;
pub const pci_count: u16 = @as(u16, n_id_1_count) * @as(u16, n_id_2_count);

/// Supported 5G NR waveform profile parameters.
pub const Profile = struct {
    name: []const u8,
    sample_rate_hz: u32,
    subcarrier_spacing_hz: u32,
    fft_size: usize,
    cp_len_long_samples: usize,
    cp_len_short_samples: usize,
    long_cp_period: u8,
    ssb_first_symbol_in_slot: u8,
    sync_first_ssb_subcarrier: usize,

    /// FR1, 15 kHz SCS, normal CP, 7.68 MS/s, 512-point FFT, Case-A SSB.
    pub const fr1_15khz_case_a: Profile = .{
        .name = "fr1-15khz-7p68msps-case-a",
        .sample_rate_hz = 7_680_000,
        .subcarrier_spacing_hz = 15_000,
        .fft_size = 512,
        .cp_len_long_samples = 40,
        .cp_len_short_samples = 36,
        .long_cp_period = 7,
        .ssb_first_symbol_in_slot = 2,
        .sync_first_ssb_subcarrier = 56,
    };

    pub const fr1_30khz_case_c: Profile = .{
        .name = "fr1-30khz-15p36msps-case-c",
        .sample_rate_hz = 15_360_000,
        .subcarrier_spacing_hz = 30_000,
        .fft_size = 512,
        .cp_len_long_samples = 44,
        .cp_len_short_samples = 36,
        .long_cp_period = 14,
        .ssb_first_symbol_in_slot = 2,
        .sync_first_ssb_subcarrier = 56,
    };

    pub const supported = [_]Profile{ fr1_15khz_case_a, fr1_30khz_case_c };

    pub fn fromName(name: []const u8) ?Profile {
        for (supported) |profile| {
            if (std.mem.eql(u8, name, profile.name)) return profile;
        }
        return null;
    }

    pub fn parseCli(arg: []const u8) ?Profile {
        if (std.mem.eql(u8, arg, "15khz")) return fr1_15khz_case_a;
        if (std.mem.eql(u8, arg, "30khz")) return fr1_30khz_case_c;
        return fromName(arg);
    }

    pub fn coarseCfoGrid(self: Profile) [7]f64 {
        const step: f64 = @floatFromInt(self.subcarrier_spacing_hz / 6);
        return .{ -3 * step, -2 * step, -step, 0, step, 2 * step, 3 * step };
    }

    /// Cyclic prefix length for a 0-indexed OFDM symbol within a 14-symbol slot.
    pub fn cpLenForSlotSymbol(self: Profile, symbol_in_slot: u8) usize {
        return if (symbol_in_slot % self.long_cp_period == 0) self.cp_len_long_samples else self.cp_len_short_samples;
    }

    /// Distance in complex samples from PSS useful-start (SSB symbol 0)
    /// to SSS useful-start (SSB symbol 2).
    pub fn sssUsefulOffsetSamples(self: Profile) usize {
        const pbch_cp = self.cpLenForSlotSymbol(self.ssb_first_symbol_in_slot + 1);
        const sss_cp = self.cpLenForSlotSymbol(self.ssb_first_symbol_in_slot + 2);
        return self.fft_size + pbch_cp + self.fft_size + sss_cp;
    }

    /// Total complex samples required starting at PSS useful-start to cover
    /// the complete SSS useful symbol.
    pub fn sssLookaheadSamples(self: Profile) usize {
        return self.sssUsefulOffsetSamples() + self.fft_size;
    }
};

pub const CellIdError = error{
    InvalidCellId,
};

/// Compute the physical cell identity `PCI = 3 * N_ID_1 + N_ID_2` (`0..1007`).
pub fn computePci(n_id_1: u16, n_id_2: u8) CellIdError!u16 {
    if (n_id_1 >= n_id_1_count or n_id_2 >= n_id_2_count) {
        return error.InvalidCellId;
    }

    return 3 * n_id_1 + @as(u16, n_id_2);
}

test "Case-A FR1 15 kHz profile geometry matches TS 38.211 normal CP" {
    const profile = Profile.fr1_15khz_case_a;

    try std.testing.expectEqual(@as(usize, 512), profile.sample_rate_hz / profile.subcarrier_spacing_hz);
    try std.testing.expectEqual(@as(usize, 40), profile.cpLenForSlotSymbol(0));
    try std.testing.expectEqual(@as(usize, 40), profile.cpLenForSlotSymbol(7));
    try std.testing.expectEqual(@as(usize, 36), profile.cpLenForSlotSymbol(2));
    try std.testing.expectEqual(@as(usize, 1096), profile.sssUsefulOffsetSamples());
    try std.testing.expectEqual(@as(usize, 1608), profile.sssLookaheadSamples());
}

test "Case C has one long prefix per half-millisecond slot" {
    const profile = Profile.fr1_30khz_case_c;
    try std.testing.expectEqual(44, profile.cpLenForSlotSymbol(0));
    try std.testing.expectEqual(36, profile.cpLenForSlotSymbol(7));
    try std.testing.expectEqual(44, profile.cpLenForSlotSymbol(14));

    var samples: usize = 0;
    for (0..14) |symbol| samples += profile.fft_size + profile.cpLenForSlotSymbol(@intCast(symbol));
    try std.testing.expectEqual(7680, samples);
    try std.testing.expectEqual(profile.sample_rate_hz / 2000, samples);
}

test "computePci maps valid cell-ID pairs and rejects out-of-range inputs" {
    try std.testing.expectEqual(@as(u16, 0), try computePci(0, 0));
    try std.testing.expectEqual(@as(u16, 127), try computePci(42, 1));
    try std.testing.expectEqual(@as(u16, 1007), try computePci(335, 2));

    try std.testing.expectError(error.InvalidCellId, computePci(336, 0));
    try std.testing.expectError(error.InvalidCellId, computePci(0, 3));
}

test {
    _ = Complex;
    _ = dft;
    _ = fft;
    _ = nr_sync;
    _ = iq;
    _ = pbch;
    _ = generator;
    _ = pss_detector;
    _ = manifest;
    _ = compare;
}

test "release contract for the CLI, waveform, schema and detection gates" {
    const equal = std.testing.expectEqual;
    try std.testing.expectEqualStrings("0.1.0", version);
    try std.testing.expectEqualStrings("3GPP TS 38.211 / TS 38.213 Release 17 (v17.11.0)", spec_edition);
    const profile = Profile.fr1_15khz_case_a;
    try std.testing.expectEqualDeep(Profile{
        .name = "fr1-15khz-7p68msps-case-a",
        .sample_rate_hz = 7_680_000,
        .subcarrier_spacing_hz = 15_000,
        .fft_size = 512,
        .cp_len_long_samples = 40,
        .cp_len_short_samples = 36,
        .long_cp_period = 7,
        .ssb_first_symbol_in_slot = 2,
        .sync_first_ssb_subcarrier = 56,
    }, profile);
    const case_c = Profile.fr1_30khz_case_c;
    try std.testing.expectEqualDeep(Profile{
        .name = "fr1-30khz-15p36msps-case-c",
        .sample_rate_hz = 15_360_000,
        .subcarrier_spacing_hz = 30_000,
        .fft_size = 512,
        .cp_len_long_samples = 44,
        .cp_len_short_samples = 36,
        .long_cp_period = 14,
        .ssb_first_symbol_in_slot = 2,
        .sync_first_ssb_subcarrier = 56,
    }, case_c);
    try std.testing.expectEqualSlices(f64, &.{ -15000, -10000, -5000, 0, 5000, 10000, 15000 }, &case_c.coarseCfoGrid());
    for (Profile.supported) |p| {
        try equal(1096, p.sssUsefulOffsetSamples());
        try equal(1608, p.sssLookaheadSamples());
        try std.testing.expectEqualDeep(p, Profile.parseCli(p.name).?);
    }

    try equal(16 * 1024 * 1024, max_iq_bytes);
    try equal(127, pss_len);
    try equal(127, sss_len);
    try equal(240, ssb_subcarrier_count);
    try equal(4, ssb_symbol_count);
    try equal(3, n_id_2_count);
    try equal(336, n_id_1_count);
    try equal(1008, pci_count);
    try equal(3, manifest.schema_version);
    try equal(2_097_152, iq.max_samples);
    try equal(64 * 1024, capture_io.max_json_bytes);

    try std.testing.expectEqualSlices(f64, &.{ -7500, -5000, -2500, 0, 2500, 5000, 7500 }, &nr_sync.coarse_cfo_grid);
    try equal(8, pss_detector.max_candidates);
    try equal(512, pss_detector.suppression_radius);
    try equal(1e-12, pss_detector.min_window_energy);
    try equal(0.15, pss_detector.min_score);
    try equal(2.0, pss_detector.min_nid2_margin);
    try equal(5.12e-10, pss_detector.min_sss_energy);
    try equal(0.15, pss_detector.min_sss_score);
    try equal(2.0, pss_detector.min_sss_margin);
    try equal(2048, pss_detector.fft_block_size);
    try equal(1537, pss_detector.fft_valid_step);
    try equal(7162, pss_detector.exact_retained_peaks);
}

test "clean sidelobes before the cyclic prefix stay below the PSS gate for every identity" {
    const templates = try std.testing.allocator.create(nr_sync.PssTemplates);
    defer std.testing.allocator.destroy(templates);
    templates.init();

    const size = Profile.fr1_15khz_case_a.fft_size;
    const start = size + Profile.fr1_15khz_case_a.cp_len_short_samples;
    var samples: [start + size]Complex = undefined;
    for ([_]f64{ 0.06123, 0.06919, 0.07782 }, 0..) |expected, id| {
        try generator.generate(.{ .pss = .{
            .pss_useful_start = start,
            .n_id_2 = @intCast(id),
            .gain = .{ .re = 1 },
        } }, &samples);

        var highest: f64 = 0;
        for (0..size) |i| {
            const peak = pss_detector.scoreWindow(templates, samples[i..][0..size], i) orelse continue;
            highest = @max(highest, peak.score);
        }
        try std.testing.expectApproxEqAbs(expected, highest, 5e-6);
        try std.testing.expect(highest < pss_detector.min_score);
    }
}
