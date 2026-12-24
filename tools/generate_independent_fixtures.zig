//! Independent TS 38.211 reference. Sum carriers directly so FFT and bin mapping
//! mistakes in the receiver cannot cancel out in its fixtures.
const std = @import("std");
const Complex = std.math.Complex(f64);
const Signs = [127]i8;
const Grid = [4][240]Complex;

const source = "3GPP TS 38.211 Release 17 v17.11.0 sections 7.4.2.2 and 7.4.2.3. " ++
    "Cross-checked against OCUDU 4baf4260014636f2b4adcca7eb0657cd890c0bd6 " ++
    "(BSD-3-Clause-Open-MPI).";

// OCUDU unit amplitudes, first sign in bit 126, negative = 1.
const PSS_SIGNS = [_]u127{
    0x379CACC1B5D191024D3DC3F8EC52FAA1,
    0x0C881269EE1FC76297D50B79CACC1B5D,
    0x7E3B14BEA85BCE5660DAE8C881269EE1,
};
const SSS_SIGNS = [_]struct { pci: u16, bits: u127 }{
    .{ .pci = 0, .bits = 0x0010454C75018BFD216D79E7C5062277 },
    .{ .pci = 127, .bits = 0x7814E03B1DBC5142785334C8030CFD49 },
    .{ .pci = 1007, .bits = 0x5E4B7E2B51F2DD5A45AB41B7912F4420 },
};
// SHA-256 of the 4x240 SSB resource-element sign grid from OCUDU 4baf4260014636f2b4adcca7eb0657cd890c0bd6.
const SSB_GRID_SHA256 = [_]struct { pci: u16, hex: *const [64]u8 }{
    .{ .pci = 0, .hex = "c1c035e50af78e972dc4d8e5d549c13f4a196cbfdb3c8d4f625dad8d81547645" },
    .{ .pci = 127, .hex = "1920b4e5fab58bd6f5c0fbefb78e3f72f2087a868934d48fab875c85b4e2e63e" },
    .{ .pci = 502, .hex = "18c5804078f27dd7a15009cf3137df2c81997954cdb14f9ec1531adc9a1d0efa" },
    .{ .pci = 793, .hex = "c221dc6635bcc3bb510d9d69096aa73b9a7b1fb8f69b36cbba20d3362ceb35eb" },
    .{ .pci = 1007, .hex = "5317d819f4bf4de53e80580c1e3169f2e4de53f55544235aeddd8d9da8092e5f" },
};

fn sequence(seed: u7, tap: u3, shift: usize) Signs {
    var register = seed;
    var signs: Signs = undefined;
    for (0..127) |i| {
        signs[(i + 127 - shift) % 127] = if (register & 1 == 0) 1 else -1;
        const feedback = (register ^ (register >> tap)) & 1;
        register = (register >> 1) | (feedback << 6);
    }
    return signs;
}

fn secondary(pci: u16) Signs {
    const group = pci / 3;
    var signs = sequence(1, 4, 15 * (group / 112) + 5 * (pci % 3));
    const other = sequence(1, 1, group % 112);
    for (&signs, other) |*x, y| x.* *= y;
    return signs;
}

fn checkSigns(signs: Signs, expected: u127) !void {
    var bits: u127 = 0;
    for (signs) |sign| bits = (bits << 1) | @intFromBool(sign < 0);
    if (bits != expected) return error.ReferenceMismatch;
}

// TS 38.211 section 5.2.1, with explicit histories to check both shift registers.
fn qpsk(comptime count: usize, seed: u32) [count]Complex {
    var a: [1600 + 2 * count]u1 = @splat(0);
    var b: [a.len]u1 = undefined;
    a[0] = 1;
    for (0..31) |i| b[i] = @truncate(seed >> @intCast(i));
    for (31..a.len) |i| {
        a[i] = a[i - 28] ^ a[i - 31];
        b[i] = b[i - 28] ^ b[i - 29] ^ b[i - 30] ^ b[i - 31];
    }
    var symbols: [count]Complex = undefined;
    for (&symbols, 0..) |*x, i| {
        const j = 1600 + 2 * i;
        const level = @sqrt(0.5);
        x.* = .init(if (a[j] == b[j]) level else -level, if (a[j + 1] == b[j + 1]) level else -level);
    }
    return symbols;
}

