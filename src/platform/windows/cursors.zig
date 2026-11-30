//! 系统没有的光标，程序化画成带透明通道的位图光标，按窗口的 DPI 出不同大小：
//! 抓手、握拳、放大镜（加 / 减）、复制（箭头加小加号）、链接（箭头加弯箭头）、竖排文字。
//! 移植自 world_engine `platform/windows/cursors.rs`。
//!
//! 形状在 32×32 的设计坐标里用有符号距离场拼（圆角矩形、胶囊、圆环、多边形），按像素算抗锯齿；白色填充加黑色描边，
//! 浅色深色背景上都看得清。光标用内存里的 `.cur` 数据（热点 + 带 32 位通道的 DIB）交给 `CreateIconFromResourceEx`。
const std = @import("std");
const win = @import("win32.zig");
const root = @import("../root.zig");

/// 设计坐标的边长
const design: f32 = 32;
/// 描边的宽度（设计坐标，画在形状外面；32 像素时 1 像素，和系统箭头一样）。
/// Rust 版描边按半宽 1.1 骑在边缘上，半径不到 1.1 的细笔画（竖排文字、放大镜里的加减号）全是黑的，深色背景上看不见；
/// 改成形状本身是白的、描边在外（自己定的）
const outline: f32 = 1.0;

const P = @Vector(2, f32);

fn len(v: P) f32 {
    return @sqrt(@reduce(.Add, v * v));
}

/// 点到线段的距离减半径：胶囊的有符号距离
fn capsule(p: P, a: P, b: P, r: f32) f32 {
    const pa = p - a;
    const ba = b - a;
    const l2 = @reduce(.Add, ba * ba);
    const k: f32 = if (l2 == 0) 0 else std.math.clamp(@reduce(.Add, pa * ba) / l2, 0, 1);
    return len(pa - ba * @as(P, @splat(k))) - r;
}

/// 圆角矩形的有符号距离（中心、半宽半高、圆角半径）
fn roundBox(p: P, c: P, half: P, r: f32) f32 {
    const q = @abs(p - c) - half + @as(P, @splat(r));
    return len(@max(q, @as(P, @splat(0)))) + @min(@max(q[0], q[1]), 0) - r;
}

/// 圆环：中心、半径、环的半宽
fn ring(p: P, c: P, radius: f32, half_width: f32) f32 {
    return @abs(len(p - c) - radius) - half_width;
}

/// 多边形的有符号距离（顶点按顺序给，自动闭合）
fn polygon(p: P, pts: []const P) f32 {
    var d = std.math.floatMax(f32);
    var inside = false;
    for (pts, 0..) |a, i| {
        const b = pts[(i + 1) % pts.len];
        d = @min(d, capsule(p, a, b, 0));
        // 射线法判断在不在里面
        if ((a[1] > p[1]) != (b[1] > p[1]) and p[0] < (b[0] - a[0]) * (p[1] - a[1]) / (b[1] - a[1]) + a[0]) inside = !inside;
    }
    return if (inside) -d else d;
}

