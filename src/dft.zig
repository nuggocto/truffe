const std = @import("std");
const Complex = @import("complex.zig").Complex;

pub fn signedBinToIndex(bin: isize, size: usize) usize {
    return @intCast(@mod(bin, @as(isize, @intCast(size))));
}

/// Direct reference transform. Input and output must be disjoint and equally sized.
pub fn transform(input: []const Complex, output: []Complex, direction: enum { forward, inverse }) void {
    std.debug.assert(input.len == output.len);
    if (input.len == 0) return;

    const size: f64 = @floatFromInt(input.len);
    const step = (if (direction == .forward) -2.0 else @as(f64, 2.0)) * std.math.pi / size;
    for (output, 0..) |*result, k| {
        var sum: Complex = .{};
        for (input, 0..) |x, n| {
            const phase = step * @as(f64, @floatFromInt((k * n) % input.len));
            sum = sum.add(x.mul(Complex.expI(phase)));
        }
        result.* = if (direction == .inverse) sum.scale(1 / size) else sum;
    }
}

fn expectSamples(expected: []const Complex, actual: []const Complex) !void {
    for (expected, actual) |want, got| {
        try std.testing.expectApproxEqAbs(want.re, got.re, 1e-12);
        try std.testing.expectApproxEqAbs(want.im, got.im, 1e-12);
    }
}

test "four-point impulses, constant and signed tones" {
    const one: Complex = .{ .re = 1 };
    const j: Complex = .{ .im = 1 };
    const minus_one: Complex = .{ .re = -1 };
    const minus_j: Complex = .{ .im = -1 };

    const constant = [4]Complex{ one, one, one, one };
    const positive = [4]Complex{ one, j, minus_one, minus_j };
    const negative = [4]Complex{ one, minus_j, minus_one, j };
    var out: [4]Complex = undefined;

    transform(&.{ one, .{}, .{}, .{} }, &out, .forward);
    try expectSamples(&constant, &out);
    transform(&.{ .{}, one, .{}, .{} }, &out, .forward);
    try expectSamples(&negative, &out);
    transform(&constant, &out, .forward);
    try expectSamples(&.{ .{ .re = 4 }, .{}, .{}, .{} }, &out);
    transform(&positive, &out, .forward);
    try expectSamples(&.{ .{}, .{ .re = 4 }, .{}, .{} }, &out);
    transform(&negative, &out, .forward);
    try expectSamples(&.{ .{}, .{}, .{}, .{ .re = 4 } }, &out);
    transform(&.{ .{}, .{ .re = 4 }, .{}, .{} }, &out, .inverse);
    try expectSamples(&positive, &out);
}

test "non-power-of-two round trip and Parseval energy" {
    const x = [_]Complex{ .{ .re = 3, .im = -4 }, .{ .im = 2 }, .{ .re = -1 } };
    var spectrum: [3]Complex = undefined;
    var reconstructed: [3]Complex = undefined;
    transform(&x, &spectrum, .forward);
    var energy: f64 = 0;
    for (spectrum) |bin| energy += bin.magSq();
    try std.testing.expectApproxEqAbs(90, energy, 1e-12);
    transform(&spectrum, &reconstructed, .inverse);
    try expectSamples(&x, &reconstructed);
    try std.testing.expectEqual(2, signedBinToIndex(-7, 3));
}
