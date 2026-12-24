const std = @import("std");
const nr = @import("truffe");
const detector = nr.pss_detector;
const vaxis = @import("vaxis");
const Window = vaxis.Window;
const Color = vaxis.Color;
const Palette = @import("palette.zig");
const Model = @import("model.zig");
const Rabasse = @import("rabasse.zig");
const Field = @import("particles.zig").Field;
const Trace = @import("telemetry.zig").Trace;
const View = @This();

palette: Palette,
snapshot: bool = false,
// Vaxis borrows grapheme slices until render completes.
buffer: [4096]u8 = undefined,
used: usize = 0,

pub fn window(screen: *vaxis.Screen) Window {
    return .{ .x_off = 0, .y_off = 0, .parent_x_off = 0, .parent_y_off = 0, .width = screen.width, .height = screen.height, .screen = screen };
}

fn fmt(self: *View, comptime format: []const u8, args: anytype) []const u8 {
    const bytes = std.fmt.bufPrint(self.buffer[self.used..], format, args) catch return "…";
    self.used += bytes.len;
    return bytes;
}

fn text(win: Window, x: u16, y: u16, value: []const u8, style: vaxis.Style) void {
    if (x >= win.width or y >= win.height) return;
    _ = win.printSegment(.{ .text = value, .style = style }, .{ .col_offset = x, .row_offset = y, .wrap = .none });
}

fn label(self: *View, win: Window, x: u16, y: u16, value: []const u8, tone: Color) void {
    text(win, x, y, value, .{ .fg = tone, .bg = self.palette.paper });
}

fn pill(self: *View, win: Window, x: u16, y: u16, value: []const u8, tone: Color) void {
    text(win, x, y, value, .{ .fg = self.palette.pill_fg, .bg = tone, .bold = true });
}

fn center(self: *View, win: Window, y: u16, value: []const u8, tone: Color) void {
    self.label(win, (win.width -| win.gwidth(value)) / 2, y, value, tone);
}

fn frame(self: *View, win: Window, title: []const u8) Window {
    const p = self.palette;
    const inside = win.child(.{ .border = .{ .where = .all, .style = .{ .fg = p.border, .bg = p.paper } } });
    text(win, 2, 0, title, .{ .fg = p.ruler, .bg = p.paper, .bold = true });
    return inside;
}

fn toneFor(self: *View, m: *const Model) Color {
    const p = self.palette;
    return switch (Rabasse.scene(m)) {
        .pci_locked => p.peak,
        .no_signal, .pss_only => p.warn,
        .ambiguous => p.danger,
        else => p.corr,
    };
}

fn truth(self: *View, m: *const Model) []const u8 {
    const e = &m.evidence;
    if (e.truth) |manifest| {
        const r = e.comparison.?;
        const expected = manifest.expected orelse return self.fmt("Truth · no burst · {d} false alarms", .{r.false_alarms});
        const id = if (expected.pci) |pci| self.fmt("PCI {d}", .{pci}) else self.fmt("PSS {d}", .{expected.n_id_2});
        const hz = if (expected.cfo_hz) |f| self.fmt(" · {d:.0} Hz", .{Model.displayHz(f)}) else "";
        const delta = if (r.cfo_error_hz) |f| self.fmt(" · Δ {d:.2} Hz", .{Model.displayHz(f)}) else "";
        return self.fmt("Truth · {s} @ {d}{s} · {s}{s} · {d} false alarms", .{ id, expected.sample_index, hz, if (r.matches == 1) "match" else "miss", delta, r.false_alarms });
    }
    if (m.scenario) |s| switch (s) {
        .repeat => return "Truth · PCI 127 @ 36 + 153636 · +3750 Hz",
        .collision => return "Truth · PCI 127 + 128 @ 4096 · equal power",
        else => {},
    };
    return "No truth manifest supplied";
}