/// 自绘的光标形状
pub const Shape = enum {
    grab,
    grabbing,
    zoom_in,
    zoom_out,
    copy,
    alias,
    vertical_text,

    /// 自绘的形状；系统有的光标返回 null
    pub fn of(c: root.Cursor) ?Shape {
        return switch (c) {
            .grab => .grab,
            .grabbing => .grabbing,
            .zoom_in => .zoom_in,
            .zoom_out => .zoom_out,
            .copy => .copy,
            .alias => .alias,
            .vertical_text => .vertical_text,
            else => null,
        };
    }

    /// 热点（设计坐标）
    fn hotspot(s: Shape) P {
        return switch (s) {
            .grab, .grabbing, .vertical_text => .{ 16, 16 },
            .zoom_in, .zoom_out => .{ 13, 13 },
            .copy, .alias => .{ 7, 4 },
        };
    }

    /// 整个形状的有符号距离（负数在里面）
    fn distance(s: Shape, p: P) f32 {
        switch (s) {
            .grabbing => {
                // 握拳：手掌加一排指节和拇指
                var d = roundBox(p, .{ 16, 19.5 }, .{ 7.5, 5.5 }, 3);
                // 指节之间留缝，描边把缝填成黑线
                for ([_]f32{ 10.5, 14, 17.5, 21 }) |x| d = @min(d, capsule(p, .{ x, 13.4 }, .{ x, 14.6 }, 1.5));
                return @min(d, capsule(p, .{ 9, 18 }, .{ 11.5, 16 }, 1.8));
            },
            .grab => {
                // 张开：手掌加四根手指和拇指
                var d = roundBox(p, .{ 16, 20 }, .{ 7, 6.5 }, 3);
                for ([_][2]f32{ .{ 10.5, 9 }, .{ 14, 6 }, .{ 17.5, 6 }, .{ 21, 9 } }) |f| d = @min(d, capsule(p, .{ f[0], 15 }, .{ f[0], f[1] }, 1.35));
                return @min(d, capsule(p, .{ 9.5, 20 }, .{ 5.5, 15 }, 1.8));
            },
            .zoom_in, .zoom_out => {
                // 放大镜：镜片环加手柄；镜片里的加号 / 减号单独画（环内是透明的）
                const lens = ring(p, .{ 13, 13 }, 7, 1.4);
                const handle = capsule(p, .{ 18.5, 18.5 }, .{ 26, 26 }, 1.9);
                const bar = capsule(p, .{ 9.5, 13 }, .{ 16.5, 13 }, 0.9);
                const d = @min(lens, handle, bar);
                return if (s == .zoom_in) @min(d, capsule(p, .{ 13, 9.5 }, .{ 13, 16.5 }, 0.9)) else d;
            },
            .copy, .alias => {
                const arrow = polygon(p, &.{ .{ 7, 4 }, .{ 7, 24 }, .{ 12, 19.5 }, .{ 15.5, 27 }, .{ 18.5, 25.5 }, .{ 15, 18.5 }, .{ 21.5, 18.5 } });
                const badge = if (s == .copy)
                    // 右下角的加号
                    @min(capsule(p, .{ 22, 25 }, .{ 28, 25 }, 1.3), capsule(p, .{ 25, 22 }, .{ 25, 28 }, 1.3))
                else
                    // 右下角的弯箭头：一横、一竖、箭头尖
                    @min(capsule(p, .{ 21.5, 28 }, .{ 25, 28 }, 1.2), capsule(p, .{ 25, 28 }, .{ 25, 23 }, 1.2), polygon(p, &.{ .{ 25, 19.5 }, .{ 28.5, 23.5 }, .{ 21.5, 23.5 } }));
                return @min(arrow, badge);
            },
            // 横过来的 I 形：一横加两端的短竖
            .vertical_text => return @min(capsule(p, .{ 7, 16 }, .{ 25, 16 }, 1), capsule(p, .{ 7, 11 }, .{ 7, 21 }, 1), capsule(p, .{ 25, 11 }, .{ 25, 21 }, 1)),
        }
    }
};

/// 抗锯齿的覆盖率：`d` 是距离（设计坐标），`px` 是一个像素有多大
fn coverage(d: f32, px: f32) f32 {
    return std.math.clamp(0.5 - d / px, 0, 1);
}

/// 光标的像素写进 out（BGRA，预乘透明度，自上而下，size×size）
fn pixels(size: u32, shape: Shape, out: []u8) void {
    std.debug.assert(out.len == size * size * 4);
    const px = design / @as(f32, @floatFromInt(size));
    for (0..size) |y| for (0..size) |x| {
        const p: P = .{ (@as(f32, @floatFromInt(x)) + 0.5) * px, (@as(f32, @floatFromInt(y)) + 0.5) * px };
        var d = shape.distance(p);
        if (std.math.isNan(d)) d = std.math.floatMax(f32);
        const alpha = coverage(d - outline, px);
        // 形状本身是白的，外面一圈黑；预乘后黑色的通道是 0，所以只有白色部分有颜色
        const white = @min(coverage(d, px), alpha);
        const c: u8 = @intFromFloat(@round(white * 255));
        const o = (y * size + x) * 4;
        out[o..][0..4].* = .{ c, c, c, @intFromFloat(@round(alpha * 255)) };
    };
}

/// 内存里的 `.cur` 数据的长度：热点 4 + 位图信息头 40 + 颜色 + 与掩码（每行补齐到 4 字节）
fn resourceLen(size: u32) usize {
    return 4 + 40 + size * size * 4 + (size + 31) / 32 * 4 * size;
}

