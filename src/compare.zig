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

    var report: CompareReport = .{};
    for (detection.candidates) |candidate| {
        if (candidate.status == .ambiguous_pss or candidate.status == .ambiguous_sss) {
            report.ambiguous += 1;
            continue;
        }
        if (truth.expected) |expected| {
            if (report.matches == 0 and expected.sample_index == candidate.sample_index and expected.n_id_2 == candidate.n_id_2) {
                // A correct PSS without the requested PCI is a miss, with no false identity claim.
                if (expected.pci != null and candidate.pci == null) continue;
                if (candidate.pci == expected.pci and candidate.n_id_1 == expected.n_id_1) {
                    report.matches += 1;
                    continue;
                }
            }
        }
        report.false_alarms += 1;
    }
    if (truth.expected != null and report.matches == 0) report.misses = 1;
    return report;
}
