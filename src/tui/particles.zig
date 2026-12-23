const std = @import("std");

const Point = struct { x: u16, y: u16, glyph: []const u8 };
pub const Field = struct {
    points: [18]Point = undefined,
    count: usize = 0,

    pub fn sample(width: u16, height: u16, tick: u64, active: bool) Field {
        var field: Field = .{};
        if (!active or width == 0 or height == 0) return field;
        const glyphs = [_][]const u8{ "·", "˖", "°", "∿" };
        field.count = @min(field.points.len, @as(usize, width) * height / 52);
        for (field.points[0..field.count], 0..) |*point, i| {
            const age = tick / (3 + i % 4);
            point.* = .{
                .x = @intCast((i * 13 + age / 3) % width),
                .y = @intCast(height - 1 - (i * 7 + age) % height),
                .glyph = glyphs[i % glyphs.len],
            };
        }
        return field;
    }
};

test "ambient specks stay on the bench and stop with motion" {
    for (0..100) |tick| {
        const f = Field.sample(72, 20, tick, true);
        try std.testing.expect(f.count > 0 and f.count <= 18);
        for (f.points[0..f.count]) |point| try std.testing.expect(point.x < 72 and point.y < 20);
    }
    try std.testing.expectEqual(0, Field.sample(0, 0, 0, true).count);
    try std.testing.expectEqual(0, Field.sample(72, 20, 42, false).count);
}