fn header(self: *View, win: Window, m: *const Model) void {
    const p = self.palette;
    const e = &m.evidence;
    text(win, 1, 0, "≡ TRUFFE", .{ .fg = if (m.scheme == .light) p.danger else p.pig_pink, .bg = p.paper, .bold = true });
    const badge = self.fmt(" {s} ", .{m.status()});
    self.pill(win, 11, 0, badge, self.toneFor(m));
    if (m.paused) self.pill(win, @intCast(12 + badge.len), 0, " PAUSED ", p.warn);
    const rate = if (self.snapshot) self.fmt("{d:.2} MS/s · CF32 LE", .{e.sampleRateMsps()}) else self.fmt("search {d:.2} ms · {d:.1} MS/s", .{ e.elapsed_ns / 1e6, e.rate() });
    const right = win.width -| win.gwidth(rate) -| 1;
    if (right > badge.len + @as(usize, if (m.paused) 21 else 12)) self.label(win, right, 0, rate, p.corr);
    if (m.show_truth) {
        self.label(win, 1, 1, self.truth(m), p.ruler);
    } else {
        const title = if (m.scenario) |s| self.fmt("{d}/6  {s}", .{ @backingInt(s), if (m.stage() == .decision) s.title() else "Synthetic capture" }) else "External capture";
        self.label(win, 1, 1, title, p.text);
        const info = self.fmt("{d} samples · FR1 / {d} kHz", .{ e.sample_count, e.profile.subcarrier_spacing_hz / 1000 });
        const x = win.width -| win.gwidth(info) -| 1;
        if (x > win.gwidth(title) + 1) self.label(win, x, 1, info, p.text);
    }
}

fn footer(self: *View, win: Window, m: *const Model) void {
    const p = self.palette;
    const hints = [_]struct { []const u8, []const u8 }{
        .{ " 1–6 ", "capture" },
        .{ " ← → ", "cycle" },
        .{ " Space ", if (m.paused) "resume" else "pause" },
        .{ " Enter ", "result" },
        .{ " r ", "replay" },
        .{ " g ", "truth" },
        .{ " m ", if (m.motion) "motion on" else "motion off" },
        .{ " t ", Palette.label(m.scheme) },
        .{ " q ", "quit" },
    };
    if (win.height == 1) {
        self.label(win, 1, 0, if (win.width < 55) "1–6  ←→  Space  ↵  r  g  m  t  q quit" else "1–6 ←→  Space pause  ↵ skip  r replay  g m t  q quit", p.text);
        return;
    }
    for (0..2) |row| {
        const group = if (row == 0) hints[0..4] else hints[4..];
        var x: u16 = 1;
        for (group) |hint| {
            self.pill(win, x, @intCast(row), hint[0], if (row == 0) p.corr else p.ruler);
            x += win.gwidth(hint[0]) + 1;
            self.label(win, x, @intCast(row), hint[1], p.text);
            x += win.gwidth(hint[1]) + 2;
        }
    }
}

fn bench(self: *View, area: Window, m: *const Model) void {
    const win = self.frame(area, " Rabasse's Bench ");
    const caption = win.height >= 12;
    const height = win.height - @as(u16, @intFromBool(caption));
    const x = (win.width - Rabasse.cols) / 2;
    const y = (height - Rabasse.rows) / 2;
    const field = Field.sample(win.width, height, m.tick, m.motion and Rabasse.scene(m) != .no_signal);
    for (field.points[0..field.count]) |point| {
        if (point.x < x or point.x >= x + Rabasse.cols or point.y < y or point.y >= y + Rabasse.rows)
            self.label(win, point.x, point.y, point.glyph, self.palette.border);
    }
    Rabasse.draw(win.child(.{ .x_off = x, .y_off = y, .width = Rabasse.cols, .height = Rabasse.rows }), &self.palette, m);
    if (caption) self.center(win, height, switch (Rabasse.scene(m)) {
        .scanning => "Following the trace",
        .pss_lock => if (m.stage() == .sss) "Checking identities" else "Found a peak!",
        .cfo_refine => "Correcting the offset",
        .pci_locked => "Both identities agree",
        .ambiguous => "Too close to call",
        .no_signal => "Below the PSS threshold",
        .pss_only => "PSS without a PCI",
    }, self.toneFor(m));
}

