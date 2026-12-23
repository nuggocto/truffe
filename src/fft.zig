const std = @import("std");
const Complex = @import("complex.zig").Complex;
const dft = @import("dft.zig");

pub fn Plan(comptime n: usize) type {
    if (n == 0 or n > 512 or !std.math.isPowerOfTwo(n))
        @compileError("FFT length must be a power of two in 1..512");

    return struct {
        const twiddles = blk: {
            @setEvalBranchQuota(5000);
            var table: [n / 2]Complex = undefined;
            for (&table, 0..) |*w, k|
                w.* = Complex.expI(-2 * std.math.pi * @as(f64, @floatFromInt(k)) / n);
            break :blk table;
        };

        /// Natural bin order in both directions. Only the inverse scales by 1/N.
        pub fn transformInPlace(buf: *[n]Complex, direction: enum { forward, inverse }) void {
            if (n == 1) return;
            for (0..n) |i| {
                const reversed = @bitReverse(i) >> @clz(@as(usize, n - 1));
                if (i < reversed) std.mem.swap(Complex, &buf[i], &buf[reversed]);
            }

            var span: usize = 2;
            while (span <= n) : (span *= 2) {
                const half = span / 2;
                const stride = n / span;
                var start: usize = 0;
                while (start < n) : (start += span) {
                    for (0..half) |j| {
                        const w = twiddles[j * stride];
                        const i = start + j;
                        const even = buf[i];
                        const odd = buf[i + half].mul(if (direction == .forward) w else w.conj());
                        buf[i] = even.add(odd);
                        buf[i + half] = even.sub(odd);
                    }
                }
            }

            if (direction == .inverse) {
                for (buf) |*x| x.* = x.scale(1.0 / @as(f64, @floatFromInt(n)));
            }
        }
    };
}

test "natural-order FFT agrees with direct DFT, preserves energy and inverts" {
    const Signal = enum { impulse, shifted, constant, positive, negative, mixture };
    inline for (.{ 1, 2, 4, 8, 16, 512 }) |n| {
        for (std.enums.values(Signal)) |signal| {
            var input: [n]Complex = undefined;
            var energy: f64 = 0;
            for (&input, 0..) |*x, i| {
                const tone = Complex.expI(2 * std.math.pi * @as(f64, @floatFromInt(i)) / n);
                x.* = switch (signal) {
                    .impulse => .{ .re = if (i == 0) 1 else 0 },
                    .shifted => .{ .im = if (i == n - 1) 1 else 0 },
                    .constant => .{ .re = 0.5, .im = -0.5 },
                    .positive => tone,
                    .negative => tone.conj(),
                    .mixture => tone.scale(0.25).add(tone.conj().mul(tone.conj()).scale(0.5)),
                };
                energy += x.magSq();
            }

            var reference: [n]Complex = undefined;
            dft.transform(&input, &reference, .forward);
            var actual = input;
            Plan(n).transformInPlace(&actual, .forward);
            var spectrum_energy: f64 = 0;
            for (reference, actual) |want, got| {
                try std.testing.expect(got.sub(want).mag() < 1e-12);
                spectrum_energy += got.magSq();
            }
            try std.testing.expectApproxEqRel(energy, spectrum_energy / n, 1e-12);
            Plan(n).transformInPlace(&actual, .inverse);
            for (input, actual) |want, got| try std.testing.expect(got.sub(want).mag() < 1e-12);

            dft.transform(&input, &reference, .inverse);
            actual = input;
            Plan(n).transformInPlace(&actual, .inverse);
            for (reference, actual) |want, got| try std.testing.expect(got.sub(want).mag() < 1e-12);
        }
    }
}

pub const default_simd_lanes: usize = blk: {
    const suggested = std.simd.suggestVectorLength(f64) orelse 1;
    break :blk if (suggested >= 4) 4 else if (suggested >= 2) 2 else 1;
};

pub fn SplitBlock(comptime n: usize) type {
    return struct {
        re: [n]f64 align(64),
        im: [n]f64 align(64),
    };
}

fn Pack(comptime width: usize) type {
    const T = if (width == 1) f64 else @Vector(width, f64);
    return struct {
        const Self = @This();
        re: T,
        im: T,

        fn load(block: anytype, i: usize) Self {
            if (width == 1) return .{ .re = block.re[i], .im = block.im[i] };
            return .{ .re = block.re[i..][0..width].*, .im = block.im[i..][0..width].* };
        }

        fn store(x: Self, block: anytype, i: usize) void {
            if (width == 1) {
                block.re[i] = x.re;
                block.im[i] = x.im;
            } else {
                block.re[i..][0..width].* = x.re;
                block.im[i..][0..width].* = x.im;
            }
        }

        fn add(a: Self, b: Self) Self {
            return .{ .re = a.re + b.re, .im = a.im + b.im };
        }

        fn sub(a: Self, b: Self) Self {
            return .{ .re = a.re - b.re, .im = a.im - b.im };
        }

        fn mul(a: Self, b: Self) Self {
            return .{ .re = a.re * b.re - a.im * b.im, .im = a.re * b.im + a.im * b.re };
        }
    };
}

