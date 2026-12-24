const std = @import("std");
const Io = std.Io;
const truffe = @import("truffe");
const Complex = truffe.Complex;
const iq = truffe.iq;
const Capture = truffe.manifest.CaptureManifest;
const testing = std.testing;

const default_profile = truffe.Profile.fr1_15khz_case_a;
const max_factor = 16;
const max_delay = 11 * max_factor;
const chunk_bytes = 64 * 1024;
const tau = 2 * std.math.pi;

const usage =
    \\Usage: convert_capture INPUT OUTPUT_DIR --format ci16_le|ci32_le|cf32_le --rate-hz HZ
    \\       [--profile 15khz|30khz] [--shift-hz HZ] [--start-sample N] [--max-samples N] [--sigmf-meta PATH]
    \\
    \\Use a new output directory and a rate of 1..16 times 7680000 Hz (default) or 15360000 Hz (30khz).
    \\Shift is SSB center minus recording center in Hz (default 0).
    \\Start and length count complex input samples (default the entire file).
    \\
;

const Format = enum {
    ci16_le,
    ci32_le,
    cf32_le,

    fn pairBytes(self: Format) usize {
        return if (self == .ci16_le) 4 else 8;
    }

    fn decode(self: Format, bytes: []const u8, samples: []Complex) !void {
        if (bytes.len % self.pairBytes() != 0) return error.TruncatedSamplePair;
        if (bytes.len / self.pairBytes() != samples.len) return error.SampleCountMismatch;

        switch (self) {
            inline .ci16_le, .ci32_le => |format| {
                const T = if (format == .ci16_le) i16 else i32;
                const width = @sizeOf(T);
                const scale = if (format == .ci16_le) 0x1p-15 else 0x1p-31;
                for (samples, 0..) |*x, i| {
                    const pair = bytes[i * 2 * width ..][0 .. 2 * width];
                    x.re = @as(f64, @floatFromInt(std.mem.readInt(T, pair[0..width], .little))) * scale;
                    x.im = @as(f64, @floatFromInt(std.mem.readInt(T, pair[width..], .little))) * scale;
                }
            },
            .cf32_le => try iq.decode(bytes, samples),
        }
    }
};

const Options = struct {
    profile: truffe.Profile = default_profile,
    format: Format,
    rate_hz: u32,
    shift_hz: f64 = 0,
    start: u64 = 0,
    count: ?u64 = null,
    meta: ?[]const u8 = null,

    fn parse(args: []const []const u8) !Options {
        if (args.len < 2 or args.len % 2 != 0) return error.MissingArgument;
        for (args[0..2]) |path| if (std.mem.startsWith(u8, path, "-")) return error.ExpectedPath;

        var profile = default_profile;
        var format: ?Format = null;
        var rate: u32 = 0;
        var shift: f64 = 0;
        var start: u64 = 0;
        var count: ?u64 = null;
        var meta: ?[]const u8 = null;
        var i: usize = 2;
        while (i < args.len) : (i += 2) {
            const key = args[i];
            const value = args[i + 1];
            if (std.mem.eql(u8, key, "--format")) {
                format = std.meta.stringToEnum(Format, value) orelse return error.InvalidFormat;
            } else if (std.mem.eql(u8, key, "--profile")) {
                profile = truffe.Profile.parseCli(value) orelse return error.UnsupportedProfile;
            } else if (std.mem.eql(u8, key, "--rate-hz")) {
                rate = try std.fmt.parseInt(u32, value, 10);
            } else if (std.mem.eql(u8, key, "--shift-hz")) {
                shift = try std.fmt.parseFloat(f64, value);
            } else if (std.mem.eql(u8, key, "--start-sample")) {
                start = try std.fmt.parseInt(u64, value, 10);
            } else if (std.mem.eql(u8, key, "--max-samples")) {
                count = try std.fmt.parseInt(u64, value, 10);
            } else if (std.mem.eql(u8, key, "--sigmf-meta")) {
                meta = value;
            } else return error.UnknownOption;
        }

        const output_rate = profile.sample_rate_hz;
        if (rate == 0 or rate % output_rate != 0 or rate / output_rate > max_factor) return error.InvalidRate;
        if (!std.math.isFinite(shift)) return error.InvalidShift;
        if (count == 0) return error.EmptySlice;
        return .{
            .profile = profile,
            .format = format orelse return error.MissingFormat,
            .rate_hz = rate,
            .shift_hz = shift,
            .start = start,
            .count = count,
            .meta = meta,
        };
    }

    fn factor(self: Options) usize {
        return self.rate_hz / self.profile.sample_rate_hz;
    }

    fn sliceLength(self: Options, file_size: u64) !usize {
        const width = self.format.pairBytes();
        if (file_size % width != 0) return error.TruncatedSamplePair;
        const total = file_size / width;
        if (self.start >= total) return error.StartOutsideCapture;
        const remaining = total - self.start;
        const count = self.count orelse remaining;
        if (count > remaining) return error.SliceOutsideCapture;
        if (count > iq.max_samples * self.factor()) return error.CaptureTooLarge;
        return @intCast(count);
    }
};

