const std = @import("std");
const nr = @import("root.zig");
const detector = nr.pss_detector;
const profile = nr.Profile.fr1_15khz_case_a;
const Writer = std.Io.Writer;

pub const schema_version = 1;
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
        try validateHeader(self.schema_version, self.sample_count);
        if (!std.mem.eql(u8, self.profile, profile.name)) return error.UnsupportedProfile;
        if (!std.mem.eql(u8, self.sample_format, "cf32_le")) return error.UnsupportedSampleFormat;
        if (self.sample_rate_hz != profile.sample_rate_hz) return error.UnsupportedSampleRate;

        const name = self.iq_file;
        if (name.len == 0 or std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..") or
            std.mem.findAny(u8, name, "/\\:\x00") != null) return error.InvalidIqFile;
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
    expected: ?struct { sample_index: usize, n_id_2: u8 },

    pub fn validate(self: TruthManifest) !void {
        try validateHeader(self.schema_version, self.sample_count);
        if (self.expected) |e| {
            if (e.n_id_2 >= nr.n_id_2_count or e.sample_index >= detector.windowCount(self.sample_count))
                return error.InvalidTruth;
        }
    }
};

pub const DetectionReport = struct {
    schema_version: u32,
    sample_count: usize,
    candidates: []const detector.Candidate,

    pub fn validate(self: DetectionReport) !void {
        try validateHeader(self.schema_version, self.sample_count);
        if (self.candidates.len > detector.max_candidates) return error.InvalidCandidate;
        for (self.candidates) |c| {
            if (c.sample_index >= detector.windowCount(self.sample_count) or
                c.n_id_2 >= nr.n_id_2_count or c.competing_nid2 >= nr.n_id_2_count or c.n_id_2 == c.competing_nid2 or
                !std.math.isFinite(c.score) or !std.math.isFinite(c.competing_nid2_score) or
                c.score > 1 or c.competing_nid2_score < 0 or c.competing_nid2_score > c.score)
                return error.InvalidCandidate;
        }
    }

    fn writeCsv(self: DetectionReport, writer: *Writer) !void {
        try writer.writeAll("schema_version,sample_count,sample_index,n_id_2,score,competing_nid2,competing_nid2_score,status\n");
        for (self.candidates) |c| {
            try writer.print("{d},{d},{d},{d},{d},{d},{d},{s}\n", .{
                self.schema_version, self.sample_count, c.sample_index,         c.n_id_2,
                c.score,             c.competing_nid2,  c.competing_nid2_score, @tagName(c.status),
            });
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

    pub fn inspect(samples: []const nr.Complex) Inspection {
        var energy: f64 = 0;
        var peak: f64 = 0;
        for (samples) |x| {
            energy += x.magSq();
            peak = @max(peak, x.magSq());
        }
        return .{
            .schema_version = schema_version,
            .profile = profile.name,
            .sample_rate_hz = profile.sample_rate_hz,
            .sample_count = samples.len,
            .energy = energy,
            .peak_magnitude = @sqrt(peak),
        };
    }

    fn writeCsv(self: Inspection, writer: *Writer) !void {
        try writer.writeAll("schema_version,profile,sample_rate_hz,sample_count,energy,peak_magnitude\n");
        try writer.print("{d},{s},{d},{d},{d},{d}\n", .{
            self.schema_version, self.profile, self.sample_rate_hz, self.sample_count, self.energy, self.peak_magnitude,
        });
    }
};
