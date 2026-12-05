//! 确定性的三角函数：结果不随编译后端、C 运行库变（@sin / @cos 在 LLVM 后端可能变成 libc 调用，各家结果末位不同）。
//! 和上游 math.h 逐位一致（都来自 FreeBSD msun / musl）。sind / cosd 让 90° 的倍数精确。
//! 移植自 Manifold v3.5.2 include/manifold/math.h、common.h（Apache-2.0；算法和系数 Copyright (C) 1993 Sun Microsystems）。
const std = @import("std");

fn bits(x: f64) u64 {
    return @bitCast(x);
}
fn highWord(x: f64) u32 {
    return @truncate(bits(x) >> 32);
}
fn lowWord(x: f64) u32 {
    return @truncate(bits(x));
}
fn withLowWord(x: f64, low: u32) f64 {
    return @bitCast((bits(x) & 0xffffffff00000000) | low);
}

fn sinKernel(x: f64, y: f64, iy: bool) f64 {
    const S1 = -1.66666666666666324348e-01;
    const S2 = 8.33333333332248946124e-03;
    const S3 = -1.98412698298579493134e-04;
    const S4 = 2.75573137070700676789e-06;
    const S5 = -2.50507602534068634195e-08;
    const S6 = 1.58969099521155010221e-10;
    const z = x * x;
    const w = z * z;
    const r = S2 + z * (S3 + z * S4) + z * w * (S5 + z * S6);
    const v = z * x;
    if (!iy) return x + v * (S1 + z * r);
    return x - ((z * (0.5 * y - v * r) - y) - v * S1);
}

fn cosKernel(x: f64, y: f64) f64 {
    const C1 = 4.16666666666666019037e-02;
    const C2 = -1.38888888888741095749e-03;
    const C3 = 2.48015872894767294178e-05;
    const C4 = -2.75573143513906633035e-07;
    const C5 = 2.08757232129817482790e-09;
    const C6 = -1.13596475577881948265e-11;
    const z = x * x;
    const w = z * z;
    const r = z * (C1 + z * (C2 + z * C3)) + w * w * (C4 + z * (C5 + z * C6));
    const hz = 0.5 * z;
    const w1 = 1.0 - hz;
    return w1 + (((1.0 - w1) - hz) + (z * r - x * y));
}

/// x 对 π/2 取余：返回象限 n，y[0] + y[1] 是余数（上游 RemPio2；超大的 |x| 用 remquo，这里不会遇到）
fn remPio2(x: f64, y: *[2]f64) i32 {
    const toint = 1.5 / std.math.floatEps(f64);
    const pio4 = 0x1.921fb54442d18p-1;
    const invpio2 = 6.36619772367581382433e-01;
    const pio2_1 = 1.57079632673412561417e+00;
    const pio2_1t = 6.07710050650619224932e-11;
    const pio2_2 = 6.07710050630396597660e-11;
    const pio2_2t = 2.02226624879595063154e-21;
    const pio2_3 = 2.02226624871116645580e-21;
    const pio2_3t = 8.47842766036889956997e-32;

    const ux = bits(x);
    const sign = ux >> 63 != 0;
    const ix: u32 = @truncate((ux >> 32) & 0x7fffffff);

    const medium = blk: {
        if (ix <= 0x400f6a7a) { // |x| ~<= 5π/4
            if (ix & 0xfffff == 0x921fb) break :blk true;
            const k: f64 = if (ix <= 0x4002d97c) 1 else 2; // |x| ~<= 3π/4
            return quick(x, sign, k, pio2_1, pio2_1t, y);
        }
        if (ix <= 0x401c463b) { // |x| ~<= 9π/4
            if (ix <= 0x4015fdbc) { // |x| ~<= 7π/4
                if (ix == 0x4012d97c) break :blk true;
                return quick(x, sign, 3, pio2_1, pio2_1t, y);
            }
            if (ix == 0x401921fb) break :blk true;
            return quick(x, sign, 4, pio2_1, pio2_1t, y);
        }
        break :blk ix < 0x413921fb; // |x| ~< 2^20·π/2
    };
    if (medium) {
        var fn_ = x * invpio2 + toint - toint;
        var n: i32 = @intFromFloat(fn_);
        var r = x - fn_ * pio2_1;
        var w = fn_ * pio2_1t;
        if (r - w < -pio4) {
            n -= 1;
            fn_ -= 1;
            r = x - fn_ * pio2_1;
            w = fn_ * pio2_1t;
        } else if (r - w > pio4) {
            n += 1;
            fn_ += 1;
            r = x - fn_ * pio2_1;
            w = fn_ * pio2_1t;
        }
        y[0] = r - w;
        const ex: i32 = @intCast(ix >> 20);
        var ey: i32 = @intCast((bits(y[0]) >> 52) & 0x7ff);
        if (ex - ey > 16) {
            const t = r;
            w = fn_ * pio2_2;
            r = t - w;
            w = fn_ * pio2_2t - ((t - r) - w);
            y[0] = r - w;
            ey = @intCast((bits(y[0]) >> 52) & 0x7ff);
            if (ex - ey > 49) {
                const t2 = r;
                w = fn_ * pio2_3;
                r = t2 - w;
                w = fn_ * pio2_3t - ((t2 - r) - w);
                y[0] = r - w;
            }
        }
        y[1] = (r - y[0]) - w;
        return n;
    }
    if (ix >= 0x7ff00000) {
        y[0] = x - x;
        y[1] = y[0];
        return 0;
    }
    // 超大的角度（> 2^20·π/2）：几何里不会出现
    const q = remquo(x, 1.57079632679489661923132169163975144);
    y[0] = q.r;
    y[1] = 0;
    return q.quo;
}

