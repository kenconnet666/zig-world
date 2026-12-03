//! 路径的 GPU 数据（Slug 算法，Eric Lengyel，MIT / Apache-2.0，专利已捐给公有领域；参考实现 C:\code\refs\Slug）：
//! 曲线表（每条曲线 6 个 float）和每条路径的条带记录（格式见 canvas.slang 的 `pathCoverage`）。
//! 只追加：字形、图标加进来一次，之后每帧直接引用；渲染器每帧把新追加的尾部同步到 GPU。
//! 超过预算时整体清空、代数加一（`reset`）：用路径的一方（画布的图标表、文字后端的字形表）按代数判断 id 失效、画到时重新加，
//! 等于只留下还在用的；渲染器看到代数变了换新的 GPU 缓冲（旧的等在飞的帧用完再销毁）。
//! 移植自 world_engine `crates/canvas/src/outline.rs`。
const std = @import("std");
const path = @import("path.zig");
const Rect = @import("geometry.zig").Rect;

/// 加进来的一条路径
pub const OutlineId = struct {
    /// 记录在 words 里的起点
    word: u32,
    /// 路径自己坐标系下的包围盒
    bounds: Rect,
};

/// 单个方向上最多多少个条带
const max_bands = 16;

pub const OutlineStore = struct {
    gpa: std.mem.Allocator,
    /// 每条曲线 6 个 float：p1 p2 p3
    curves: std.ArrayList(f32) = .empty,
    words: std.ArrayList(u32) = .empty,
    /// 清空过几次：之前发出的 OutlineId 只在同一代里有效
    generation: u32 = 0,

    pub fn init(gpa: std.mem.Allocator) OutlineStore {
        return .{ .gpa = gpa };
    }

    /// 曲线表和条带记录一共多少字节（GPU 上也是这么多）
    pub fn bytes(s: *const OutlineStore) usize {
        return s.curves.items.len * @sizeOf(f32) + s.words.items.len * @sizeOf(u32);
    }

    /// 全部清掉、代数加一（保留容量）
    pub fn reset(s: *OutlineStore) void {
        s.curves.clearRetainingCapacity();
        s.words.clearRetainingCapacity();
        s.generation +%= 1;
    }

    pub fn deinit(s: *OutlineStore) void {
        s.curves.deinit(s.gpa);
        s.words.deinit(s.gpa);
    }

    /// 加一条路径；空路径返回 null
    pub fn add(s: *OutlineStore, curves: []const path.Curve) error{OutOfMemory}!?OutlineId {
        if (curves.len == 0) return null;
        const gpa = s.gpa;
        const base: u32 = @intCast(s.curves.items.len / 6);
        const curve_start = s.curves.items.len;
        const word_start = s.words.items.len;
        errdefer {
            s.curves.shrinkRetainingCapacity(curve_start);
            s.words.shrinkRetainingCapacity(word_start);
        }
        try s.curves.ensureUnusedCapacity(gpa, curves.len * 6);
        for (curves) |c| for (c) |p| s.curves.appendSliceAssumeCapacity(&.{ p[0], p[1] });
        const b = path.bounds(curves);
        const w = @max(b.width(), 1e-6);
        const h = @max(b.height(), 1e-6);
        // 条带数随曲线数增长：每个条带里的曲线越少，像素着色器的循环越短
        const n: usize = std.math.clamp(@as(usize, @intFromFloat(@ceil(@sqrt(@as(f32, @floatFromInt(curves.len)))))), 1, max_bands);
        const scale: [2]f32 = .{ @as(f32, @floatFromInt(n)) / w, @as(f32, @floatFromInt(n)) / h };
        const offset: [2]f32 = .{ -b.min[0] * scale[0], -b.min[1] * scale[1] };
        // 条带之间稍微重叠，免得落在边界上的曲线被漏掉
        const eps = @max(w, h) / 1024;

        const start: u32 = @intCast(s.words.items.len);
        // 下标相对这条路径的第一条曲线；每个 32 位字存 4、2 或 1 个，下标宽度覆盖整条路径。
        const packing: u2 = if (curves.len <= 256) 2 else if (curves.len <= 65536) 1 else 0;
        const lanes = @as(usize, 1) << packing;
        const bits = @as(u32, 32) >> packing;
        try s.words.appendSlice(gpa, &.{ @as(u32, @intCast(n)) | (@as(u32, packing) << 8), base, @bitCast(scale[0]), @bitCast(scale[1]), @bitCast(offset[0]), @bitCast(offset[1]) });
        const table = s.words.items.len;
        try s.words.appendNTimes(gpa, 0, 2 * 2 * n);
        // 横条带（按最大 x 从大到小）在前，竖条带（按最大 y 从大到小）在后
        var list: std.ArrayList(struct { key: f32, index: u32 }) = .empty;
        defer list.deinit(gpa);
        for (0..2) |axis| {
            // axis 0：横条带，按 y 分段、排 x；axis 1：竖条带，按 x 分段、排 y
            const along: usize = 1 - axis; // 分段用的坐标
            const lo_edge = if (axis == 0) b.min[1] else b.min[0];
            const extent = if (axis == 0) h else w;
            for (0..n) |k| {
                const lo = lo_edge + extent * @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(n)) - eps;
                const hi = lo_edge + extent * @as(f32, @floatFromInt(k + 1)) / @as(f32, @floatFromInt(n)) + eps;
                list.clearRetainingCapacity();
                for (curves, 0..) |c, i| {
                    // @Vector 不能用运行时下标：先转数组
                    const p0: [2]f32 = c[0];
                    const p1: [2]f32 = c[1];
                    const p2: [2]f32 = c[2];
                    // 和射线平行的直线没有贡献
                    if (p0[along] == p1[along] and p1[along] == p2[along]) continue;
                    const cmin = @min(p0[along], p1[along], p2[along]);
                    const cmax = @max(p0[along], p1[along], p2[along]);
                    if (cmin > hi or cmax < lo) continue;
                    try list.append(gpa, .{ .key = @max(p0[axis], p1[axis], p2[axis]), .index = @intCast(i) });
                }
                std.mem.sort(@TypeOf(list.items[0]), list.items, {}, struct {
                    fn gt(_: void, x: @TypeOf(list.items[0]), y: @TypeOf(list.items[0])) bool {
                        return x.key > y.key;
                    }
                }.gt);
                const slot = table + (axis * n + k) * 2;
                s.words.items[slot] = @intCast(list.items.len);
                s.words.items[slot + 1] = @intCast(s.words.items.len);
                try s.words.ensureUnusedCapacity(gpa, @divCeil(list.items.len, lanes));
                var groups = std.mem.window(@TypeOf(list.items[0]), list.items, lanes, lanes);
                while (groups.next()) |group| {
                    var word: u32 = 0;
                    for (group, 0..) |entry, lane| word |= entry.index << @intCast(lane * bits);
                    s.words.appendAssumeCapacity(word);
                }
            }
        }
        return .{ .word = start, .bounds = b };
    }
};

test "条带记录：格式、横条带里没有水平边、按最大 x 从大到小" {
    const t = std.testing;
    var store: OutlineStore = .init(t.allocator);
    defer store.deinit();
    var b: path.Builder = .init(t.allocator, 0.01);
    defer b.deinit();
    b.rect(Rect.xywh(0, 0, 10, 10));
    const id = (try store.add(try b.finish())).?;
    const w = store.words.items;
    const s = id.word;
    try t.expectEqual(2 | (2 << 8), w[s]);
    try t.expectEqual(0, w[s + 1]);
    const count = w[s + 6];
    const start = w[s + 7];
    try t.expectEqual(2, count);
    const x0 = store.curves.items[(w[start] & 255) * 6];
    const x1 = store.curves.items[((w[start] >> 8) & 255) * 6];
    try t.expect(x0 >= x1);
    try t.expectEqual(Rect.xywh(0, 0, 10, 10), id.bounds);
    try t.expectEqual(null, try store.add(&.{}));
}
