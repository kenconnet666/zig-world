//! 排版基准：典型界面形状的树（列容器里若干行，每行有图标、两段文字、按钮一样的盒子），每帧冷缓存从头排一遍
//! （即时模式每帧重建节点，缓存是空的），临时内存用帧 arena。`zig build bench-layout -Doptimize=ReleaseFast`。
const std = @import("std");
const layout = @import("ui").layout;
const Style = layout.Style;
const Size = layout.Size;

const Node = struct {
    style: Style,
    first_child: u32 = 0,
    child_count: u32 = 0,
    /// 叶子的"文字"宽度（每 10 像素一段，可以在段之间换行）
    text_width: f32 = 0,
    cache: layout.Cache = .{},
    unrounded: layout.Layout = .{},
    final: layout.Layout = .{},
};

const Tree = struct {
    nodes: std.ArrayList(Node) = .empty,
    children: std.ArrayList(u32) = .empty,
    arena: std.mem.Allocator,
    /// 一帧里的调用统计（看重复量了多少次）
    calls: usize = 0,
    leaf_measures: usize = 0,
    flex_runs: usize = 0,
    /// 只在统计那一遍计数（计时的那些遍不加额外的缓存查询）
    counting: bool = false,

    pub fn childCount(t: *Tree, n: u32) usize {
        return t.nodes.items[n].child_count;
    }
    pub fn childAt(t: *Tree, n: u32, i: usize) u32 {
        return t.children.items[t.nodes.items[n].first_child + i];
    }
    pub fn style(t: *Tree, n: u32) *const Style {
        return &t.nodes.items[n].style;
    }
    pub fn setUnroundedLayout(t: *Tree, n: u32, l: layout.Layout) void {
        t.nodes.items[n].unrounded = l;
    }
    pub fn unroundedLayout(t: *Tree, n: u32) layout.Layout {
        return t.nodes.items[n].unrounded;
    }
    pub fn setFinalLayout(t: *Tree, n: u32, l: layout.Layout) void {
        t.nodes.items[n].final = l;
    }
    pub fn cache(t: *Tree, n: u32) *layout.Cache {
        return &t.nodes.items[n].cache;
    }
    pub fn allocator(t: *Tree) std.mem.Allocator {
        return t.arena;
    }
    pub fn computeChildLayout(t: *Tree, n: u32, inputs: layout.LayoutInput) layout.Error!layout.LayoutOutput {
        if (t.counting) {
            t.calls += 1;
            if (t.nodes.items[n].child_count > 0 and t.nodes.items[n].cache.get(&inputs) == null) t.flex_runs += 1;
        }
        return layout.computeCachedLayout(t, n, inputs);
    }
    pub fn measureLeaf(t: *Tree, n: u32, inputs: layout.LayoutInput) layout.LayoutOutput {
        if (t.counting) t.leaf_measures += 1;
        return layout.computeLeaf(inputs, &t.nodes.items[n].style, Text{ .width = t.nodes.items[n].text_width });
    }
};

/// 假的文字：宽 width，按 10 像素一段折行，行高 16
const Text = struct {
    width: f32,
    pub fn measure(m: Text, known: Size(?f32), available: Size(layout.AvailableSpace)) Size(f32) {
        const w = known.width orelse switch (available.width) {
            .min_content => @min(m.width, 10),
            .max_content => m.width,
            .definite => |v| @max(@min(v, m.width), @min(m.width, 10)),
        };
        const lines = if (w <= 0) 1 else @ceil(m.width / w);
        return .{ .width = w, .height = known.height orelse (lines * 16) };
    }
};

fn add(t: *Tree, gpa: std.mem.Allocator, style: Style, text_width: f32) !u32 {
    try t.nodes.append(gpa, .{ .style = style, .text_width = text_width });
    return @intCast(t.nodes.items.len - 1);
}