fn openRegular(dir: Io.Dir, io: Io, path: []const u8) !Io.File {
    // Check before opening so a named pipe cannot block conversion.
    const stat = try dir.statFile(io, path, .{ .follow_symlinks = false });
    if (stat.kind != .file) return error.NotRegularFile;

    const file = try dir.openFile(io, path, .{ .follow_symlinks = false });
    errdefer file.close(io);
    if ((try file.stat(io)).kind != .file) return error.NotRegularFile;
    return file;
}

fn checkMetadata(dir: Io.Dir, io: Io, arena: std.mem.Allocator, path: []const u8, options: Options) !void {
    const file = try openRegular(dir, io, path);
    defer file.close(io);
    const size = try file.length(io);
    if (size > 64 * 1024) return error.StreamTooLong;
    const bytes = try arena.alloc(u8, @intCast(size));
    if (try file.readPositionalAll(io, bytes, 0) != bytes.len) return error.TruncatedMetadata;

    // Trimmed SigMF recordings can retain the original core:length.
    const Metadata = struct {
        global: struct {
            @"core:datatype": []const u8,
            @"core:sample_rate": f64,
            @"core:num_channels": u32 = 1,
        },
    };
    const meta = try std.json.parseFromSliceLeaky(Metadata, arena, bytes, .{ .ignore_unknown_fields = true });
    if (!std.mem.eql(u8, meta.global.@"core:datatype", @tagName(options.format))) return error.FormatMismatch;
    if (meta.global.@"core:sample_rate" != @as(f64, @floatFromInt(options.rate_hz))) return error.RateMismatch;
    if (meta.global.@"core:num_channels" != 1) return error.UnsupportedChannelCount;
}

fn mix(samples: []Complex, offset: usize, shift: f64, rate: f64) void {
    if (shift == 0) return;
    const radians = -tau * @rem(shift, rate) / rate;
    const step = Complex.expI(radians);
    var oscillator = Complex.expI(radians * @as(f64, @floatFromInt(offset)));
    for (samples) |*x| {
        x.* = x.mul(oscillator);
        oscillator = oscillator.mul(step);
    }
}

