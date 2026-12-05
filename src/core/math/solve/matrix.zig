//! 稠密矩阵（行主序、f64、大小运行时定）和向量小工具：非线性求解的雅可比和 QR 用。
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Matrix = struct {
    rows: usize,
    cols: usize,
    data: []f64,

    /// 全零矩阵
    pub fn init(gpa: Allocator, rows: usize, cols: usize) Allocator.Error!Matrix {
        const data = try gpa.alloc(f64, rows * cols);
        @memset(data, 0);
        return .{ .rows = rows, .cols = cols, .data = data };
    }
    pub fn deinit(m: *Matrix, gpa: Allocator) void {
        gpa.free(m.data);
        m.* = undefined;
    }
    pub fn clone(m: Matrix, gpa: Allocator) Allocator.Error!Matrix {
        return .{ .rows = m.rows, .cols = m.cols, .data = try gpa.dupe(f64, m.data) };
    }

    pub fn at(m: Matrix, i: usize, j: usize) f64 {
        return m.data[i * m.cols + j];
    }
    pub fn ptr(m: Matrix, i: usize, j: usize) *f64 {
        return &m.data[i * m.cols + j];
    }
    pub fn row(m: Matrix, i: usize) []f64 {
        return m.data[i * m.cols ..][0..m.cols];
    }
    pub fn fill(m: Matrix, v: f64) void {
        @memset(m.data, v);
    }

    /// out = m x
    pub fn mulVec(m: Matrix, x: []const f64, out: []f64) void {
        std.debug.assert(x.len == m.cols and out.len == m.rows);
        for (out, 0..) |*o, i| o.* = dot(m.row(i), x);
    }

    /// out = mᵀ x
    pub fn mulTransVec(m: Matrix, x: []const f64, out: []f64) void {
        std.debug.assert(x.len == m.rows and out.len == m.cols);
        @memset(out, 0);
        for (x, 0..) |xi, i| {
            if (xi == 0) continue;
            for (out, m.row(i)) |*o, a| o.* += a * xi;
        }
    }

    pub fn transpose(m: Matrix, gpa: Allocator) Allocator.Error!Matrix {
        var t = try init(gpa, m.cols, m.rows);
        for (0..m.rows) |i| for (0..m.cols) |j| {
            t.ptr(j, i).* = m.at(i, j);
        };
        return t;
    }
};

pub fn dot(a: []const f64, b: []const f64) f64 {
    std.debug.assert(a.len == b.len);
    var s: f64 = 0;
    for (a, b) |x, y| s += x * y;
    return s;
}

pub fn norm(a: []const f64) f64 {
    return @sqrt(dot(a, a));
}

pub fn normInf(a: []const f64) f64 {
    var m: f64 = 0;
    for (a) |x| m = @max(m, @abs(x));
    return m;
}

/// y += k x
pub fn axpy(k: f64, x: []const f64, y: []f64) void {
    for (x, y) |a, *b| b.* += k * a;
}

pub fn scale(k: f64, x: []f64) void {
    for (x) |*a| a.* *= k;
}

test "稠密矩阵：乘向量、转置乘" {
    const gpa = std.testing.allocator;
    var m = try Matrix.init(gpa, 2, 3);
    defer m.deinit(gpa);
    @memcpy(m.data, &[_]f64{ 1, 2, 3, 4, 5, 6 });
    var out: [2]f64 = undefined;
    m.mulVec(&.{ 1, 0, -1 }, &out);
    try std.testing.expectEqualSlices(f64, &.{ -2, -2 }, &out);
    var out2: [3]f64 = undefined;
    m.mulTransVec(&.{ 1, 1 }, &out2);
    try std.testing.expectEqualSlices(f64, &.{ 5, 7, 9 }, &out2);
    var t = try m.transpose(gpa);
    defer t.deinit(gpa);
    try std.testing.expectEqual(@as(f64, 6), t.at(2, 1));
}
