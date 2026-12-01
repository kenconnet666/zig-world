//! 浮层贴着锚点定位（纯函数）：移植自 vue-tsx-pro `utils/dom/floating.ts` 的 computePlacement（自己定的：对面早先用
//! @floating-ui/dom，后来换成了这一版，我们对齐的是对面的行为，所以移植它而不是 floating-ui；规则同对面）：
//! 1. 按想要的一侧放；放不下换对侧（cross_axis_fallback 时再试垂直的两侧）；都放不下选溢出最少的一侧；
//! 2. 沿着对齐的方向挪回视口（离边缘至少 padding）；
//! 3. 箭头对准锚点的中间，但不画到浮层两端的圆角外；
//! 4. 报告这一侧能用的高度（菜单、选项列表限高用）。
//! start / end 是逻辑方向：从右到左排版时上下弹出的 start 贴锚点的右边。坐标都是物理像素，结果取整到像素（文字、细边框不发虚）。
const std = @import("std");

pub const Side = enum {
    top,
    right,
    bottom,
    left,

    pub fn opposite(s: Side) Side {
        return switch (s) {
            .top => .bottom,
            .bottom => .top,
            .left => .right,
            .right => .left,
        };
    }
    pub fn isVertical(s: Side) bool {
        return s == .top or s == .bottom;
    }
};

pub const Align = enum { start, center, end };

/// 想要的位置：一侧 + 对齐
pub const Placement = struct { side: Side, @"align": Align = .center };

pub const Rect = struct { x: f32, y: f32, w: f32, h: f32 };

pub const Input = struct {
    anchor: Rect,
    /// 浮层的宽、高
    w: f32,
    h: f32,
    viewport: Rect,
    placement: Placement,
    /// 和锚点的距离
    gap: f32,
    rtl: bool = false,
    /// 离视口边缘至少留出的距离
    padding: f32,
    /// 主方向和对侧都放不下时再试垂直的两侧
    cross_axis_fallback: bool = false,
    /// 箭头：边长、离浮层两端至少留出的距离
    arrow: ?struct { size: f32, padding: f32 } = null,
};

pub const Result = struct {
    x: f32,
    y: f32,
    side: Side,
    @"align": Align,
    /// 箭头在浮层里的位置（上下弹出时是横向、左右弹出时是纵向）；没有箭头时为 null
    arrow: ?f32 = null,
    /// 这一侧能用的高度
    available_height: f32,
};

/// 浮层在锚点这一侧、这样对齐时的左上角
fn coordsOf(side: Side, al: Align, in: Input) [2]f32 {
    const a = in.anchor;
    const right = a.x + a.w;
    const bottom = a.y + a.h;
    if (side.isVertical()) {
        const x = switch (al) {
            .center => a.x + (a.w - in.w) / 2,
            // start 贴锚点的起始边（从右到左时是右边）
            else => if ((al == .start) != in.rtl) a.x else right - in.w,
        };
        return .{ x, if (side == .top) a.y - in.h - in.gap else bottom + in.gap };
    }
    return .{
        if (side == .left) a.x - in.w - in.gap else right + in.gap,
        switch (al) {
            .start => a.y,
            .end => bottom - in.h,
            .center => a.y + (a.h - in.h) / 2,
        },
    };
}

/// 夹在 lo–hi 之间；放不下（hi < lo）时贴着 lo 那一边
fn clampTo(v: f32, lo: f32, hi: f32) f32 {
    return @max(lo, @min(v, hi));
}