fn plot(self: *View, win: Window, values: []const f64, visible: usize, threshold: f64) void {
    const p = self.palette;
    const bars = [_][]const u8{ " ", "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" };
    const h: f64 = @floatFromInt(win.height);
    const gate = thresholdRow(win.height, threshold);
    for (0..win.width) |x| {
        const start = x * values.len / win.width;
        const stop = @min(visible, @max(start + 1, (x + 1) * values.len / win.width));
        const score = if (start < stop) std.mem.max(f64, values[start..stop]) else 0;
        const levels: usize = @intFromFloat(@ceil(score * h * 8));
        for (0..win.height) |row| {
            const n = @min(8, levels -| row * 8);
            const cursor = visible < values.len and x == visible * win.width / values.len;
            const glyph = if (n > 0) bars[n] else if (cursor) "│" else if (row == gate) "┄" else if (x % 8 == 0) "·" else " ";
            const color = if (n > 0) (if (score >= threshold) p.peak else p.corr) else if (cursor or row == gate) p.ruler else p.grid;
            win.writeCell(@intCast(x), @intCast(win.height - 1 - row), .{ .char = .{ .grapheme = glyph }, .style = .{ .fg = color, .bg = p.paper } });
        }
    }
}

fn thresholdRow(height: u16, threshold: f64) u16 {
    return @max(1, @as(u16, @intFromFloat(@as(f64, @floatFromInt(height)) * threshold)));
}

fn margin(self: *View, a: f64, b: f64) []const u8 {
    return if (b == 0) "∞" else self.fmt("{d:.2}×", .{a / b});
}

fn pss(self: *View, area: Window, m: *const Model) void {
    const p = self.palette;
    const e = &m.evidence;
    const win = self.frame(area, " PSS · max per column ");
    const h = win.height - 4;
    const chart = win.child(.{ .x_off = 6, .y_off = 1, .width = win.width - 7, .height = h });
    const visible = m.visibleBuckets();
    self.plot(chart, &e.trace.scores, visible, detector.min_score);
    self.label(win, 1, h - thresholdRow(h, detector.min_score), std.fmt.comptimePrint("{d:.2}", .{detector.min_score}), p.ruler);
    if (h > 2) self.label(win, 1, 1, "1.00", p.border);
    const ruler = win.child(.{ .x_off = 6, .y_off = h + 1, .width = chart.width, .height = 1 });
    for (0..ruler.width) |x| self.label(ruler, @intCast(x), 0, if (x % 8 == 0) "┬" else "─", p.border);
    const last = self.fmt(" {d}", .{e.trace.windows -| 1});
    self.label(ruler, 0, 0, "0 ", p.ruler);
    self.label(ruler, ruler.width - win.gwidth(last), 0, last, p.ruler);
    self.center(ruler, 0, " sample index ", p.ruler);
    if (m.stage() == .scanning) {
        self.label(win, 1, 0, self.fmt("Sweep  {d}%   ·   21 PSS / CFO pairs", .{visible * 100 / Trace.count}), p.corr);
        self.center(win, h + 2, "Searching complete 512-sample windows", p.text);
        return;
    }
    // Draw weakest-to-strongest so a higher-ranked peak always wins a shared column.
    const candidates = e.candidates();
    var idx = candidates.len;
    while (idx > 0) {
        idx -= 1;
        const c = candidates[idx];
        const bucket = c.sample_index * Trace.count / e.trace.windows;
        const x: u16 = @intCast(((bucket + 1) * chart.width - 1) / Trace.count);
        self.pill(win, 6 + x, 0, self.fmt("{d}", .{idx + 1}), if (c.status == .ambiguous_pss) p.danger else p.peak);
    }
    if (e.best()) |c| {
        self.label(win, 1, h + 2, self.fmt("#1 @ {d}  ·  N_ID_2 {d}  ·  score {d:.4}", .{ c.sample_index, c.n_id_2, c.score }), p.text);
        if (e.count > 1) {
            const other = e.peaks[1].sample_index;
            const dt = @max(c.sample_index, other) - @min(c.sample_index, other);
            const ms = @as(f64, @floatFromInt(dt)) * 1000 / @as(f64, @floatFromInt(e.profile.sample_rate_hz));
            const summary = self.fmt("{d} peaks · #2 @ {d} · Δ {d:.2} ms", .{ e.count, other, ms });
            self.label(win, 1, h + 3, summary, p.ruler);
        } else {
            const runner = self.fmt("vs {d}  {d:.4}  ·  margin {s} / 2×", .{ c.competing_nid2, c.competing_nid2_score, self.margin(c.score, c.competing_nid2_score) });
            self.label(win, 1, h + 3, runner, if (c.status == .ambiguous_pss) p.danger else p.corr);
        }
    } else {
        self.label(win, 1, h + 2, self.fmt("Maximum {d:.5}  ·  no retained peak", .{e.max_score}), p.warn);
        self.label(win, 1, h + 3, self.fmt("{d} complete windows", .{e.trace.windows}), p.text);
    }
}

