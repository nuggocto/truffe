const std = @import("std");
const Io = std.Io;
const truffe = @import("truffe");
const manifest = truffe.manifest;
const detector = truffe.pss_detector;
const Allocator = std.mem.Allocator;
const eql = std.mem.eql;

const Command = enum {
    generate,
    detect,
    decode,
    inspect,
    compare,
    help,
    version,

    fn parse(arg: []const u8) ?Command {
        if (eql(u8, arg, "generate")) return .generate;
        if (eql(u8, arg, "detect")) return .detect;
        if (eql(u8, arg, "decode")) return .decode;
        if (eql(u8, arg, "inspect")) return .inspect;
        if (eql(u8, arg, "compare")) return .compare;
        if (eql(u8, arg, "help") or eql(u8, arg, "-h") or eql(u8, arg, "--help")) {
            return .help;
        }
        if (eql(u8, arg, "-V") or eql(u8, arg, "--version")) {
            return .version;
        }
        return null;
    }
};

const usage_text =
    \\Usage: truffe <command> [arguments] [--format json|csv]
    \\
    \\  generate NEW_DIR    Write capture.json, samples.cf32 and truth.json
    \\  detect CAPTURE      Search for PSS peaks, CFO and candidate PCIs
    \\  decode CAPTURE      Decode PBCH at complete candidate PCI peaks
    \\  inspect CAPTURE     Check capture.json and measure the signal
    \\  compare TRUTH DETECTION   Evaluate a JSON detection report against truth.json
    \\
    \\Generation options
    \\  --profile 15khz|30khz             SSB spacing or full profile name (15khz)
    \\  --kind pss|pss_sss|ssb|silence|impulse|tone|noise   Default pss
    \\  --samples COUNT                   Default 8192
    \\  --start INDEX                     Useful PSS start or impulse index (4096)
    \\  --n-id-2 ID                       PSS identity 0, 1 or 2 (1)
    \\  --n-id-1 ID                       SSS identity 0..335 (42)
    \\  --sfn N                           Encode a MIB for --kind ssb (0..1023)
    \\  --ssb-index N --half-frame N --k-ssb N   With --sfn (defaults 0)
    \\  --beta-pss 1|sqrt2                PSS amplitude factor (1)
    \\  --gain-re REAL --gain-im IMAG     Burst gain (0.5 + 0.25j)
    \\  --tone-bin BIN                    Signed subcarrier bin (1)
    \\  --cfo-hz HZ                       Burst frequency offset (0)
    \\  --snr-db DB                       Add noise relative to useful PSS power
    \\  --tap DELAY:RE,IM                 Channel tap in samples, up to 16 taps
    \\  --seed U64                        Noise seed for --snr-db or noise (0)
    \\  --noise-rms RMS                   Complex RMS for noise alone (1)
    \\
    \\Receiver options
    \\  --equalize                        Use PSS-assisted SSS equalization
    \\  --l-max 4|8                       Decode only (15khz: 4, 30khz: 8)
    \\
    \\Comparison options
    \\  --timing-tolerance SAMPLES        Maximum absolute timing error (0)
    \\
    \\Reports go to stdout as JSON by default. Use -h or --help for help,
    \\or -V or --version for the Truffe version and standards.
    \\
;