pub fn computePlacement(in: Input) Result {
    const want = in.placement.side;
    const al = in.placement.@"align";
    const b = .{ .left = in.viewport.x + in.padding, .top = in.viewport.y + in.padding, .right = in.viewport.x + in.viewport.w - in.padding, .bottom = in.viewport.y + in.viewport.h - in.padding };
    const overflowOf = struct {
        fn f(side: Side, a: Align, i: Input, bb: @TypeOf(b)) f32 {
            const c = coordsOf(side, a, i);
            return switch (side) {
                .top => bb.top - c[1],
                .bottom => c[1] + i.h - bb.bottom,
                .left => bb.left - c[0],
                .right => c[0] + i.w - bb.right,
            };
        }
    }.f;
    var candidates: [4]Side = undefined;
    var n: usize = 0;
    candidates[n] = want;
    n += 1;
    candidates[n] = want.opposite();
    n += 1;
    if (in.cross_axis_fallback) {
        const perp: [2]Side = if (want.isVertical()) (if (in.rtl) .{ .left, .right } else .{ .right, .left }) else .{ .bottom, .top };
        candidates[n] = perp[0];
        candidates[n + 1] = perp[1];
        n += 2;
    }
    // 第一个放得下的；都放不下取溢出最少的
    var side = candidates[0];
    var best = std.math.inf(f32);
    for (candidates[0..n]) |c| {
        const o = overflowOf(c, al, in, b);
        if (o <= 0) {
            side = c;
            break;
        }
        if (o < best) {
            best = o;
            side = c;
        }
    }

    var pos = coordsOf(side, al, in);
    if (side.isVertical()) pos[0] = clampTo(pos[0], b.left, b.right - in.w) else pos[1] = clampTo(pos[1], b.top, b.bottom - in.h);
    var r: Result = .{
        .x = @round(pos[0]),
        .y = @round(pos[1]),
        .side = side,
        .@"align" = al,
        .available_height = @max(0, switch (side) {
            .bottom => b.bottom - pos[1],
            .top => pos[1] + in.h - b.top,
            else => b.bottom - b.top,
        }),
    };
    if (in.arrow) |ar| {
        // 对准锚点的中间；离浮层两端留出距离，尖角不画到圆角外
        r.arrow = if (side.isVertical())
            clampTo(in.anchor.x + in.anchor.w / 2 - r.x - ar.size / 2, ar.padding, in.w - ar.size - ar.padding)
        else
            clampTo(in.anchor.y + in.anchor.h / 2 - r.y - ar.size / 2, ar.padding, in.h - ar.size - ar.padding);
    }
    return r;
}

// ───────────── 测试（同 vue-tsx-pro utils/dom/.test/floating 的场景） ─────────────

const view: Rect = .{ .x = 0, .y = 0, .w = 800, .h = 600 };

fn input(anchor: Rect, w: f32, h: f32, p: Placement) Input {
    return .{ .anchor = anchor, .w = w, .h = h, .viewport = view, .placement = p, .gap = 6, .padding = 8 };
}

test "定位：放在想要的一侧，按对齐贴锚点的边" {
    const r = computePlacement(input(.{ .x = 100, .y = 100, .w = 80, .h = 30 }, 120, 60, .{ .side = .bottom, .@"align" = .start }));
    try std.testing.expectEqual(Side.bottom, r.side);
    try std.testing.expectEqual(@as(f32, 100), r.x);
    try std.testing.expectEqual(@as(f32, 136), r.y);
    const c = computePlacement(input(.{ .x = 100, .y = 100, .w = 80, .h = 30 }, 120, 60, .{ .side = .top }));
    try std.testing.expectEqual(@as(f32, 80), c.x);
    try std.testing.expectEqual(@as(f32, 34), c.y);
}

test "定位：放不下翻到对侧，都放不下取溢出少的；沿对齐方向挪回视口" {
    // 贴着视口底：下方放不下，翻到上方
    const up = computePlacement(input(.{ .x = 100, .y = 560, .w = 80, .h = 30 }, 120, 60, .{ .side = .bottom }));
    try std.testing.expectEqual(Side.top, up.side);
    // 贴着右边：横向挪回来，离边缘 8
    const shifted = computePlacement(input(.{ .x = 760, .y = 100, .w = 30, .h = 30 }, 120, 60, .{ .side = .bottom, .@"align" = .start }));
    try std.testing.expectEqual(@as(f32, 800 - 8 - 120), shifted.x);
    // 上下都放不下（浮层比视口还高）：取溢出少的一侧，能用的高度按那一侧算
    const tall = computePlacement(input(.{ .x = 100, .y = 400, .w = 80, .h = 30 }, 120, 500, .{ .side = .bottom }));
    try std.testing.expectEqual(Side.top, tall.side);
    try std.testing.expectEqual(@as(f32, 400 - 6 - 8), tall.available_height);
}

test "定位：从右到左时 start 贴锚点的右边；箭头对准锚点中间但不出浮层两端" {
    var in = input(.{ .x = 300, .y = 100, .w = 40, .h = 30 }, 200, 60, .{ .side = .bottom, .@"align" = .start });
    in.rtl = true;
    in.arrow = .{ .size = 10, .padding = 10 };
    const r = computePlacement(in);
    try std.testing.expectEqual(@as(f32, 340 - 200), r.x);
    // 锚点中心 320 → 浮层里 320 - 140 - 5 = 175，夹到 200 - 10 - 10 = 180 以内
    try std.testing.expectEqual(@as(f32, 175), r.arrow.?);
}