const Decimator = struct {
    factor: usize,
    taps: [2 * max_delay + 1]f64 = undefined,
    history: [2 * max_delay]Complex = @splat(.{}),
    pending: usize,

    fn init(factor: usize) Decimator {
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
    fn process(self: *Decimator, buffer: []Complex, count: usize, final: bool) []Complex {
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

fn stream(
    io: Io,
    input: Io.File,
    output: Io.File,
    options: Options,
    length: usize,
    source: []const u8,
    destination: []const u8,
    failed_path: ?*[]const u8,
) !usize {
    var bytes: [chunk_bytes]u8 = undefined;
    var buffer: [chunk_bytes / 4 + 3 * max_delay]Complex = undefined;
    const width = options.format.pairBytes();
    var fir = Decimator.init(options.factor());
    var offset: usize = 0;
    var written: usize = 0;
    while (offset < length) {
        const count = @min(bytes.len / width, length - offset);
        const raw = bytes[0 .. count * width];
        if (failed_path) |p| p.* = source;
        if (try input.readPositionalAll(io, raw, (options.start + offset) * width) != raw.len)
            return error.TruncatedSamplePair;

        const samples = buffer[fir.pending..][0..count];
        try options.format.decode(raw, samples);
        mix(samples, offset, options.shift_hz, @floatFromInt(options.rate_hz));
        offset += count;

        var result = fir.process(&buffer, count, offset == length);
        written += result.len;
        if (failed_path) |p| p.* = destination;
        while (result.len > 0) {
            const chunk = result[0..@min(iq.chunk_samples, result.len)];
            const encoded = bytes[0 .. chunk.len * iq.pair_bytes];
            try iq.encode(chunk, encoded);
            try output.writeStreamingAll(io, encoded);
            result = result[chunk.len..];
        }
    }
    return written;
}

fn convert(
    dir: Io.Dir,
    io: Io,
    arena: std.mem.Allocator,
    source: []const u8,
    destination: []const u8,
    options: Options,
    failed_path: ?*[]const u8,
) !Capture {
    if (failed_path) |p| p.* = source;
    const input = try openRegular(dir, io, source);
    defer input.close(io);
    const length = try options.sliceLength(try input.length(io));
    if (options.meta) |path| {
        if (failed_path) |p| p.* = path;
        try checkMetadata(dir, io, arena, path, options);
    }

    if (failed_path) |p| p.* = destination;
    try dir.createDir(io, destination, .default_dir);
    errdefer dir.deleteDir(io, destination) catch {};
    const out = try dir.openDir(io, destination, .{});
    defer out.close(io);
    const file = try out.createFile(io, "samples.cf32", .{});
    errdefer out.deleteFile(io, "samples.cf32") catch {};
    defer file.close(io);
    const written = try stream(io, input, file, options, length, source, destination, failed_path);
    const capture = Capture.initForProfile(options.profile, written);
    if (failed_path) |p| p.* = destination;
    errdefer out.deleteFile(io, "capture.json") catch {};
    try out.writeFile(io, .{ .sub_path = "capture.json", .data = try std.json.Stringify.valueAlloc(arena, capture, .{}) });
    return capture;
}

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = (try init.minimal.args.toSlice(arena))[1..];
    const stdout = Io.File.stdout();
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            try stdout.writeStreamingAll(init.io, usage);
            return 0;
        }
    }

    const options = Options.parse(args) catch |err| {
        std.debug.print("convert_capture: {s}\n{s}", .{ @errorName(err), usage });
        return 2;
    };
    var failed_path: []const u8 = args[0];
    const capture = convert(.cwd(), init.io, arena, args[0], args[1], options, &failed_path) catch |err| {
        std.debug.print("convert_capture: {s}: {s}\n", .{ failed_path, @errorName(err) });
        return 1;
    };
    var buffer: [512]u8 = undefined;
    var writer = Io.File.Writer.init(stdout, init.io, &buffer);
    try truffe.manifest.writeReport(&writer.interface, .json, capture);
    try writer.interface.flush();
    return 0;
}

test "signed little-endian pairs preserve both extremes and zero" {
    var samples: [2]Complex = undefined;
    const short = [_]u8{ 0, 128, 255, 127, 0, 0, 0, 0 };
    try Format.ci16_le.decode(&short, &samples);
    try testing.expectEqual(Complex{ .re = -1, .im = 1 - 0x1p-15 }, samples[0]);
    try testing.expectEqual(Complex{}, samples[1]);
    try testing.expectError(error.TruncatedSamplePair, Format.ci16_le.decode(short[0..7], &samples));

    const long = [_]u8{ 255, 255, 255, 127, 0, 0, 0, 128, 0, 0, 0, 0, 0, 0, 0, 0 };
    try Format.ci32_le.decode(&long, &samples);
    try testing.expectEqual(Complex{ .re = 1 - 0x1p-31, .im = -1 }, samples[0]);
    try testing.expectEqual(Complex{}, samples[1]);
    try testing.expectError(error.TruncatedSamplePair, Format.ci32_le.decode(long[0..15], &samples));
    try testing.expectError(error.NonFiniteSample, Format.cf32_le.decode(&long, &samples));
}

test "invalid rates, shifts, partial files and oversized slices fail before conversion" {
    for ([_][]const u8{ "0", "7680001", "130560000" }) |rate| {
        try testing.expectError(error.InvalidRate, Options.parse(&.{ "in", "out", "--format", "ci16_le", "--rate-hz", rate }));
    }
    try testing.expectError(error.InvalidShift, Options.parse(&.{ "in", "out", "--rate-hz", "7680000", "--shift-hz", "inf" }));
    var options: Options = .{ .format = .ci16_le, .rate_hz = 23_040_000, .start = 1 };
    try testing.expectError(error.TruncatedSamplePair, options.sliceLength(9));
    try testing.expectError(error.StartOutsideCapture, options.sliceLength(4));
    try testing.expectEqual(iq.max_samples * 3, try options.sliceLength((iq.max_samples * 3 + 1) * 4));
    try testing.expectError(error.CaptureTooLarge, options.sliceLength((iq.max_samples * 3 + 2) * 4));
    options.count = std.math.maxInt(u64);
    try testing.expectError(error.SliceOutsideCapture, options.sliceLength(8));
}

