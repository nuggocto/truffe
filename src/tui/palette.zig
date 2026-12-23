const std = @import("std");
const Color = @import("vaxis").Color;
const Palette = @This();

pub const Scheme = Color.Scheme;
pub const Preference = enum { auto, dark, light };

paper: Color = .default,
text: Color = .default,
grid: Color = .default,
border: Color = .default,
ruler: Color = .default,
corr: Color = .default,
peak: Color = .default,
warn: Color = .default,
danger: Color = .default,
pig_pink: Color = .default,
tan: Color = .default,
snout: Color = .default,
ear_ink: Color = .default,
indigo_scarf: Color = .default,
jade_pin: Color = .default,
pill_fg: Color = .default,

pub fn init(scheme: Scheme, rgb: bool, mono: bool) Palette {
    if (mono) return .{};
    return switch (scheme) {
        .dark => if (rgb) comptime build(true, true) else comptime build(true, false),
        .light => if (rgb) comptime build(false, true) else comptime build(false, false),
    };
}

fn build(comptime dark: bool, comptime rgb: bool) Palette {
    return .{
        .paper = color(if (dark) 0x181616 else 0xfaf4ed, rgb),
        .text = color(if (dark) 0xc5c9c5 else 0x575279, rgb),
        .grid = color(if (dark) 0x393836 else 0xdfdad9, rgb),
        .border = color(if (dark) 0x625e5a else 0xb9adb7, rgb),
        .ruler = color(if (dark) 0xc4b28a else 0xa35420, rgb),
        .corr = color(if (dark) 0x8ba4b0 else 0x907aa9, rgb),
        .peak = color(if (dark) 0xa5dfc2 else 0x286983, rgb),
        .warn = color(if (dark) 0xc4b28a else 0xa35420, rgb),
        .danger = color(if (dark) 0xc4746e else 0xb4637a, rgb),
        .pig_pink = color(if (dark) 0xf5b5ad else 0xeeaa9f, rgb),
        .tan = color(if (dark) 0xca9775 else 0xc98e69, rgb),
        .snout = color(if (dark) 0xd77982 else 0xd7827e, rgb),
        .ear_ink = color(if (dark) 0x432e36 else 0x4b3443, rgb),
        .indigo_scarf = color(if (dark) 0x575397 else 0x494980, rgb),
        .jade_pin = color(0xb6e4cc, rgb),
        .pill_fg = color(if (dark) 0x0d0c0c else 0xfffaf3, rgb),
    };
}

pub fn noColor(value: ?[]const u8) bool {
    return if (value) |s| s.len != 0 else false;
}

pub fn label(scheme: Scheme) []const u8 {
    return switch (scheme) {
        .dark => "dragon",
        .light => "dawn",
    };
}

pub fn isTruecolor(colorterm: ?[]const u8) bool {
    const term = colorterm orelse return false;
    return std.ascii.eqlIgnoreCase(term, "truecolor") or std.ascii.eqlIgnoreCase(term, "24bit");
}

pub fn schemeFromEnv(colorfgbg: ?[]const u8) Scheme {
    const raw = colorfgbg orelse return .dark;
    const sep = std.mem.findScalarLast(u8, raw, ';');
    const bg_field = if (sep) |index| raw[index + 1 ..] else raw;
    const bg = std.fmt.parseUnsigned(u8, bg_field, 10) catch return .dark;
    return if (bg == 7 or (bg >= 9 and bg <= 15)) .light else .dark;
}

pub fn schemeFromRgb(rgb: [3]u8) Scheme {
    const luma: u32 = @as(u32, rgb[0]) * 299 + @as(u32, rgb[1]) * 587 + @as(u32, rgb[2]) * 114;
    return if (luma >= 128_000) .light else .dark;
}

pub fn parsePreference(raw: []const u8) !Preference {
    if (std.mem.eql(u8, raw, "auto")) return .auto;
    if (std.mem.eql(u8, raw, "dark")) return .dark;
    if (std.mem.eql(u8, raw, "light")) return .light;
    return error.InvalidTheme;
}

fn color(comptime hex: u24, comptime rgb: bool) Color {
    @setEvalBranchQuota(100_000);
    const target = Color.rgbFromUint(hex);
    if (rgb) return target;

    var nearest: u8 = 16;
    var best: i32 = std.math.maxInt(i32);
    for (16..256) |i| {
        const candidate = indexedRgb(@intCast(i));

        var distance: i32 = 0;
        for (target.rgb, candidate) |a, b| {
            const delta = @as(i32, a) - b;
            distance += delta * delta;
        }
        if (distance < best) {
            nearest = @intCast(i);
            best = distance;
        }
    }
    return .{ .index = nearest };
}

test "detects dark and light terminal schemes from COLORFGBG and background RGB" {
    const testing = std.testing;
    try testing.expectEqual(.dark, schemeFromEnv(null));
    try testing.expectEqual(.dark, schemeFromEnv("15;0"));
    try testing.expectEqual(.dark, schemeFromEnv("15;default;0"));
    try testing.expectEqual(.dark, schemeFromEnv("15;8"));
    try testing.expectEqual(.light, schemeFromEnv("0;15"));
    try testing.expectEqual(.light, schemeFromEnv("0;default;7"));
    try testing.expectEqual(.dark, schemeFromEnv("bad"));

    try testing.expectEqual(.dark, schemeFromRgb(.{ 0x18, 0x16, 0x16 }));
    try testing.expectEqual(.light, schemeFromRgb(.{ 0xfa, 0xf4, 0xed }));

    try testing.expect(noColor("1"));
    try testing.expect(!noColor(""));
    try testing.expectEqual(.auto, try parsePreference("auto"));
    try testing.expectError(error.InvalidTheme, parsePreference("other"));
}

pub fn indexedRgb(index: u8) [3]u8 {
    const ansi = [_]u24{ 0x000000, 0x800000, 0x008000, 0x808000, 0x000080, 0x800080, 0x008080, 0xc0c0c0, 0x808080, 0xff0000, 0x00ff00, 0xffff00, 0x0000ff, 0xff00ff, 0x00ffff, 0xffffff };
    if (index < 16) return Color.rgbFromUint(ansi[index]).rgb;
    if (index >= 232) return @splat(8 + 10 * (index - 232));
    const cube = [_]u8{ 0, 95, 135, 175, 215, 255 };
    const n = index - 16;
    return .{ cube[n / 36], cube[n / 6 % 6], cube[n % 6] };
}