/// |x| 小于 9π/4 时减 k 个 π/2
fn quick(x: f64, sign: bool, k: f64, pio2_1: f64, pio2_1t: f64, y: *[2]f64) i32 {
    const n: i32 = @intFromFloat(k);
    if (!sign) {
        const z = x - k * pio2_1;
        y[0] = z - k * pio2_1t;
        y[1] = (z - y[0]) - k * pio2_1t;
        return n;
    }
    const z = x + k * pio2_1;
    y[0] = z + k * pio2_1t;
    y[1] = (z - y[0]) + k * pio2_1t;
    return -n;
}

pub fn sin(x: f64) f64 {
    const ix = highWord(x) & 0x7fffffff;
    if (ix <= 0x3fe921fb) {
        if (ix < 0x3e500000) return x;
        return sinKernel(x, 0, false);
    }
    if (ix >= 0x7ff00000) return x - x;
    var y: [2]f64 = undefined;
    const n = remPio2(x, &y);
    return switch (n & 3) {
        0 => sinKernel(y[0], y[1], true),
        1 => cosKernel(y[0], y[1]),
        2 => -sinKernel(y[0], y[1], true),
        else => -cosKernel(y[0], y[1]),
    };
}

pub fn cos(x: f64) f64 {
    const ix = highWord(x) & 0x7fffffff;
    if (ix <= 0x3fe921fb) {
        if (ix < 0x3e46a09e) return 1.0;
        return cosKernel(x, 0);
    }
    if (ix >= 0x7ff00000) return x - x;
    var y: [2]f64 = undefined;
    const n = remPio2(x, &y);
    return switch (n & 3) {
        0 => cosKernel(y[0], y[1]),
        1 => -sinKernel(y[0], y[1], true),
        2 => -cosKernel(y[0], y[1]),
        else => sinKernel(y[0], y[1], true),
    };
}

