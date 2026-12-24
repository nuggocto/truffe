const std = @import("std");
const builtin = @import("builtin");
const vaxis = @import("vaxis");
const nr = @import("truffe");
const Palette = @import("palette.zig");
const Scenario = @import("scenarios.zig").Scenario;
const Receiver = @import("telemetry.zig").Receiver;
const Model = @import("model.zig");
const View = @import("view.zig");
const html = @import("html.zig");
const eql = std.mem.eql;

pub const std_options: std.Options = .{ .log_level = .warn };

const help =
    \\Usage: truffe-tui -V | --version
    \\Usage: truffe-tui [--scenario 1..6 | --capture PATH [--truth PATH]]
    \\                  [--theme auto|dark|light] [--no-motion]
    \\                  [--once | --snapshot-html PATH [--tick N] [--cols W] [--rows H]]
    \\
    \\  1  Clean SSB         2  +3750 Hz CFO     3  -4 dB AWGN
    \\  4  20 ms repetition  5  Colliding cells  6  Noise only
    \\
    \\Linux controls: 1–6 or arrows select a capture, Space pauses, Enter skips,
    \\r replays, g reveals truth, m toggles motion, t switches theme, q quits.
    \\--once prints a report. --snapshot-html writes a new file at 110 × 32 by default.
    \\
;

const Options = struct {
    scenario: ?Scenario = null,
    capture: ?[]const u8 = null,
    truth: ?[]const u8 = null,
    theme: Palette.Preference = .auto,
    motion: bool = true,
    once: bool = false,
    snapshot: ?[]const u8 = null,
    tick: ?u64 = null,
    cols: u16 = 110,
    rows: u16 = 32,

    fn parse(args: []const []const u8) !Options {
        var o: Options = .{};
        var frame_options = false;
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const arg = args[i];
            if (eql(u8, arg, "--once")) {
                o.once = true;
                continue;
            }
            if (eql(u8, arg, "--no-motion")) {
                o.motion = false;
                continue;
            }
            i += 1;
            if (i == args.len or std.mem.startsWith(u8, args[i], "--")) return error.MissingOptionValue;
            const value = args[i];
            if (eql(u8, arg, "--scenario")) {
                const n = try std.fmt.parseUnsigned(u8, value, 10);
                if (n < 1 or n > 6) return error.InvalidScenario;
                o.scenario = @fromBackingInt(n);
            } else if (eql(u8, arg, "--capture")) {
                o.capture = value;
            } else if (eql(u8, arg, "--truth")) {
                o.truth = value;
            } else if (eql(u8, arg, "--theme")) {
                o.theme = try Palette.parsePreference(value);
            } else if (eql(u8, arg, "--snapshot-html")) {
                o.snapshot = value;
            } else {
                frame_options = true;
                if (eql(u8, arg, "--tick")) {
                    o.tick = try std.fmt.parseUnsigned(u64, value, 10);
                } else if (eql(u8, arg, "--cols")) {
                    o.cols = try std.fmt.parseUnsigned(u16, value, 10);
                } else if (eql(u8, arg, "--rows")) {
                    o.rows = try std.fmt.parseUnsigned(u16, value, 10);
                } else return error.UnknownOption;
            }
        }
        if (o.scenario != null and o.capture != null) return error.ConflictingInputs;
        if (o.truth != null and o.capture == null) return error.TruthRequiresCapture;
        if (o.once and o.snapshot != null) return error.ConflictingOutputs;
        if (frame_options and o.snapshot == null) return error.SnapshotRequired;
        if (@as(usize, o.cols) * o.rows > 1_000_000) return error.SnapshotTooLarge;
        if (o.capture == null and o.scenario == null) o.scenario = .clean;
        return o;
    }
};

fn writeSnapshot(dir: std.Io.Dir, io: std.Io, path: []const u8, screen: *const vaxis.Screen) !void {
    // Exclusive creation prevents overwriting an input capture, manifest, or symlink target.
    const file = try dir.createFile(io, path, .{ .exclusive = true });
    errdefer dir.deleteFile(io, path) catch {};
    defer file.close(io);
    var buf: [16384]u8 = undefined;
    var writer = file.writer(io, &buf);
    try html.write(&writer.interface, screen);
    try writer.interface.flush();
}