/// rows 行，每行：图标（固定 16×16）+ 伸缩的标题 + 次要文字 + 按钮（内边距 + 文字）
fn buildTree(t: *Tree, gpa: std.mem.Allocator, rows: usize) !u32 {
    const root = try add(t, gpa, .{ .flex_direction = .column, .size = .{ .width = .{ .length = 1200 }, .height = .auto }, .padding = .splat(.{ .length = 8 }), .gap = .{ .width = .zero, .height = .{ .length = 4 } } }, 0);
    var row_ids: std.ArrayList(u32) = .empty;
    defer row_ids.deinit(gpa);
    for (0..rows) |_| {
        const row = try add(t, gpa, .{ .align_items = .center, .padding = .{ .left = .{ .length = 12 }, .right = .{ .length = 12 }, .top = .{ .length = 6 }, .bottom = .{ .length = 6 } }, .gap = .splat(.{ .length = 8 }) }, 0);
        try row_ids.append(gpa, row);
        const icon = try add(t, gpa, .{ .size = .{ .width = .{ .length = 16 }, .height = .{ .length = 16 } }, .flex_shrink = 0 }, 0);
        const title = try add(t, gpa, .{ .flex_grow = 1, .min_size = .{ .width = .{ .length = 0 }, .height = .auto } }, 240);
        const sub = try add(t, gpa, .{}, 120);
        const button = try add(t, gpa, .{ .padding = .{ .left = .{ .length = 12 }, .right = .{ .length = 12 }, .top = .{ .length = 4 }, .bottom = .{ .length = 4 } }, .border = .splat(.{ .length = 1 }) }, 0);
        const label = try add(t, gpa, .{}, 40);
        // 子节点表：行的四个孩子连续放，按钮的一个孩子
        t.nodes.items[row].first_child = @intCast(t.children.items.len);
        t.nodes.items[row].child_count = 4;
        try t.children.appendSlice(gpa, &.{ icon, title, sub, button });
        t.nodes.items[button].first_child = @intCast(t.children.items.len);
        t.nodes.items[button].child_count = 1;
        try t.children.append(gpa, label);
    }
    t.nodes.items[root].first_child = @intCast(t.children.items.len);
    t.nodes.items[root].child_count = @intCast(rows);
    try t.children.appendSlice(gpa, row_ids.items);
    return root;
}

fn invalidateSubtree(t: *Tree, n: u32) void {
    t.nodes.items[n].cache = .{};
    for (0..t.childCount(n)) |i| invalidateSubtree(t, t.childAt(n, i));
}

fn bench(gpa: std.mem.Allocator, io: std.Io, rows: usize) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    var t: Tree = .{ .arena = arena_state.allocator() };
    defer {
        t.nodes.deinit(gpa);
        t.children.deinit(gpa);
    }
    const root = try buildTree(&t, gpa, rows);
    var samples: [200]u64 = undefined;
    for (&samples) |*s| {
        for (t.nodes.items) |*n| n.cache = .{};
        _ = arena_state.reset(.retain_capacity);
        const start = std.Io.Clock.awake.now(io);
        try layout.computeRootLayout(&t, root, .{ .width = .{ .definite = 1280 }, .height = .{ .definite = 800 } });
        layout.roundLayout(&t, root);
        s.* = @intCast(start.durationTo(std.Io.Clock.awake.now(io)).nanoseconds);
    }
    std.mem.sort(u64, &samples, {}, std.sort.asc(u64));
    t.counting = true;
    for (t.nodes.items) |*n| n.cache = .{};
    try layout.computeRootLayout(&t, root, .{ .width = .{ .definite = 1280 }, .height = .{ .definite = 800 } });
    std.debug.print("  cold frame: {d} computeChildLayout calls, {d} flex runs (cache misses), {d} leaf measures\n", .{ t.calls, t.flex_runs, t.leaf_measures });
    t.counting = false;

    // 缓存跨帧保留、每帧只有一行变了（清掉这一行的子树和祖先的缓存）：界面稳定时的常见情况
    var warm: [200]u64 = undefined;
    for (&warm, 0..) |*s, k| {
        const row = t.children.items[t.nodes.items[root].first_child + (k * 7) % rows];
        invalidateSubtree(&t, row);
        t.nodes.items[root].cache = .{};
        _ = arena_state.reset(.retain_capacity);
        const start = std.Io.Clock.awake.now(io);
        try layout.computeRootLayout(&t, root, .{ .width = .{ .definite = 1280 }, .height = .{ .definite = 800 } });
        layout.roundLayout(&t, root);
        s.* = @intCast(start.durationTo(std.Io.Clock.awake.now(io)).nanoseconds);
    }
    std.mem.sort(u64, &warm, {}, std.sort.asc(u64));
    std.debug.print("  one row changed per frame (caches kept): median {d:.3} ms\n", .{@as(f64, @floatFromInt(warm[100])) / 1e6});
    const last = t.nodes.items[t.nodes.items.len - 1].final;
    std.debug.print("{d} nodes: layout median {d:.3} ms, min {d:.3} ms (last node at {d},{d} {d}x{d}, root height {d})\n", .{
        t.nodes.items.len,
        @as(f64, @floatFromInt(samples[100])) / 1e6,
        @as(f64, @floatFromInt(samples[0])) / 1e6,
        last.location.x,
        last.location.y,
        last.size.width,
        last.size.height,
        t.nodes.items[root].final.size.height,
    });
}

pub fn main(init: std.process.Init) !void {
    try bench(init.gpa, init.io, 166); // ≈1000 个节点
    try bench(init.gpa, init.io, 1666); // ≈1 万个节点
}
