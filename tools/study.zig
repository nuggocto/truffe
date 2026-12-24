const std = @import("std");
const nr = @import("truffe");
const detector = nr.pss_detector;
const gen = nr.generator;
const schema = nr.manifest.schema_version;

pub const Profile = enum {
    @"5ms",
    @"20ms",
    @"30khz",

    pub fn firstSeed(self: Profile) u64 {
        return switch (self) {
            .@"5ms" => 2100,
            .@"20ms" => 21_100,
            .@"30khz" => 61_100,
        };
    }

    pub fn waveform(self: Profile) nr.Profile {
        return if (self == .@"30khz") nr.Profile.fr1_30khz_case_c else nr.Profile.fr1_15khz_case_a;
    }

    pub fn offsets(self: Profile) [cfos.len]f64 {
        var hz = cfos;
        if (self == .@"30khz") {
            for (&hz) |*f| f.* *= 2;
        }
        return hz;
    }
};
pub const cfos = [_]f64{ -7500, -3750, -1250, 0, 1250, 3750, 7500 };
pub const snrs = [_]f64{ -10, -8, -6, -4, -2, 0, 3, 6, 10 };
pub const repeats = 3;

pub const Study = struct {
    profile: Profile,
    samples: []nr.Complex,
    correlator: *const detector.FftCorrelator,
    workspace: *detector.Workspace,
    equalize_sss: bool = false,
    fallback_windows: usize = 0,
    candidates: [detector.max_candidates]detector.Candidate = undefined,

    /// The arena owns all buffers for the study. A trial borrows candidates until the next search.
    pub fn init(arena: std.mem.Allocator, profile: Profile) !Study {
        const templates = try arena.create(nr.nr_sync.PssTemplates);
        templates.init();
        const correlator = try arena.create(detector.FftCorrelator);
        correlator.init(templates);
        return .{
            .profile = profile,
            .correlator = correlator,
            .samples = try arena.alloc(nr.Complex, if (profile == .@"5ms") 38_400 else profile.waveform().sample_rate_hz / 50),
            .workspace = try arena.create(detector.Workspace),
        };
    }

    fn run(self: *Study, waveform: gen.Waveform) !detector.SearchResult {
        try gen.generate(waveform, self.samples);
        const result = detector.searchWithOptions(self.profile.waveform(), self.samples, self.correlator, self.workspace, &self.candidates, .{ .equalize_sss = self.equalize_sss });
        self.fallback_windows += result.fallback_windows;
        return result;
    }

    pub fn trialKind(
        self: *Study,
        seed: u64,
        snr: ?f64,
        cfo: f64,
        taps: []const gen.Tap,
        kind: enum { pss, ssb },
    ) !Trial {
        var prng = std.Random.DefaultPrng.init(seed + 10_000);
        const rng = prng.random();
        const pci = rng.uintLessThan(u16, nr.pci_count);
        const profile = self.profile.waveform();

        // Reserve the same trailing delay for every channel so paired trials share timing.
        const last_start = self.samples.len - nr.pbch.lookahead - nr.Profile.fr1_30khz_case_c.cp_len_long_samples;

        const burst: gen.Burst = .{
            .profile = profile,
            .pss_useful_start = @intCast(rng.intRangeAtMost(u64, profile.cp_len_short_samples, last_start)),
            .gain = nr.Complex.expI(rng.float(f64) * 2 * std.math.pi).scale(0.5),
            .n_id_1 = pci / 3,
            .n_id_2 = @intCast(pci % 3),
            .impairments = .{ .seed = seed, .snr_db = snr, .cfo_hz = cfo, .taps = taps },
        };
        const waveform: gen.Waveform = switch (kind) {
            .pss => .{ .pss = burst },
            .ssb => .{ .ssb = burst },
        };
        const result = try self.run(waveform);
        return .{
            .max_score = result.max_score,
            .truth = .{ .schema_version = schema, .sample_count = self.samples.len, .expected = .{
                .sample_index = burst.pss_useful_start,
                .n_id_1 = if (kind == .ssb) burst.n_id_1 else null,
                .n_id_2 = burst.n_id_2,
                .pci = if (kind == .ssb) pci else null,
                .cfo_hz = cfo,
            } },
            .detection = .{ .schema_version = schema, .sample_count = self.samples.len, .candidates = result.candidates },
        };
    }

    pub fn trial(self: *Study, seed: u64, snr: ?f64, cfo: f64, taps: []const gen.Tap) !Trial {
        return self.trialKind(seed, snr, cfo, taps, .ssb);
    }
};