/// 内存里的 `.cur` 数据：热点（两个 u16）+ 带通道的 DIB（高度写实际的两倍，后面跟一张全 0 的与掩码）
fn cursorResource(size: u32, shape: Shape, data: []u8) void {
    std.debug.assert(data.len == resourceLen(size));
    @memset(data, 0);
    const scale = @as(f32, @floatFromInt(size)) / design;
    const hot = shape.hotspot() * @as(P, @splat(scale));
    std.mem.writeInt(u16, data[0..2], @intFromFloat(hot[0]), .little);
    std.mem.writeInt(u16, data[2..4], @intFromFloat(hot[1]), .little);
    // BITMAPINFOHEADER：大小、宽、高（含掩码）、平面数、位深，其余 0
    std.mem.writeInt(u32, data[4..8], 40, .little);
    std.mem.writeInt(i32, data[8..12], @intCast(size), .little);
    std.mem.writeInt(i32, data[12..16], @intCast(size * 2), .little);
    std.mem.writeInt(u16, data[16..18], 1, .little);
    std.mem.writeInt(u16, data[18..20], 32, .little);
    // 颜色：先自上而下画在后面，再把行倒过来（DIB 是自下而上的）
    const row = size * 4;
    const color = data[44..][0 .. size * row];
    pixels(size, shape, color);
    for (0..size / 2) |y| {
        const a = color[y * row ..][0..row];
        const b = color[(size - 1 - y) * row ..][0..row];
        for (a, b) |*x, *z| std.mem.swap(u8, x, z);
    }
}

// 生成过的光标（形状 × 大小）；进程活着就一直留着，窗口线程之间共用
var cache_lock: win.Lock = .{};
var cache: [32]struct { shape: Shape, size: u32, handle: win.HCURSOR } = undefined;
var cache_len: usize = 0;

/// 取（或第一次生成）某个 DPI 下的自绘光标；失败返回 null
pub fn get(shape: Shape, dpi: u32) ?win.HCURSOR {
    const size: u32 = @intCast(@max(win.GetSystemMetricsForDpi(win.SM_CXCURSOR, dpi), 16));
    cache_lock.lock();
    defer cache_lock.unlock();
    for (cache[0..cache_len]) |e| if (e.shape == shape and e.size == size) return e.handle;
    const data = std.heap.page_allocator.alloc(u8, resourceLen(size)) catch return null;
    defer std.heap.page_allocator.free(data);
    cursorResource(size, shape, data);
    // 系统复制数据；第三个参数 FALSE 表示光标，版本固定 0x00030000
    const handle: win.HCURSOR = @ptrCast(win.CreateIconFromResourceEx(data.ptr, @intCast(data.len), 0, 0x00030000, @intCast(size), @intCast(size), 0) orelse return null);
    if (cache_len < cache.len) {
        cache[cache_len] = .{ .shape = shape, .size = size, .handle = handle };
        cache_len += 1;
    }
    return handle;
}

const t = std.testing;

fn testPixels(size: comptime_int, shape: Shape) [size * size * 4]u8 {
    var out: [size * size * 4]u8 = undefined;
    pixels(size, shape, &out);
    return out;
}

fn opaqueCount(shape: Shape) usize {
    const px = testPixels(32, shape);
    var n: usize = 0;
    var i: usize = 3;
    while (i < px.len) : (i += 4) n += @intFromBool(px[i] > 0);
    return n;
}

fn topRow(shape: Shape) usize {
    const px = testPixels(32, shape);
    for (0..32) |y| for (0..32) |x| if (px[(y * 32 + x) * 4 + 3] > 0) return y;
    unreachable;
}

test "自绘光标：每种形状角落透明、画了东西、热点在图里" {
    for (std.enums.values(Shape)) |s| {
        const px = testPixels(32, s);
        try t.expectEqual(0, px[3]);
        try t.expect(opaqueCount(s) > 40);
        const h = s.hotspot();
        try t.expect(h[0] >= 0 and h[0] < design and h[1] >= 0 and h[1] < design);
    }
}

test "自绘光标：张开的手掌心是不透明的白，比握拳高；放大镜比缩小镜多一竖" {
    const px = testPixels(32, .grab);
    const c = (20 * 32 + 16) * 4;
    try t.expectEqualSlices(u8, &.{ 255, 255, 255, 255 }, px[c..][0..4]);
    try t.expect(topRow(.grab) < topRow(.grabbing));
    try t.expect(opaqueCount(.zoom_in) > opaqueCount(.zoom_out));
}

test "自绘光标：资源的长度和头部，系统接受，不同 DPI 各一个并缓存" {
    var data: [4 + 40 + 32 * 32 * 4 + 32 * 4]u8 = undefined;
    try t.expectEqual(data.len, resourceLen(32));
    cursorResource(32, .grab, &data);
    try t.expectEqual(16, std.mem.readInt(u16, data[0..2], .little));
    try t.expectEqual(32, std.mem.readInt(u32, data[8..12], .little));
    // 高度把掩码也算上
    try t.expectEqual(64, std.mem.readInt(u32, data[12..16], .little));
    for ([_]u32{ 96, 144, 192 }) |dpi| for (std.enums.values(Shape)) |s| {
        const h = get(s, dpi) orelse return error.CursorRejected;
        try t.expectEqual(h, get(s, dpi).?);
    };
}