test "SigMF checks rate and format while the physical file bounds the unfiltered slice" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const io = testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "meta", .data =
        \\{"global":{"core:datatype":"cf32_le","core:sample_rate":7680000.0},"captures":[{"core:length":999}]}
    });
    const data = [_]u8{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 128, 63, 0, 0, 128, 191 };
    try tmp.dir.writeFile(io, .{ .sub_path = "input", .data = &data });
    var options: Options = .{ .format = .ci32_le, .rate_hz = default_profile.sample_rate_hz, .start = 1, .count = 1, .meta = "meta" };
    var failed: []const u8 = "";
    try testing.expectError(error.FormatMismatch, convert(tmp.dir, io, arena.allocator(), "input", "out", options, &failed));
    try testing.expectEqualStrings("meta", failed);
    options.format = .cf32_le;
    options.rate_hz *= 2;
    try testing.expectError(error.RateMismatch, convert(tmp.dir, io, arena.allocator(), "input", "out", options, &failed));
    options.rate_hz = default_profile.sample_rate_hz;

    for ([_][]const u8{
        \\{"global":{"core:datatype":"cf32_le","core:sample_rate":7680000.0,"core:num_channels":2}}
        ,
        \\{"global":{"core:datatype":"cf32_le","core:sample_rate":7680000.0,"core:num_channels":0}}
    }) |bad_meta| {
        try tmp.dir.writeFile(io, .{ .sub_path = "bad_meta", .data = bad_meta });
        options.meta = "bad_meta";
        try testing.expectError(error.UnsupportedChannelCount, convert(tmp.dir, io, arena.allocator(), "input", "out", options, &failed));
        try testing.expectEqualStrings("bad_meta", failed);
    }

    options.meta = "missing_meta";
    try testing.expectError(error.FileNotFound, convert(tmp.dir, io, arena.allocator(), "input", "out", options, &failed));
    try testing.expectEqualStrings("missing_meta", failed);

    options.meta = "meta";
    const capture = try convert(tmp.dir, io, arena.allocator(), "input", "out", options, &failed);
    try testing.expectEqual(1, capture.sample_count);
    const bytes = try tmp.dir.readFileAlloc(io, "out/samples.cf32", arena.allocator(), .limited(32));
    try testing.expectEqualSlices(u8, data[8..], bytes);

    try testing.expectError(error.PathAlreadyExists, convert(tmp.dir, io, arena.allocator(), "input", "out", options, &failed));
    try testing.expectEqualStrings("out", failed);
}

test "either sign of SSB offset mixes to DC with phase continuous across reads" {
    var samples: [2057]Complex = undefined;
    for ([_]f64{ -7.05e6, 7.05e6 }) |shift| {
        for (&samples, 0..) |*x, n| x.* = Complex.expI(tau * (shift / 23.04e6) * @as(f64, @floatFromInt(n)));
        mix(samples[0..1024], 0, shift, 23.04e6);
        mix(samples[1024..], 1024, shift, 23.04e6);
        for (samples) |x| try testing.expect(x.sub(.{ .re = 1 }).mag() < 2e-12);
    }
}

test "23.04 MS/s filter preserves the SSB and rejects aliases by over 70 dB" {
    const fir = Decimator.init(3);
    for (0..1153) |i| {
        const hz: f64 = @floatFromInt(i * 10_000);
        if (hz > 1.8e6 and hz < 3.84e6) continue;
        var response: Complex = .{};
        for (fir.taps[0..67], 0..) |tap, k| {
            const phase = tau * hz * @as(f64, @floatFromInt(k)) / 23.04e6;
            response = response.add(Complex.expI(phase).scale(tap));
        }
        if (hz == 0) try testing.expectApproxEqAbs(1, response.mag(), 1e-14);
        if (hz <= 1.8e6) try testing.expectApproxEqAbs(1, response.mag(), 0.0004);
        if (hz >= 3.84e6) try testing.expect(response.magSq() < 1e-7);
    }
}