fn cfo(self: *View, area: Window, m: *const Model) void {
    const p = self.palette;
    const win = self.frame(area, " CFO Convergence ");
    const e = &m.evidence;
    const stage = m.stage();
    if (stage == .scanning or stage == .pss_lock or e.cfo == null) {
        self.center(win, win.height / 2, if (stage == .decision) "No unique PSS" else "Awaiting PSS lock", p.corr);
        return;
    }
    const trace = e.cfo.?;
    const steps = [_][]const u8{ " ", "▏", "▎", "▍", "▌", "▋", "▊", "▉", "█" };
    const tall = win.height >= 9;
    const wide = tall and win.width >= 30;
    const width = if (tall) win.width else win.width / 2;
    const length = width - @as(u16, if (wide) 15 else 7);
    const visible: usize = if (stage == .coarse) @intCast(m.tick - 22) else e.grid.len;
    for (e.profile.coarseCfoGrid(), e.grid, 0..) |hz, value, i| {
        const x: u16 = if (tall or i < 4) 0 else width;
        const y: u16 = @intCast(if (tall) i else i % 4);
        const selected = stage != .coarse and hz == trace.coarse_hz;
        const color = if (selected) p.peak else p.corr;
        self.label(win, x, y, self.fmt("{d:5.0}", .{Model.displayHz(hz)}), if (selected) p.peak else p.text);
        if (i >= visible) continue;
        const levels: usize = @intFromFloat(@round(value * @as(f64, @floatFromInt(length)) * 8));
        for (0..length) |j| {
            const n = @min(8, levels -| j * 8);
            text(win, @intCast(x + 6 + j), y, steps[n], .{ .fg = color, .bg = p.grid });
        }
        if (wide) self.label(win, x + 7 + length, y, self.fmt("{d:.4}", .{value}), color);
    }
    const base = win.height - 2;
    if (stage == .coarse) {
        self.center(win, base, self.fmt("Grid  {d} / 7  ·  Hz", .{visible}), p.ruler);
        return;
    }
    const first = if (trace.first_pass_hz) |hz| self.fmt("{d:.2}", .{Model.displayHz(hz)}) else "—";
    const second = if (trace.second_pass_hz) |hz| self.fmt("{d:.2}", .{Model.displayHz(hz)}) else "—";
    const reveal = stage != .fine or m.tick >= 33;
    if (wide and win.height >= 11) {
        self.label(win, 1, base - 1, "Coarse → pass 1 → pass 2", p.ruler);
        self.label(win, 1, base, self.fmt("{d:.0} → {s} → {s}", .{ trace.coarse_hz, first, if (reveal) second else "…" }), p.text);
    } else {
        self.center(win, base, self.fmt("{d:.0} → {s}", .{ trace.coarse_hz, first }), p.text);
    }
    if (reveal) self.center(win, base + 1, self.fmt("Final  {d:.2} Hz", .{Model.displayHz(trace.final_hz)}), p.peak);
}

