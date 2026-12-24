const std = @import("std");
const Io = std.Io;
const nr = @import("truffe");
const Complex = nr.Complex;
const pipeline = @import("iq_pipeline.zig");
const sampler = @import("sample_ssb.zig");
const testing = std.testing;

const usage =
    \\Usage: capture_sdr OUT_DIR (--stdin | --simulate) [options]
    \\  --format cu8|cs8|ci16_le|ci32_le|cf32_le --rate-hz HZ  (required for stdin)
    \\  --profile 15khz|30khz  --shift-hz HZ  --dc-remove
    \\  --duration-ms MS (default 25) | --max-samples N (input pairs)
    \\  --driver NAME  --center-freq-hz HZ
    \\Simulation accepts cu8, cs8 (default) or ci16_le and defaults to the profile rate.
    \\  --pci N (127)  --sfn N (optional MIB)  --cfo-hz HZ  --snr-db DB (30)
    \\  --dc-re RE  --dc-im IM  --seed U64 (7001)
    \\
;

const gain = 4.0;

const Simulation = struct {
    pci: u16 = 127,
    sfn: ?u10 = null,
    cfo_hz: f64 = 0,
    snr_db: f64 = 30,
    dc: Complex = .{},
    seed: u64 = 7001,

    fn noiseSigma(self: Simulation) f64 {
        const pss_rms = gain * @sqrt(@as(f64, nr.pss_len)) / @as(f64, nr.Profile.fr1_15khz_case_a.fft_size);
        return pss_rms * std.math.pow(f64, 10, -self.snr_db / 20) / std.math.sqrt2;
    }
};

const Options = struct {
    stream: pipeline.Options,
    simulation: Simulation,

    fn parse(args: []const []const u8) !Options {
        if (args.len == 0 or args[0].len == 0 or args[0][0] == '-') return error.ExpectedPath;

        var mode: ?pipeline.Source = null;
        var profile = nr.Profile.fr1_15khz_case_a;
        var format: ?pipeline.Format = null;
        var rate: ?u32 = null;
        var shift: f64 = 0;
        var remove = false;
        var duration: ?u32 = null;
        var limit: ?u64 = null;
        var driver: ?[]const u8 = null;
        var center: ?u64 = null;

        var sim: Simulation = .{};
        var sim_flags = false;

        var i: usize = 1;
        while (i < args.len) : (i += 1) {
            const key = args[i];
            if (std.mem.eql(u8, key, "--stdin") or std.mem.eql(u8, key, "--simulate")) {
                if (mode != null) return error.ConflictingSources;
                mode = if (std.mem.eql(u8, key, "--stdin")) .stdin else .simulate;
                continue;
            }
            if (std.mem.eql(u8, key, "--dc-remove")) {
                remove = true;
                continue;
            }

            i += 1;
            if (i == args.len) return error.MissingArgument;
            const value = args[i];

            if (std.mem.eql(u8, key, "--format")) {
                format = std.meta.stringToEnum(pipeline.Format, value) orelse return error.InvalidFormat;
            } else if (std.mem.eql(u8, key, "--profile")) {
                profile = nr.Profile.parseCli(value) orelse return error.UnsupportedProfile;
            } else if (std.mem.eql(u8, key, "--rate-hz")) {
                rate = try std.fmt.parseInt(u32, value, 10);
            } else if (std.mem.eql(u8, key, "--shift-hz")) {
                shift = try std.fmt.parseFloat(f64, value);
            } else if (std.mem.eql(u8, key, "--duration-ms")) {
                duration = try std.fmt.parseInt(u32, value, 10);
            } else if (std.mem.eql(u8, key, "--max-samples")) {
                limit = try std.fmt.parseInt(u64, value, 10);
            } else if (std.mem.eql(u8, key, "--center-freq-hz")) {
                center = try std.fmt.parseInt(u64, value, 10);
            } else if (std.mem.eql(u8, key, "--driver")) {
                if (value.len == 0 or std.mem.startsWith(u8, value, "--") or !std.unicode.utf8ValidateSlice(value))
                    return error.InvalidDriver;
                driver = value;
            } else {
                sim_flags = true;
                if (std.mem.eql(u8, key, "--pci")) {
                    sim.pci = try std.fmt.parseInt(u16, value, 10);
                } else if (std.mem.eql(u8, key, "--sfn")) {
                    sim.sfn = try std.fmt.parseInt(u10, value, 10);
                } else if (std.mem.eql(u8, key, "--cfo-hz")) {
                    sim.cfo_hz = try std.fmt.parseFloat(f64, value);
                } else if (std.mem.eql(u8, key, "--snr-db")) {
                    sim.snr_db = try std.fmt.parseFloat(f64, value);
                } else if (std.mem.eql(u8, key, "--dc-re")) {
                    sim.dc.re = try std.fmt.parseFloat(f64, value);
                } else if (std.mem.eql(u8, key, "--dc-im")) {
                    sim.dc.im = try std.fmt.parseFloat(f64, value);
                } else if (std.mem.eql(u8, key, "--seed")) {
                    sim.seed = try std.fmt.parseInt(u64, value, 10);
                } else return error.UnknownOption;
            }
        }

        const source = mode orelse return error.MissingSource;
        if (source == .stdin) {
            if (sim_flags) return error.SimulationOnly;
            if (format == null) return error.MissingFormat;
            if (rate == null) return error.MissingRate;
        } else {
            if (format == .ci32_le or format == .cf32_le) return error.InvalidFormat;
            if (sim.pci >= nr.pci_count) return error.InvalidCellId;
            if (!std.math.isFinite(sim.dc.re) or !std.math.isFinite(sim.dc.im)) return error.InvalidDc;
            if (!std.math.isFinite(sim.cfo_hz)) return error.InvalidCfo;
            if (!std.math.isFinite(sim.snr_db) or !std.math.isFinite(sim.noiseSigma())) return error.InvalidSnr;
        }

        const hz = rate orelse profile.sample_rate_hz;
        const factor = try pipeline.decimation(profile, hz);
        if (!std.math.isFinite(shift) or @abs(shift) > @as(f64, @floatFromInt(hz)) / 2) return error.InvalidShift;

        if (duration != null and limit != null) return error.ConflictingLengths;
        const count = limit orelse @as(u64, duration orelse 25) * (hz / 1000);
        if (count == 0) return error.EmptySlice;
        if (count > nr.iq.max_samples * factor) return error.CaptureTooLarge;

        return .{
            .stream = .{
                .profile = profile,
                .format = format orelse .cs8,
                .rate_hz = hz,
                .shift_hz = shift,
                .limit = @intCast(count),
                .dc_remove = remove,
                .rx = source,
                .driver = driver,
                .center_freq_hz = center,
            },
            .simulation = sim,
        };
    }
};