fn run(init: std.process.Init, o: Options, stdout: *std.Io.Writer) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const rx = try Receiver.create(arena);
    var m: Model = .{
        .scenario = o.scenario,
        .evidence = if (o.scenario) |s| try rx.scenario(io, s) else rx.searchCapture(io, try nr.capture_io.loadCapture(arena, io, o.capture.?)),
        .motion = o.motion,
        .scheme = switch (o.theme) {
            .auto => Palette.schemeFromEnv(init.environ_map.get("COLORFGBG")),
            .dark => .dark,
            .light => .light,
        },
    };
    if (o.truth) |path| try m.evidence.compare(try nr.capture_io.loadTruth(arena, io, path));
    if (o.once) return m.report(stdout);
    if (o.snapshot) |path| {
        m.tick = o.tick orelse m.end();
        var screen = try vaxis.Screen.init(arena, .{ .cols = o.cols, .rows = o.rows, .x_pixel = 0, .y_pixel = 0 });
        var view: View = .{ .palette = Palette.init(m.scheme, true, false), .snapshot = true };
        view.draw(View.window(&screen), &m);
        return writeSnapshot(std.Io.Dir.cwd(), io, path, &screen);
    }
    if (builtin.os.tag == .linux) return @import("terminal.zig").run(init, rx, &m, o.theme == .auto);
    return error.UnsupportedPlatform;
}

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const rest = args[@min(1, args.len)..];
    var buf: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buf);
    if (rest.len == 1 and (eql(u8, rest[0], "-V") or eql(u8, rest[0], "--version"))) {
        try stdout.interface.print("truffe-tui {s} ({s})\n", .{ nr.version, nr.spec_edition });
        try stdout.interface.flush();
        return 0;
    }
    for (rest) |arg| {
        if (eql(u8, arg, "-h") or eql(u8, arg, "--help")) {
            try stdout.interface.writeAll(help);
            try stdout.interface.flush();
            return 0;
        }
    }
    const o = Options.parse(rest) catch |err| {
        std.debug.print("truffe-tui: {s}. See --help\n", .{@errorName(err)});
        return 2;
    };
    run(init, o, &stdout.interface) catch |err| {
        std.debug.print("truffe-tui: {s}\n", .{@errorName(err)});
        return 1;
    };
    try stdout.interface.flush();
    return 0;
}

test "options keep file truth separate from scenarios and snapshots separate from reports" {
    const t = std.testing;
    try t.expectError(error.InvalidScenario, Options.parse(&.{ "--scenario", "7" }));
    try t.expectError(error.TruthRequiresCapture, Options.parse(&.{ "--truth", "a" }));
    try t.expectError(error.ConflictingInputs, Options.parse(&.{ "--scenario", "3", "--capture", "a" }));
    try t.expectError(error.ConflictingOutputs, Options.parse(&.{ "--once", "--snapshot-html", "b" }));
    try t.expectError(error.SnapshotRequired, Options.parse(&.{ "--tick", "4" }));
    try t.expectError(error.InvalidScenario, Options.parse(&.{ "--scenario", "7", "--version" }));
    try t.expectError(error.MissingOptionValue, Options.parse(&.{ "--capture", "--version", "--once" }));
    try t.expectEqualStrings("-V", (try Options.parse(&.{ "--snapshot-html", "-V" })).snapshot.?);
    try t.expectEqual(.noise, (try Options.parse(&.{ "--scenario", "6", "--once" })).scenario.?);
}

test "snapshot export refuses to overwrite existing files or symlink targets" {
    const t = std.testing;
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const io = t.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "keep.cf32", .data = "original" });
    var screen = try vaxis.Screen.init(t.allocator, .{ .cols = 1, .rows = 1, .x_pixel = 0, .y_pixel = 0 });
    defer screen.deinit(t.allocator);

    try t.expectError(error.PathAlreadyExists, writeSnapshot(tmp.dir, io, "keep.cf32", &screen));
    if (builtin.os.tag != .windows) {
        try tmp.dir.symLink(io, "keep.cf32", "link.html", .{});
        try t.expectError(error.PathAlreadyExists, writeSnapshot(tmp.dir, io, "link.html", &screen));
    }
    const intact = try tmp.dir.readFileAlloc(io, "keep.cf32", t.allocator, .limited(64));
    defer t.allocator.free(intact);
    try t.expectEqualStrings("original", intact);

    try writeSnapshot(tmp.dir, io, "fresh.html", &screen);
    try t.expectError(error.PathAlreadyExists, writeSnapshot(tmp.dir, io, "fresh.html", &screen));
}

test {
    _ = View;
    _ = Model;
    _ = html;
    _ = Receiver;
}
