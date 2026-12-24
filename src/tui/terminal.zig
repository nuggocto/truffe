//! Linux only. POSIX Tty.init and Loop.start would each start a background task.
const std = @import("std");
const posix = std.posix;
const linux = std.os.linux;
const vaxis = @import("vaxis");
const Palette = @import("palette.zig");
const View = @import("view.zig");
const Model = @import("model.zig");
const Receiver = @import("telemetry.zig").Receiver;

fn now(io: std.Io) i64 {
    return std.Io.Clock.awake.now(io).toMilliseconds();
}

pub fn run(init: std.process.Init, rx: *Receiver, m: *Model, auto: bool) !void {
    const io = init.io;

    var mask = posix.sigemptyset();
    for ([_]posix.SIG{ .WINCH, .INT, .TERM }) |sig| posix.sigaddset(&mask, sig);
    var previous: posix.sigset_t = undefined;
    posix.sigprocmask(posix.SIG.BLOCK, &mask, &previous);
    defer posix.sigprocmask(posix.SIG.SETMASK, &previous, null);

    const signals = try posix.signalfd(-1, &mask, linux.SFD.CLOEXEC);
    defer _ = linux.close(signals);

    const file = try std.Io.Dir.openFileAbsolute(io, "/dev/tty", .{ .mode = .read_write });
    defer file.close(io);
    const original = try vaxis.Tty.makeRaw(file.handle);
    defer posix.tcsetattr(file.handle, .FLUSH, original) catch |err| std.log.err("Restoring terminal failed: {t}", .{err});

    var buf: [16384]u8 = undefined;
    var tty: vaxis.Tty = .{ .io = io, .fd = file, .termios = original, .tty_writer = file.writerStreaming(io, &buf) };
    const w = tty.writer();

    var vx = try vaxis.init(io, init.gpa, init.environ_map, .{});
    defer vx.deinit(init.gpa, w);
    try vx.enterAltScreen(w);
    try vx.resize(init.gpa, w, try tty.getWinsize());

    var parser: vaxis.Parser = .{};
    defer parser.deinit();

    const rgb = vx.caps.rgb or Palette.isTruecolor(init.environ_map.get("COLORTERM"));
    const mono = Palette.noColor(init.environ_map.get("NO_COLOR"));
    var query = auto and !mono;
    if (query) try vx.queryColor(w, .bg);
    const deadline = now(io) + 200;

    var fds = [_]posix.pollfd{
        .{ .fd = file.handle, .events = posix.POLL.IN, .revents = 0 },
        .{ .fd = signals, .events = posix.POLL.IN, .revents = 0 },
    };
    var input: [4096]u8 = undefined;
    var used: usize = 0;
    var esc_deadline: ?i64 = null;
    var next = now(io) + 100;

    while (true) {
        var view: View = .{ .palette = Palette.init(m.scheme, rgb, mono) };
        if (vx.screen.buf.len != 0) {
            view.draw(vx.window(), m);
            try vx.render(w);
        }

        const current = now(io);
        var wake: ?i64 = if (m.motion and !m.paused) next else null;
        if (esc_deadline) |esc| wake = if (wake) |t| @min(t, esc) else esc;
        const delay: i32 = if (wake) |t| @intCast(@max(0, t - current)) else -1;
        _ = try posix.poll(&fds, delay);

        if (fds[1].revents != 0) {
            var info: linux.signalfd_siginfo = undefined;
            if (try posix.read(signals, std.mem.asBytes(&info)) != @sizeOf(@TypeOf(info))) return error.ShortSignal;
            if (info.signo != @backingInt(posix.SIG.WINCH)) return;
            try vx.resize(init.gpa, w, try tty.getWinsize());
        }

        if (fds[0].revents != 0) {
            if (fds[0].revents & posix.POLL.IN == 0) return;
            const n = try posix.read(file.handle, input[used..]);
            if (n == 0) return;
            used += n;

            // Honor Ctrl-C immediately even if an Escape byte arrived just before it.
            if (std.mem.findScalar(u8, input[0..used], 3) != null) return;

            var offset: usize = 0;
            while (offset < used) {
                if (input[offset] == 27 and used - offset == 1) break;
                const result = parser.parse(input[offset..used], null) catch {
                    offset += 1;
                    continue;
                };
                if (result.n == 0) break;
                offset += result.n;
                switch (result.event orelse continue) {
                    .key_press => |k| {
                        if (k.codepoint == 't') query = false;
                        switch (m.key(k)) {
                            .quit => return,
                            .none => {},
                            .select => |choice| {
                                m.evidence = try rx.scenario(io, choice);
                                m.scenario = choice;
                                m.replay();
                                next = now(io) + 100;
                            },
                        }
                    },
                    .color_report => |report| if (query and report.kind == .bg and now(io) <= deadline) {
                        m.scheme = Palette.schemeFromRgb(report.value);
                        query = false;
                    },
                    else => {},
                }
            }

            std.mem.copyForwards(u8, &input, input[offset..used]);
            used -= offset;
            if (used == input.len) used = 0;
            esc_deadline = if (used > 0) (esc_deadline orelse now(io) + 50) else null;
        }

        const time = now(io);
        if (esc_deadline) |esc| {
            if (time >= esc) {
                // Drop stalled incomplete escape sequences so subsequent keys stay responsive.
                if (std.mem.findScalar(u8, input[0..used], 3) != null) return;
                used = 0;
                esc_deadline = null;
            }
        }

        if (time >= next) {
            m.advance();
            next = time + 100;
        }
    }
}
