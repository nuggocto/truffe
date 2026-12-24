const std = @import("std");
const nr = @import("truffe");
const Complex = nr.Complex;
const detector = nr.pss_detector;

pub const Receiver = struct {
    templates: nr.nr_sync.PssTemplates,
    correlator: detector.FftCorrelator,
    workspace: detector.Workspace,
    out: [detector.max_candidates]detector.Candidate,

    pub fn create() !*Receiver {
        const self = try std.testing.allocator.create(Receiver);
        self.templates.init();
        self.correlator.init(&self.templates);
        return self;
    }

    pub fn detect(self: *Receiver, samples: []const Complex) []const detector.Candidate {
        return detector.detect(samples, &self.correlator, &self.workspace, &self.out);
    }
};

pub const block_len = @import("sample_ssb").block_len;

pub fn burst(pci: u16) nr.generator.Burst {
    return .{
        .pss_useful_start = 36,
        .n_id_1 = pci / 3,
        .n_id_2 = @intCast(pci % 3),
        .gain = .{ .re = 1 },
    };
}

pub fn sampleBlock(samples: []Complex, start: usize, step: f64) !void {
    var cell = burst(127);
    cell.pss_useful_start = start;
    try @import("sample_ssb").sample(samples, cell, step);
}
