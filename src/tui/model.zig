const std = @import("std");
const Key = @import("vaxis").Key;
const Palette = @import("palette.zig");
const Scenario = @import("scenarios.zig").Scenario;
const telemetry = @import("telemetry.zig");
const Model = @This();

pub const Stage = enum { scanning, pss_lock, coarse, fine, sss, decision };
pub const Action = union(enum) { none, quit, select: Scenario };

evidence: telemetry.Evidence,
scenario: ?Scenario = null,
scheme: Palette.Scheme = .dark,
motion: bool = true,
paused: bool = false,
show_truth: bool = false,
tick: u64 = 0,

pub fn end(self: *const Model) u64 {
    const c = self.evidence.best() orelse return 18;
    return switch (c.status) {
        .ambiguous_pss => 18,
        .incomplete_window => 36,
        else => 48,
    };
}

pub fn stage(self: *const Model) Stage {
    if (!self.motion or self.tick >= self.end()) return .decision;
    return switch (self.tick) {
        0...17 => .scanning,
        18...22 => .pss_lock,
        23...29 => .coarse,
        30...35 => .fine,
        36...45 => .sss,
        else => .decision,
    };
}

pub fn status(self: *const Model) []const u8 {
    return switch (self.stage()) {
        .scanning => "SCANNING",
        .pss_lock => "PSS LOCK",
        .coarse => "COARSE CFO",
        .fine => "FINE CFO",
        .sss => "SSS SEARCH",
        .decision => if (self.evidence.best()) |c| switch (c.status) {
            .candidate_pci => "PCI LOCKED",
            .pss_only => "PSS ONLY",
            .incomplete_window => "INCOMPLETE WINDOW",
            .ambiguous_pss => "AMBIGUOUS PSS",
            .ambiguous_sss => "AMBIGUOUS SSS",
        } else "NO SIGNAL",
    };
}

pub fn visibleBuckets(self: *const Model) usize {
    if (self.stage() != .scanning) return telemetry.Trace.count;
    return @intCast((self.tick + 1) * telemetry.Trace.count / 18);
}

pub fn advance(self: *Model) void {
    if (!self.paused and self.motion) self.tick +|= 1;
}

pub fn replay(self: *Model) void {
    self.tick = if (self.motion) 0 else self.end();
    self.paused = false;
}

pub fn key(self: *Model, k: Key) Action {
    if (k.matches('c', .{ .ctrl = true }) or k.matches('q', .{})) return .quit;
    if (k.mods.ctrl or k.mods.alt) return .none;
    const current: u8 = if (self.scenario) |s| @backingInt(s) else 0;
    switch (k.codepoint) {
        '1'...'6' => return .{ .select = @fromBackingInt(@intCast(k.codepoint - '0')) },
        Key.left => return .{ .select = @fromBackingInt(@intCast(if (current <= 1) 6 else current - 1)) },
        Key.right => return .{ .select = @fromBackingInt(@intCast(current % 6 + 1)) },
        ' ' => if (self.motion) {
            self.paused = !self.paused;
        },
        Key.enter => self.tick = self.end(),
        'r' => self.replay(),
        'g' => self.show_truth = !self.show_truth,
        'm' => {
            self.motion = !self.motion;
            self.paused = false;
            if (!self.motion) self.tick = self.end();
        },
        't' => self.scheme = if (self.scheme == .dark) .light else .dark,
        else => {},
    }
    return .none;
}

pub fn displayHz(hz: f64) f64 {
    return if (@abs(hz) < 0.005) 0 else hz;
}

