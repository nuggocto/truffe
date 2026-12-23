const std = @import("std");
const vaxis = @import("vaxis");
const Writer = std.Io.Writer;

fn escape(w: *Writer, grapheme: []const u8) !void {
    for (grapheme) |c| switch (c) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '"' => try w.writeAll("&quot;"),
        '\'' => try w.writeAll("&#39;"),
        else => try w.writeByte(c),
    };
}

fn color(w: *Writer, property: []const u8, value: vaxis.Color) !void {
    const rgb = switch (value) {
        .default => return,
        .rgb => |rgb| rgb,
        .index => |i| @import("palette.zig").indexedRgb(i),
    };
    try w.print("{s}:#{x:0>2}{x:0>2}{x:0>2};", .{ property, rgb[0], rgb[1], rgb[2] });
}

pub fn write(w: *Writer, screen: *const vaxis.Screen) !void {
    try w.writeAll(
        \\<!doctype html>
        \\<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        \\<title>Truffe · Rabasse's Bench</title><style>
        \\*{box-sizing:border-box}
        \\body{margin:0;padding:16px;display:flex;justify-content:center;background:#252326;color:#c5c9c5}
        \\main{border-radius:10px;overflow:hidden;box-shadow:0 16px 48px #0006;background:#181616}
        \\header{background:#302d2b;color:#c5c9c5;padding:9px 14px;font:12px/1 system-ui,sans-serif;letter-spacing:.06em;display:flex;align-items:center;gap:10px}
        \\header b{color:#f5b5ad;letter-spacing:.35em}
        \\.term{padding:10px 12px;font:13px/1 "JetBrains Mono","DejaVu Sans Mono","Liberation Mono",monospace;font-variant-ligatures:none}
        \\.row{display:flex;height:15px}
        \\.c{display:inline-flex;align-items:center;justify-content:center;width:8px;height:15px;flex:0 0 8px;overflow:hidden;white-space:pre}
        \\.w2{width:16px;flex:0 0 16px}
        \\.b{font-weight:700}
        \\.d{opacity:.65}
        \\</style></head><body><main><header><b>●●●</b><span>truffe-tui · offline NR receiver</span></header><div class="term" style="
    );
    if (screen.buf.len > 0) try color(w, "background", screen.buf[0].style.bg);
    try w.writeAll("\">");
    for (0..screen.height) |y| {
        try w.writeAll("<div class=\"row\">");
        var x: usize = 0;
        while (x < screen.width) {
            const cell = screen.buf[y * screen.width + x];
            const width = @max(1, cell.char.width);
            try w.writeAll("<span class=\"c");
            if (width > 1) try w.writeAll(" w2");
            if (cell.style.bold) try w.writeAll(" b");
            if (cell.style.dim) try w.writeAll(" d");
            try w.writeAll("\" style=\"");
            try color(w, "color", cell.style.fg);
            try color(w, "background", cell.style.bg);
            try w.writeAll("\">");
            try escape(w, cell.char.grapheme);
            try w.writeAll("</span>");
            x += width;
        }
        try w.writeAll("</div>");
    }
    try w.writeAll("</div></main></body></html>\n");
}

test "HTML preserves graphemes and escapes markup in cells" {
    var cells = [_]vaxis.Cell{.{ .char = .{ .grapheme = "<&>\"'▝" } }};
    var buf: [2048]u8 = undefined;
    var w = Writer.fixed(&buf);
    try write(&w, &.{ .buf = &cells, .width = 1, .height = 1 });
    try std.testing.expect(std.mem.find(u8, w.buffered(), "&lt;&amp;&gt;&quot;&#39;▝") != null);
}