const Options = struct {
    format: manifest.Format = .json,
    profile: truffe.Profile = truffe.Profile.fr1_15khz_case_a,
    count: usize = 8192,
    kind: Kind = .pss,
    start: ?usize = null,
    n_id_2: ?u8 = null,
    n_id_1: ?u16 = null,
    beta_pss: ?f64 = null,
    gain_re: ?f64 = null,
    gain_im: ?f64 = null,
    tone_bin: ?isize = null,
    cfo_hz: ?f64 = null,
    snr_db: ?f64 = null,
    seed: ?u64 = null,
    noise_rms: ?f64 = null,
    taps: [16]truffe.generator.Tap = undefined,
    tap_count: usize = 0,
    timing_tolerance: usize = 0,
    equalize: bool = false,
    l_max: ?truffe.pbch.LMax = null,
    sfn: ?u10 = null,
    ssb_index: ?u3 = null,
    half_frame: ?u1 = null,
    k_ssb: ?u5 = null,

    const Kind = std.meta.Tag(truffe.generator.Waveform);

    fn parse(args: []const []const u8, command: Command) !Options {
        var options: Options = .{};
        var i: usize = 0;

        while (i < args.len) {
            const key = args[i];
            i += 1;

            if ((command == .detect or command == .decode) and eql(u8, key, "--equalize")) {
                options.equalize = true;
                continue;
            }

            if (i == args.len) return error.MissingOptionValue;
            const value = args[i];
            i += 1;

            if (command == .help or command == .version) {
                return error.UnknownOption;
            } else if (eql(u8, key, "--format")) {
                options.format = std.meta.stringToEnum(manifest.Format, value) orelse return error.InvalidFormat;
            } else if (command == .compare and eql(u8, key, "--timing-tolerance")) {
                options.timing_tolerance = try std.fmt.parseInt(usize, value, 10);
            } else if (command == .decode and eql(u8, key, "--l-max")) {
                options.l_max = if (eql(u8, value, "4")) .four else if (eql(u8, value, "8")) .eight else return error.InvalidLMax;
            } else if (command != .generate) {
                return error.UnknownOption;
            } else if (eql(u8, key, "--profile")) {
                options.profile = truffe.Profile.parseCli(value) orelse return error.UnsupportedProfile;
            } else if (eql(u8, key, "--kind")) {
                options.kind = std.meta.stringToEnum(Kind, value) orelse return error.InvalidKind;
            } else if (eql(u8, key, "--samples")) {
                options.count = try std.fmt.parseInt(usize, value, 10);
            } else if (eql(u8, key, "--start")) {
                options.start = try std.fmt.parseInt(usize, value, 10);
            } else if (eql(u8, key, "--n-id-2")) {
                options.n_id_2 = try std.fmt.parseInt(u8, value, 10);
            } else if (eql(u8, key, "--n-id-1")) {
                options.n_id_1 = try std.fmt.parseInt(u16, value, 10);
            } else if (eql(u8, key, "--sfn")) {
                options.sfn = try std.fmt.parseInt(u10, value, 10);
            } else if (eql(u8, key, "--ssb-index")) {
                options.ssb_index = try std.fmt.parseInt(u3, value, 10);
            } else if (eql(u8, key, "--half-frame")) {
                options.half_frame = try std.fmt.parseInt(u1, value, 10);
            } else if (eql(u8, key, "--k-ssb")) {
                options.k_ssb = try std.fmt.parseInt(u5, value, 10);
            } else if (eql(u8, key, "--beta-pss")) {
                options.beta_pss = if (eql(u8, value, "1"))
                    1
                else if (eql(u8, value, "sqrt2"))
                    std.math.sqrt2
                else
                    return error.InvalidPssScale;
            } else if (eql(u8, key, "--gain-re")) {
                options.gain_re = try std.fmt.parseFloat(f64, value);
            } else if (eql(u8, key, "--gain-im")) {
                options.gain_im = try std.fmt.parseFloat(f64, value);
            } else if (eql(u8, key, "--tone-bin")) {
                options.tone_bin = try std.fmt.parseInt(isize, value, 10);
            } else if (eql(u8, key, "--cfo-hz")) {
                options.cfo_hz = try std.fmt.parseFloat(f64, value);
            } else if (eql(u8, key, "--snr-db")) {
                options.snr_db = try std.fmt.parseFloat(f64, value);
            } else if (eql(u8, key, "--seed")) {
                options.seed = try std.fmt.parseInt(u64, value, 10);
            } else if (eql(u8, key, "--noise-rms")) {
                options.noise_rms = try std.fmt.parseFloat(f64, value);
            } else if (eql(u8, key, "--tap")) {
                if (options.tap_count == options.taps.len) return error.TooManyTaps;
                const delay, const gain = std.mem.cutScalar(u8, value, ':') orelse return error.InvalidTap;
                const re, const im = std.mem.cutScalar(u8, gain, ',') orelse return error.InvalidTap;
                options.taps[options.tap_count] = .{
                    .delay = try std.fmt.parseInt(usize, delay, 10),
                    .gain = .{ .re = try std.fmt.parseFloat(f64, re), .im = try std.fmt.parseFloat(f64, im) },
                };
                options.tap_count += 1;
            } else return error.UnknownOption;
        }

        const kind = options.kind;
        if (options.sfn != null and kind != .ssb) return error.UnexpectedMib;
        if (options.sfn == null and (options.ssb_index != null or options.half_frame != null or options.k_ssb != null))
            return error.MissingSfn;

        const has_sss = kind == .pss_sss or kind == .ssb;
        const has_pss = kind == .pss or has_sss;
        if (!has_sss and options.n_id_1 != null) return error.UnexpectedSssOption;
        if (!has_pss and (options.n_id_2 != null or options.beta_pss != null or
            options.gain_re != null or options.gain_im != null or options.cfo_hz != null or
            options.snr_db != null or options.tap_count != 0))
            return error.UnexpectedPssOption;

        if (kind != .noise and options.noise_rms != null) return error.UnexpectedNoiseRms;
        if (kind != .noise and options.snr_db == null and options.seed != null) return error.UnexpectedSeed;
        if (!has_pss and kind != .impulse and options.start != null) return error.UnexpectedStart;
        if (kind != .tone and options.tone_bin != null) return error.UnexpectedToneBin;

        return options;
    }

    fn waveform(self: *const Options) truffe.generator.Waveform {
        return switch (self.kind) {
            inline .pss, .pss_sss, .ssb => |kind| @unionInit(truffe.generator.Waveform, @tagName(kind), .{
                .profile = self.profile,
                .pss_useful_start = self.start orelse 4096,
                .n_id_2 = self.n_id_2 orelse 1,
                .n_id_1 = self.n_id_1 orelse 42,
                .mib = if (self.sfn) |sfn| .{
                    .sfn = sfn,
                    .ssb_index = self.ssb_index orelse 0,
                    .half_frame = self.half_frame orelse 0,
                    .k_ssb = self.k_ssb orelse 0,
                    .subcarrier_spacing_common = @intFromBool(self.profile.subcarrier_spacing_hz == 30000),
                } else null,
                .beta_pss = self.beta_pss orelse 1,
                .gain = .{ .re = self.gain_re orelse 0.5, .im = self.gain_im orelse 0.25 },
                .impairments = .{
                    .cfo_hz = self.cfo_hz orelse 0,
                    .snr_db = self.snr_db,
                    .seed = self.seed orelse 0,
                    .taps = self.taps[0..self.tap_count],
                },
            }),
            .silence => .silence,
            .impulse => .{ .impulse = self.start orelse 4096 },
            .tone => .{ .tone = self.tone_bin orelse 1 },
            .noise => .{ .noise = .{ .rms = self.noise_rms orelse 1, .seed = self.seed orelse 0 } },
        };
    }
};