const Trial = struct {
    max_score: f64,
    truth: nr.manifest.TruthManifest,
    detection: nr.manifest.DetectionReport,
};

pub fn median(values: []f64) f64 {
    std.mem.sortUnstable(f64, values, {}, std.sort.asc(f64));
    const i = values.len / 2;
    return (values[i] + values[(values.len - 1) / 2]) / 2;
}

pub const Noise = struct {
    first: u64,
    count: usize,
    alarms: usize,
    min: f64,
    median_score: f64,
    max: f64,
};

pub fn heldOutNoise(study: *Study) !Noise {
    return switch (study.profile) {
        .@"5ms" => noise(study, 2000, 30),
        .@"20ms", .@"30khz" => noise(study, study.profile.firstSeed() - 100, 100),
    };
}

pub fn noise(study: *Study, first: u64, comptime n: usize) !Noise {
    var scores: [n]f64 = undefined;
    var alarms: usize = 0;
    for (&scores, 0..) |*score, idx| {
        const seed = first + @as(u64, idx);
        const result = try study.run(.{ .noise = .{ .seed = seed } });
        score.* = result.max_score;
        const report = try nr.compare.evaluate(.{ .schema_version = schema, .sample_count = study.samples.len, .expected = null }, .{
            .schema_version = schema,
            .sample_count = study.samples.len,
            .candidates = result.candidates,
        });
        alarms += report.false_alarms;
    }
    const mid = median(&scores);
    return .{ .first = first, .count = n, .alarms = alarms, .min = scores[0], .median_score = mid, .max = scores[n - 1] };
}

const Errors = struct {
    count_seen: usize = 0,
    sum_sq: f64 = 0,
    max: f64 = 0,

    fn add(self: *Errors, value: f64) void {
        self.count_seen += 1;
        self.sum_sq += value * value;
        self.max = @max(self.max, @abs(value));
    }

    pub fn rmse(self: Errors) ?f64 {
        if (self.count_seen == 0) return null;
        return @sqrt(self.sum_sq / @as(f64, @floatFromInt(self.count_seen)));
    }
};

pub const trials_per_snr = cfos.len * repeats;
pub const SweepRow = struct {
    snr: f64,
    hits: [cfos.len]usize = @splat(0),
    misses: usize = 0,
    wrong: usize = 0,
    alarms: usize = 0,
    ambiguous: usize = 0,
    sum_dt: usize = 0,
    max_dt: usize = 0,
    split: Errors = .{},
    cp: Errors = .{},

    pub fn rate(self: SweepRow) f64 {
        return @as(f64, @floatFromInt(trials_per_snr - self.misses)) * 100 / trials_per_snr;
    }
};

pub fn sweep(study: *Study, index: usize) !SweepRow {
    var seed = study.profile.firstSeed() + index * trials_per_snr;
    var row: SweepRow = .{ .snr = snrs[index] };
    for (study.profile.offsets(), &row.hits) |hz, *hit| {
        for (0..repeats) |_| {
            const trial = try study.trial(seed, row.snr, hz, &.{});
            seed += 1;
            const report = try nr.compare.evaluateWithTolerance(trial.truth, trial.detection, 2);
            row.misses += report.misses;
            row.wrong += report.wrong_pci;
            row.alarms += report.false_alarms;
            row.ambiguous += report.ambiguous;
            const dt = report.timing_error_samples orelse continue;
            hit.* += 1;
            row.sum_dt += @abs(dt);
            row.max_dt = @max(row.max_dt, @abs(dt));
            row.split.add(report.cfo_error_hz.?);
            for (trial.detection.candidates) |c| {
                if (c.sample_index != @as(isize, @intCast(trial.truth.expected.?.sample_index)) + dt) continue;
                if (detector.estimateCpCfoWithProfile(study.profile.waveform(), study.samples, c.sample_index, c.coarse_cfo_hz)) |estimate|
                    row.cp.add(estimate - hz);
            }
        }
    }
    return row;
}

fn tap(delay: usize, re: f64, im: f64) gen.Tap {
    return .{ .delay = delay, .gain = .{ .re = re, .im = im } };
}

