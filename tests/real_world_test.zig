const std = @import("std");
const testing = std.testing;
const nr = @import("truffe");
const Complex = nr.Complex;
const Candidate = nr.pss_detector.Candidate;
const sdr = @import("sdr.zig");
const Receiver = sdr.Receiver;
const block_len = sdr.block_len;
const pss_rms = @sqrt(127.0) / 512.0;

fn addCell(samples: []Complex, start: usize, pci: u16, amplitude: f64) !void {
    var block: [block_len]Complex = undefined;
    try nr.generator.generate(.{ .ssb = sdr.burst(pci) }, &block);
    for (samples[start - 36 ..][0..block_len], block) |*x, y| x.* = x.add(y.scale(amplitude));
}

fn expectCell(candidates: []const Candidate, start: usize, pci: u16) !Candidate {
    for (candidates) |c| {
        if (c.sample_index != start) continue;
        try testing.expectEqual(.candidate_pci, c.status);
        try testing.expectEqual(pci, c.pci);
        return c;
    }
    return error.MissingCell;
}

test "separated neighbors survive at the suppression radius and up to the eight-peak limit" {
    const rx = try Receiver.create();
    defer testing.allocator.destroy(rx);
    for ([_]usize{ 2192, 2192, 512 }, [_]f64{ 0, -10, 0 }) |gap, db| {
        var samples: [5500]Complex = @splat(.{});
        try addCell(&samples, 1000, 127, 1);
        try addCell(&samples, 1000 + gap, 302, std.math.pow(f64, 10, db / 20));
        const hits = rx.detect(&samples);
        try testing.expectEqual(2, hits.len);
        _ = try expectCell(hits, 1000, 127);
        _ = try expectCell(hits, 1000 + gap, 302);
    }

    var crowded: [9 * block_len]Complex = @splat(.{});
    for (0..9) |i| try addCell(&crowded, 36 + i * block_len, 127, 1);
    const hits = rx.detect(&crowded);
    try testing.expectEqual(8, hits.len);
    for (hits, 0..) |_, i| _ = try expectCell(hits, 36 + i * block_len, 127);
}

test "coincident neighbors compete at PSS or SSS, yield to a 6 dB lead or cancel" {
    const rx = try Receiver.create();
    defer testing.allocator.destroy(rx);
    var samples: [block_len]Complex = undefined;
    for ([_]u16{ 128, 301 }) |pci| {
        for ([_]f64{ 0, -6 }) |db| {
            try nr.generator.generate(.{ .ssb = sdr.burst(127) }, &samples);
            try addCell(&samples, 36, pci, std.math.pow(f64, 10, db / 20));
            const hits = rx.detect(&samples);
            try testing.expectEqual(1, hits.len);
            if (db == 0) {
                const status: @TypeOf(hits[0].status) = if (pci == 128) .ambiguous_pss else .ambiguous_sss;
                try testing.expectEqual(status, hits[0].status);
                try testing.expectEqual(null, hits[0].pci);
            } else _ = try expectCell(hits, 36, 127);
        }
    }
    try nr.generator.generate(.{ .ssb = sdr.burst(127) }, &samples);
    try addCell(&samples, 36, 301, -1);
    try testing.expectEqual(0, rx.detect(&samples).len);
}

test "two noisy occasions 20 ms apart agree on PCI and CFO" {
    const rx = try Receiver.create();
    defer testing.allocator.destroy(rx);
    const samples = try testing.allocator.alloc(Complex, 156_672);
    defer testing.allocator.free(samples);
    var burst = sdr.burst(127);
    burst.impairments = .{ .cfo_hz = 3750, .snr_db = 3, .seed = 51001 };
    try nr.generator.generate(.{ .ssb = burst }, samples);

    // Exactly 75 carrier cycles separate the bursts. Add the second to the same noise floor.
    var block: [block_len]Complex = undefined;
    burst.impairments.snr_db = null;
    try nr.generator.generate(.{ .ssb = burst }, &block);
    for (samples[153600..][0..block_len], block) |*x, y| x.* = x.add(y);

    const hits = rx.detect(samples);
    try testing.expectEqual(2, hits.len);
    for ([_]usize{ 36, 153636 }) |start| {
        const c = try expectCell(hits, start, 127);
        try testing.expectApproxEqAbs(3750, c.cfo_hz, 600);
    }
}