fn sss(self: *View, area: Window, m: *const Model) void {
    const p = self.palette;
    const win = self.frame(area, " SSS · 336 Hypotheses ");
    const e = &m.evidence;
    const stage = m.stage();
    if (stage != .sss and stage != .decision) {
        self.center(win, win.height / 2, "Awaiting CFO", p.corr);
        return;
    }
    const scores = e.sss orelse {
        const reason: []const u8 = if (e.best()) |c| switch (c.status) {
            .ambiguous_pss => "PSS margin failed",
            .incomplete_window => "Incomplete window",
            else => "Insufficient energy",
        } else "No PSS peak";
        self.center(win, win.height / 2, reason, p.warn);
        return;
    };
    const visible: usize = if (stage == .decision) e.spectrum.len else @intCast((m.tick - 35) * e.spectrum.len / 10);
    const base = win.height - 3;
    self.plot(win.child(.{ .x_off = 1, .width = win.width - 2, .height = base - 1 }), &e.spectrum, visible, detector.min_sss_score);
    self.label(win, 1, base - 1, "0", p.ruler);
    self.center(win, base - 1, "N_ID_1", p.ruler);
    self.label(win, win.width - 4, base - 1, "335", p.ruler);
    if (stage != .decision) {
        self.center(win, base + 1, self.fmt("{d} / 336", .{visible}), p.corr);
        return;
    }
    self.label(win, 1, base, self.fmt("Best   {d:3}   {d:.4}", .{ scores.best.id, scores.best.score }), p.text);
    self.label(win, 1, base + 1, self.fmt("Next   {d:3}   {d:.4}", .{ scores.second.id, scores.second.score }), p.corr);
    self.label(win, 1, base + 2, self.fmt("Margin {s} / 2×", .{self.margin(scores.best.score, scores.second.score)}), if (scores.accepted()) p.peak else p.warn);
}

fn decision(self: *View, m: *const Model) []const u8 {
    if (m.stage() == .decision) {
        if (m.evidence.best()) |c| {
            if (c.pci) |pci| return self.fmt("PCI {d} = 3 × {d} + {d}", .{ pci, c.n_id_1.?, c.n_id_2 });
        }
    }
    return m.status();
}

fn candidate(self: *View, area: Window, m: *const Model) void {
    const p = self.palette;
    const win = self.frame(area, " Candidate PCI ");
    const y = (win.height - 6) / 2;
    if (m.stage() != .decision or m.evidence.count == 0 or m.evidence.peaks[0].pci == null) {
        self.center(win, y + 1, m.status(), self.toneFor(m));
        self.center(win, y + 3, if (m.stage() == .decision) "No PCI accepted" else "3 × N_ID_1 + N_ID_2", p.text);
        return;
    }
    const c = m.evidence.peaks[0];
    const title = self.fmt(" PCI {d} ", .{c.pci.?});
    self.pill(win, (win.width - win.gwidth(title)) / 2, y, title, p.peak);
    self.center(win, y + 1, self.fmt("3 × {d} + {d}", .{ c.n_id_1.?, c.n_id_2 }), p.peak);
    self.label(win, 1, y + 3, self.fmt("PSS {d:7}  N_ID_2 {d}", .{ c.sample_index, c.n_id_2 }), p.text);
    self.label(win, 1, y + 4, self.fmt("SSS {d:7}  N_ID_1 {d}", .{ c.sample_index + m.evidence.profile.sssUsefulOffsetSamples(), c.n_id_1.? }), p.text);
    self.center(win, y + 5, self.fmt("SSS margin {s} ≥ 2×", .{self.margin(c.sss_score.?, c.competing_nid1_score.?)}), p.corr);
}

fn compact(self: *View, win: Window, m: *const Model) void {
    const e = &m.evidence;
    const p = self.palette;
    self.label(win, 1, 0, self.decision(m), self.toneFor(m));
    if (m.stage() == .scanning) {
        self.plot(win.child(.{ .height = 3, .y_off = 1 }), &e.trace.scores, m.visibleBuckets(), detector.min_score);
        return;
    }
    self.label(win, 1, 1, self.fmt("PSS max {d:.5}  ·  peaks {d}", .{ e.max_score, e.count }), p.text);
    if (!self.snapshot) self.label(win, 1, 7, self.fmt("Search {d:.2} ms · {d:.2} MS/s", .{ e.elapsed_ns / 1e6, e.rate() }), p.corr);
    const c = e.best() orelse return;
    self.label(win, 1, 2, self.fmt("@ {d}  ·  N_ID_2 {d}", .{ c.sample_index, c.n_id_2 }), p.text);
    self.label(win, 1, 3, self.fmt("PSS {d:.4} vs {d:.4}", .{ c.score, c.competing_nid2_score }), p.text);
    if (m.stage() != .decision) return;
    if (e.cfo) |f| self.label(win, 1, 4, self.fmt("CFO {d:.0} → {d:.2} Hz", .{ f.coarse_hz, Model.displayHz(f.final_hz) }), p.corr);
    if (e.sss) |s| self.label(win, 1, 5, self.fmt("SSS {d:.4} vs {d:.4}", .{ s.best.score, s.second.score }), p.text);
}