test "centered filtering aligns impulses at both slice edges and in the middle" {
    for ([_]usize{ 0, 42, 100 }) |k| {
        var fir = Decimator.init(3);
        var buffer: [301 + 66]Complex = @splat(.{});
        buffer[fir.pending + 3 * k].re = 1;
        const output = fir.process(&buffer, 301, true);
        try testing.expectEqual(101, output.len);
        for (output, 0..) |x, i| {
            if (i == k) {
                try testing.expectApproxEqAbs(0.2448, x.re, 0.0001);
            } else try testing.expect(x.mag() < output[k].re);
        }
    }
}

test "streaming convolution equals a single zero-padded buffer across 64 KiB reads" {
    const chunk = chunk_bytes / 4;
    const count = 3 * chunk + 5;
    const input = try testing.allocator.alloc(Complex, count + 66);
    defer testing.allocator.free(input);
    @memset(input, .{});
    try truffe.generator.generate(.{ .noise = .{ .seed = 5001 } }, input[33..][0..count]);

    var fir = Decimator.init(3);
    var buffer: [chunk + 99]Complex = undefined;
    var k: usize = 0;
    var offset: usize = 0;
    while (offset < count) {
        const len = @min(chunk, count - offset);
        @memcpy(buffer[fir.pending..][0..len], input[33 + offset ..][0..len]);
        offset += len;
        for (fir.process(&buffer, len, offset == count)) |actual| {
            var expected: Complex = .{};
            for (input[3 * k ..][0..67], fir.taps[0..67]) |x, tap| expected = expected.add(x.scale(tap));
            try testing.expectEqual(expected, actual);
            k += 1;
        }
    }
    try testing.expectEqual((count + 2) / 3, k);
}

test "a shifted 23.04 MS/s ci16 recording recovers PCI, useful start and residual CFO" {
    try checkShiftedCapture(default_profile, 3, -7.05e6, 3750);
}

test "122.88 MS/s ci16 downsampled by eight recovers Case C PCI, useful start and CFO" {
    try checkShiftedCapture(truffe.Profile.fr1_30khz_case_c, 8, -39.44e6, 7500);
}

fn checkShiftedCapture(profile: truffe.Profile, factor: usize, shift: f64, cfo: f64) !void {
    const sdr = @import("sdr");
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const io = testing.io;
    const alloc = arena.allocator();
    const start = 5300;
    const rate: u32 = @intCast(profile.sample_rate_hz * factor);
    const source = try alloc.alloc(Complex, factor * 8192);
    @memset(source, .{});
    try sdr.sampleBlock(source, start, 1.0 / @as(f64, @floatFromInt(factor)));

    const raw = try alloc.alloc(u8, 4 * (source.len + 7));
    @memset(raw[0..28], 0);
    for (source, 0..) |x, n| {
        const y = x.mul(Complex.expI(tau * (shift + cfo) / @as(f64, @floatFromInt(rate)) * @as(f64, @floatFromInt(n))));
        const pair = raw[(7 + n) * 4 ..][0..4];
        std.mem.writeInt(i16, pair[0..2], @intFromFloat(@round(y.re * 32768)), .little);
        std.mem.writeInt(i16, pair[2..4], @intFromFloat(@round(y.im * 32768)), .little);
    }
    try tmp.dir.writeFile(io, .{ .sub_path = "radio", .data = raw });
    const capture = try convert(tmp.dir, io, alloc, "radio", "converted", .{
        .format = .ci16_le,
        .profile = profile,
        .rate_hz = rate,
        .shift_hz = shift,
        .start = 7,
    }, null);
    try testing.expectEqualStrings(profile.name, capture.profile);
    try testing.expectEqual(profile.sample_rate_hz, capture.sample_rate_hz);
    try testing.expectEqual(8192, capture.sample_count);
    const file = try tmp.dir.openFile(io, "converted/samples.cf32", .{});
    defer file.close(io);
    const samples = try alloc.alloc(Complex, capture.sample_count);
    try iq.readSamples(file, io, 0, samples);

    const rx = try sdr.Receiver.create();
    defer testing.allocator.destroy(rx);
    const hits = truffe.pss_detector.searchWithProfile(profile, samples, &rx.correlator, &rx.workspace, &rx.out).candidates;
    try testing.expectEqual(1, hits.len);
    try testing.expectEqual(.candidate_pci, hits[0].status);
    try testing.expectEqual(127, hits[0].pci);
    try testing.expectEqual(start, hits[0].sample_index);
    try testing.expectApproxEqAbs(cfo, hits[0].cfo_hz, 1);
}