test "DC alone is rejected and increasing LO leakage biases CFO then hides SSS and PSS" {
    const rx = try Receiver.create();
    defer testing.allocator.destroy(rx);
    var samples: [block_len]Complex = @splat(.{ .re = 100 });
    const quiet = nr.pss_detector.search(&samples, &rx.correlator, &rx.workspace, &rx.out);
    try testing.expectEqual(0, quiet.candidates.len);
    try testing.expect(quiet.max_score < 0.03);

    for ([_]u8{ 1, 2, 5 }) |rho| {
        try nr.generator.generate(.{ .ssb = sdr.burst(127) }, &samples);
        for (&samples) |*x| x.re += @as(f64, @floatFromInt(rho)) * pss_rms;
        const hits = rx.detect(&samples);
        try testing.expectEqual(@as(usize, if (rho == 5) 0 else 1), hits.len);
        if (rho == 1) try testing.expect((try expectCell(hits, 36, 127)).cfo_hz > 0);
        if (rho == 2) try testing.expectEqual(.pss_only, hits[0].status);
    }
}

test "clock drift changes inter-burst spacing and eventually breaks intra-burst SSS" {
    const rx = try Receiver.create();
    defer testing.allocator.destroy(rx);
    const samples = try testing.allocator.alloc(Complex, 156_672);
    defer testing.allocator.free(samples);
    @memset(samples, .{});
    for ([_]usize{ 36, 153636 }) |start| try sdr.sampleBlock(samples, start, 1.000020);
    const hits = rx.detect(samples);
    try testing.expectEqual(2, hits.len);
    _ = try expectCell(hits, 36, 127);
    _ = try expectCell(hits, 36 + 153597, 127);

    for ([_]f64{ 1.001, 1.003 }) |step| {
        var block: [block_len]Complex = @splat(.{});
        try sdr.sampleBlock(&block, 36, step);
        const result = rx.detect(&block);
        try testing.expectEqual(1, result.len);
        if (step == 1.001) {
            try testing.expectEqual(.candidate_pci, result[0].status);
            try testing.expectEqual(127, result[0].pci);
        } else try testing.expectEqual(.pss_only, result[0].status);
    }
}

test "split-half refinement reaches a 15 kHz offset but 18 kHz misses" {
    const rx = try Receiver.create();
    defer testing.allocator.destroy(rx);
    var samples: [block_len]Complex = undefined;
    var burst = sdr.burst(127);
    burst.impairments.cfo_hz = 15000;
    try nr.generator.generate(.{ .ssb = burst }, &samples);
    const hits = rx.detect(&samples);
    try testing.expectEqual(1, hits.len);
    const c = try expectCell(hits, 36, 127);
    try testing.expectEqual(7500, c.coarse_cfo_hz);
    try testing.expect(@abs(c.cfo_hz - 15000) < 1);

    burst.impairments.cfo_hz = 18000;
    try nr.generator.generate(.{ .ssb = burst }, &samples);
    try testing.expectEqual(0, rx.detect(&samples).len);
}

test "adjacent QPSK outside the SSB still contributes to the PSS score denominator" {
    const rx = try Receiver.create();
    defer testing.allocator.destroy(rx);
    for ([_]f64{ 6, 8 }) |db| {
        var samples: [block_len]Complex = undefined;
        try nr.generator.generate(.{ .ssb = sdr.burst(127) }, &samples);
        var prng = std.Random.DefaultPrng.init(51002);
        const rng = prng.random();
        const level = @sqrt(127.0 * std.math.pow(f64, 10, db / 10) / (2 * 272));
        for (0..4) |symbol| {
            var traffic: [512]Complex = @splat(.{});
            for (traffic[120..392]) |*bin| {
                bin.* = .{ .re = if (rng.boolean()) level else -level, .im = if (rng.boolean()) level else -level };
            }
            nr.fft.Plan(512).transformInPlace(&traffic, .inverse);
            for (samples[symbol * 548 ..][0..548], 0..) |*x, i| x.* = x.add(traffic[(i + 512 - 36) % 512]);
        }
        const hits = rx.detect(&samples);
        if (db == 6) {
            try testing.expectEqual(1, hits.len);
            _ = try expectCell(hits, 36, 127);
        } else try testing.expectEqual(0, hits.len);
    }
}