const Simulator = struct {
    format: pipeline.Format,
    block: []Complex,
    start: usize,
    offset: usize = 0,
    prng: std.Random.DefaultPrng,
    sigma: f64,
    dc: Complex,

    fn init(arena: std.mem.Allocator, options: Options) !Simulator {
        const stream = options.stream;
        const sim = options.simulation;
        const factor = try pipeline.decimation(stream.profile, stream.rate_hz);
        const block = try arena.alloc(Complex, sampler.block_len * factor);
        const start = (4096 - 36) * factor;
        const burst: nr.generator.Burst = .{
            .profile = stream.profile,
            .pss_useful_start = 36,
            .n_id_1 = sim.pci / 3,
            .n_id_2 = @intCast(sim.pci % 3),
            .gain = .{ .re = gain },
            .mib = if (sim.sfn) |sfn| .{ .sfn = sfn } else null,
        };
        try sampler.sample(block, burst, 1 / @as(f64, @floatFromInt(factor)));
        pipeline.mix(block, start, -(stream.shift_hz + sim.cfo_hz), @floatFromInt(stream.rate_hz));
        return .{
            .format = stream.format,
            .block = block,
            .start = start,
            .prng = .init(sim.seed),
            .sigma = sim.noiseSigma(),
            .dc = sim.dc,
        };
    }

    fn fill(self: *Simulator, bytes: []u8) void {
        const rng = self.prng.random();
        const width = self.format.pairBytes();
        for (0..bytes.len / width) |i| {
            const n = self.offset + i;
            var x = self.dc;
            if (n >= self.start and n - self.start < self.block.len)
                x = x.add(self.block[n - self.start]);
            x.re += self.sigma * rng.floatNorm(f64);
            x.im += self.sigma * rng.floatNorm(f64);

            const pair = bytes[i * width ..][0..width];
            const half = width / 2;
            quantize(self.format, x.re, pair[0..half]);
            quantize(self.format, x.im, pair[half..]);
        }
        self.offset += bytes.len / width;
    }

    fn quantize(format: pipeline.Format, x: f64, bytes: []u8) void {
        switch (format) {
            .cu8 => bytes[0] = @intFromFloat(std.math.clamp(@round(x * 127.5 + 127.5), 0, 255)),
            .cs8 => bytes[0] = @bitCast(@as(i8, @intFromFloat(std.math.clamp(@round(x * 128), -128, 127)))),
            .ci16_le => std.mem.writeInt(i16, bytes[0..2], @intFromFloat(std.math.clamp(@round(x * 32768), -32768, 32767)), .little),
            .ci32_le, .cf32_le => unreachable,
        }
    }
};