// Consecutive butterflies read consecutive twiddles, even in the smaller stages.
fn roots(comptime span: usize, comptime stride: usize, comptime power: usize) SplitBlock(stride) {
    @setEvalBranchQuota(20 * stride + 100);
    var table: SplitBlock(stride) = undefined;
    for (0..stride) |j| {
        const w = Complex.expI(-2 * std.math.pi * @as(f64, @floatFromInt(power * j)) / span);
        table.re[j] = w.re;
        table.im[j] = w.im;
    }
    return table;
}

/// The two transforms share a private bin permutation. Both are unscaled.
pub fn CorrelationPlan(comptime n: usize, comptime lanes: usize) type {
    if (n < 4 or !std.math.isPowerOfTwo(n)) @compileError("expected a power of two >= 4");
    if (lanes != 1 and lanes != 2 and lanes != 4) @compileError("expected 1, 2 or 4 lanes");

    return struct {
        const Block = SplitBlock(n);
        const odd = @ctz(n) % 2 != 0;
        const largest_four = if (odd) n / 2 else n;

        pub fn forwardPermuted(block: *Block) void {
            if (odd) stage(block, n, 2, false);
            comptime var span = largest_four;
            inline while (span >= 4) : (span /= 4) stage(block, span, 4, false);
        }

        pub fn inversePermuted(block: *Block) void {
            comptime var span: usize = 4;
            inline while (span <= largest_four) : (span *= 4) stage(block, span, 4, true);
            if (odd) stage(block, n, 2, true);
        }

        fn stage(block: *Block, comptime span: usize, comptime radix: usize, comptime inverse: bool) void {
            const stride = span / radix;
            const width = if (stride < lanes) 1 else lanes;
            const P = Pack(width);
            const twiddles = comptime blk: {
                var table: [radix - 1]SplitBlock(stride) = undefined;
                for (&table, 1..) |*row, k| row.* = roots(span, stride, k);
                break :blk table;
            };

            var start: usize = 0;
            while (start < n) : (start += span) {
                var j: usize = 0;
                while (j < stride) : (j += width) {
                    const i = start + j;
                    var x: [radix]P = undefined;
                    inline for (0..radix) |k| {
                        x[k] = P.load(block, i + k * stride);
                        if (inverse and k > 0 and stride > 1) {
                            const w = P.load(&twiddles[k - 1], j);
                            x[k] = x[k].mul(.{ .re = w.re, .im = -w.im });
                        }
                    }

                    if (radix == 2) {
                        const a = x[0];
                        x = .{ a.add(x[1]), a.sub(x[1]) };
                    } else {
                        const even = x[0].add(x[2]);
                        const odd_sum = x[1].add(x[3]);
                        const diff = x[0].sub(x[2]);
                        const delta = x[1].sub(x[3]);
                        const turn: P = if (inverse)
                            .{ .re = -delta.im, .im = delta.re }
                        else
                            .{ .re = delta.im, .im = -delta.re };
                        x = .{ even.add(odd_sum), diff.add(turn), even.sub(odd_sum), diff.sub(turn) };
                    }

                    inline for (0..radix) |k| {
                        if (!inverse and k > 0 and stride > 1)
                            x[k] = x[k].mul(P.load(&twiddles[k - 1], j));
                        x[k].store(block, i + k * stride);
                    }
                }
            }
        }

        /// Fold inverse scaling into the reusable reference spectrum.
        pub fn prepareReference(block: *Block) void {
            forwardPermuted(block);
            for (&block.re, &block.im) |*re, *im| {
                re.* /= n;
                im.* /= -@as(f64, n);
            }
        }

        pub fn correlate(input: *const Block, reference: *const Block, out: *Block) void {
            const P = Pack(lanes);
            var i: usize = 0;
            while (i < n) : (i += lanes)
                P.load(input, i).mul(P.load(reference, i)).store(out, i);
            inversePermuted(out);
        }
    };
}

test "permuted transforms give linear complex correlation at every valid lag" {
    inline for (.{ 4, 8, 16, 64, 128, 256 }) |n| {
        const length = n / 4 + 1;
        var samples: [n]Complex = undefined;
        var reference: [length]Complex = undefined;
        var prng = std.Random.DefaultPrng.init(n);
        const rng = prng.random();
        for (&samples) |*x| x.* = .{ .re = rng.float(f64), .im = rng.float(f64) };
        for (&reference) |*x| x.* = .{ .re = rng.float(f64), .im = rng.float(f64) };

        inline for (.{ 1, 2, 4, default_simd_lanes }) |width| {
            const Fft = CorrelationPlan(n, width);
            var x: SplitBlock(n) = undefined;
            var r: SplitBlock(n) = std.mem.zeroes(SplitBlock(n));
            var y: SplitBlock(n) = undefined;
            for (samples, 0..) |v, i| {
                x.re[i] = v.re;
                x.im[i] = v.im;
            }
            for (reference, 0..) |v, i| {
                r.re[i] = v.re;
                r.im[i] = v.im;
            }
            Fft.forwardPermuted(&x);
            Fft.prepareReference(&r);
            Fft.correlate(&x, &r, &y);
            for (0..n - length + 1) |lag| {
                var sum: Complex = .{};
                for (reference, 0..) |v, i| sum = sum.add(samples[lag + i].mulConj(v));
                try std.testing.expectApproxEqAbs(sum.re, y.re[lag], 1e-12);
                try std.testing.expectApproxEqAbs(sum.im, y.im[lag], 1e-12);
            }
        }
    }
}