pub fn acos(x: f64) f64 {
    const pio2_hi = 1.57079632679489655800e+00;
    const pio2_lo = 6.12323399573676603587e-17;
    const R = struct {
        fn r(z: f64) f64 {
            const pS0 = 1.66666666666666657415e-01;
            const pS1 = -3.25565818622400915405e-01;
            const pS2 = 2.01212532134862925881e-01;
            const pS3 = -4.00555345006794114027e-02;
            const pS4 = 7.91534994289814532176e-04;
            const pS5 = 3.47933107596021167570e-05;
            const qS1 = -2.40339491173441421878e+00;
            const qS2 = 2.02094576023350569471e+00;
            const qS3 = -6.88283971605453293030e-01;
            const qS4 = 7.70381505559019352791e-02;
            const p = z * (pS0 + z * (pS1 + z * (pS2 + z * (pS3 + z * (pS4 + z * pS5)))));
            const q = 1.0 + z * (qS1 + z * (qS2 + z * (qS3 + z * qS4)));
            return p / q;
        }
    }.r;
    const hx = highWord(x);
    const ix = hx & 0x7fffffff;
    if (ix >= 0x3ff00000) {
        if ((ix - 0x3ff00000) | lowWord(x) == 0) {
            if (hx >> 31 != 0) return 2 * pio2_hi + 0x1p-120;
            return 0;
        }
        return std.math.nan(f64);
    }
    if (ix < 0x3fe00000) {
        if (ix <= 0x3c600000) return pio2_hi + 0x1p-120;
        return pio2_hi - (x - (pio2_lo - x * R(x * x)));
    }
    if (hx >> 31 != 0) {
        const z = (1.0 + x) * 0.5;
        const s = @sqrt(z);
        const w = R(z) * s - pio2_lo;
        return 2 * (pio2_hi - (s + w));
    }
    const z = (1.0 - x) * 0.5;
    const s = @sqrt(z);
    const df = withLowWord(s, 0);
    const c = (z - df * df) / (s + df);
    const w = R(z) * s + c;
    return 2 * (df + w);
}

pub fn asin(x: f64) f64 {
    const half_pi = 1.57079632679489661923132169163975144;
    if (!std.math.isFinite(x) or x < -1.0 or x > 1.0) return std.math.nan(f64);
    if (x == 1.0) return half_pi;
    if (x == -1.0) return -half_pi;
    return half_pi - acos(x);
}

pub fn atan(x_in: f64) f64 {
    const atanhi = [_]f64{ 4.63647609000806093515e-01, 7.85398163397448278999e-01, 9.82793723247329054082e-01, 1.57079632679489655800e+00 };
    const atanlo = [_]f64{ 2.26987774529616870924e-17, 3.06161699786838301793e-17, 1.39033110312309984516e-17, 6.12323399573676603587e-17 };
    const aT = [_]f64{
        3.33333333333329318027e-01,  -1.99999999998764832476e-01, 1.42857142725034663711e-01,
        -1.11111104054623557880e-01, 9.09088713343650656196e-02,  -7.69187620504482999495e-02,
        6.66107313738753120669e-02,  -5.83357013379057348645e-02, 4.97687799461593236017e-02,
        -3.65315727442169155270e-02, 1.62858201153657823623e-02,
    };
    var x = x_in;
    var ix = highWord(x);
    const sign = ix >> 31 != 0;
    ix &= 0x7fffffff;
    var id: i32 = undefined;
    if (ix >= 0x44100000) { // |x| >= 2^66
        if (std.math.isNan(x)) return x;
        const z = atanhi[3] + 0x1p-120;
        return if (sign) -z else z;
    }
    if (ix < 0x3fdc0000) { // |x| < 0.4375
        if (ix < 0x3e400000) return x;
        id = -1;
    } else {
        x = @abs(x);
        if (ix < 0x3ff30000) {
            if (ix < 0x3fe60000) {
                id = 0;
                x = (2.0 * x - 1.0) / (2.0 + x);
            } else {
                id = 1;
                x = (x - 1.0) / (x + 1.0);
            }
        } else if (ix < 0x40038000) {
            id = 2;
            x = (x - 1.5) / (1.0 + 1.5 * x);
        } else {
            id = 3;
            x = -1.0 / x;
        }
    }
    const z = x * x;
    const w = z * z;
    const s1 = z * (aT[0] + w * (aT[2] + w * (aT[4] + w * (aT[6] + w * (aT[8] + w * aT[10])))));
    const s2 = w * (aT[1] + w * (aT[3] + w * (aT[5] + w * (aT[7] + w * aT[9]))));
    if (id < 0) return x - x * (s1 + s2);
    const k: usize = @intCast(id);
    const zz = atanhi[k] - (x * (s1 + s2) - atanlo[k] - x);
    return if (sign) -zz else zz;
}