pub fn draw(self: *View, win: Window, m: *const Model) void {
    self.used = 0;
    if (win.width == 0 or win.height == 0) return;
    win.fill(.{ .style = .{ .bg = self.palette.paper, .fg = self.palette.text } });
    if (win.width < 40 or win.height < 12) {
        self.label(win, 0, 0, m.status(), self.toneFor(m));
        if (win.height > 1) self.label(win, 0, 1, self.decision(m), self.palette.text);
        if (win.height > 2) self.label(win, 0, win.height - 1, "q quit", self.palette.ruler);
        return;
    }
    self.header(win, m);
    const full = win.width >= 80 and win.height >= 24;
    const body = win.child(.{ .y_off = 2, .height = win.height - 4 });
    self.footer(win.child(.{ .y_off = win.height - @as(u16, if (full) 2 else 1) }), m);
    if (win.width < 56 or win.height < 20) {
        self.compact(win.child(.{ .y_off = 2, .height = win.height - 3 }), m);
        return;
    }
    const wide = win.width >= 110 and win.height >= 32;
    const left: u16 = if (wide) 32 else 28;
    const top = if (full) @max(12, body.height / 2) else body.height / 2;
    const offset = if (full) left + 1 else 0;
    if (full) {
        self.bench(body.child(.{ .width = left, .height = top }), m);
        self.candidate(body.child(.{ .width = left, .y_off = top }), m);
    } else self.center(win, win.height - 2, self.decision(m), self.toneFor(m));
    self.pss(body.child(.{ .x_off = offset, .height = top }), m);
    const width: u16 = if (wide) 35 else if (full) 24 else 26;
    self.cfo(body.child(.{ .x_off = offset, .y_off = top, .width = width }), m);
    self.sss(body.child(.{ .x_off = offset + width + 1, .y_off = top }), m);
}

fn contains(screen: *const vaxis.Screen, needle: []const u8) bool {
    var matched: usize = 0;
    for (screen.buf) |cell| {
        const glyph = cell.char.grapheme;
        if (glyph.len == 1 and glyph[0] == needle[matched]) {
            matched += 1;
            if (matched == needle.len) return true;
        } else matched = 0;
    }
    return false;
}

test "all layouts remove stale PCI and CFO evidence on noise, collision and replay" {
    const t = std.testing;
    const rx = try @import("telemetry.zig").Receiver.create(t.allocator);
    defer t.allocator.destroy(rx);
    const success = try rx.scenario(t.io, .offset);
    const noise = try rx.scenario(t.io, .noise);
    const collision = try rx.scenario(t.io, .collision);
    const sizes = [_][2]u16{ .{ 120, 34 }, .{ 110, 32 }, .{ 100, 30 }, .{ 80, 24 }, .{ 60, 22 }, .{ 56, 20 }, .{ 40, 12 }, .{ 1, 1 }, .{ 0, 0 } };
    for (sizes) |size| {
        var screen = try vaxis.Screen.init(t.allocator, .{ .cols = size[0], .rows = size[1], .x_pixel = 0, .y_pixel = 0 });
        defer screen.deinit(t.allocator);
        const win = window(&screen);
        for ([_]Palette.Scheme{ .dark, .light, .dark }, 0..) |scheme, i| {
            var view: View = .{ .palette = Palette.init(scheme, true, i == 2) };
            var m: Model = .{ .evidence = success, .scheme = scheme, .scenario = .offset };
            for ([_]u64{ 0, 17, 18, 23, 29, 30, 35, 36, 45, 48 }) |tick| {
                m.tick = tick;
                view.draw(win, &m);
            }
            if (size[0] < 40) continue;
            try t.expect(contains(&screen, "PCI 127"));
            m.replay();
            view.draw(win, &m);
            try t.expect(!contains(&screen, "PCI 127"));
            m.tick = 18;
            m.scenario = .noise;
            m.evidence = noise;
            view.draw(win, &m);
            try t.expect(contains(&screen, "NO SIGNAL"));
            try t.expect(!contains(&screen, "PCI 127"));
            try t.expect(!contains(&screen, "3750"));
            m.evidence = collision;
            m.scenario = .collision;
            view.draw(win, &m);
            try t.expect(contains(&screen, "AMBIGUOUS PSS"));
            try t.expect(!contains(&screen, "PCI 127"));
            try t.expect(!contains(&screen, "3750"));
        }
    }
}

