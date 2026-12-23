const std = @import("std");
const manifest = @import("manifest.zig");

pub const CompareReport = struct {
    schema_version: u32 = manifest.schema_version,
    matches: usize = 0,
    misses: usize = 0,
    false_alarms: usize = 0,
    ambiguous: usize = 0,
    wrong_pci: usize = 0,
    timing_error_samples: ?isize = null,
    cfo_error_hz: ?f64 = null,

    pub fn writeCsv(self: CompareReport, writer: *std.Io.Writer) !void {
        try writer.writeAll("schema_version,matches,misses,false_alarms,ambiguous,wrong_pci,timing_error_samples,cfo_error_hz\n");
        try writer.print("{d},{d},{d},{d},{d},{d},", .{
            self.schema_version, self.matches, self.misses, self.false_alarms, self.ambiguous, self.wrong_pci,
        });
        if (self.timing_error_samples) |dt| try writer.print("{d}", .{dt});
        try writer.writeByte(',');
        if (self.cfo_error_hz) |hz| try writer.print("{d}", .{hz});
        try writer.writeByte('\n');
    }
};

pub fn evaluate(truth: manifest.TruthManifest, detection: manifest.DetectionReport) !CompareReport {
    return evaluateWithTolerance(truth, detection, 0);
}

/// Match the closest correct identity, preferring the earlier sample at equal distance.
pub fn evaluateWithTolerance(
    truth: manifest.TruthManifest,
    detection: manifest.DetectionReport,
    max_timing_error: usize,
) !CompareReport {
    try truth.validate();
    try detection.validate();
    if (truth.sample_count != detection.sample_count) return error.SampleCountMismatch;

    var report: CompareReport = .{};
    var pss_only = false;
    var accepted: usize = 0;
    for (detection.candidates) |candidate| {
        if (candidate.status == .ambiguous_pss or candidate.status == .ambiguous_sss) {
            report.ambiguous += 1;
            continue;
        }
        accepted += 1;
        const expected = truth.expected orelse continue;
        const dt = @as(isize, @intCast(candidate.sample_index)) - @as(isize, @intCast(expected.sample_index));
        if (@abs(dt) > max_timing_error) continue;

        if (candidate.pci != null and expected.pci != null and candidate.pci != expected.pci)
            report.wrong_pci += 1;
        if (candidate.n_id_2 != expected.n_id_2) continue;
        if (candidate.pci != expected.pci) {
            if (candidate.pci == null) pss_only = true;
            continue;
        }

        if (report.timing_error_samples) |prior| {
            if (@abs(dt) > @abs(prior) or (@abs(dt) == @abs(prior) and dt > prior)) continue;
        }
        report.matches = 1;
        report.timing_error_samples = dt;
        if (expected.cfo_hz) |hz| report.cfo_error_hz = candidate.cfo_hz - hz;
    }

    report.misses = @intFromBool(truth.expected != null and report.matches == 0);
    // A lone correct PSS with missing SSS is a miss. Only one result can explain the burst.
    report.false_alarms = accepted - @as(usize, @intFromBool(report.matches == 1 or pss_only));
    return report;
}
