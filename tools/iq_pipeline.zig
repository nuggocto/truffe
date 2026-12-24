const std = @import("std");
const Io = std.Io;
const truffe = @import("truffe");
const Complex = truffe.Complex;
const iq = truffe.iq;
const Capture = truffe.manifest.CaptureManifest;

const max_factor = 16;
const max_delay = 11 * max_factor;
pub const chunk_bytes = 64 * 1024;
pub const tau = 2 * std.math.pi;

pub const Format = enum {
    cu8,
    cs8,
    ci16_le,
    ci32_le,
    cf32_le,

    pub fn pairBytes(self: Format) usize {
        return switch (self) {
            .cu8, .cs8 => 2,
            .ci16_le => 4,
            .ci32_le, .cf32_le => 8,
        };
    }

    pub fn decode(self: Format, bytes: []const u8, samples: []Complex) !void {
        if (bytes.len % self.pairBytes() != 0) return error.TruncatedSamplePair;
        if (bytes.len / self.pairBytes() != samples.len) return error.SampleCountMismatch;

        switch (self) {
            .cu8 => for (samples, 0..) |*x, i| {
                x.re = (@as(f64, @floatFromInt(bytes[2 * i])) - 127.5) / 127.5;
                x.im = (@as(f64, @floatFromInt(bytes[2 * i + 1])) - 127.5) / 127.5;
            },
            inline .cs8, .ci16_le, .ci32_le => |format| {
                const T = switch (format) {
                    .cs8 => i8,
                    .ci16_le => i16,
                    .ci32_le => i32,
                    else => unreachable,
                };
                const width = @sizeOf(T);
                const scale = 1.0 / -@as(f64, std.math.minInt(T));
                for (samples, 0..) |*x, i| {
                    const pair = bytes[i * 2 * width ..][0 .. 2 * width];
                    x.re = @as(f64, @floatFromInt(std.mem.readInt(T, pair[0..width], .little))) * scale;
                    x.im = @as(f64, @floatFromInt(std.mem.readInt(T, pair[width..], .little))) * scale;
                }
            },
            .cf32_le => try iq.decode(bytes, samples),
        }
    }

    fn clipped(self: Format, x: Complex) bool {
        const high: f64 = switch (self) {
            .cu8, .cf32_le => 1,
            .cs8 => 1 - 0x1p-7,
            .ci16_le => 1 - 0x1p-15,
            .ci32_le => 1 - 0x1p-31,
        };
        return x.re <= -1 or x.re >= high or x.im <= -1 or x.im >= high;
    }
};

pub fn decimation(profile: truffe.Profile, rate: u32) !usize {
    const output_rate = profile.sample_rate_hz;
    if (rate == 0 or rate % output_rate != 0 or rate / output_rate > max_factor) return error.InvalidRate;
    return rate / output_rate;
}

pub fn mix(samples: []Complex, offset: usize, shift: f64, rate: f64) void {
    if (shift == 0) return;
    const radians = -tau * @rem(shift, rate) / rate;
    const step = Complex.expI(radians);
    var oscillator = Complex.expI(radians * @as(f64, @floatFromInt(offset)));
    for (samples) |*x| {
        x.* = x.mul(oscillator);
        oscillator = oscillator.mul(step);
    }
}

pub const Decimator = struct {
    factor: usize,
    taps: [2 * max_delay + 1]f64 = undefined,
    history: [2 * max_delay]Complex = @splat(.{}),
    pending: usize,

    pub fn init(factor: usize) Decimator {
        const delay = 11 * factor;
        if (factor == 1) return .{ .factor = 1, .pending = 0 };
        var self: Decimator = .{ .factor = factor, .pending = delay };

        // The midpoint between the SSB edge and output Nyquist scales with SCS.
        const cutoff = (2.82 / 7.68) / @as(f64, @floatFromInt(factor));
        const taps = self.taps[0 .. 2 * delay + 1];
        var sum: f64 = 0;
        for (taps, 0..) |*tap, i| {
            const t = @as(f64, @floatFromInt(i)) - @as(f64, @floatFromInt(delay));
            const angle = std.math.pi * t / @as(f64, @floatFromInt(delay));
            const window = 0.42 + 0.5 * @cos(angle) + 0.08 * @cos(2 * angle);
            const sinc = if (i == delay) 2 * cutoff else @sin(tau * cutoff * t) / (std.math.pi * t);
            tap.* = sinc * window;
            sum += tap.*;
        }
        for (taps) |*tap| tap.* /= sum;
        return self;
    }

    // The first window starts at -delay. Later chunks carry every sample from the
    // next window start, including the decimation phase when count % factor != 0.
    pub fn process(self: *Decimator, buffer: []Complex, count: usize, final: bool) []Complex {
        if (self.factor == 1) return buffer[0..count];
        const delay = 11 * self.factor;
        const taps = self.taps[0 .. 2 * delay + 1];
        const end = self.pending + count;
        const padded = buffer[0 .. end + if (final) delay else 0];
        @memcpy(padded[0..self.pending], self.history[0..self.pending]);
        @memset(padded[end..], .{});

        // Each output overwrites only samples already consumed by the next window.
        var pos: usize = 0;
        var written: usize = 0;
        while (pos + taps.len <= padded.len) : (pos += self.factor) {
            var sum: Complex = .{};
            for (padded[pos..][0..taps.len], taps) |x, tap| sum = sum.add(x.scale(tap));
            padded[written] = sum;
            written += 1;
        }
        self.pending = padded.len - pos;
        @memcpy(self.history[0..self.pending], padded[pos..]);
        return padded[0..written];
    }
};

