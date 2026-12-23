//! Core definitions and signal-processing entry points for Truffe,
//! an offline 5G NR synchronization-signal receiver.

const std = @import("std");

pub const Complex = @import("complex.zig").Complex;
pub const dft = @import("dft.zig");
pub const fft = @import("fft.zig");
pub const nr_sync = @import("nr_sync.zig");
pub const iq = @import("iq.zig");
pub const capture_io = @import("capture_io.zig");
pub const generator = @import("generator.zig");
pub const pss_detector = @import("pss_detector.zig");
pub const manifest = @import("manifest.zig");
pub const compare = @import("compare.zig");

pub const version = "0.0.0";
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
        .ssb_first_symbol_in_slot = 2,
        .sync_first_ssb_subcarrier = 56,
    };

    /// Cyclic prefix length for a 0-indexed OFDM symbol within a 14-symbol slot.
    pub fn cpLenForSlotSymbol(self: Profile, symbol_in_slot: u8) usize {
        return if (symbol_in_slot % 7 == 0) self.cp_len_long_samples else self.cp_len_short_samples;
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
    _ = generator;
    _ = pss_detector;
    _ = manifest;
    _ = compare;
}
