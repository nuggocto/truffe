const nr = @import("truffe");

pub const max_samples = 156_672;
pub const Scenario = enum(u8) {
    clean = 1,
    offset,
    noisy,
    repeat,
    collision,
    noise,

    pub fn title(self: Scenario) []const u8 {
        return switch (self) {
            .clean => "PCI 127 · Clean SSB",
            .offset => "PCI 127 · +3,750 Hz CFO",
            .noisy => "PCI 502 · -4 dB AWGN (20 ms)",
            .repeat => "PCI 127 · 20 ms Repetition",
            .collision => "Colliding Cells · Ambiguous PSS",
            .noise => "Noise Only · 20 ms",
        };
    }

    pub fn count(self: Scenario) usize {
        return switch (self) {
            .clean, .offset, .collision => 8192,
            .noisy, .noise => 153_600,
            .repeat => max_samples,
        };
    }

    fn burst(self: Scenario) nr.generator.Burst {
        var b: nr.generator.Burst = .{
            .pss_useful_start = 4096,
            .n_id_2 = 1,
            .gain = .{ .re = 0.5, .im = 0.25 },
        };
        switch (self) {
            .clean, .collision => {},
            .offset => b.impairments.cfo_hz = 3750,
            .noisy => {
                b.n_id_1 = 167;
                b.pss_useful_start = 76800;
                b.impairments = .{ .cfo_hz = 1250, .snr_db = -4, .seed = 41027 };
            },
            .repeat => {
                b.pss_useful_start = 36;
                b.gain = .{ .re = 1 };
                b.impairments = .{ .cfo_hz = 3750, .snr_db = 3, .seed = 51001 };
            },
            .noise => unreachable,
        }
        return b;
    }

    pub fn generate(self: Scenario, storage: *[max_samples]nr.Complex) ![]const nr.Complex {
        const samples = storage[0..self.count()];
        if (self == .noise) {
            try nr.generator.generate(.{ .noise = .{ .seed = 41027 } }, samples);
        } else {
            var b = self.burst();
            try nr.generator.generate(.{ .ssb = b }, samples);
            if (self == .repeat or self == .collision) {
                // The repeat is exactly 75 carrier cycles later and shares the first noise floor.
                const offset = if (self == .repeat) @as(usize, 153600) else b.pss_useful_start - 36;
                b.pss_useful_start = 36;
                b.impairments.snr_db = null;
                if (self == .collision) b.n_id_2 = 2;
                var block: [nr.ssb_symbol_count * nr.pbch.stride]nr.Complex = undefined;
                try nr.generator.generate(.{ .ssb = b }, &block);
                for (samples[offset..][0..block.len], block) |*x, y| x.* = x.add(y);
            }
        }

        var bytes: [nr.iq.chunk_samples * nr.iq.pair_bytes]u8 = undefined;
        var start: usize = 0;
        while (start < samples.len) : (start += nr.iq.chunk_samples) {
            const chunk = samples[start..@min(start + nr.iq.chunk_samples, samples.len)];
            const encoded = bytes[0 .. chunk.len * nr.iq.pair_bytes];
            try nr.iq.encode(chunk, encoded);
            try nr.iq.decode(encoded, chunk);
        }
        return samples;
    }

    pub fn truth(self: Scenario) ?nr.manifest.TruthManifest {
        // A single-burst manifest cannot represent two transmitters or two occasions.
        if (self == .repeat or self == .collision) return null;
        var manifest: nr.manifest.TruthManifest = .{ .schema_version = nr.manifest.schema_version, .sample_count = self.count(), .expected = null };
        if (self != .noise) {
            const b = self.burst();
            manifest.expected = .{
                .sample_index = b.pss_useful_start,
                .n_id_2 = b.n_id_2,
                .n_id_1 = b.n_id_1,
                .pci = nr.computePci(b.n_id_1, b.n_id_2) catch unreachable,
                .cfo_hz = b.impairments.cfo_hz,
            };
        }
        return manifest;
    }
};