pub const equalTaps = gen.equalTaps;

pub const Channel = struct { name: []const u8, taps: []const gen.Tap };
pub const mild: Channel = .{ .name = "mild", .taps = &gen.mild };
pub const channels = [_]Channel{
    .{ .name = "flat", .taps = &.{tap(0, 1, 0)} },
    mild,
    .{ .name = "selective", .taps = &.{ tap(0, 1, 0), tap(6, 0.8, 0) } },
    .{ .name = "equal", .taps = &equalTaps(&.{ 0, 8 }) },
    .{ .name = "near-CP", .taps = &.{
        tap(0, 0.7, 0),
        .{ .delay = 12, .gain = nr.Complex.expI(1.2).scale(0.5) },
        .{ .delay = 28, .gain = nr.Complex.expI(-0.8).scale(0.5) },
    } },
    .{ .name = "beyond-CP", .taps = &.{ tap(0, 0.75, 0), tap(44, 0, 0.66) } },
    .{ .name = "dense6", .taps = &gen.dense6 },
    .{ .name = "dense8", .taps = &gen.dense8 },
};

pub const multipath_snrs = [_]?f64{ null, 10, 0 };
pub const MultipathRow = struct {
    exact: usize,
    recovered: usize,
    wrong: usize,
    earliest: isize,
    latest: isize,
    primary: f64,
    secondary: ?f64,
    scored: usize,
    margin: ?f64,
    known: f64,
    known_hits: usize,
    below_gate: usize,
};

pub fn multipath(study: *Study, channel: Channel, snr: ?f64) !MultipathRow {
    const profile = study.profile.waveform();
    const delay = channel.taps[channel.taps.len - 1].delay;
    var below_gate: usize = 0;
    var exact: usize = 0;
    var recovered: usize = 0;
    var wrong: usize = 0;
    var earliest: isize = std.math.maxInt(isize);
    var latest: isize = std.math.minInt(isize);

    var primary: [cfos.len]f64 = undefined;
    var known: [cfos.len]f64 = undefined;
    var known_hits: usize = 0;
    var secondary: [cfos.len]f64 = undefined;
    var margins: [cfos.len]f64 = undefined;
    var s: usize = 0;

    for (study.profile.offsets(), &primary, &known, 0..) |hz, *pss, *sss, idx| {
        const seed: u64 = 3000 + @as(u64, idx);
        const trial = try study.trial(seed, snr, hz, channel.taps);

        exact += (try nr.compare.evaluate(trial.truth, trial.detection)).matches;
        const report = try nr.compare.evaluateWithTolerance(trial.truth, trial.detection, delay);
        recovered += report.matches;
        wrong += report.wrong_pci;
        pss.* = trial.max_score;
        if (trial.max_score < detector.min_score) below_gate += 1;

        // Isolate SSS loss even when the blind search never clears the PSS threshold.
        const expected = trial.truth.expected.?;
        const start = expected.sample_index + profile.sssUsefulOffsetSamples();
        const window = study.samples[start..][0..nr.nr_sync.fft_size];
        const scores = (if (study.equalize_sss)
            detector.scoreSssEqualized(study.samples[expected.sample_index..][0..profile.fft_size], window, expected.n_id_2, hz, profile)
        else
            detector.scoreSssSpectrumWithProfile(profile, window, expected.n_id_2, hz, null)) orelse return error.MissingSss;
        sss.* = scores.best.score;
        if (scores.accepted() and scores.best.id == expected.n_id_1) known_hits += 1;

        for (trial.detection.candidates) |c| {
            const dt = @as(isize, @intCast(c.sample_index)) - @as(isize, @intCast(expected.sample_index));
            if (@abs(dt) > 48) continue;
            earliest = @min(earliest, dt);
            latest = @max(latest, dt);
            if (c.sss_score) |score| {
                secondary[s] = score;
                margins[s] = score / c.competing_nid1_score.?;
                s += 1;
            }
        }
    }

    return .{
        .exact = exact,
        .recovered = recovered,
        .wrong = wrong,
        .earliest = earliest,
        .latest = latest,
        .primary = median(&primary),
        .secondary = if (s > 0) median(secondary[0..s]) else null,
        .scored = s,
        .margin = if (s > 0) median(margins[0..s]) else null,
        .known = median(&known),
        .known_hits = known_hits,
        .below_gate = below_gate,
    };
}