fn inspect(arena: Allocator, io: Io, path: []const u8) !manifest.Inspection {
    const capture = try truffe.capture_io.openCapture(arena, io, path);
    defer capture.file.close(io);
    var buffer: [truffe.iq.chunk_samples]truffe.Complex = undefined;
    var accumulator: manifest.Inspection.Accumulator = .{};
    while (accumulator.count < capture.count) {
        const chunk = buffer[0..@min(buffer.len, capture.count - accumulator.count)];
        try truffe.iq.readSamples(capture.file, io, accumulator.count, chunk);
        accumulator.add(chunk);
    }
    return accumulator.finishForProfile(capture.profile);
}

fn generate(arena: Allocator, io: Io, path: []const u8, options: Options) !manifest.CaptureManifest {
    const capture = manifest.CaptureManifest.initForProfile(options.profile, options.count);
    try capture.validate();
    const waveform = options.waveform();
    const samples = try arena.alloc(truffe.Complex, options.count);
    try truffe.generator.generate(waveform, samples);
    const bytes = try arena.alloc(u8, options.count * truffe.iq.pair_bytes);
    try truffe.iq.encode(samples, bytes);

    const truth: manifest.TruthManifest = .{
        .schema_version = manifest.schema_version,
        .sample_count = options.count,
        .expected = switch (waveform) {
            .pss => |burst| .{
                .sample_index = burst.pss_useful_start,
                .n_id_2 = burst.n_id_2,
                .cfo_hz = burst.impairments.cfo_hz,
            },
            .pss_sss, .ssb => |burst| .{
                .sample_index = burst.pss_useful_start,
                .n_id_2 = burst.n_id_2,
                .n_id_1 = burst.n_id_1,
                .pci = try truffe.computePci(burst.n_id_1, burst.n_id_2),
                .cfo_hz = burst.impairments.cfo_hz,
            },
            else => null,
        },
    };

    try Io.Dir.cwd().createDir(io, path, .default_dir);
    const dir = try Io.Dir.cwd().openDir(io, path, .{});
    defer dir.close(io);
    try dir.writeFile(io, .{ .sub_path = capture.iq_file, .data = bytes });
    try dir.writeFile(io, .{ .sub_path = "truth.json", .data = try std.json.Stringify.valueAlloc(arena, truth, .{}) });
    try dir.writeFile(io, .{ .sub_path = "capture.json", .data = try std.json.Stringify.valueAlloc(arena, capture, .{}) });
    return capture;
}