test "stronger peak marker wins when two candidates share one scope column" {
    const t = std.testing;
    const rx = try @import("telemetry.zig").Receiver.create(t.allocator);
    defer t.allocator.destroy(rx);
    const samples = rx.samples[0..153_600];
    @memset(samples, .{});
    const block_len = nr.ssb_symbol_count * nr.pbch.stride;
    var a: [block_len]nr.Complex = undefined;
    var b: [block_len]nr.Complex = undefined;
    try nr.generator.generate(.{ .ssb = .{ .pss_useful_start = 36, .n_id_2 = 1, .n_id_1 = 42, .gain = .{ .re = 1 } } }, &a);
    try nr.generator.generate(.{ .ssb = .{ .pss_useful_start = 36, .n_id_2 = 2, .n_id_1 = 10, .gain = .{ .re = 1 }, .impairments = .{ .cfo_hz = 1250 } } }, &b);
    for (samples[0..block_len], a) |*x, y| x.* = x.add(y);
    for (samples[1024..][0..block_len], b) |*x, y| x.* = x.add(y);

    var m: Model = .{ .evidence = rx.search(t.io, samples), .tick = 48 };
    try t.expectEqual(2, m.evidence.count);
    try t.expectEqual(36, m.evidence.peaks[0].sample_index);
    try t.expectEqual(1060, m.evidence.peaks[1].sample_index);

    var screen = try vaxis.Screen.init(t.allocator, .{ .cols = 110, .rows = 32, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(t.allocator);
    var view: View = .{ .palette = Palette.init(.dark, true, false), .snapshot = true };
    view.draw(window(&screen), &m);
    // PSS card starts at x=33, inner border +1 -> 34, chart x_off=6 -> col 40, marker row y=2+1=3.
    const marker = screen.buf[3 * 110 + 40].char.grapheme;
    try t.expectEqualStrings("1", marker);
}

test "multi-peak interval uses the capture profile sample rate" {
    const t = std.testing;
    var e: @import("telemetry.zig").Evidence = .{
        .profile = nr.Profile.fr1_30khz_case_c,
        .sample_count = 320_000,
        .trace = .{ .windows = detector.windowCount(320_000) },
        .count = 2,
        .max_score = 1,
    };
    e.peaks[0] = .{
        .sample_index = 4096,
        .coarse_cfo_hz = 0,
        .cfo_hz = 0,
        .n_id_2 = 1,
        .score = 1,
        .competing_nid2 = 0,
        .competing_nid2_score = 0.001,
        .n_id_1 = 42,
        .pci = 127,
        .sss_score = 1,
        .competing_nid1 = 0,
        .competing_nid1_score = 0.01,
        .status = .candidate_pci,
    };
    e.peaks[1] = e.peaks[0];
    e.peaks[1].sample_index = 311_296;

    var screen = try vaxis.Screen.init(t.allocator, .{ .cols = 110, .rows = 32, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(t.allocator);
    var view: View = .{ .palette = Palette.init(.dark, true, false), .snapshot = true };
    var m: Model = .{ .evidence = e, .tick = 48 };
    view.draw(window(&screen), &m);
    try t.expect(contains(&screen, "15.36 MS/s"));
    try t.expect(contains(&screen, "20.00 ms"));
    try t.expect(!contains(&screen, "40.00 ms"));
}
