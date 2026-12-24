const std = @import("std");
const Io = std.Io;
const truffe = @import("root.zig");
const manifest = truffe.manifest;
const Allocator = std.mem.Allocator;

pub const max_json_bytes: usize = 64 * 1024;

pub fn readJson(comptime T: type, arena: Allocator, io: Io, path: []const u8) !T {
    const stat = try Io.Dir.cwd().statFile(io, path, .{});
    if (stat.kind != .file) return error.NotRegularFile;
    if (stat.size > max_json_bytes) return error.StreamTooLong;

    // Limit is exclusive in Zig's reader, so allow one extra byte to make 64 KiB inclusive.
    const bytes = try Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(max_json_bytes + 1));
    return std.json.parseFromSliceLeaky(T, arena, bytes, .{ .ignore_unknown_fields = false });
}

const CaptureFile = struct { file: Io.File, count: usize, profile: truffe.Profile };

pub fn openCapture(arena: Allocator, io: Io, path: []const u8) !CaptureFile {
    const capture = try readJson(manifest.CaptureManifest, arena, io, path);
    const profile = try capture.validatedProfile();
    const dir = try Io.Dir.cwd().openDir(io, Io.Dir.path.dirname(path) orelse ".", .{});
    defer dir.close(io);

    // Reject FIFOs, symlinks and non-regular files before openFile can block.
    const stat = try dir.statFile(io, capture.iq_file, .{ .follow_symlinks = false });
    if (stat.kind != .file) return error.NotRegularFile;

    const file = try dir.openFile(io, capture.iq_file, .{ .follow_symlinks = false });
    errdefer file.close(io);
    if ((try file.stat(io)).kind != .file) return error.NotRegularFile;

    const count = try truffe.iq.sampleCount(try file.length(io));
    if (count != capture.sample_count) return error.SampleCountMismatch;
    return .{ .file = file, .count = count, .profile = profile };
}

pub fn loadSamples(arena: Allocator, io: Io, path: []const u8) ![]const truffe.Complex {
    return (try loadCapture(arena, io, path)).samples;
}

pub const Capture = struct { profile: truffe.Profile, samples: []const truffe.Complex };

pub fn loadCapture(arena: Allocator, io: Io, path: []const u8) !Capture {
    const capture = try openCapture(arena, io, path);
    defer capture.file.close(io);
    const samples = try arena.alloc(truffe.Complex, capture.count);
    try truffe.iq.readSamples(capture.file, io, 0, samples);
    return .{ .profile = capture.profile, .samples = samples };
}

pub fn loadTruth(arena: Allocator, io: Io, path: []const u8) !manifest.TruthManifest {
    return readJson(manifest.TruthManifest, arena, io, path);
}