const RxSource = union(pipeline.Source) {
    stdin: *Io.Reader,
    simulate: Simulator,

    pub fn readSliceShort(self: *RxSource, bytes: []u8) !usize {
        switch (self.*) {
            .stdin => |reader| return reader.readSliceShort(bytes),
            .simulate => |*sim| sim.fill(bytes),
        }
        return bytes.len;
    }
};

fn capture(dir: Io.Dir, io: Io, arena: std.mem.Allocator, path: []const u8, options: Options, stdin: *Io.Reader) !pipeline.RxMeta {
    var source: RxSource = switch (options.stream.rx.?) {
        .stdin => .{ .stdin = stdin },
        .simulate => .{ .simulate = try Simulator.init(arena, options) },
    };
    const result = try pipeline.writeCapture(dir, io, arena, path, &source, options.stream);
    return result.meta.?;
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
        std.debug.print("capture_sdr: {s}\n{s}", .{ @errorName(err), usage });
        return 2;
    };
    var reader = Io.File.stdin().readerStreaming(init.io, &.{});
    const meta = capture(.cwd(), init.io, arena, args[0], options, &reader.interface) catch |err| {
        std.debug.print("capture_sdr: {s}: {s}\n", .{ args[0], @errorName(err) });
        return 1;
    };
    var buffer: [512]u8 = undefined;
    var writer = Io.File.Writer.init(stdout, init.io, &buffer);
    try std.json.Stringify.value(meta, .{}, &writer.interface);
    try writer.interface.writeByte('\n');
    try writer.interface.flush();
    return 0;
}

test "capture validates input rate, output cap, lengths and mode-specific arguments" {
    for ([_][]const u8{ "0", "3200000", "7680001", "130560000" }) |rate|
        try testing.expectError(error.InvalidRate, Options.parse(&.{ "rx", "--simulate", "--rate-hz", rate }));
    try testing.expectError(error.CaptureTooLarge, Options.parse(&.{ "rx", "--simulate", "--duration-ms", "274" }));
    try testing.expectError(error.CaptureTooLarge, Options.parse(&.{ "rx", "--simulate", "--profile", "30khz", "--duration-ms", "137" }));
    try testing.expectError(error.CaptureTooLarge, Options.parse(&.{ "rx", "--simulate", "--rate-hz", "15360000", "--max-samples", "4194305" }));
    const max = try Options.parse(&.{ "rx", "--simulate", "--rate-hz", "15360000", "--max-samples", "4194304" });
    try testing.expectEqual(4194304, max.stream.limit);
    try testing.expectError(error.EmptySlice, Options.parse(&.{ "rx", "--simulate", "--duration-ms", "0" }));
    try testing.expectError(error.ConflictingLengths, Options.parse(&.{ "rx", "--simulate", "--duration-ms", "1", "--max-samples", "5" }));
    try testing.expectError(error.MissingSource, Options.parse(&.{"rx"}));
    try testing.expectError(error.ConflictingSources, Options.parse(&.{ "rx", "--simulate", "--stdin" }));
    try testing.expectError(error.MissingFormat, Options.parse(&.{ "rx", "--stdin" }));
    try testing.expectError(error.MissingRate, Options.parse(&.{ "rx", "--stdin", "--format", "cs8" }));
    try testing.expectError(error.SimulationOnly, Options.parse(&.{ "rx", "--stdin", "--seed", "1" }));
    try testing.expectError(error.InvalidFormat, Options.parse(&.{ "rx", "--simulate", "--format", "cf32_le" }));
    try testing.expectError(error.InvalidCellId, Options.parse(&.{ "rx", "--simulate", "--pci", "1008" }));
    try testing.expectError(error.Overflow, Options.parse(&.{ "rx", "--simulate", "--sfn", "1024" }));
    try testing.expectError(error.InvalidShift, Options.parse(&.{ "rx", "--simulate", "--shift-hz", "inf" }));
    try testing.expectError(error.InvalidDc, Options.parse(&.{ "rx", "--simulate", "--dc-im", "nan" }));
    try testing.expectError(error.InvalidCfo, Options.parse(&.{ "rx", "--simulate", "--cfo-hz", "inf" }));
    try testing.expectError(error.InvalidSnr, Options.parse(&.{ "rx", "--simulate", "--snr-db", "nan" }));
}

