const std = @import("std");
const vaxis = @import("vaxis");
const Palette = @import("palette.zig");
const Model = @import("model.zig");
const Trace = @import("telemetry.zig").Trace;
const detector = @import("truffe").pss_detector;

pub const cols = 26;
pub const rows = 10;
pub const Scene = enum { scanning, pss_lock, cfo_refine, pci_locked, pss_only, ambiguous, no_signal };

pub fn scene(m: *const Model) Scene {
    return switch (m.stage()) {
        .scanning => .scanning,
        .pss_lock, .sss => .pss_lock,
        .coarse, .fine => .cfo_refine,
        .decision => if (m.evidence.best()) |c| switch (c.status) {
            .candidate_pci => .pci_locked,
            .pss_only, .incomplete_window => .pss_only,
            .ambiguous_pss, .ambiguous_sss => .ambiguous,
        } else .no_signal,
    };
}

const stamp = [_]*const [32:0]u8{
    "........................kkkk....",
    "..........kkkkk........kkkkk....",
    ".........kkkttttk......kttttk...",
    ".........kktrrttpppppppttrrtk...",
    "...........trrppppppppppptrtk...",
    "...........ttppppppppppppptt....",
    ".......tttttpppppppppppppppp....",
    ".....ttttttpppppppppppppppppp...",
    "..pppttttttpppppppkkppppppkkp...",
    ".p..pttttttpppppppkkppppppkkp...",
    "..pptttttttipprrppppprrrrrrrrr..",
    "...ttttttttiippppppprrrrrrrrrrr.",
    "...ttttttttiiiippppprrkkrrrkkrr.",
    "...ttttttpppiiiiiippprrrrrrrrr..",
    "....tttppppppiiijjiijjiirrrrr...",
    "....ttttppppppiiijjjjii.........",
    ".....ttttpppppppiiiiiip.........",
    ".....tttt....ttttii.ppp.........",
    ".....kkkk....kkkk...kkk.........",
    "................................",
};

const Ink = enum {
    empty,
    tan,
    pig_pink,
    snout,
    indigo_scarf,
    ear_ink,
    jade_pin,
    grid,
    ruler,
    corr,
    peak,
    text,

    fn color(self: Ink, p: *const Palette) vaxis.Color {
        return switch (self) {
            .empty => p.paper,
            inline else => |k| @field(p, @tagName(k)),
        };
    }
};

const Grid = struct {
    pixels: [rows * 2][cols * 2]Ink = @splat(@splat(.empty)),

    fn pose(self: *Grid, state: Scene, tick: u64, motion: bool) void {
        const t = if (motion) tick else 0;
        const breath = t % 30 >= 15;
        const blink = t % 43 >= 41 or (state == .pci_locked and t % 30 == 17);
        const sniff = state == .scanning and t % 5 >= 3;
        const tilt = state == .cfo_refine and t % 6 >= 3;

        for (stamp, 0..) |line, y| {
            for (line, 0..) |ch, x| {
                var ink: Ink = switch (ch) {
                    '.' => continue,
                    't' => .tan,
                    'p' => .pig_pink,
                    'k' => .ear_ink,
                    'r' => .snout,
                    'i' => .indigo_scarf,
                    'j' => .jade_pin,
                    else => unreachable,
                };
                var px = x;
                var py = y;
                if (y < 6) {
                    if (x < 17 and (state == .pss_lock or state == .pss_only)) py -|= 1;
                    if (state == .ambiguous and y < 4) px = if (x < 17) x - 1 else x + 1;
                    if (state == .no_signal) py += 1;
                }
                if (y < 16 and (breath or (x >= 17 and state == .no_signal))) py += 1;
                if (tilt and x >= 23) py += 1;
                if (sniff and y >= 10 and y <= 14 and x >= 21) px += 1;
                if (y == 8 or y == 9) {
                    if (ink == .ear_ink) {
                        if (blink and y == 8) ink = .pig_pink;
                        if (state == .pss_lock or (state == .ambiguous and t % 8 < 4)) px += 1;
                    }
                }
                if (state == .pci_locked) {
                    if (ink == .indigo_scarf and x < 13) py -= 1;
                    if (ink == .jade_pin and x == 17 and t % 12 < 3) ink = .text;
                }
                self.pixels[py][px] = ink;
            }
        }
    }

    fn graph(self: *Grid, trace: *const Trace, visible: usize) void {
        for (0..16) |x| {
            const px = x + 36;
            for (1..17) |y| {
                if (x % 4 == 0 or y % 4 == 0) self.pixels[y][px] = .grid;
            }
            self.pixels[17][px] = .ruler;
            if (x % 2 == 0) self.pixels[18][px] = .ruler;
            if (x % 4 == 0) self.pixels[19][px] = .ruler;
            const start = x * Trace.count / 16;
            if (start >= visible) continue;
            const value = std.mem.max(f64, trace.scores[start..@min(visible, start + Trace.count / 16)]);
            const height: usize = @intFromFloat(@ceil(value * 16));
            for (17 - height..17) |y| self.pixels[y][px] = if (value >= detector.min_score) .peak else .corr;
        }
    }

    fn draw(self: *const Grid, win: vaxis.Window, p: *const Palette) void {
        const glyphs = [_][]const u8{ " ", "▘", "▝", "▀", "▖", "▌", "▞", "▛", "▗", "▚", "▐", "▜", "▄", "▙", "▟", "█" };
        for (0..rows) |y| {
            for (0..cols) |x| {
                const parts = self.pixels[2 * y][2 * x ..][0..2].* ++ self.pixels[2 * y + 1][2 * x ..][0..2].*;
                var fg: Ink = .empty;
                var bg: Ink = .empty;
                for (parts) |ink| {
                    if (@backingInt(ink) > @backingInt(fg)) fg = ink;
                }
                if (fg == .empty) continue;
                var mask: u4 = 0;
                for (parts, 0..) |ink, bit| {
                    if (ink == fg) mask |= @as(u4, 1) << @intCast(bit) else if (@backingInt(ink) > @backingInt(bg)) bg = ink;
                }
                const glyph = if (p.paper == .default and mask == 15) switch (fg) {
                    .pig_pink => "░",
                    .tan, .snout => "▒",
                    .indigo_scarf => "▓",
                    else => "█",
                } else glyphs[mask];
                win.writeCell(@intCast(x), @intCast(y), .{
                    .char = .{ .grapheme = glyph },
                    .style = .{ .fg = fg.color(p), .bg = bg.color(p) },
                });
            }
        }
    }
};

pub fn draw(win: vaxis.Window, p: *const Palette, m: *const Model) void {
    var grid: Grid = .{};
    grid.pose(scene(m), m.tick, m.motion);
    grid.graph(&m.evidence.trace, m.visibleBuckets());
    grid.draw(win, p);
}

test "all scenes move with playback and hold a stable pose without motion" {
    for (std.enums.values(Scene)) |state| {
        var first: Grid = .{};
        first.pose(state, 0, true);
        var changed = false;
        for (1..86) |tick| {
            var next: Grid = .{};
            next.pose(state, tick, true);
            if (!std.meta.eql(first, next)) changed = true;
            var frozen: Grid = .{};
            frozen.pose(state, tick, false);
            try std.testing.expectEqualDeep(first, frozen);
        }
        try std.testing.expect(changed);
    }
}
