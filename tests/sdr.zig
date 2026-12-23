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

pub const block_len = 4 * 548;

pub fn burst(pci: u16) nr.generator.Burst {
    return .{
        .pss_useful_start = 36,
        .n_id_1 = pci / 3,
        .n_id_2 = @intCast(pci % 3),
        .gain = .{ .re = 1 },
    };
}

// Evaluate the occupied OFDM carriers at fractional TX times, including the cyclic
// prefix. Rounding each symbol start would discard the drift within a block.
pub fn sampleBlock(samples: []Complex, tx_start: usize, tx_step: f64) !void {
    var block: [block_len]Complex = undefined;
    try nr.generator.generate(.{ .ssb = burst(127) }, &block);
    for (0..4) |symbol| {
        const bins = block[symbol * 548 + 36 ..][0..512];
        nr.fft.Plan(512).transformInPlace(bins, .forward);
        const start: f64 = @floatFromInt(tx_start - 36 + symbol * 548);
        const first: usize = @intFromFloat(@ceil(start / tx_step));
        const end: usize = @intFromFloat(@ceil((start + 548) / tx_step));
        for (samples[first..end], first..) |*x, i| {
            const t = @as(f64, @floatFromInt(i)) * tx_step - start - 36;
            const angle = 2 * std.math.pi * t / 512;
            const step = Complex.expI(angle);
            var phase = Complex.expI(-120 * angle);
            var sum: Complex = .{};
            for (0..240) |k| {
                sum = sum.add(bins[nr.nr_sync.ssbBin(k)].mul(phase));
                phase = phase.mul(step);
            }
            x.* = sum.scale(1.0 / 512.0);
        }
    }
}
