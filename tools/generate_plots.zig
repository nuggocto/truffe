//! Draw the same observations and trials as the terminal demo and evaluator.
//! Only the benchmark reads saved measurements. Host timing must never enter a plot.
const std = @import("std");
const nr = @import("truffe");
const detector = nr.pss_detector;
const telemetry = @import("telemetry");
const study = @import("study.zig");
const Writer = std.Io.Writer;

const blue = "#006ba6";
const teal = "#00765f";
const orange = "#b44b08";
const purple = "#794994";
const grid = "#d8d5cc";
const ink = "#203344";

fn number(i: usize) f64 {
    return @floatFromInt(i);
}

const Svg = struct {
    w: *Writer,

    fn begin(s: Svg, height: usize, title: []const u8, desc: []const u8) !void {
        try s.w.print(
            \\<svg xmlns="http://www.w3.org/2000/svg" width="960" height="{d}" viewBox="0 0 960 {d}" role="img" aria-labelledby="title desc">
            \\<title id="title">{s}</title>
            \\<desc id="desc">{s}</desc>
            \\<rect x="1" y="1" width="958" height="{d}" rx="14" fill="#fcfcfa" stroke="#d8d5cc" stroke-width="2"/>
            \\
        , .{ height, height, title, desc, height - 2 });
        try s.w.writeAll(
            \\<style>
            \\text { font: 16px "DejaVu Sans", sans-serif; fill: #203344 }
            \\.title { font-size: 25px; font-weight: bold }
            \\.head { font-size: 19px; font-weight: bold }
            \\.note { fill: #42586a; font-size: 15px }
            \\.num { font: 15px "DejaVu Sans Mono", monospace }
            \\.tick { font: 14px "DejaVu Sans Mono", monospace; fill: #42586a }
            \\</style>
            \\
        );
        try s.label(36, 44, "title", .start, "{s}", .{title});
    }

    fn label(s: Svg, x: f64, y: f64, class: []const u8, anchor: enum { start, middle, end }, comptime fmt: []const u8, args: anytype) !void {
        try s.w.print("<text x=\"{d:.1}\" y=\"{d:.1}\" class=\"{s}\" text-anchor=\"{t}\">", .{ x, y, class, anchor });
        try s.w.print(fmt, args);
        try s.w.writeAll("</text>\n");
    }

    fn line(s: Svg, x: f64, y: f64, x2: f64, y2: f64, color: []const u8, width: f64, dashed: bool) !void {
        try s.w.print("<path d=\"M{d:.2} {d:.2}L{d:.2} {d:.2}\" stroke=\"{s}\" stroke-width=\"{d:.1}\"{s}/>\n", .{
            x, y, x2, y2, color, width, if (dashed) " stroke-dasharray=\"6 4\"" else "",
        });
    }

    fn rect(s: Svg, x: f64, y: f64, width: f64, height: f64, color: []const u8) !void {
        try s.w.print("<rect x=\"{d:.2}\" y=\"{d:.2}\" width=\"{d:.2}\" height=\"{d:.2}\" rx=\"2\" fill=\"{s}\"/>\n", .{
            x, y, width, height, color,
        });
    }

    fn dot(s: Svg, x: f64, y: f64, color: []const u8, hollow: bool) !void {
        try s.w.print("<circle cx=\"{d:.2}\" cy=\"{d:.2}\" r=\"{d}\" stroke=\"{s}\" stroke-width=\"2\" fill=\"{s}\"/>\n", .{
            x, y, @as(u8, if (hollow) 6 else 3), color, if (hollow) "none" else color,
        });
    }

    fn key(s: Svg, x: f64, y: f64, color: []const u8, dashed: bool, name: []const u8) !void {
        try s.line(x, y - 5, x + 36, y - 5, color, 3, dashed);
        try s.dot(x + 18, y - 5, color, dashed);
        try s.label(x + 46, y, "note", .start, "{s}", .{name});
    }
};

fn spectrum(s: Svg, base: f64, scores: []const f64, limit: usize, threshold: f64, color: []const u8) !void {
    for ([_]f64{ 0, 0.5, 1 }) |tick| {
        const y = base - 155 * tick;
        try s.line(80, y, 592, y, grid, 1, false);
        try s.label(67, y + 5, "tick", .end, "{d:.1}", .{tick});
    }
    for (0..5) |i| {
        try s.label(80 + 128 * number(i), base + 22, "tick", .middle, "{d}", .{limit * i / 4});
    }
    try s.w.print("<path stroke=\"{s}\" stroke-width=\"1.3\" d=\"", .{color});
    for (scores, 0..) |score, i| {
        if (score <= 0) continue;
        try s.w.print("M{d:.2} {d:.2}v-{d:.2}", .{ 80 + 512 * number(i) / number(scores.len - 1), base, 155 * score });
    }
    try s.w.writeAll("\"/>\n");

    const gate = base - 155 * threshold;
    try s.line(80, gate, 592, gate, orange, 1.8, true);
    try s.label(67, gate + 5, "tick", .end, "{d:.2}", .{threshold});
}

fn correlation(s: Svg, arena: std.mem.Allocator, io: std.Io) !void {
    const dir = "fixtures/independent/pci127_ssb_cfo_pos3750_idx4096/";
    const samples = try nr.capture_io.loadSamples(arena, io, dir ++ "capture.json");
    const receiver = try telemetry.Receiver.create(arena);
    const e = receiver.search(io, samples);
    const c = e.best() orelse return error.MissingPeak;
    if (c.status != .candidate_pci) return error.MissingPci;
    const trace = e.cfo.?;
    const truth = try nr.capture_io.loadTruth(arena, io, dir ++ "truth.json");

    try s.begin(
        868,
        "How the receiver finds a cell",
        "Blind search on an independent complete SSB. Dashed lines mark score gates. The " ++
            "three panels show timing, frequency and identity.",
    );
    try s.label(36, 73, "note", .start, "Independent SSB   /   {d} samples at 7.68 MS/s   /   Dashed lines mark the score gates", .{samples.len});

    try s.label(36, 118, "head", .start, "1  Normalized PSS correlation by sample index", .{});
    try spectrum(s, 300, &e.trace.scores, e.trace.windows - 1, detector.min_score, blue);
    try s.label(634, 164, "head", .start, "Peak #1 @ {d}", .{c.sample_index});
    try s.label(634, 198, "num", .start, "N_ID_2 = {d}", .{c.n_id_2});
    try s.label(634, 223, "num", .start, "score = {d:.4}", .{c.score});
    try s.label(634, 267, "note", .start, "Runner-up at this sample", .{});
    try s.label(634, 292, "num", .start, "N_ID_2 = {d} ({d:.4})", .{ c.competing_nid2, c.competing_nid2_score });

    try s.line(36, 350, 924, 350, grid, 1, false);
    try s.label(36, 387, "head", .start, "2    Coarse CFO scores by frequency (Hz)", .{});
    for (detector.coarse_cfo_grid, e.grid, 0..) |hz, value, i| {
        const y = 418 + 25 * number(i);
        try s.label(94, y + 5, "tick", .end, "{d:.0}", .{hz});
        try s.rect(110, y - 7, 400 * value, 14, if (hz == trace.coarse_hz) teal else blue);
        try s.label(588, y + 5, "num", .end, "{d:.4}", .{value});
    }

    try s.label(634, 445, "head", .start, "Split-half refinement", .{});
    try s.label(634, 482, "num", .start, "+{d:.0} → +{d:.2}", .{ trace.coarse_hz, trace.first_pass_hz.? });
    try s.label(634, 508, "num", .start, "→ +{d:.2} Hz", .{trace.final_hz});
    try s.label(634, 550, "note", .start, "Truth   +{d:.0} Hz", .{truth.expected.?.cfo_hz.?});

    try s.line(36, 597, 924, 597, grid, 1, false);
    try s.label(36, 634, "head", .start, "3    Non-coherent SSS scores by N_ID_1", .{});
    try spectrum(s, 821, &e.spectrum, nr.n_id_1_count - 1, detector.min_sss_score, teal);
    try s.label(634, 696, "num", .start, "N_ID_1 = {d} ({d:.4})", .{ c.n_id_1.?, c.sss_score.? });
    try s.label(634, 732, "note", .start, "Runner-up   {d} ({d:.4})", .{ c.competing_nid1.?, c.competing_nid1_score.? });
    try s.label(634, 789, "head", .start, "PCI = 3 × {d} + {d} = {d}", .{ c.n_id_1.?, c.n_id_2, c.pci.? });
}

const Sweep = struct {
    rows: [study.snrs.len]study.SweepRow,
    noise: study.Noise,
    wrong: usize = 0,

    fn measure(runner: *study.Study) !Sweep {
        var result: Sweep = .{ .noise = try study.heldOutNoise(runner), .rows = undefined };
        for (&result.rows, 0..) |*row, index| {
            row.* = try study.sweep(runner, index);
            result.wrong += row.wrong;
        }
        return result;
    }
};

fn snrX(snr: f64) f64 {
    return 92 + (snr + 10) * 40;
}

fn qualityAxes(s: Svg, base: f64, step: usize) !void {
    for (0..6) |i| {
        const y = base - 36 * number(i);
        try s.line(92, y, 892, y, grid, 1, false);
        try s.label(75, y + 5, "tick", .end, "{d}", .{step * i});
    }
    for (study.snrs) |snr| try s.label(snrX(snr), base + 25, "tick", .middle, "{d:.0}", .{snr});
    try s.label(492, base + 51, "note", .middle, "SNR (dB)", .{});
}

fn curve(s: Svg, data: *const Sweep, metric: enum { recovery, split, cp }, color: []const u8, dashed: bool) !void {
    const Point = struct { x: f64, y: f64 };
    var last: ?Point = null;
    for (data.rows) |row| {
        const x = snrX(row.snr);
        const y = switch (metric) {
            .recovery => 330 - 1.8 * row.rate(),
            .split => 672 - 180 * (row.split.rmse() orelse continue) / 2500,
            .cp => 672 - 180 * (row.cp.rmse() orelse continue) / 2500,
        };
        if (last) |p| try s.line(p.x, p.y, x, y, color, 2.5, dashed);
        try s.dot(x, y, color, dashed);
        last = .{ .x = x, .y = y };
    }
}

fn quality(s: Svg, short: *const Sweep, long: *const Sweep) !void {
    try s.begin(
        788,
        "Held-out PCI recovery and frequency error",
        "Each duration uses 21 complete SSBs per SNR. Rings show 20 ms captures and dots " ++
            "show 5 ms captures. Frequency errors include only matches.",
    );
    try s.label(36, 74, "note", .start, "{d} SSBs per duration   /   {d} per SNR   /   ±2 samples   /   {d} wrong PCIs", .{
        study.snrs.len * study.trials_per_snr, study.trials_per_snr, short.wrong + long.wrong,
    });

    try s.label(36, 119, "head", .start, "PCI recovery (%)", .{});
    try s.key(619, 119, blue, false, "5 ms");
    try s.key(754, 119, orange, true, "20 ms");
    try qualityAxes(s, 330, 20);
    try curve(s, short, .recovery, blue, false);
    try curve(s, long, .recovery, orange, true);
    try s.label(403, 244, "num", .start, "{d:.0} dB  ·  5 ms {d}/{d}  ·  20 ms {d}/{d}", .{
        short.rows[1].snr, study.trials_per_snr - short.rows[1].misses, study.trials_per_snr, study.trials_per_snr - long.rows[1].misses, study.trials_per_snr,
    });

    try s.line(36, 401, 924, 401, grid, 1, false);
    try s.label(36, 436, "head", .start, "CFO RMSE (Hz) on matched trials", .{});
    try s.key(92, 468, blue, false, "Split-half · 5 ms");
    try s.key(303, 468, orange, true, "Split-half · 20 ms");
    try s.key(547, 468, teal, false, "CP · 5 ms");
    try s.key(720, 468, purple, true, "CP · 20 ms");
    try qualityAxes(s, 672, 500);
    try curve(s, short, .cp, teal, false);
    try curve(s, long, .cp, purple, true);
    try curve(s, short, .split, blue, false);
    try curve(s, long, .split, orange, true);

    try s.label(36, 761, "note", .start, "Held-out noise false alarms  ·  5 ms {d}/{d} captures  ·  20 ms {d}/{d} captures", .{
        short.noise.alarms, short.noise.count, long.noise.alarms, long.noise.count,
    });
}

fn multipath(s: Svg, runner: *study.Study) !void {
    const cases = [_]study.Channel{
        .{ .name = "Mild 2-tap", .taps = study.mild.taps },
        .{ .name = "Dense 3-tap", .taps = &study.equalTaps(&.{ 0, 5, 11 }) },
        .{ .name = "Long-delay 4-tap", .taps = &study.equalTaps(&.{ 0, 12, 28, 44 }) },
    };
    try s.begin(
        539,
        "Multipath recovery in 5 ms captures",
        "Bars count seven paired trials per condition. Exact timing requires the first path. " ++
            "The delay window allows timing error up to the last tap. Known sync tests SSS alone.",
    );
    try s.label(36, 75, "note", .start, "Hits out of {d} paired trials per group   /   One trial per CFO   /   No equalizer", .{study.cfos.len});

    const colors = [_][]const u8{ blue, orange, teal };
    for (colors, [_][]const u8{ "Exact timing PCI", "Delay-window PCI", "Known-sync SSS" }, 0..) |color, name, i| {
        const x = 119 + 260 * number(i);
        try s.rect(x, 105, 14, 14, color);
        try s.label(x + 23, 118, "", .start, "{s}", .{name});
    }

    for (0..study.cfos.len + 1) |i| {
        const y = 384 - 26 * number(i);
        try s.label(48, y + 5, "tick", .end, "{d}", .{i});
        try s.line(60, y, 924, y, grid, 1, false);
    }

    for (cases, 0..) |channel, i| {
        const x = 204 + number(i) * 288;
        try s.label(x, 164, "head", .middle, "{s}", .{channel.name});
        if (i > 0) try s.line(x - 144, 144, x - 144, 418, grid, 1, false);

        for (study.multipath_snrs, [_][]const u8{ "Clean", "+10 dB", "0 dB" }, 0..) |snr, name, j| {
            const row = try study.multipath(runner, channel, snr);
            const center = x - 94 + 94 * number(j);
            try s.label(center, 409, "tick", .middle, "{s}", .{name});
            for ([_]usize{ row.exact, row.recovered, row.known_hits }, colors, 0..) |hits, color, k| {
                const h = 26 * number(hits);
                const bar = center - 23 + 23 * number(k);
                try s.rect(bar - 9, 384 - h, 18, h, color);
                try s.label(bar, 376 - h, "num", .middle, "{d}", .{hits});
            }
        }
    }

    try s.line(36, 439, 924, 439, grid, 1, false);
    try s.label(36, 472, "", .start, "At 0 dB the PSS gate ({d:.2}) stopped blind search before SSS on these denser channels", .{detector.min_score});

    var x: f64 = 36;
    for (study.channels) |channel| {
        if (channel.taps.len < 6) continue;
        const row = try study.multipath(runner, channel, 0);
        try s.label(x, 505, "num", .start, "{d} taps   {d}/{d} below gate   median {d:.3}", .{
            channel.taps.len, row.below_gate, study.cfos.len, row.primary,
        });
        x += 460;
    }
}

const Timing = struct { wall_ms: f64, cpu_ms: f64, wall_iqr_ms: f64, cpu_iqr_ms: f64 };
const Searches = struct { direct: Timing, scalar: Timing, simd: Timing };
const Repetitions = struct { warmups: usize, trials: usize };
const Snapshot = struct {
    version: []const u8,
    cpu: []const u8,
    target: []const u8,
    zig: []const u8,
    lanes: usize,
    samples: usize,
    seed: usize,
    direct: Repetitions,
    fft: Repetitions,
    runs: [2]struct { mode: []const u8, peak_rss_kib: usize, ssb: Searches, noise: Searches },
};

fn benchmark(s: Svg) !void {
    const snapshot: Snapshot = @import("snapshot");
    if (!std.mem.eql(u8, snapshot.version, nr.version)) return error.StaleBenchmark;

    try s.begin(
        730,
        "Search time per 20 ms capture",
        "Bars show median wall time on a logarithmic scale starting at 1 ms. The dashed " ++
            "marker shows capture duration. CPU medians and wall speedups follow each bar.",
    );
    try s.label(36, 74, "note", .start, "Truffe {s}   /   {s}   /   Zig {s}   /   {d} samples   /   {d} SIMD lanes   /   Dash = 20 ms", .{
        snapshot.version, snapshot.cpu, snapshot.zig, snapshot.samples, snapshot.lanes,
    });
    try s.label(36, 113, "note", .start, "Median wall time (log scale, ms)", .{});
    try s.label(718, 113, "note", .end, "Wall ms", .{});
    try s.label(815, 113, "note", .end, "CPU ms", .{});
    try s.label(924, 113, "note", .end, "Speedup", .{});

    for ([_]f64{ 1, 10, 20, 100, 1000 }) |tick| {
        const x = 225 + 132 * @log10(tick);
        try s.label(x, 142, "tick", .middle, "{d:.0}", .{tick});
        try s.line(x, 155, x, 655, grid, 1, false);
    }

    for (snapshot.runs, 0..) |run, i| {
        for ([_]Searches{ run.ssb, run.noise }, [_][]const u8{ "SSB", "Noise" }, 0..) |input, kind, j| {
            const base = 182 + 128 * number(i * 2 + j);
            try s.label(36, base, "head", .start, "{s}", .{run.mode});
            try s.label(36, base + 26, "note", .start, "{s}", .{kind});
            if (i + j > 0) try s.line(36, base - 30, 924, base - 30, grid, 1, false);

            const timings = [_]Timing{ input.direct, input.scalar, input.simd };
            const names = [_][]const u8{ "Direct", "Scalar FFT", "SIMD FFT" };
            for (timings, names, [_][]const u8{ ink, blue, teal }, 0..) |t, name, color, k| {
                const y = base + 34 * number(k);
                try s.label(211, y, "note", .end, "{s}", .{name});
                try s.rect(225, y - 14, 132 * @log10(t.wall_ms), 16, color);
                try s.label(718, y, "num", .end, "{d:.2}", .{t.wall_ms});
                try s.label(815, y, "num", .end, "{d:.2}", .{t.cpu_ms});
                try s.label(924, y, "num", .end, "{d:.1}×", .{input.direct.wall_ms / t.wall_ms});
            }
        }
    }

    const marker = 225 + 132 * @log10(@as(f64, 20));
    try s.line(marker, 155, marker, 655, orange, 2.5, true);
    try s.label(36, 697, "", .start, "Offline throughput on preloaded buffers is not a real-time SDR claim.", .{});
}

const Plot = enum { correlation, quality, multipath, benchmark };

fn rejectNonRegularPlot(cwd: std.Io.Dir, io: std.Io, path: []const u8) !void {
    if (cwd.statFile(io, path, .{ .follow_symlinks = false })) |stat| {
        if (stat.kind != .file) {
            std.debug.print("Non-regular plot {s}\n", .{path});
            return error.NonRegularPlot;
        }
    } else |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    }
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len > 2 or (args.len == 2 and !std.mem.eql(u8, args[1], "--check"))) return error.InvalidArgument;
    const check = args.len == 2;

    const cwd = std.Io.Dir.cwd();
    for (std.enums.values(Plot)) |plot| {
        const path = try std.fmt.allocPrint(arena, "docs/plots/{t}.svg", .{plot});
        try rejectNonRegularPlot(cwd, io, path);
    }

    var short = try study.Study.init(arena, .@"5ms");
    var long = try study.Study.init(arena, .@"20ms");
    var stale = false;
    for (std.enums.values(Plot)) |plot| {
        var buffer: Writer.Allocating = .init(arena);
        const s: Svg = .{ .w = &buffer.writer };
        switch (plot) {
            .correlation => try correlation(s, arena, io),
            .quality => {
                const five_ms = try Sweep.measure(&short);
                const twenty_ms = try Sweep.measure(&long);
                try quality(s, &five_ms, &twenty_ms);
            },
            .multipath => try multipath(s, &short),
            .benchmark => try benchmark(s),
        }
        try s.w.writeAll("</svg>\n");

        const path = try std.fmt.allocPrint(arena, "docs/plots/{t}.svg", .{plot});
        const data = buffer.written();
        try rejectNonRegularPlot(cwd, io, path);
        if (!check) {
            try cwd.writeFile(io, .{ .sub_path = path, .data = data });
            continue;
        }

        const stored = cwd.readFileAlloc(io, path, arena, .limited(data.len + 1)) catch |err| switch (err) {
            error.FileNotFound, error.StreamTooLong => "",
            else => return err,
        };
        if (!std.mem.eql(u8, stored, data)) {
            std.debug.print("Missing or stale plot {s}\n", .{path});
            stale = true;
        }
    }
    if (stale) return error.StalePlots;
}
