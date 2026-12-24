const std = @import("std");
const nr = @import("truffe");
const Complex = nr.Complex;

pub const block_len = 4 * 548;

// Evaluate the occupied carriers at fractional sample times, including the
// prefix. Rounding each symbol start would discard drift within the block.
pub fn sample(samples: []Complex, burst: nr.generator.Burst, step_size: f64) !void {
    var block: [block_len]Complex = undefined;
    var local = burst;
    local.pss_useful_start = 36;
    try nr.generator.generate(.{ .ssb = local }, &block);
    for (0..4) |symbol| {
        const bins = block[symbol * 548 + 36 ..][0..512];
        nr.fft.Plan(512).transformInPlace(bins, .forward);
        const start: f64 = @floatFromInt(burst.pss_useful_start - 36 + symbol * 548);
        const first: usize = @intFromFloat(@ceil(start / step_size));
        const end: usize = @intFromFloat(@ceil((start + 548) / step_size));
        for (samples[@min(first, samples.len)..@min(end, samples.len)], first..) |*x, i| {
            const t = @as(f64, @floatFromInt(i)) * step_size - start - 36;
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