fn mapPbch(grid: *Grid, pci: u16) !void {
    // First SSB, first half-frame, zero coded bits before scrambling.
    const v = pci % 4;
    const pilots = qpsk(144, ((@as(u32, pci) >> 2) + 1) << 11 | 64 | v);
    const data = qpsk(432, pci);
    var pilot: usize = 0;
    var bit_pair: usize = 0;
    for (grid[1..], 1..) |*row, l| {
        for (0..60) |m| {
            if (l == 2 and m >= 12 and m < 48) continue;
            for (row[4 * m ..][0..4], 0..) |*bin, offset| {
                if (offset == v) {
                    bin.* = pilots[pilot];
                    pilot += 1;
                } else {
                    bin.* = data[bit_pair];
                    bit_pair += 1;
                }
            }
        }
    }
    if (pilot != pilots.len or bit_pair != data.len) return error.IncompleteBlock;
}

const Capture = struct {
    name: []const u8,
    start: usize,
    count: usize,
    gain: Complex,
    nid2: u8,
    pci: ?u16 = null,
    full: bool = false,
    boost: bool = false,
    cfo_hz: f64 = 0,
    case_c: bool = false,

    fn rate(self: Capture) u32 {
        return if (self.case_c) 15_360_000 else 7_680_000;
    }
};

const captures = [_]Capture{
    .{ .name = "nid2_0_idx36", .start = 36, .count = 548, .gain = .init(0, -0.75), .nid2 = 0 },
    .{ .name = "nid2_1_idx4096", .start = 4096, .count = 8192, .gain = .init(0.5, 0.25), .nid2 = 1 },
    .{ .name = "nid2_2_idx719", .start = 719, .count = 1536, .gain = .init(-0.375, 0.625), .nid2 = 2 },
    .{ .name = "pci127_pss_sss_idx4096", .start = 4096, .count = 8192, .gain = .init(0.5, 0.25), .nid2 = 1, .pci = 127 },
    .{ .name = "pci127_ssb_idx4096", .start = 4096, .count = 8192, .gain = .init(0.5, 0.25), .nid2 = 1, .pci = 127, .full = true },
    .{ .name = "pci0_ssb_idx584", .start = 584, .count = 3072, .gain = .init(0, -0.75), .nid2 = 0, .pci = 0, .full = true, .boost = true },
    .{ .name = "pci502_ssb_idx400", .start = 400, .count = 3072, .gain = .init(0.6, -0.3), .nid2 = 1, .pci = 502, .full = true, .boost = true },
    .{ .name = "pci1007_ssb_idx1132", .start = 1132, .count = 4096, .gain = .init(-0.375, 0.625), .nid2 = 2, .pci = 1007, .full = true },
    .{ .name = "pci127_ssb_cfo_pos3750_idx4096", .start = 4096, .count = 8192, .gain = .init(0.5, 0.25), .nid2 = 1, .pci = 127, .full = true, .cfo_hz = 3750 },
    .{ .name = "pci502_ssb_cfo_neg7500_idx400", .start = 400, .count = 3072, .gain = .init(0.6, -0.3), .nid2 = 1, .pci = 502, .full = true, .boost = true, .cfo_hz = -7500 },
    .{ .name = "pci127_30khz_ssb_idx4096", .start = 4096, .count = 8192, .gain = .init(0.5, 0.25), .nid2 = 1, .pci = 127, .full = true, .case_c = true },
    .{ .name = "pci793_30khz_ssb_cfo_pos7500_idx4096", .start = 4096, .count = 8192, .gain = .init(0.5, 0.25), .nid2 = 1, .pci = 793, .full = true, .case_c = true, .cfo_hz = 7500 },
    .{ .name = "pci502_30khz_ssb_cfo_neg15000_idx400", .start = 400, .count = 4096, .gain = .init(0.6, -0.3), .nid2 = 1, .pci = 502, .full = true, .case_c = true, .boost = true, .cfo_hz = -15000 },
};

