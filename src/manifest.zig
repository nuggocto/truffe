const std = @import("std");
const nr = @import("root.zig");
const detector = nr.pss_detector;
const default_profile = nr.Profile.fr1_15khz_case_a;
const Writer = std.Io.Writer;

pub const schema_version = 3;
pub const Format = enum { json, csv };

pub fn writeReport(writer: *Writer, format: Format, report: anytype) !void {
    switch (format) {
        .json => {
            try std.json.Stringify.value(report, .{}, writer);
            try writer.writeByte('\n');
        },
        .csv => try report.writeCsv(writer),
    }
}

fn validateHeader(version: u32, count: usize) !void {
    if (version != schema_version) return error.UnsupportedSchema;
    if (count > nr.iq.max_samples) return error.CaptureTooLarge;
}

pub const CaptureManifest = struct {
    schema_version: u32,
    profile: []const u8,
    sample_format: []const u8,
    sample_rate_hz: u32,
    sample_count: usize,
    iq_file: []const u8,

    pub fn init(count: usize) CaptureManifest {
        return initForProfile(default_profile, count);
    }

    pub fn initForProfile(profile: nr.Profile, count: usize) CaptureManifest {
        return .{
            .schema_version = schema_version,
            .profile = profile.name,
            .sample_format = "cf32_le",
            .sample_rate_hz = profile.sample_rate_hz,
            .sample_count = count,
            .iq_file = "samples.cf32",
        };
    }

    pub fn validate(self: CaptureManifest) !void {
        _ = try self.validatedProfile();
    }

    pub fn validatedProfile(self: CaptureManifest) !nr.Profile {
        try validateHeader(self.schema_version, self.sample_count);
        const profile = nr.Profile.fromName(self.profile) orelse return error.UnsupportedProfile;
        if (!std.mem.eql(u8, self.sample_format, "cf32_le")) return error.UnsupportedSampleFormat;
        if (self.sample_rate_hz != profile.sample_rate_hz) return error.UnsupportedSampleRate;

        const name = self.iq_file;
        if (name.len == 0 or std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..") or
            std.mem.findAny(u8, name, "/\\:\x00") != null) return error.InvalidIqFile;
        return profile;
    }

    fn writeCsv(self: CaptureManifest, writer: *Writer) !void {
        try writer.writeAll("schema_version,profile,sample_format,sample_rate_hz,sample_count,iq_file\n");
        try writer.print("{d},{s},{s},{d},{d},\"", .{ self.schema_version, self.profile, self.sample_format, self.sample_rate_hz, self.sample_count });
        for (self.iq_file) |c| {
            if (c == '"') try writer.writeByte('"');
            try writer.writeByte(c);
        }
        try writer.writeAll("\"\n");
    }
};

pub const TruthManifest = struct {
    schema_version: u32,
    sample_count: usize,
    expected: ?struct {
        sample_index: usize,
        n_id_2: u8,
        n_id_1: ?u16 = null,
        pci: ?u16 = null,
        cfo_hz: ?f64 = null,
    },

    pub fn validate(self: TruthManifest) !void {
        try validateHeader(self.schema_version, self.sample_count);
        if (self.expected) |e| {
            if (e.cfo_hz) |hz| if (!std.math.isFinite(hz)) return error.InvalidTruth;
            if (e.n_id_2 >= nr.n_id_2_count or e.sample_index >= detector.windowCount(self.sample_count))
                return error.InvalidTruth;
            if (e.n_id_1) |id| {
                const pci = nr.computePci(id, e.n_id_2) catch return error.InvalidTruth;
                if (e.pci != pci or self.sample_count - e.sample_index < default_profile.sssLookaheadSamples())
                    return error.InvalidTruth;
            } else if (e.pci != null) return error.InvalidTruth;
        }
    }
};

fn validScores(best: f64, second: f64) bool {
    return std.math.isFinite(best) and std.math.isFinite(second) and
        second >= 0 and second <= best and best <= 1;
}