pub const Source = enum { stdin, simulate };

pub const RxMeta = struct {
    mode: []const u8 = "receive_only",
    source: Source,
    driver: ?[]const u8,
    center_freq_hz: ?u64,
    input_format: Format,
    input_rate_hz: u32,
    shift_hz: f64,
    decimation: usize,
    dc_removed: bool,
    input_samples: usize,
    output_samples: usize,
    clipped_samples: usize,
    dc_offset_re: f64,
    dc_offset_im: f64,
};

pub const Options = struct {
    profile: truffe.Profile,
    format: Format,
    rate_hz: u32,
    shift_hz: f64 = 0,
    limit: usize,
    dc_remove: bool = false,
    rx: ?Source = null,
    driver: ?[]const u8 = null,
    center_freq_hz: ?u64 = null,
    source_path: []const u8 = "",
    failed_path: ?*[]const u8 = null,
};

const Result = struct {
    capture: Capture,
    meta: ?RxMeta,
};

/// The reader fills each request unless it reaches EOF. File slices require
/// their full length, while pipes may end early on a complete pair.
pub fn writeCapture(
    dir: Io.Dir,
    io: Io,
    arena: std.mem.Allocator,
    destination: []const u8,
    reader: anytype,
    options: Options,
) !Result {
    const factor = try decimation(options.profile, options.rate_hz);
    if (options.limit > iq.max_samples * factor) return error.CaptureTooLarge;
    if (options.failed_path) |p| p.* = destination;
    try dir.createDir(io, destination, .default_dir);
    errdefer dir.deleteDir(io, destination) catch {};
    const out = try dir.openDir(io, destination, .{ .follow_symlinks = false });
    defer out.close(io);

    const file = try out.createFile(io, "samples.cf32", .{ .exclusive = true });
    errdefer out.deleteFile(io, "samples.cf32") catch {};
    defer file.close(io);

    var bytes: [chunk_bytes]u8 = undefined;
    var buffer: [chunk_bytes / 2 + 3 * max_delay]Complex = undefined;
    const width = options.format.pairBytes();
    var fir = Decimator.init(factor);
    var offset: usize = 0;
    var written: usize = 0;
    var clipped: usize = 0;
    var total: Complex = .{};

    while (offset < options.limit) {
        const requested = @min(bytes.len / width, options.limit - offset) * width;
        if (options.failed_path) |p| p.* = options.source_path;
        const n = try reader.readSliceShort(bytes[0..requested]);
        const count = n / width;
        const samples = buffer[fir.pending..][0..count];
        try options.format.decode(bytes[0..n], samples);

        // A frequency shift moves LO leakage away from DC. Estimate it at
        // the input rate and keep block boundaries independent of pipe reads.
        if ((options.rx != null or options.dc_remove) and count != 0) {
            var sum: Complex = .{};
            for (samples) |x| {
                sum = sum.add(x);
                clipped += @intFromBool(options.format.clipped(x));
            }
            total = total.add(sum);
            if (options.dc_remove) {
                const mean = sum.scale(1 / @as(f64, @floatFromInt(count)));
                for (samples) |*x| x.* = x.sub(mean);
            }
        }
        mix(samples, offset, options.shift_hz, @floatFromInt(options.rate_hz));
        offset += count;

        // A pipe can close exactly at a chunk boundary. Feed the final
        // padding even when the last read produced zero new samples.
        const final = n < requested or offset == options.limit;
        var result = fir.process(&buffer, count, final);
        written += result.len;
        if (options.failed_path) |p| p.* = destination;
        while (result.len > 0) {
            const chunk = result[0..@min(iq.chunk_samples, result.len)];
            const encoded = bytes[0 .. chunk.len * iq.pair_bytes];
            try iq.encode(chunk, encoded);
            try file.writeStreamingAll(io, encoded);
            result = result[chunk.len..];
        }
        if (final) break;
    }
    if (offset == 0) return error.EmptySlice;

    const capture = Capture.initForProfile(options.profile, written);
    try writeExclusiveFile(out, io, "capture.json", try std.json.Stringify.valueAlloc(arena, capture, .{}));
    errdefer out.deleteFile(io, "capture.json") catch {};
    const source = options.rx orelse return .{ .capture = capture, .meta = null };
    const mean = total.scale(1 / @as(f64, @floatFromInt(offset)));
    const meta: RxMeta = .{
        .source = source,
        .driver = options.driver,
        .center_freq_hz = options.center_freq_hz,
        .input_format = options.format,
        .input_rate_hz = options.rate_hz,
        .shift_hz = options.shift_hz,
        .decimation = factor,
        .dc_removed = options.dc_remove,
        .input_samples = offset,
        .output_samples = written,
        .clipped_samples = clipped,
        .dc_offset_re = mean.re,
        .dc_offset_im = mean.im,
    };
    try writeExclusiveFile(out, io, "rx_meta.json", try std.json.Stringify.valueAlloc(arena, meta, .{}));
    return .{ .capture = capture, .meta = meta };
}

fn writeExclusiveFile(dir: Io.Dir, io: Io, sub_path: []const u8, data: []const u8) !void {
    const file = try dir.createFile(io, sub_path, .{ .exclusive = true });
    errdefer dir.deleteFile(io, sub_path) catch {};
    defer file.close(io);
    try file.writeStreamingAll(io, data);
}