fn checkSsbGrid(grid: *const Grid, pci: u16) !void {
    const expected_hex = for (SSB_GRID_SHA256) |ref| {
        if (ref.pci == pci) break ref.hex;
    } else return error.MissingSsbReference;

    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    for (grid) |row| {
        for (row) |x| {
            const tag: u8 = if (x.re == 0 and x.im == 0)
                0
            else if (x.im == 0)
                if (x.re > 0) 1 else 2
            else
                3 + (@as(u8, @intFromBool(x.re < 0)) | (@as(u8, @intFromBool(x.im < 0)) << 1));
            hasher.update(&.{tag});
        }
    }
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    const actual_hex = std.fmt.bytesToHex(digest, .lower);
    if (!std.mem.eql(u8, &actual_hex, expected_hex)) return error.ReferenceMismatch;
}

fn waveform(c: Capture, primary: Signs, bytes: []u8) !void {
    var grid: Grid = @splat(@splat(.init(0, 0)));
    const beta: f64 = if (c.boost) @sqrt(2.0) else 1;
    for (primary, 56..) |sign, k| grid[0][k].re = beta * @as(f64, @floatFromInt(sign));

    if (c.pci) |pci| {
        if (pci % 3 != c.nid2) return error.InvalidPci;
        for (secondary(pci), 56..) |sign, k| grid[2][k].re = @floatFromInt(sign);
        if (c.full) {
            try mapPbch(&grid, pci);
            try checkSsbGrid(&grid, pci);
        }
    }

    var roots: [512]Complex = undefined;
    for (&roots, 0..) |*root, i| {
        const angle = 2 * std.math.pi * @as(f64, @floatFromInt(i)) / 512;
        root.* = .init(@cos(angle), @sin(angle));
    }

    @memset(bytes, 0);
    for (&grid, 0..) |*row, l| {
        if (!c.full and l != 0 and !(l == 2 and c.pci != null)) continue;
        const start = c.start + 548 * l;
        var symbol: [512]Complex = undefined;
        for (&symbol, 0..) |*x, t| {
            var sum: Complex = .init(0, 0);
            for (row, 0..) |d, k| {
                if (d.re == 0 and d.im == 0) continue;
                const frequency = @as(isize, @intCast(k)) - 120;
                const phase = @mod(frequency * @as(isize, @intCast(t)), 512);
                sum = sum.add(d.mul(roots[@intCast(phase)]));
            }
            x.* = sum.mul(c.gain);
        }
        // The prefix repeats the unrotated tail but has its own absolute sample phase.
        for (start - 36..start + 512) |i| {
            var value = symbol[(i + 512 - start) % 512];
            if (c.cfo_hz != 0) {
                const phase = 2 * std.math.pi * c.cfo_hz * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(c.rate()));
                value = value.mul(.init(@cos(phase), @sin(phase)));
            }
            const pair = bytes[i * 8 ..][0..8];
            const re: f32 = @floatCast(value.re / 512);
            const im: f32 = @floatCast(value.im / 512);
            std.mem.writeInt(u32, pair[0..4], @bitCast(re), .little);
            std.mem.writeInt(u32, pair[4..8], @bitCast(im), .little);
        }
    }
}

