const std = @import("std");
const Io = std.Io;
const truffe = @import("truffe");

const Command = enum {
    generate,
    detect,
    inspect,
    compare,
    help,
    version,

    fn parse(arg: []const u8) ?Command {
        if (std.mem.eql(u8, arg, "generate")) return .generate;
        if (std.mem.eql(u8, arg, "detect")) return .detect;
        if (std.mem.eql(u8, arg, "inspect")) return .inspect;
        if (std.mem.eql(u8, arg, "compare")) return .compare;
        if (std.mem.eql(u8, arg, "help") or std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            return .help;
        }
        if (std.mem.eql(u8, arg, "-V") or std.mem.eql(u8, arg, "--version")) {
            return .version;
        }
        return null;
    }
};

const usage_text =
    \\Usage: truffe <command> [options]
    \\
    \\Offline 5G NR synchronization-signal receiver.
    \\
    \\Commands:
    \\  generate   Generate synthetic I/Q captures and evaluator truth manifests
    \\  detect     Search an I/Q capture for PSS/SSS and candidate PCIs
    \\  inspect    Inspect a capture manifest and signal statistics
    \\  compare    Evaluate detector output against ground-truth manifests
    \\
    \\Options:
    \\  -h, --help      Show this help message
    \\  -V, --version   Show version and pinned 3GPP edition
    \\
;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const io = init.io;

    var stdout_buf: [1024]u8 = undefined;
    var stdout_file_writer: Io.File.Writer = .init(.stdout(), io, &stdout_buf);
    const stdout = &stdout_file_writer.interface;

    var stderr_buf: [1024]u8 = undefined;
    var stderr_file_writer: Io.File.Writer = .init(.stderr(), io, &stderr_buf);
    const stderr = &stderr_file_writer.interface;

    if (args.len < 2) {
        try stdout.writeAll(usage_text);
        try stdout.flush();
        return 0;
    }

    const command = Command.parse(args[1]) orelse {
        try stderr.print("truffe: unknown command '{s}'\n\n{s}", .{ args[1], usage_text });
        try stderr.flush();
        return 2;
    };

    switch (command) {
        .help => {
            try stdout.writeAll(usage_text);
            try stdout.flush();
            return 0;
        },
        .version => {
            try stdout.print("truffe {s} ({s})\n", .{ truffe.version, truffe.spec_edition });
            try stdout.flush();
            return 0;
        },
        .generate, .detect, .inspect, .compare => {
            try stderr.print("truffe: '{s}' is not implemented yet\n", .{args[1]});
            try stderr.flush();
            return 1;
        },
    }
}

test "Command.parse recognizes planned CLI commands and flags" {
    try std.testing.expectEqual(@as(?Command, .generate), Command.parse("generate"));
    try std.testing.expectEqual(@as(?Command, .detect), Command.parse("detect"));
    try std.testing.expectEqual(@as(?Command, .inspect), Command.parse("inspect"));
    try std.testing.expectEqual(@as(?Command, .compare), Command.parse("compare"));
    try std.testing.expectEqual(@as(?Command, .help), Command.parse("--help"));
    try std.testing.expectEqual(@as(?Command, .version), Command.parse("--version"));
    try std.testing.expectEqual(@as(?Command, null), Command.parse("unknown"));
}