pub const DetectionReport = struct {
    schema_version: u32,
    sample_count: usize,
    candidates: []const detector.Candidate,

    pub fn validate(self: DetectionReport) !void {
        try validateHeader(self.schema_version, self.sample_count);
        if (self.candidates.len > detector.max_candidates) return error.InvalidCandidate;
        // Schema 3 reports omit the capture profile; every candidate must fit one common grid.
        var matches_profile = false;
        for (nr.Profile.supported) |profile| {
            const grid = profile.coarseCfoGrid();
            const max_delta: f64 = @floatFromInt(profile.subcarrier_spacing_hz);
            var all_fit = true;
            for (self.candidates) |c| {
                if (std.mem.findScalar(f64, &grid, c.coarse_cfo_hz) == null or !(@abs(c.cfo_hz - c.coarse_cfo_hz) <= max_delta)) {
                    all_fit = false;
                    break;
                }
            }
            if (all_fit) {
                matches_profile = true;
                break;
            }
        }
        if (!matches_profile) return error.InvalidCandidate;

        for (self.candidates, 0..) |c, i| {
            if (c.sample_index >= detector.windowCount(self.sample_count) or
                c.n_id_2 >= nr.n_id_2_count or c.competing_nid2 >= nr.n_id_2_count or c.n_id_2 == c.competing_nid2 or
                !validScores(c.score, c.competing_nid2_score) or c.score < detector.min_score)
                return error.InvalidCandidate;

            for (self.candidates[i + 1 ..]) |other| {
                const distance = @max(c.sample_index, other.sample_index) - @min(c.sample_index, other.sample_index);
                if (distance < detector.suppression_radius) return error.InvalidCandidate;
            }

            const pss_passes_margin = c.score >= detector.min_nid2_margin * c.competing_nid2_score;
            const has_sss_window = self.sample_count - c.sample_index >= default_profile.sssLookaheadSamples();
            if (c.status == .ambiguous_pss) {
                if (pss_passes_margin) return error.InvalidCandidate;
            } else if (!pss_passes_margin) return error.InvalidCandidate;

            if (c.status == .incomplete_window) {
                if (has_sss_window) return error.InvalidCandidate;
            } else if (c.status != .ambiguous_pss and !has_sss_window) return error.InvalidCandidate;

            if (c.status == .candidate_pci) {
                const id = c.n_id_1 orelse return error.InvalidCandidate;
                const pci = nr.computePci(id, c.n_id_2) catch return error.InvalidCandidate;
                if (c.pci != pci or c.competing_nid1 == id) return error.InvalidCandidate;
            } else if (c.n_id_1 != null or c.pci != null) return error.InvalidCandidate;

            switch (c.status) {
                .candidate_pci, .ambiguous_sss => {
                    const second = c.competing_nid1 orelse return error.InvalidCandidate;
                    const score = c.sss_score orelse return error.InvalidCandidate;
                    const runner_up = c.competing_nid1_score orelse return error.InvalidCandidate;
                    if (second >= nr.n_id_1_count or !validScores(score, runner_up) or score < detector.min_sss_score)
                        return error.InvalidCandidate;
                    const sss_passes_margin = score >= detector.min_sss_margin * runner_up;
                    if ((c.status == .candidate_pci) != sss_passes_margin) return error.InvalidCandidate;
                },
                .pss_only, .incomplete_window, .ambiguous_pss => {
                    if (c.sss_score != null or c.competing_nid1 != null or c.competing_nid1_score != null)
                        return error.InvalidCandidate;
                },
            }
        }
    }

    fn writeCsv(self: DetectionReport, writer: *Writer) !void {
        try writer.writeAll("schema_version,sample_count,sample_index,coarse_cfo_hz,cfo_hz,n_id_2,score,competing_nid2,competing_nid2_score," ++
            "n_id_1,pci,sss_score,competing_nid1,competing_nid1_score,status\n");
        for (self.candidates) |c| {
            try writer.print("{d},{d},{d},{d},{d},{d},{d},{d},{d}", .{
                self.schema_version, self.sample_count, c.sample_index,         c.coarse_cfo_hz, c.cfo_hz, c.n_id_2,
                c.score,             c.competing_nid2,  c.competing_nid2_score,
            });
            inline for (.{ c.n_id_1, c.pci, c.sss_score, c.competing_nid1, c.competing_nid1_score }) |field| {
                try writer.writeByte(',');
                if (field) |value| try writer.print("{d}", .{value});
            }
            try writer.print(",{s}\n", .{@tagName(c.status)});
        }
    }
};

pub const DecodeRow = struct {
    pci: u16,
    sample_index: usize,
    cfo_hz: f64,
    ssb_index: ?u3 = null,
    half_frame: ?u1 = null,
    sfn: ?u10 = null,
    k_ssb: ?u5 = null,
    subcarrier_spacing_common: ?u1 = null,
    dmrs_type_a_position: ?u1 = null,
    pdcch_config_sib1: ?u8 = null,
    cell_barred: ?u1 = null,
    intra_freq_reselection: ?u1 = null,
    dmrs_score: f64,
    dmrs_margin: f64,
    crc_ok: bool,

    pub fn init(candidate: detector.Candidate, result: nr.pbch.Result) DecodeRow {
        var row: DecodeRow = .{
            .pci = candidate.pci.?,
            .sample_index = candidate.sample_index,
            .cfo_hz = candidate.cfo_hz,
            .dmrs_score = result.dmrs_score,
            .dmrs_margin = result.dmrs_margin,
            .crc_ok = result.mib != null,
        };
        if (result.mib) |mib| {
            row.ssb_index = mib.ssb_index;
            row.half_frame = mib.half_frame;
            row.sfn = mib.sfn;
            row.k_ssb = mib.k_ssb;
            row.subcarrier_spacing_common = mib.subcarrier_spacing_common;
            row.dmrs_type_a_position = mib.dmrs_type_a_position;
            row.pdcch_config_sib1 = mib.pdcch_config_sib1;
            row.cell_barred = mib.cell_barred;
            row.intra_freq_reselection = mib.intra_freq_reselection;
        }
        return row;
    }
};