const fixture_sha256 = [1 + 3 * captures.len]struct { path: []const u8, hex: *const [64]u8 }{
    .{ .path = "fixtures/independent/nid2_0_idx36/capture.json", .hex = "e4a92821a210e3791d9e7af62aae3aec08247a52e8d566a1b8a14ded5b935c25" },
    .{ .path = "fixtures/independent/nid2_0_idx36/samples.cf32", .hex = "22d397f75f19c29606b9eb0c056010c3f9af3008c02c780bb20140ecff78abc8" },
    .{ .path = "fixtures/independent/nid2_0_idx36/truth.json", .hex = "b943192ab5501170986e48151004e1a5cdacf2ad17dd5abe97dbbaef459a21a9" },
    .{ .path = "fixtures/independent/nid2_1_idx4096/capture.json", .hex = "f88c6263a5d95b2922c881c9638c2b1ab3a09b8eabe2fca48404ac44480fea4d" },
    .{ .path = "fixtures/independent/nid2_1_idx4096/samples.cf32", .hex = "732e41fe1c36941b0c5a91c77e7cf4d81e8082cd7fc6a0f7b97cc869e2296c8c" },
    .{ .path = "fixtures/independent/nid2_1_idx4096/truth.json", .hex = "f8a44ed6a59361551321e73f2cdb532657e7e96c9f35277c070a70358be59a94" },
    .{ .path = "fixtures/independent/nid2_2_idx719/capture.json", .hex = "3aba132eddb7e3c4149a732967997baf6b0576019b5788244742d463ed3e95ff" },
    .{ .path = "fixtures/independent/nid2_2_idx719/samples.cf32", .hex = "7ec3517f497de694758eac950029d07420a4394aa7430e2bdc78c6f0ffe4dce4" },
    .{ .path = "fixtures/independent/nid2_2_idx719/truth.json", .hex = "2ce99e88fb0129ff6f8a797c3dabc1f581489761aee50dbd89fc832f7004ced0" },
    .{ .path = "fixtures/independent/pci0_ssb_idx584/capture.json", .hex = "a76581c0716a2e377433c76f26794a35deda1a9a973c1f689eb8aadc72b18dee" },
    .{ .path = "fixtures/independent/pci0_ssb_idx584/samples.cf32", .hex = "92a441526ab52acb436ac8670ef94fbd9980a68413a178b3f16c6e2ea83864b8" },
    .{ .path = "fixtures/independent/pci0_ssb_idx584/truth.json", .hex = "1037107eabe32f5fc3704ccf9bef246b42e3c7d4ed02b137b2000ec8593bcaf1" },
    .{ .path = "fixtures/independent/pci1007_ssb_idx1132/capture.json", .hex = "6647fb163c54a56dfac80837c7dfe60b8bcc871f502a9127e4d1f8c0b1087313" },
    .{ .path = "fixtures/independent/pci1007_ssb_idx1132/samples.cf32", .hex = "e55cbafc354ec87a59c4330fc5dbf7fa40cf45bcad17ce036d53af592ff0cd42" },
    .{ .path = "fixtures/independent/pci1007_ssb_idx1132/truth.json", .hex = "fc6dc98be7d99e9d17c7d1a22243b80345c8a297cc3381d7cef50b0edcae2339" },
    .{ .path = "fixtures/independent/pci127_pss_sss_idx4096/capture.json", .hex = "f88c6263a5d95b2922c881c9638c2b1ab3a09b8eabe2fca48404ac44480fea4d" },
    .{ .path = "fixtures/independent/pci127_pss_sss_idx4096/samples.cf32", .hex = "d75311fb8e76b66566b905a46b0a10c1112b443f9ff9613369a551f19b7ea1db" },
    .{ .path = "fixtures/independent/pci127_pss_sss_idx4096/truth.json", .hex = "1b1fee245ad351fc6204a7cfcd9ec6afc69782417bce3e388349a291af8c62d4" },
    .{ .path = "fixtures/independent/pci127_ssb_cfo_pos3750_idx4096/capture.json", .hex = "f88c6263a5d95b2922c881c9638c2b1ab3a09b8eabe2fca48404ac44480fea4d" },
    .{ .path = "fixtures/independent/pci127_ssb_cfo_pos3750_idx4096/samples.cf32", .hex = "6bf2112d631e0da74a7bd0d1cf4cf2e7f21e0879aecc953f1321980165ad11c4" },
    .{ .path = "fixtures/independent/pci127_ssb_cfo_pos3750_idx4096/truth.json", .hex = "3654b4d56f5eeb02cff369aeca383160244b64d97a394fba3bf3f5e6c7181bd0" },
    .{ .path = "fixtures/independent/pci127_ssb_idx4096/capture.json", .hex = "f88c6263a5d95b2922c881c9638c2b1ab3a09b8eabe2fca48404ac44480fea4d" },
    .{ .path = "fixtures/independent/pci127_ssb_idx4096/samples.cf32", .hex = "93d38e39ad23e0e7a79ccac50cb4bdce6896be209f94bfcd0044c8aa95079022" },
    .{ .path = "fixtures/independent/pci127_ssb_idx4096/truth.json", .hex = "1b1fee245ad351fc6204a7cfcd9ec6afc69782417bce3e388349a291af8c62d4" },
    .{ .path = "fixtures/independent/pci502_ssb_cfo_neg7500_idx400/capture.json", .hex = "a76581c0716a2e377433c76f26794a35deda1a9a973c1f689eb8aadc72b18dee" },
    .{ .path = "fixtures/independent/pci502_ssb_cfo_neg7500_idx400/samples.cf32", .hex = "8065d9a2fb9849946d5ac85398e5e7284ff2bd799372b67e7f257fecd6ec4368" },
    .{ .path = "fixtures/independent/pci502_ssb_cfo_neg7500_idx400/truth.json", .hex = "ee290922c0b471d37c319d5d3e423d8d9e887ae037198c38c82df41d45a6b081" },
    .{ .path = "fixtures/independent/pci502_ssb_idx400/capture.json", .hex = "a76581c0716a2e377433c76f26794a35deda1a9a973c1f689eb8aadc72b18dee" },
    .{ .path = "fixtures/independent/pci502_ssb_idx400/samples.cf32", .hex = "94cb921edd5788438812bdff48a16e8245021d3306c38256c25eee1a78ae60fb" },
    .{ .path = "fixtures/independent/pci502_ssb_idx400/truth.json", .hex = "2eb0fa531a51d43fa13775f1c324ad0aab0915a58d4c6b54f814b3605ccc1035" },
    .{ .path = "fixtures/independent/pci127_30khz_ssb_idx4096/capture.json", .hex = "073530e90705b4a047bcf16d02a4f708c8c037c916831b75246fc4f84641024f" },
    .{ .path = "fixtures/independent/pci127_30khz_ssb_idx4096/samples.cf32", .hex = "93d38e39ad23e0e7a79ccac50cb4bdce6896be209f94bfcd0044c8aa95079022" },
    .{ .path = "fixtures/independent/pci127_30khz_ssb_idx4096/truth.json", .hex = "1b1fee245ad351fc6204a7cfcd9ec6afc69782417bce3e388349a291af8c62d4" },
    .{ .path = "fixtures/independent/pci502_30khz_ssb_cfo_neg15000_idx400/capture.json", .hex = "21e37339e146a0cc0c06461cd4b38c367afdc4a589631924ab7c0aa26988a651" },
    .{ .path = "fixtures/independent/pci502_30khz_ssb_cfo_neg15000_idx400/samples.cf32", .hex = "4ed6788df3b13294a0fcd5d6871b9cae0fa986abb2e8815a1e1d684e83b01f9e" },
    .{ .path = "fixtures/independent/pci502_30khz_ssb_cfo_neg15000_idx400/truth.json", .hex = "26b3e71980a9e5365f5db087b647e52063c50cf4e084fc1cd73722828cb2685f" },
    .{ .path = "fixtures/independent/pci793_30khz_ssb_cfo_pos7500_idx4096/capture.json", .hex = "073530e90705b4a047bcf16d02a4f708c8c037c916831b75246fc4f84641024f" },
    .{ .path = "fixtures/independent/pci793_30khz_ssb_cfo_pos7500_idx4096/samples.cf32", .hex = "32ac1ab8c74922cf83987a1f64a2dcaf727911b52c8595ed59a841bc971a3972" },
    .{ .path = "fixtures/independent/pci793_30khz_ssb_cfo_pos7500_idx4096/truth.json", .hex = "0302a1d2c7c35e6970412ad9d290ca5dbfcb8cb73b94f051b8ed38eb5c9b9c68" },
    .{ .path = "fixtures/reference/sync_vectors.json", .hex = "5e21f298cf82b1883766b6b5e9dc178d19624bf983b66e2de8280f7165fd9d81" },
};