pub fn atan2(y: f64, x: f64) f64 {
    const pi = 3.1415926535897931160E+00;
    const pi_lo = 1.2246467991473531772E-16;
    if (std.math.isNan(x) or std.math.isNan(y)) return x + y;
    var ix = highWord(x);
    var iy = highWord(y);
    const lx = lowWord(x);
    const ly = lowWord(y);
    if ((ix -% 0x3ff00000) | lx == 0) return atan(y); // x = 1
    const m = ((iy >> 31) & 1) | ((ix >> 30) & 2);
    ix &= 0x7fffffff;
    iy &= 0x7fffffff;
    if (iy | ly == 0) return switch (m) { // y = 0
        0, 1 => y,
        2 => pi,
        else => -pi,
    };
    if (ix | lx == 0) return if (m & 1 != 0) -pi / 2.0 else pi / 2.0; // x = 0
    if (ix == 0x7ff00000) { // x 是无穷
        if (iy == 0x7ff00000) return switch (m) {
            0 => pi / 4.0,
            1 => -pi / 4.0,
            2 => 3 * pi / 4.0,
            else => -3 * pi / 4.0,
        };
        return switch (m) {
            0 => 0.0,
            1 => -0.0,
            2 => pi,
            else => -pi,
        };
    }
    if (ix + (64 << 20) < iy or iy == 0x7ff00000) return if (m & 1 != 0) -pi / 2.0 else pi / 2.0;
    const z = if (m & 2 != 0 and iy + (64 << 20) < ix) 0 else atan(@abs(y / x));
    return switch (m) {
        0 => z,
        1 => -z,
        2 => pi - (z - pi_lo),
        else => (z - pi_lo) - pi,
    };
}

/// C 的 remquo（只给有限的 x、正的 y）：r = x - n·y，n 是 x / y 四舍六入五成双的整数，返回 r 和 n
fn remquo(x: f64, y: f64) struct { r: f64, quo: i32 } {
    const ax = @abs(x);
    var r = @rem(ax, y); // 精确
    var k = @round((ax - r) / y);
    if (r > y / 2 or (r == y / 2 and @mod(k, 2) == 1)) {
        r -= y;
        k += 1;
    }
    const n: i32 = @intFromFloat(@mod(k, 1 << 30));
    return if (x < 0) .{ .r = -r, .quo = -n } else .{ .r = r, .quo = n };
}

fn radians(a: f64) f64 {
    return a * 3.14159265358979323846264338327950288 / 180.0;
}

/// 正弦（角度制），90° 的倍数精确（上游 sind）
pub fn sind(x: f64) f64 {
    if (!std.math.isFinite(x)) return std.math.nan(f64);
    if (x < 0) return -sind(-x);
    const q = remquo(x, 90);
    const xr = radians(q.r);
    return switch (@mod(q.quo, 4)) {
        0 => sin(xr),
        1 => cos(xr),
        2 => -sin(xr),
        else => -cos(xr),
    };
}

/// 余弦（角度制），90° 的倍数精确（上游 cosd）
pub fn cosd(x: f64) f64 {
    return sind(x + 90.0);
}

const testing = std.testing;

test "三角函数：和标准库接近、90° 的倍数精确" {
    var x: f64 = -20;
    while (x < 20) : (x += 0.137) {
        try testing.expectApproxEqAbs(@sin(x), sin(x), 1e-15);
        try testing.expectApproxEqAbs(@cos(x), cos(x), 1e-15);
        try testing.expectApproxEqAbs(std.math.atan2(x, 1.3), atan2(x, 1.3), 1e-15);
        try testing.expectApproxEqAbs(std.math.atan2(-1.3, x), atan2(-1.3, x), 1e-15);
    }
    var c: f64 = -1;
    while (c <= 1) : (c += 0.01) try testing.expectApproxEqAbs(std.math.acos(c), acos(c), 1e-15);
    try testing.expectEqual(@as(f64, 0), acos(1));
    try testing.expectEqual(@as(f64, 1), sind(90));
    try testing.expectEqual(@as(f64, 0), sind(180));
    try testing.expectEqual(@as(f64, -1), cosd(180));
    try testing.expectEqual(@as(f64, 0), cosd(270));
    try testing.expectEqual(@as(f64, -1), sind(-450));
    try testing.expectApproxEqAbs(@as(f64, 0.5), sind(30), 1e-15);
    try testing.expectApproxEqAbs(@as(f64, 0.5), cosd(300), 1e-15);
}
