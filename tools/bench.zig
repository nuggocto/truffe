const std = @import("std");
const builtin = @import("builtin");
const nr = @import("truffe");
const detector = nr.pss_detector;
const Io = std.Io;
const print = std.debug.print;
const Scalar = detector.FftCorrelatorWithLanes(1);
const seed = 41_027;
const trials = 25;
const warmups = 3;
const direct_trials = 5;
const direct_warmups = 1;
const batch = 1000;

const Clocks = struct {
    io: Io,
    cpu: bool,

    fn now(self: Clocks) Stamp {
        return .{
            .wall = Io.Clock.awake.now(self.io),
            .cpu = if (self.cpu) Io.Clock.cpu_process.now(self.io) else .zero,
        };
    }
};

const Stamp = struct {
    wall: Io.Timestamp,
    cpu: Io.Timestamp,

    fn elapsed(self: Stamp, end: Stamp) Time {
        return .{
            .wall = @as(f64, @floatFromInt(self.wall.durationTo(end.wall).nanoseconds)) / 1e6,
            .cpu = @as(f64, @floatFromInt(self.cpu.durationTo(end.cpu).nanoseconds)) / 1e6,
        };
    }
};

const Time = struct {
    wall: f64 = 0,
    cpu: f64 = 0,

    fn report(self: Time, name: []const u8, clocks: Clocks, divisor: f64) void {
        print("{s}: {d:.6} ms", .{ name, self.wall / divisor });
        if (clocks.cpu) print(" cpu {d:.6} ms", .{self.cpu / divisor});
        print("\n", .{});
    }
};

const Stats = struct {
    wall: [trials]f64 = undefined,
    cpu: [trials]f64 = undefined,
    n: usize = 0,

    fn add(self: *Stats, t: Time) void {
        self.wall[self.n] = t.wall;
        self.cpu[self.n] = t.cpu;
        self.n += 1;
    }

    fn median(self: *Stats) Time {
        std.mem.sortUnstable(f64, self.wall[0..self.n], {}, std.sort.asc(f64));
        std.mem.sortUnstable(f64, self.cpu[0..self.n], {}, std.sort.asc(f64));
        return .{ .wall = self.wall[self.n / 2], .cpu = self.cpu[self.n / 2] };
    }

    fn report(self: *Stats, name: []const u8, clocks: Clocks, count: usize, baseline: ?f64, fallback: usize) f64 {
        const mid = self.median();
        mid.report(name, clocks, 1);
        const last = self.n - 1;
        print("  IQR {d:.6} min {d:.6} max {d:.6} ms, {d:.4} MS/s, offline {d:.4}x, vs direct {d:.2}x, fallback_windows={d}\n", .{
            self.wall[3 * last / 4] - self.wall[last / 4],      self.wall[0],  self.wall[last],
            @as(f64, @floatFromInt(count)) / 1000.0 / mid.wall, 20 / mid.wall, (baseline orelse mid.wall) / mid.wall,
            fallback,
        });
        if (clocks.cpu) print("  CPU IQR {d:.6} ms\n", .{self.cpu[3 * last / 4] - self.cpu[last / 4]});
        return mid.wall;
    }
};

const Stage = enum { unpack, energy, forward, correlate, select };
const stages = std.enums.values(Stage);
const Observer = struct {
    clocks: Clocks,
    last: Stamp,
    totals: [stages.len]Time = @splat(.{}),

    pub fn lap(self: *Observer, stage: Stage) void {
        const end = self.clocks.now();
        const t = self.last.elapsed(end);
        self.last = end;
        const total = &self.totals[@backingInt(stage)];
        total.wall += t.wall;
        total.cpu += t.cpu;
    }
};