const Output = struct {
    io: std.Io,
    arena: std.mem.Allocator,
    check: bool,
    verified: usize = 0,

    fn file(self: *Output, path: []const u8, data: []const u8) !void {
        const cwd = std.Io.Dir.cwd();
        if (self.check) {
            errdefer std.debug.print("Missing or stale fixture {s}\n", .{path});
            const stored = try cwd.readFileAlloc(self.io, path, self.arena, .limited(data.len + 1));
            if (!std.mem.eql(u8, stored, data)) return error.StaleFixture;
            const expected = for (fixture_sha256) |entry| {
                if (std.mem.eql(u8, path, entry.path)) break entry.hex;
            } else return error.UnpinnedFixture;
            var digest: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(stored, &digest, .{});
            if (!std.mem.eql(u8, &std.fmt.bytesToHex(digest, .lower), expected)) return error.FixtureDigestMismatch;
            self.verified += 1;
        } else {
            if (cwd.statFile(self.io, path, .{ .follow_symlinks = false })) |stat| {
                if (stat.kind != .file) return error.UnexpectedFixtureKind;
            } else |err| switch (err) {
                error.FileNotFound => {},
                else => return err,
            }
            try cwd.createDirPath(self.io, std.Io.Dir.path.dirname(path).?);
            try cwd.writeFile(self.io, .{ .sub_path = path, .data = data });
        }
    }

    fn json(self: *Output, path: []const u8, value: anytype) !void {
        var buffer: std.Io.Writer.Allocating = .init(self.arena);
        try std.json.Stringify.value(value, .{ .whitespace = .indent_2 }, &buffer.writer);
        try buffer.writer.writeByte('\n');
        try self.file(path, buffer.written());
    }

    fn checkInventory(self: *const Output) !void {
        var root = try std.Io.Dir.cwd().openDir(self.io, "fixtures", .{ .iterate = true });
        defer root.close(self.io);
        var walker = try root.walk(self.arena);
        defer walker.deinit();

        var found: usize = 0;
        while (try walker.next(self.io)) |entry| {
            if (entry.kind == .directory) continue;
            const rel = try std.fmt.allocPrint(self.arena, "fixtures/{s}", .{entry.path});
            std.mem.replaceScalar(u8, rel, '\\', '/');
            if (entry.kind != .file) {
                std.debug.print("Unexpected non-regular fixture {s}\n", .{rel});
                return error.UnexpectedFixtureKind;
            }
            const pinned = for (fixture_sha256) |item| {
                if (std.mem.eql(u8, rel, item.path)) break true;
            } else false;
            if (!pinned) {
                std.debug.print("Unexpected extra fixture {s}\n", .{rel});
                return error.UnexpectedFixture;
            }
            found += 1;
        }
        if (found != fixture_sha256.len) return error.FixtureCountMismatch;
    }
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len > 2 or (args.len == 2 and !std.mem.eql(u8, args[1], "--check"))) return error.InvalidArgument;
    var output: Output = .{ .io = init.io, .arena = arena, .check = args.len == 2 };
    if (output.check) try output.checkInventory();

    var pss: [3]Signs = undefined;
    for (&pss, PSS_SIGNS, 0..) |*signs, bits, id| {
        signs.* = sequence(0b1110110, 4, 43 * id);
        try checkSigns(signs.*, bits);
    }
    var sss: [3]struct { pci: u16, signs: Signs } = undefined;
    for (&sss, SSS_SIGNS) |*s, ref| {
        s.* = .{ .pci = ref.pci, .signs = secondary(ref.pci) };
        try checkSigns(s.signs, ref.bits);
    }
    try output.json("fixtures/reference/sync_vectors.json", .{ .source = source, .pss = pss, .sss = sss });

    for (captures) |c| {
        const dir = try std.fmt.allocPrint(arena, "fixtures/independent/{s}/", .{c.name});
        try output.json(try std.mem.concat(arena, u8, &.{ dir, "capture.json" }), .{
            .schema_version = 3,
            .profile = if (c.case_c) "fr1-30khz-15p36msps-case-c" else "fr1-15khz-7p68msps-case-a",
            .sample_format = "cf32_le",
            .sample_rate_hz = c.rate(),
            .sample_count = c.count,
            .iq_file = "samples.cf32",
        });
        try output.json(try std.mem.concat(arena, u8, &.{ dir, "truth.json" }), .{
            .schema_version = 3,
            .sample_count = c.count,
            .expected = .{
                .sample_index = c.start,
                .n_id_2 = c.nid2,
                .n_id_1 = if (c.pci) |pci| pci / 3 else null,
                .pci = c.pci,
                .cfo_hz = c.cfo_hz,
            },
        });
        const bytes = try arena.alloc(u8, c.count * 8);
        try waveform(c, pss[c.nid2], bytes);
        try output.file(try std.mem.concat(arena, u8, &.{ dir, "samples.cf32" }), bytes);
    }
    if (output.check and output.verified != fixture_sha256.len) return error.FixtureCountMismatch;
}