pub const DecodeReport = struct {
    candidates: []const DecodeRow,

    fn writeCsv(self: DecodeReport, writer: *Writer) !void {
        try writer.writeAll("pci,sample_index,cfo_hz,ssb_index,half_frame,sfn,k_ssb,subcarrier_spacing_common," ++
            "dmrs_type_a_position,pdcch_config_sib1,cell_barred,intra_freq_reselection,dmrs_score,dmrs_margin,crc_ok\n");
        for (self.candidates) |c| {
            try writer.print("{d},{d},{d}", .{ c.pci, c.sample_index, c.cfo_hz });
            inline for (.{ c.ssb_index, c.half_frame, c.sfn, c.k_ssb, c.subcarrier_spacing_common, c.dmrs_type_a_position, c.pdcch_config_sib1, c.cell_barred, c.intra_freq_reselection }) |field| {
                try writer.writeByte(',');
                if (field) |value| try writer.print("{d}", .{value});
            }
            try writer.print(",{d},{d},{}\n", .{ c.dmrs_score, c.dmrs_margin, c.crc_ok });
        }
    }
};

pub const Inspection = struct {
    schema_version: u32,
    profile: []const u8,
    sample_rate_hz: u32,
    sample_count: usize,
    energy: f64,
    peak_magnitude: f64,

    pub const Accumulator = struct {
        count: usize = 0,
        energy: f64 = 0,
        peak_power: f64 = 0,

        pub fn add(self: *Accumulator, samples: []const nr.Complex) void {
            for (samples) |x| {
                const power = x.magSq();
                self.energy += power;
                self.peak_power = @max(self.peak_power, power);
            }
            self.count += samples.len;
        }

        pub fn finish(self: Accumulator) Inspection {
            return self.finishForProfile(default_profile);
        }

        pub fn finishForProfile(self: Accumulator, profile: nr.Profile) Inspection {
            return .{
                .schema_version = schema_version,
                .profile = profile.name,
                .sample_rate_hz = profile.sample_rate_hz,
                .sample_count = self.count,
                .energy = self.energy,
                .peak_magnitude = @sqrt(self.peak_power),
            };
        }
    };

    pub fn inspect(samples: []const nr.Complex) Inspection {
        var accumulator: Accumulator = .{};
        accumulator.add(samples);
        return accumulator.finish();
    }

    fn writeCsv(self: Inspection, writer: *Writer) !void {
        try writer.writeAll("schema_version,profile,sample_rate_hz,sample_count,energy,peak_magnitude\n");
        try writer.print("{d},{s},{d},{d},{d},{d}\n", .{
            self.schema_version, self.profile, self.sample_rate_hz, self.sample_count, self.energy, self.peak_magnitude,
        });
    }
};

test "DetectionReport rejects candidates mixing 15 kHz and 30 kHz coarse CFO grids" {
    const base: detector.Candidate = .{
        .sample_index = 4096,
        .coarse_cfo_hz = 2500,
        .cfo_hz = 2500,
        .n_id_2 = 1,
        .score = 0.9,
        .competing_nid2 = 0,
        .competing_nid2_score = 0.01,
        .n_id_1 = 42,
        .pci = 127,
        .sss_score = 0.9,
        .competing_nid1 = 0,
        .competing_nid1_score = 0.01,
        .status = .candidate_pci,
    };
    var second = base;
    second.sample_index = 5000;
    second.coarse_cfo_hz = 15000;
    second.cfo_hz = 15000;

    const mixed: DetectionReport = .{
        .schema_version = schema_version,
        .sample_count = 8192,
        .candidates = &.{ base, second },
    };
    try std.testing.expectError(error.InvalidCandidate, mixed.validate());

    var valid_30k = base;
    valid_30k.coarse_cfo_hz = 5000;
    valid_30k.cfo_hz = 7500;
    const consistent: DetectionReport = .{
        .schema_version = schema_version,
        .sample_count = 8192,
        .candidates = &.{ valid_30k, second },
    };
    try consistent.validate();
}