pub fn report(self: *const Model, w: *std.Io.Writer) !void {
    const e = &self.evidence;
    try w.print("Truffe | {s} | {d} samples at {d:.2} MS/s\n", .{ if (self.scenario) |s| s.title() else "Capture", e.sample_count, e.sampleRateMsps() });
    try w.print("Search {d:.3} ms ({d:.2} MS/s) | PSS max {d:.6} | candidates {d}\n", .{ e.elapsed_ns / 1e6, e.rate(), e.max_score, e.count });
    if (e.count == 0) try w.writeAll("No signal\n");
    for (e.candidates(), 1..) |c, i| {
        try w.print("#{d} {t} at sample {d} | N_ID_2 {d} | PSS {d:.6} vs {d:.6}\n", .{ i, c.status, c.sample_index, c.n_id_2, c.score, c.competing_nid2_score });
        if (c.status == .ambiguous_pss) continue;
        try w.print("   CFO {d:.0} -> {d:.2} Hz\n", .{ c.coarse_cfo_hz, displayHz(c.cfo_hz) });
        if (c.sss_score) |score| try w.print("   SSS {d:.6} vs {d:.6}\n", .{ score, c.competing_nid1_score.? });
        if (c.pci) |pci| try w.print("   PCI {d} = 3 x {d} + {d}\n", .{ pci, c.n_id_1.?, c.n_id_2 });
    }
    if (e.comparison) |r| {
        try w.print("Truth | matches {d}, misses {d}, false alarms {d}, ambiguous {d}, wrong PCI {d}", .{ r.matches, r.misses, r.false_alarms, r.ambiguous, r.wrong_pci });
        if (r.cfo_error_hz) |hz| try w.print(", CFO error {d:.2} Hz", .{displayHz(hz)});
        try w.writeByte('\n');
    }
}

test "playback reveals retained evidence in order, pauses and skips without rerunning" {
    const t = std.testing;
    const rx = try telemetry.Receiver.create(t.allocator);
    defer t.allocator.destroy(rx);
    var m: Model = .{ .scenario = .offset, .evidence = try rx.scenario(t.io, .offset) };
    for ([_]u64{ 0, 18, 23, 30, 36, 46 }, std.enums.values(Stage)) |tick, expected| {
        while (m.tick < tick) m.advance();
        try t.expectEqual(expected, m.stage());
    }
    _ = m.key(.{ .codepoint = 'r' });
    _ = m.key(.{ .codepoint = ' ' });
    m.advance();
    try t.expectEqual(0, m.tick);
    _ = m.key(.{ .codepoint = Key.enter });
    try t.expectEqual(.decision, m.stage());
    _ = m.key(.{ .codepoint = 'm' });
    _ = m.key(.{ .codepoint = 'r' });
    try t.expectEqual(.decision, m.stage());
    try t.expectEqual(.clean, m.key(.{ .codepoint = Key.left }).select);
    try t.expectEqual(.quit, m.key(.{ .codepoint = 'c', .mods = .{ .ctrl = true } }));
    var buf: [1024]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try m.report(&w);
    try t.expect(std.mem.find(u8, w.buffered(), "PCI 127 = 3 x 42 + 1") != null);
    try t.expect(std.mem.findScalar(u8, w.buffered(), 27) == null);
}

test "truncated windows skip SSS and ambiguous SSS never becomes a PCI" {
    const t = std.testing;
    const nr = @import("truffe");
    const rx = try telemetry.Receiver.create(t.allocator);
    defer t.allocator.destroy(rx);
    const samples = rx.samples[0..1644];
    var other: [1644]nr.Complex = undefined;
    var burst: nr.generator.Burst = .{ .pss_useful_start = 36, .n_id_2 = 1, .gain = .{ .re = 1 } };
    try nr.generator.generate(.{ .pss_sss = burst }, samples);
    var m: Model = .{ .evidence = rx.search(t.io, samples[0..1643]), .tick = 35 };
    try t.expectEqual(.fine, m.stage());
    m.advance();
    try t.expectEqual(.decision, m.stage());
    try t.expectEqualStrings("INCOMPLETE WINDOW", m.status());

    burst.n_id_1 = 335;
    try nr.generator.generate(.{ .pss_sss = burst }, &other);
    for (samples, other) |*x, y| x.* = x.add(y);
    m.evidence = rx.search(t.io, samples);
    try t.expectEqual(.sss, m.stage());
    _ = m.key(.{ .codepoint = Key.enter });
    try t.expectEqualStrings("AMBIGUOUS SSS", m.status());
    try t.expectEqual(null, m.evidence.best().?.pci);
    try t.expect(!m.evidence.sss.?.accepted());
}
