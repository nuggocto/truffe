const std = @import("std");
const nr = @import("truffe");
const Complex = nr.Complex;

const fft_size: comptime_int = nr.nr_sync.fft_size;
const stride: comptime_int = nr.pbch.stride;
const cp = stride - fft_size;
pub const block_len = nr.ssb_symbol_count * stride;

// Evaluate the occupied carriers at fractional sample times, including the
// prefix. Rounding each symbol start would discard drift within the block.
pub fn sample(samples: []Complex, burst: nr.generator.Burst, step_size: f64) !void {
    var block: [block_len]Complex = undefined;
    var local = burst;
    local.pss_useful_start = cp;
    try nr.generator.generate(.{ .ssb = local }, &block);

    for (0..nr.ssb_symbol_count) |symbol| {
        const bins = block[symbol * stride + cp ..][0..fft_size];
        nr.fft.Plan(fft_size).transformInPlace(bins, .forward);

        const start: f64 = @floatFromInt(burst.pss_useful_start - cp + symbol * stride);
        const first: usize = @intFromFloat(@ceil(start / step_size));
        const end: usize = @intFromFloat(@ceil((start + stride) / step_size));

        for (samples[@min(first, samples.len)..@min(end, samples.len)], first..) |*x, i| {
            const t = @as(f64, @floatFromInt(i)) * step_size - start - cp;
            const angle = 2 * std.math.pi * t / fft_size;
            const step = Complex.expI(angle);
            var phase = Complex.expI(-120 * angle);
            var sum: Complex = .{};
            for (0..nr.ssb_subcarrier_count) |k| {
                sum = sum.add(bins[nr.nr_sync.ssbBin(k)].mul(phase));
                phase = phase.mul(step);
            }
            x.* = sum.scale(1.0 / @as(f64, fft_size));
        }
    }
}
