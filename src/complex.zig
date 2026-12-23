const std = @import("std");

pub const Complex = struct {
    re: f64 = 0,
    im: f64 = 0,

    pub fn add(a: Complex, b: Complex) Complex {
        return .{ .re = a.re + b.re, .im = a.im + b.im };
    }

    pub fn sub(a: Complex, b: Complex) Complex {
        return .{ .re = a.re - b.re, .im = a.im - b.im };
    }

    pub fn mul(a: Complex, b: Complex) Complex {
        return .{ .re = a.re * b.re - a.im * b.im, .im = a.re * b.im + a.im * b.re };
    }

    pub fn conj(a: Complex) Complex {
        return .{ .re = a.re, .im = -a.im };
    }

    pub fn mulConj(a: Complex, b: Complex) Complex {
        return a.mul(b.conj());
    }

    pub fn magSq(a: Complex) f64 {
        return a.re * a.re + a.im * a.im;
    }

    pub fn mag(a: Complex) f64 {
        return @sqrt(a.magSq());
    }

    pub fn scale(a: Complex, factor: f64) Complex {
        return .{ .re = a.re * factor, .im = a.im * factor };
    }

    pub fn expI(radians: f64) Complex {
        return .{ .re = @cos(radians), .im = @sin(radians) };
    }
};

test "complex product, conjugate product and norm" {
    const a: Complex = .{ .re = 3, .im = 4 };
    const b: Complex = .{ .re = 2, .im = -1 };
    try std.testing.expectEqual(Complex{ .re = 5, .im = 3 }, a.add(b));
    try std.testing.expectEqual(Complex{ .re = 1, .im = 5 }, a.sub(b));
    try std.testing.expectEqual(Complex{ .re = 10, .im = 5 }, a.mul(b));
    try std.testing.expectEqual(Complex{ .re = 2, .im = 11 }, a.mulConj(b));
    try std.testing.expectEqual(Complex{ .re = 6, .im = -8 }, a.conj().scale(2));
    try std.testing.expectEqual(25, a.magSq());
    try std.testing.expectEqual(5, a.mag());

    const quarter_turn = Complex.expI(std.math.pi / 2.0);
    try std.testing.expectApproxEqAbs(0, quarter_turn.re, 1e-15);
    try std.testing.expectApproxEqAbs(1, quarter_turn.im, 1e-15);
}
