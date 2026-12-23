const std = @import("std");
const nr = @import("root.zig");
const Complex = nr.Complex;

pub const pair_bytes = 8;
pub const max_samples = nr.max_iq_bytes / pair_bytes;
pub const chunk_samples = 64 * 1024 / pair_bytes;

/// Read a range of complex samples from a file whose size the caller validated.
pub fn readSamples(file: std.Io.File, io: std.Io, start: usize, samples: []Complex) !void {
    if (start > max_samples or samples.len > max_samples - start) return error.CaptureTooLarge;
    var buffer: [chunk_samples * pair_bytes]u8 = undefined;
    var offset: usize = 0;
    while (offset < samples.len) {
        const pairs: usize = @min(chunk_samples, samples.len - offset);
        const bytes = buffer[0 .. pairs * pair_bytes];
        if (try file.readPositionalAll(io, bytes, @as(u64, start + offset) * pair_bytes) != bytes.len)
            return error.TruncatedSamplePair;
        try decode(bytes, samples[offset..][0..pairs]);
        offset += pairs;
    }
}

pub fn sampleCount(byte_count: u64) !usize {
    if (byte_count > nr.max_iq_bytes) return error.CaptureTooLarge;
    if (byte_count % pair_bytes != 0) return error.TruncatedSamplePair;
    return @intCast(byte_count / pair_bytes);
}

fn readComponent(bytes: *const [4]u8) !f64 {
    const value: f32 = @bitCast(std.mem.readInt(u32, bytes, .little));
    if (!std.math.isFinite(value)) return error.NonFiniteSample;
    return value;
}

fn writeComponent(bytes: *[4]u8, value: f64) !void {
    const narrow: f32 = @floatCast(value);
    if (!std.math.isFinite(narrow)) return error.NonFiniteSample;
    std.mem.writeInt(u32, bytes, @bitCast(narrow), .little);
}

pub fn decode(bytes: []const u8, samples: []Complex) !void {
    if (try sampleCount(bytes.len) != samples.len) return error.SampleCountMismatch;
    for (samples, 0..) |*x, i| {
        const pair = bytes[i * pair_bytes ..][0..pair_bytes];
        x.* = .{ .re = try readComponent(pair[0..4]), .im = try readComponent(pair[4..8]) };
    }
}

pub fn encode(samples: []const Complex, bytes: []u8) !void {
    if (try sampleCount(bytes.len) != samples.len) return error.SampleCountMismatch;
    for (samples, 0..) |x, i| {
        const pair = bytes[i * pair_bytes ..][0..pair_bytes];
        try writeComponent(pair[0..4], x.re);
        try writeComponent(pair[4..8], x.im);
    }
}

test "cf32 little endian has I first and Q second" {
    const bytes = [_]u8{ 0, 0, 0, 0x3f, 0, 0, 0x80, 0xbf };
    var samples: [1]Complex = undefined;
    try decode(&bytes, &samples);
    try std.testing.expectEqual(Complex{ .re = 0.5, .im = -1 }, samples[0]);

    var encoded: [8]u8 = undefined;
    try encode(&samples, &encoded);
    try std.testing.expectEqualSlices(u8, &bytes, &encoded);
    try std.testing.expectError(error.NonFiniteSample, encode(&.{.{ .im = 1e100 }}, &encoded));
    try std.testing.expectError(error.TruncatedSamplePair, decode(bytes[0..7], &samples));
    try std.testing.expectEqual(max_samples, try sampleCount(nr.max_iq_bytes));
    try std.testing.expectError(error.CaptureTooLarge, sampleCount(nr.max_iq_bytes + 8));
    try std.testing.expectError(error.CaptureTooLarge, readSamples(undefined, undefined, max_samples, &samples));
    try std.testing.expectError(error.CaptureTooLarge, readSamples(undefined, undefined, std.math.maxInt(usize), &samples));
}
