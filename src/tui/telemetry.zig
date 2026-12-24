const std = @import("std");
const nr = @import("truffe");
const detector = nr.pss_detector;
const scenarios = @import("scenarios.zig");
const Scenario = scenarios.Scenario;

pub const Trace = struct {
    pub const count = 512;
    windows: usize,
    scores: [count]f64 = @splat(0),
    indices: [count]usize = @splat(0),

    pub fn score(self: *Trace, index: usize, value: f64) void {
        const bucket = index * count / self.windows;
        if (value > self.scores[bucket]) {
            self.scores[bucket] = value;
            self.indices[bucket] = index;
        }
    }
};

pub const Evidence = struct {
    profile: nr.Profile = nr.Profile.fr1_15khz_case_a,
    sample_count: usize,
    trace: Trace,
    peaks: [detector.max_candidates]detector.Candidate = undefined,
    count: usize = 0,
    max_score: f64 = 0,
    elapsed_ns: f64 = 0,
    grid: [detector.coarse_cfo_grid.len]f64 = @splat(0),
    cfo: ?detector.CfoTrace = null,
    spectrum: [nr.n_id_1_count]f64 = @splat(0),
    sss: ?detector.SssScores = null,
    truth: ?nr.manifest.TruthManifest = null,
    comparison: ?nr.compare.CompareReport = null,

    pub fn candidates(self: *const Evidence) []const detector.Candidate {
        return self.peaks[0..self.count];
    }

    pub fn best(self: *const Evidence) ?detector.Candidate {
        return if (self.count > 0) self.peaks[0] else null;
    }

    pub fn sampleRateMsps(self: *const Evidence) f64 {
        return @as(f64, @floatFromInt(self.profile.sample_rate_hz)) / 1e6;
    }

    pub fn rate(self: *const Evidence) f64 {
        return @as(f64, @floatFromInt(self.sample_count)) * 1000 / @max(1, self.elapsed_ns);
    }

    pub fn compare(self: *Evidence, truth: nr.manifest.TruthManifest) !void {
        self.comparison = try nr.compare.evaluateWithTolerance(truth, .{
            .schema_version = nr.manifest.schema_version,
            .sample_count = self.sample_count,
            .candidates = self.candidates(),
        }, 0);
        self.truth = truth;
    }
};

pub const Receiver = struct {
    templates: nr.nr_sync.PssTemplates,
    correlator: detector.FftCorrelator,
    workspace: detector.Workspace,
    samples: [scenarios.max_samples]nr.Complex,

    /// The correlator borrows the template bank. Keep the receiver at a stable address.
    pub fn create(allocator: std.mem.Allocator) !*Receiver {
        const self = try allocator.create(Receiver);
        self.templates.init();
        self.correlator.init(&self.templates);
        return self;
    }

    pub fn scenario(self: *Receiver, io: std.Io, choice: Scenario) !Evidence {
        const samples = try choice.generate(&self.samples);
        var evidence = self.search(io, samples);
        if (choice.truth()) |truth| try evidence.compare(truth);
        return evidence;
    }

    pub fn search(self: *Receiver, io: std.Io, samples: []const nr.Complex) Evidence {
        return self.searchCapture(io, .{ .profile = nr.Profile.fr1_15khz_case_a, .samples = samples });
    }

    pub fn searchCapture(self: *Receiver, io: std.Io, capture: nr.capture_io.Capture) Evidence {
        const profile = capture.profile;
        const samples = capture.samples;
        var e: Evidence = .{
            .profile = profile,
            .sample_count = samples.len,
            .trace = .{ .windows = detector.windowCount(samples.len) },
        };
        const start = std.Io.Clock.awake.now(io);
        const result = self.correlator.searchProfileWithObserver(profile, samples, &self.workspace, &e.peaks, &e.trace);
        e.elapsed_ns = @floatFromInt(start.durationTo(std.Io.Clock.awake.now(io)).nanoseconds);
        e.count = result.candidates.len;
        e.max_score = result.max_score;

        const top = e.best() orelse return e;
        if (top.status == .ambiguous_pss) return e;
        const burst = samples[top.sample_index..];
        const pss = burst[0..nr.nr_sync.fft_size];
        const peak = detector.scoreWindow(&self.templates, pss, top.sample_index) orelse unreachable;
        if (!detector.scoreWindowCoarseGrid(&self.templates, pss, top.n_id_2, &e.grid)) unreachable;
        e.cfo = detector.traceCfoWithProfile(profile, pss, &self.templates, peak);
        if (top.status != .incomplete_window) {
            const sss = burst[profile.sssUsefulOffsetSamples()..][0..nr.nr_sync.fft_size];
            e.sss = detector.scoreSssSpectrumWithProfile(profile, sss, top.n_id_2, top.cfo_hz, &e.spectrum);
        }
        return e;
    }
};

test "every generated capture gives the ordinary search result and exact diagnostics" {
    const t = std.testing;
    const rx = try Receiver.create(t.allocator);
    defer t.allocator.destroy(rx);
    for (std.enums.values(Scenario)) |choice| {
        const e = try rx.scenario(t.io, choice);
        var out: [detector.max_candidates]detector.Candidate = undefined;
        const plain = detector.search(rx.samples[0..e.sample_count], &rx.correlator, &rx.workspace, &out);
        try t.expectEqualDeep(plain.candidates, e.candidates());
        try t.expectEqual(plain.max_score, std.mem.max(f64, &e.trace.scores));
        try t.expectEqual(plain.max_score, e.max_score);
        if (e.best()) |c| {
            const bucket = c.sample_index * Trace.count / e.trace.windows;
            try t.expectEqual(c.sample_index, e.trace.indices[bucket]);
        }
        switch (choice) {
            .noise => try t.expectEqual(0, e.count),
            .collision => {
                try t.expectEqual(.ambiguous_pss, e.best().?.status);
                try t.expectEqual(null, e.cfo);
                try t.expectEqual(null, e.sss);
            },
            else => {
                const c = e.best().?;
                try t.expectEqual(if (choice == .noisy) @as(u16, 502) else 127, c.pci.?);
                try t.expectEqual(c.cfo_hz, e.cfo.?.final_hz);
                try t.expectEqual(c.score, std.mem.max(f64, &e.grid));
                try t.expectEqual(c.sss_score.?, e.spectrum[c.n_id_1.?]);
                try t.expectEqual(c.competing_nid1_score.?, e.sss.?.second.score);
                if (choice == .repeat) {
                    try t.expectEqual(2, e.count);
                    const other = e.peaks[1];
                    try t.expectEqual(127, other.pci.?);
                    try t.expectEqual(36, @min(c.sample_index, other.sample_index));
                    try t.expectEqual(153636, @max(c.sample_index, other.sample_index));
                } else try t.expectEqual(1, e.comparison.?.matches);
            },
        }
    }
}

test "missing and truncated SSS have distinct outcomes and no spectrum" {
    const t = std.testing;
    const rx = try Receiver.create(t.allocator);
    defer t.allocator.destroy(rx);
    const samples = rx.samples[0..1644];
    try nr.generator.generate(.{ .pss = .{ .pss_useful_start = 36, .n_id_2 = 1, .gain = .{ .re = 1 } } }, samples);
    const full = rx.search(t.io, samples);
    const short = rx.search(t.io, samples[0..1643]);
    try t.expectEqual(.pss_only, full.best().?.status);
    try t.expectEqual(.incomplete_window, short.best().?.status);
    try t.expectEqual(null, full.sss);
    try t.expectEqual(null, short.sss);
}
