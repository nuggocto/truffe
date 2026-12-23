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