fn run(arena: Allocator, io: Io, stdout: *Io.Writer, command: Command, paths: []const []const u8, options: Options) !void {
    switch (command) {
        .generate => try manifest.writeReport(stdout, options.format, try generate(arena, io, paths[0], options)),
        .inspect => try manifest.writeReport(stdout, options.format, try inspect(arena, io, paths[0])),
        .detect, .decode => {
            const capture = try truffe.capture_io.loadCapture(arena, io, paths[0]);

            const templates = try arena.create(truffe.nr_sync.PssTemplates);
            templates.init();
            const correlator = try arena.create(detector.FftCorrelator);
            correlator.init(templates);
            const workspace = try arena.create(detector.Workspace);

            var out: [detector.max_candidates]detector.Candidate = undefined;
            const search = detector.searchWithOptions(capture.profile, capture.samples, correlator, workspace, &out, .{
                .equalize_sss = options.equalize,
            });

            if (command == .decode) {
                const l_max = options.l_max orelse truffe.pbch.LMax.forProfile(capture.profile);
                var rows: [detector.max_candidates]manifest.DecodeRow = undefined;
                var count: usize = 0;

                for (search.candidates) |candidate| {
                    if (candidate.status != .candidate_pci) continue;
                    const burst = capture.samples[candidate.sample_index..];
                    if (burst.len < truffe.pbch.lookahead) continue;

                    const result = try truffe.pbch.decodeSsb(burst, candidate.pci.?, candidate.cfo_hz, capture.profile, l_max);
                    rows[count] = manifest.DecodeRow.init(candidate, result);
                    count += 1;
                }

                return manifest.writeReport(stdout, options.format, manifest.DecodeReport{ .candidates = rows[0..count] });
            }

            const report: manifest.DetectionReport = .{
                .schema_version = manifest.schema_version,
                .sample_count = capture.samples.len,
                .candidates = search.candidates,
            };
            try manifest.writeReport(stdout, options.format, report);
        },
        .compare => {
            const truth = try truffe.capture_io.loadTruth(arena, io, paths[0]);
            const detection = try truffe.capture_io.readJson(manifest.DetectionReport, arena, io, paths[1]);
            const result = try truffe.compare.evaluateWithTolerance(truth, detection, options.timing_tolerance);
            try manifest.writeReport(stdout, options.format, result);
        },
        .help => try stdout.writeAll(usage_text),
        .version => try stdout.print("truffe {s} ({s})\n", .{ truffe.version, truffe.spec_edition }),
    }
}

fn usageError(stderr: *Io.Writer, detail: []const u8) !u8 {
    try stderr.print("truffe: {s}. See truffe --help\n", .{detail});
    try stderr.flush();
    return 2;
}

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var stdout_buf: [4096]u8 = undefined;
    var stdout: Io.File.Writer = .init(.stdout(), init.io, &stdout_buf);
    var stderr_buf: [1024]u8 = undefined;
    var stderr: Io.File.Writer = .init(.stderr(), init.io, &stderr_buf);

    const rest = args[@min(2, args.len)..];
    const command = Command.parse(if (args.len > 1) args[1] else "--help") orelse
        return usageError(&stderr.interface, "unknown command");
    for (rest) |arg| {
        if (eql(u8, arg, "--help") or eql(u8, arg, "-h")) {
            try stdout.interface.writeAll(usage_text);
            try stdout.interface.flush();
            return 0;
        }
    }
    const path_count: usize = switch (command) {
        .generate, .inspect, .detect, .decode => 1,
        .compare => 2,
        .help, .version => 0,
    };
    if (rest.len < path_count) return usageError(&stderr.interface, "missing path");
    for (rest[0..path_count]) |path| {
        if (std.mem.startsWith(u8, path, "-")) return usageError(&stderr.interface, "expected path before options");
    }
    const options = Options.parse(rest[path_count..], command) catch |err|
        return usageError(&stderr.interface, @errorName(err));

    run(arena, init.io, &stdout.interface, command, rest[0..path_count], options) catch |err| {
        try stderr.interface.print("truffe: {s}", .{@tagName(command)});
        for (rest[0..path_count]) |path| try stderr.interface.print(" {s}", .{path});
        try stderr.interface.print(": {s}\n", .{@errorName(err)});
        try stderr.interface.flush();
        return 1;
    };
    try stdout.interface.flush();
    return 0;
}

test "Command.parse recognizes CLI commands and flags" {
    try std.testing.expectEqual(@as(?Command, .generate), Command.parse("generate"));
    try std.testing.expectEqual(@as(?Command, .detect), Command.parse("detect"));
    try std.testing.expectEqual(@as(?Command, .decode), Command.parse("decode"));
    try std.testing.expectEqual(@as(?Command, .inspect), Command.parse("inspect"));
    try std.testing.expectEqual(@as(?Command, .compare), Command.parse("compare"));
    try std.testing.expectEqual(@as(?Command, .help), Command.parse("--help"));
    try std.testing.expectEqual(@as(?Command, .version), Command.parse("--version"));
    try std.testing.expectEqual(@as(?Command, null), Command.parse("unknown"));
}