test "ADC rail counts include either component once, before DC removal and input limit" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var memory = std.heap.ArenaAllocator.init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const options = try Options.parse(&.{ "rx", "--stdin", "--format", "cs8", "--rate-hz", "7680000", "--max-samples", "3", "--dc-remove", "--driver", "receiver", "--center-freq-hz", "3500000000" });
    var reader = Io.Reader.fixed(&.{ 128, 127, 32, 127, 0, 0, 127, 127 });
    const report = try capture(tmp.dir, testing.io, arena, "rx", options, &reader);
    try testing.expectEqual(3, report.input_samples);
    try testing.expectEqual(3, report.output_samples);
    try testing.expectEqual(2, report.clipped_samples);
    try testing.expectEqual(-0.25, report.dc_offset_re);
    try testing.expectApproxEqAbs(254.0 / 384.0, report.dc_offset_im, 1e-14);
    try testing.expectEqualStrings("receiver", report.driver.?);
    try testing.expectEqual(3500000000, report.center_freq_hz);
    try testing.expectEqual(2, reader.bufferedLen());

    const out = try tmp.dir.readFileAlloc(testing.io, "rx/samples.cf32", arena, .limited(25));
    var samples: [3]Complex = undefined;
    try nr.iq.decode(out, &samples);
    try testing.expect(samples[0].add(samples[1]).add(samples[2]).mag() < 1e-7);
    try testing.expectEqual(-0.75, samples[0].re);
}

test "unsigned offset binary and signed ADC codes use different zero points" {
    var pair: [1]Complex = undefined;
    try pipeline.Format.cu8.decode(&.{ 0, 255 }, &pair);
    try testing.expectEqual(Complex{ .re = -1, .im = 1 }, pair[0]);
    try pipeline.Format.cu8.decode(&.{ 127, 128 }, &pair);
    try testing.expectEqual(Complex{ .re = -1.0 / 255.0, .im = 1.0 / 255.0 }, pair[0]);
    try pipeline.Format.cs8.decode(&.{ 128, 127 }, &pair);
    try testing.expectEqual(Complex{ .re = -1, .im = 127.0 / 128.0 }, pair[0]);
}

test "malformed and empty input leave no directory, existing paths and symlinks survive" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var memory = std.heap.ArenaAllocator.init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const io = testing.io;
    const options = try Options.parse(&.{ "rx", "--stdin", "--format", "cf32_le", "--rate-hz", "7680000" });
    var empty = Io.Reader.fixed("");
    try testing.expectError(error.EmptySlice, capture(tmp.dir, io, arena, "rx", options, &empty));
    const broken = try arena.alloc(u8, pipeline.chunk_bytes + 1);
    @memset(broken, 0);
    var partial = Io.Reader.fixed(broken);
    try testing.expectError(error.TruncatedSamplePair, capture(tmp.dir, io, arena, "rx", options, &partial));
    var invalid = Io.Reader.fixed(&.{ 0, 0, 128, 127, 0, 0, 0, 0 });
    try testing.expectError(error.NonFiniteSample, capture(tmp.dir, io, arena, "rx", options, &invalid));
    try tmp.dir.createDir(io, "rx", .default_dir);
    try tmp.dir.writeFile(io, .{ .sub_path = "rx/samples.cf32", .data = "intact" });
    try tmp.dir.symLink(io, "rx", "link", .{ .is_directory = true });
    try tmp.dir.symLink(io, "missing", "dangling", .{ .is_directory = true });
    for ([_][]const u8{ "rx", "rx/samples.cf32", "link", "dangling" }) |path|
        try testing.expectError(error.PathAlreadyExists, capture(tmp.dir, io, arena, path, options, &empty));
    try testing.expectEqualStrings("intact", try tmp.dir.readFileAlloc(io, "rx/samples.cf32", arena, .limited(10)));
}

test "simulated ADC bytes replay across different read sizes and vary with the seed" {
    var memory = std.heap.ArenaAllocator.init(testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    var options = try Options.parse(&.{ "rx", "--simulate", "--snr-db", "12", "--seed", "44" });
    var first = try Simulator.init(arena, options);
    var replay = try Simulator.init(arena, options);
    var a: [16384]u8 = undefined;
    var b: [16384]u8 = undefined;
    first.fill(&a);
    replay.fill(b[0..8902]);
    replay.fill(b[8902..]);
    try testing.expectEqualSlices(u8, &a, &b);
    options.simulation.seed += 1;
    var other = try Simulator.init(arena, options);
    other.fill(&b);
    try testing.expect(!std.mem.eql(u8, &a, &b));
}
