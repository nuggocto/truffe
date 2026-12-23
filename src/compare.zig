const std = @import("std");
const manifest = @import("manifest.zig");

pub const CompareReport = struct {
    schema_version: u32 = manifest.schema_version,
    matches: usize = 0,
    misses: usize = 0,
    false_alarms: usize = 0,
    ambiguous: usize = 0,

    pub fn writeCsv(self: CompareReport, writer: *std.Io.Writer) !void {
        try writer.writeAll("schema_version,matches,misses,false_alarms,ambiguous\n");
        try writer.print("{d},{d},{d},{d},{d}\n", .{
            self.schema_version, self.matches, self.misses, self.false_alarms, self.ambiguous,
        });
    }
};

pub fn evaluate(truth: manifest.TruthManifest, detection: manifest.DetectionReport) !CompareReport {
    try truth.validate();
    try detection.validate();
    if (truth.sample_count != detection.sample_count) return error.SampleCountMismatch;

    // Resolve the expected burst independently of candidate ordering.
    var matched_index: ?usize = null;
    var pss_only_index: ?usize = null;
    if (truth.expected) |expected| {
        for (detection.candidates, 0..) |candidate, i| {
            if (candidate.status == .ambiguous_pss or candidate.status == .ambiguous_sss) continue;
            if (candidate.sample_index != expected.sample_index or candidate.n_id_2 != expected.n_id_2) continue;
            if (candidate.pci == expected.pci and candidate.n_id_1 == expected.n_id_1) {
                matched_index = i;
                break;
            }
            if (expected.pci != null and candidate.pci == null and pss_only_index == null) {
                pss_only_index = i;
            }
        }
    }

    var report: CompareReport = .{};
    if (matched_index != null) {
        report.matches = 1;
        pss_only_index = null;
    } else if (truth.expected != null) {
        report.misses = 1;
    }

    for (detection.candidates, 0..) |candidate, i| {
        if (candidate.status == .ambiguous_pss or candidate.status == .ambiguous_sss) {
            report.ambiguous += 1;
            continue;
        }
        if (matched_index == i or pss_only_index == i) continue;
        report.false_alarms += 1;
    }
    return report;
}