const Bench = struct {
    profile: nr.Profile,
    clocks: Clocks,
    samples: []nr.Complex,
    templates: *nr.nr_sync.PssTemplates,
    scalar: *Scalar,
    simd: *detector.FftCorrelator,
    ws: *detector.Workspace,
    scratch: []detector.Peak,
    sink: f64 = 0,

    fn measureRead(self: *Bench, bytes: []u8) !void {
        const io = self.clocks.io;
        const dir = try Io.Dir.cwd().createDirPathOpen(io, ".zig-cache", .{});
        defer dir.close(io);
        var random: [8]u8 = undefined;
        io.random(&random);
        var buf: [48]u8 = undefined;
        const name = try std.fmt.bufPrint(&buf, "truffe-{x}.cf32", .{&random});
        const file = try dir.createFile(io, name, .{ .read = true, .exclusive = true });
        defer dir.deleteFile(io, name) catch |err| print("cleanup failed: {s}\n", .{@errorName(err)});
        defer file.close(io);
        try nr.iq.encode(self.samples, bytes);
        try file.writePositionalAll(io, bytes, 0);

        var stats: Stats = .{};
        for (0..warmups + trials) |i| {
            const start = self.clocks.now();
            try nr.iq.readSamples(file, io, 0, self.samples);
            const t = start.elapsed(self.clocks.now());
            std.mem.doNotOptimizeAway(self.samples.ptr);
            self.sink += self.samples[i].im;
            if (i >= warmups) stats.add(t);
        }
        stats.median().report("cached file read + cf32_le decode", self.clocks, 1);
    }

    fn run(self: *Bench, ssb: bool) !void {
        var oracle_out: [detector.max_candidates]detector.Candidate = undefined;
        var out: [detector.max_candidates]detector.Candidate = undefined;
        var oracle: detector.SearchResult = undefined;
        var direct: Stats = .{};
        for (0..direct_warmups + direct_trials) |i| {
            const start = self.clocks.now();
            oracle = try detector.searchDirectWithProfile(self.profile, self.samples, self.templates, self.scratch, &oracle_out);
            const t = start.elapsed(self.clocks.now());
            self.sink += oracle.max_score;
            if (i >= direct_warmups) direct.add(t);
        }
        if (ssb) {
            if (oracle.candidates.len != 1 or oracle.candidates[0].pci != 127) return error.MissingPci;
        } else if (oracle.candidates.len != 0) return error.NoiseFalseAlarm;
        const baseline = direct.report("direct f64", self.clocks, self.samples.len, null, 0);
        inline for (.{ self.scalar, self.simd }, .{ "FFT scalar", "FFT SIMD" }) |correlator, label| {
            var stats: Stats = .{};
            var fallback: usize = 0;
            for (0..warmups + trials) |i| {
                const start = self.clocks.now();
                const result = correlator.searchProfileWithObserver(self.profile, self.samples, self.ws, &out, {});
                const t = start.elapsed(self.clocks.now());
                if (@abs(result.max_score - oracle.max_score) > 1e-12 or
                    result.candidates.len != oracle.candidates.len)
                    return error.ParityMismatch;
                for (result.candidates, oracle.candidates) |actual, expected| {
                    if (!std.meta.eql(actual, expected)) return error.ParityMismatch;
                }
                self.sink += result.max_score;
                fallback = result.fallback_windows;
                if (i >= warmups) stats.add(t);
            }
            _ = stats.report(label, self.clocks, self.samples.len, baseline, fallback);
        }

        var breakdown: [stages.len]Stats = @splat(.{});
        for (0..warmups + trials) |i| {
            var observer: Observer = .{ .clocks = self.clocks, .last = self.clocks.now() };
            const result = self.simd.searchProfileWithObserver(self.profile, self.samples, self.ws, &out, &observer);
            self.sink += result.max_score;
            if (i >= warmups) {
                for (&breakdown, observer.totals) |*stats, t| stats.add(t);
            }
        }
        for (&breakdown, stages) |*stats, stage|
            stats.median().report(@tagName(stage), self.clocks, 1);
        if (ssb) try self.measureCandidate(oracle.candidates[0]);
    }

    fn measureCandidate(self: *Bench, c: detector.Candidate) !void {
        const profile = self.profile;
        const pss = self.samples[c.sample_index..][0..nr.nr_sync.fft_size];
        const sss = self.samples[c.sample_index + profile.sssUsefulOffsetSamples() ..][0..nr.nr_sync.fft_size];
        const peak = detector.scoreWindow(self.templates, pss, c.sample_index) orelse return error.MissingPss;
        var cfo_stats: Stats = .{};
        var sss_stats: Stats = .{};
        for (0..warmups + trials) |i| {
            const start = self.clocks.now();
            for (0..batch) |_| {
                std.mem.doNotOptimizeAway(pss);
                self.sink += detector.traceCfoWithProfile(profile, pss, self.templates, peak).final_hz;
            }
            const middle = self.clocks.now();
            for (0..batch) |_| {
                std.mem.doNotOptimizeAway(sss);
                const scores = detector.scoreSssSpectrumWithProfile(profile, sss, c.n_id_2, c.cfo_hz, null) orelse return error.MissingSss;
                self.sink += scores.best.score + scores.second.score;
            }
            const end = self.clocks.now();
            if (i >= warmups) {
                cfo_stats.add(start.elapsed(middle));
                sss_stats.add(middle.elapsed(end));
            }
        }
        cfo_stats.median().report("fine CFO per peak", self.clocks, batch);
        sss_stats.median().report("SSS extraction + 336 hypotheses per peak", self.clocks, batch);
    }
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const profile = if (args.len == 1)
        nr.Profile.fr1_15khz_case_a
    else if (args.len == 3 and std.mem.eql(u8, args[1], "--profile"))
        nr.Profile.parseCli(args[2]) orelse return error.InvalidProfile
    else
        return error.InvalidArguments;
    const count: usize = profile.sample_rate_hz / 50;
    const cfo: f64 = @floatFromInt(profile.subcarrier_spacing_hz / 4);

    const resolution = Io.Clock.cpu_process.resolution(init.io) catch Io.Duration.zero;
    const clocks: Clocks = .{ .io = init.io, .cpu = resolution.nanoseconds > 0 };
    print("Zig {s} optimize={s} {s}-{s} cpu={s} default_simd_lanes={d} samples={d} seed={d}\n", .{
        builtin.zig_version_string, @tagName(builtin.mode),    @tagName(builtin.cpu.arch), @tagName(builtin.os.tag),
        builtin.cpu.model.name,     nr.fft.default_simd_lanes, count,                      seed,
    });
    print("warmups/trials: direct {d}/{d}, others {d}/{d}, candidate batch {d}. Medians, offline = capture duration / elapsed time.\n", .{
        direct_warmups, direct_trials, warmups, trials, batch,
    });
    print("coarse CFO mixing 0 ms (pre-rotated), correlate includes 21 products/inverses and max scan, select includes direct rescore\n", .{});
    print("bytes templates={d} correlator={d} workspace={d}\n", .{
        @sizeOf(nr.nr_sync.PssTemplates), @sizeOf(detector.FftCorrelator), @sizeOf(detector.Workspace),
    });
    var bench: Bench = .{
        .profile = profile,
        .clocks = clocks,
        .samples = try arena.alloc(nr.Complex, count),
        .templates = try arena.create(nr.nr_sync.PssTemplates),
        .scalar = try arena.create(Scalar),
        .simd = try arena.create(detector.FftCorrelator),
        .ws = try arena.create(detector.Workspace),
        .scratch = try arena.alloc(detector.Peak, detector.windowCount(count)),
    };
    const start = clocks.now();
    bench.templates.init();
    bench.simd.init(bench.templates);
    start.elapsed(clocks.now()).report("cold template + SIMD spectrum init (one run)", clocks, 1);
    bench.scalar.init(bench.templates);

    const bytes = try arena.alloc(u8, count * nr.iq.pair_bytes);
    for ([_]bool{ true, false }) |ssb| {
        if (ssb) print("\nPCI 127 SSB, +3 dB, +{d} Hz\n", .{cfo}) else print("\nnoise only\n", .{});
        const waveform: nr.generator.Waveform = if (ssb) .{ .ssb = .{
            .profile = profile,
            .pss_useful_start = count / 2,
            .n_id_2 = 1,
            .n_id_1 = 42,
            .gain = .{ .re = 0.5, .im = 0.25 },
            .impairments = .{ .seed = seed, .snr_db = 3, .cfo_hz = cfo },
        } } else .{ .noise = .{ .seed = seed } };
        try nr.generator.generate(waveform, bench.samples);
        try bench.measureRead(bytes);
        try bench.run(ssb);
    }
    print("sink={d:.6}\n", .{bench.sink});
    if (builtin.os.tag == .linux)
        print("peak RSS {d} KiB\n", .{std.posix.getrusage(std.os.linux.rusage.SELF).maxrss});
}
