//! 排版的基础类型：几何（Size / Rect / Point / Line）、"可能没有"的运算、样式值（长度、百分比、auto、
//! 尺寸关键字）、样式结构、排版的输入输出。移植自 Taffy 0.16（MIT，C:\code\refs\taffy）的 `geometry.rs`、
//! `util/math.rs`、`util/resolve.rs`、`style/`、`tree/layout.rs`。
//!
//! 和 Taffy 不同（自己定的）：
//! - 样式是一个具体结构（`Style`），不走"每种布局一个样式 trait"；界面内核把 Div 的 layout 分组换算成它。
//! - 没有 calc()、没有网格和块布局的字段；绝对定位的包含块总是父节点（见 flex.zig 开头）。
const std = @import("std");

// ─── 几何 ───

pub fn Size(comptime T: type) type {
    return struct {
        width: T,
        height: T,

        const Self = @This();

        pub fn init(width: T, height: T) Self {
            return .{ .width = width, .height = height };
        }
        pub fn splat(v: T) Self {
            return .{ .width = v, .height = v };
        }
        pub fn main(s: Self, dir: FlexDirection) T {
            return if (dir.isRow()) s.width else s.height;
        }
        pub fn cross(s: Self, dir: FlexDirection) T {
            return if (dir.isRow()) s.height else s.width;
        }
        pub fn setMain(s: *Self, dir: FlexDirection, v: T) void {
            if (dir.isRow()) s.width = v else s.height = v;
        }
        pub fn setCross(s: *Self, dir: FlexDirection, v: T) void {
            if (dir.isRow()) s.height = v else s.width = v;
        }
        pub fn withMain(s: Self, dir: FlexDirection, v: T) Self {
            var r = s;
            r.setMain(dir, v);
            return r;
        }
        pub fn withCross(s: Self, dir: FlexDirection, v: T) Self {
            var r = s;
            r.setCross(dir, v);
            return r;
        }
        pub fn get(s: Self, axis: AbsoluteAxis) T {
            return if (axis == .horizontal) s.width else s.height;
        }
        pub fn transpose(s: Self) Self {
            return .{ .width = s.height, .height = s.width };
        }
    };
}

pub fn Rect(comptime T: type) type {
    return struct {
        left: T,
        right: T,
        top: T,
        bottom: T,

        const Self = @This();

        pub fn splat(v: T) Self {
            return .{ .left = v, .right = v, .top = v, .bottom = v };
        }
        pub fn mainStart(r: Self, dir: FlexDirection) T {
            return if (dir.isRow()) r.left else r.top;
        }
        pub fn mainEnd(r: Self, dir: FlexDirection) T {
            return if (dir.isRow()) r.right else r.bottom;
        }
        pub fn crossStart(r: Self, dir: FlexDirection) T {
            return if (dir.isRow()) r.top else r.left;
        }
        pub fn crossEnd(r: Self, dir: FlexDirection) T {
            return if (dir.isRow()) r.bottom else r.right;
        }
        pub fn horizontalSum(r: Self) T {
            return r.left + r.right;
        }
        pub fn verticalSum(r: Self) T {
            return r.top + r.bottom;
        }
        pub fn sumAxes(r: Self) Size(T) {
            return .{ .width = r.left + r.right, .height = r.top + r.bottom };
        }
        pub fn mainSum(r: Self, dir: FlexDirection) T {
            return if (dir.isRow()) r.horizontalSum() else r.verticalSum();
        }
        pub fn crossSum(r: Self, dir: FlexDirection) T {
            return if (dir.isRow()) r.verticalSum() else r.horizontalSum();
        }
        pub fn add(a: Self, b: Self) Self {
            return .{ .left = a.left + b.left, .right = a.right + b.right, .top = a.top + b.top, .bottom = a.bottom + b.bottom };
        }
    };
}

pub fn Point(comptime T: type) type {
    return struct {
        x: T,
        y: T,

        const Self = @This();

        pub fn transpose(p: Self) Self {
            return .{ .x = p.y, .y = p.x };
        }
    };
}

pub fn Line(comptime T: type) type {
    return struct { start: T, end: T };
}

pub const AbsoluteAxis = enum { horizontal, vertical };

pub const zero_size: Size(f32) = .{ .width = 0, .height = 0 };
pub const none_size: Size(?f32) = .{ .width = null, .height = null };
pub const zero_rect: Rect(f32) = .{ .left = 0, .right = 0, .top = 0, .bottom = 0 };
pub const zero_point: Point(f32) = .{ .x = 0, .y = 0 };

// ─── "可能没有"的运算（Taffy 的 MaybeMath）───
// 左边没有值时结果没有值；右边没有值时当作不参与运算。结果类型总和左边一样。
// 支持 f32、?f32、AvailableSpace 和它们组成的 Size。

pub fn maybeMin(a: anytype, b: anytype) @TypeOf(a) {
    return maybeOp(.min, a, b);
}
pub fn maybeMax(a: anytype, b: anytype) @TypeOf(a) {
    return maybeOp(.max, a, b);
}
pub fn maybeAdd(a: anytype, b: anytype) @TypeOf(a) {
    return maybeOp(.add, a, b);
}
pub fn maybeSub(a: anytype, b: anytype) @TypeOf(a) {
    return maybeOp(.sub, a, b);
}
pub fn maybeClamp(v: anytype, lo: anytype, hi: anytype) @TypeOf(v) {
    const A = @TypeOf(v);
    if (comptime isSize(A)) return .{ .width = maybeClamp(v.width, lo.width, hi.width), .height = maybeClamp(v.height, lo.height, hi.height) };
    // 约束不受夹紧影响（和 maybeMin 不同）
    if (A == AvailableSpace and v != .definite) return v;
    // 先套上限再套下限：上下限冲突时下限赢（和 CSS 一致）
    return maybeMax(maybeMin(v, hi), lo);
}

const Op = enum { min, max, add, sub };

fn isSize(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasField(T, "width") and @hasField(T, "height");
}

fn apply(comptime op: Op, a: f32, b: f32) f32 {
    return switch (op) {
        .min => @min(a, b),
        .max => @max(a, b),
        .add => a + b,
        .sub => a - b,
    };
}

fn maybeOp(comptime op: Op, a: anytype, b: anytype) @TypeOf(a) {
    const A = @TypeOf(a);
    const B = @TypeOf(b);
    if (comptime isSize(A)) return .{ .width = maybeOp(op, a.width, b.width), .height = maybeOp(op, a.height, b.height) };
    const rhs: ?f32 = if (B == ?f32) b else if (B == f32 or B == comptime_float) @as(f32, b) else @compileError("maybe 运算的右边不支持 " ++ @typeName(B));
    if (A == f32) return if (rhs) |r| apply(op, a, r) else a;
    if (A == ?f32) {
        const l = a orelse return null;
        return if (rhs) |r| apply(op, l, r) else l;
    }
    if (A == AvailableSpace) return switch (a) {
        .definite => |v| .{ .definite = if (rhs) |r| apply(op, v, r) else v },
        // 约束（min-content / max-content）遇到 min 时变成确定值，其余运算保持原样
        else => if (op == .min) (if (rhs) |r| AvailableSpace{ .definite = r } else a) else a,
    };
    @compileError("maybe 运算的左边不支持 " ++ @typeName(A));
}

// ─── 可用空间 ───

pub const AvailableSpace = union(enum) {
    definite: f32,
    min_content,
    max_content,

    pub fn isDefinite(s: AvailableSpace) bool {
        return s == .definite;
    }
    pub fn toOption(s: AvailableSpace) ?f32 {
        return switch (s) {
            .definite => |v| v,
            else => null,
        };
    }
    pub fn unwrapOr(s: AvailableSpace, d: f32) f32 {
        return s.toOption() orelse d;
    }
    pub fn orElse(s: AvailableSpace, d: AvailableSpace) AvailableSpace {
        return if (s == .definite) s else d;
    }
    /// 有值就变成确定值，否则保持原样
    pub fn maybeSet(s: AvailableSpace, v: ?f32) AvailableSpace {
        return if (v) |x| .{ .definite = x } else s;
    }
    pub fn fromOption(v: ?f32) AvailableSpace {
        return if (v) |x| .{ .definite = x } else .max_content;
    }
    pub fn computeFreeSpace(s: AvailableSpace, used: f32) f32 {
        return switch (s) {
            .max_content => std.math.inf(f32),
            .min_content => 0,
            .definite => |v| v - used,
        };
    }
    pub fn isRoughlyEqual(a: AvailableSpace, b: AvailableSpace) bool {
        return switch (a) {
            .definite => |x| b == .definite and @abs(x - b.definite) < std.math.floatEps(f32),
            .min_content => b == .min_content,
            .max_content => b == .max_content,
        };
    }
};

pub const max_content_size: Size(AvailableSpace) = .{ .width = .max_content, .height = .max_content };
pub const min_content_size: Size(AvailableSpace) = .{ .width = .min_content, .height = .min_content };

pub fn optionSize(s: Size(AvailableSpace)) Size(?f32) {
    return .{ .width = s.width.toOption(), .height = s.height.toOption() };
}

/// Option 逐分量的 or
pub fn orSize(a: Size(?f32), b: Size(?f32)) Size(?f32) {
    return .{ .width = a.width orelse b.width, .height = a.height orelse b.height };
}

pub fn unwrapOrSize(a: Size(?f32), b: Size(f32)) Size(f32) {
    return .{ .width = a.width orelse b.width, .height = a.height orelse b.height };
}

/// 宽高比：只知道一边时用比例算出另一边
pub fn applyAspectRatio(s: Size(?f32), ratio: ?f32) Size(?f32) {
    const r = ratio orelse return s;
    if (s.width != null and s.height == null) return .{ .width = s.width, .height = s.width.? / r };
    if (s.width == null and s.height != null) return .{ .width = s.height.? * r, .height = s.height };
    return s;
}

// ─── 样式值 ───

pub const LengthPercentage = union(enum) {
    length: f32,
    percent: f32,

    pub const zero: LengthPercentage = .{ .length = 0 };

    pub fn resolve(v: LengthPercentage, basis: ?f32) ?f32 {
        return switch (v) {
            .length => |l| l,
            .percent => |p| if (basis) |b| b * p else null,
        };
    }
    pub fn resolveOrZero(v: LengthPercentage, basis: ?f32) f32 {
        return v.resolve(basis) orelse 0;
    }
};

pub const LengthPercentageAuto = union(enum) {
    length: f32,
    percent: f32,
    auto,

    pub const zero: LengthPercentageAuto = .{ .length = 0 };

    pub fn resolve(v: LengthPercentageAuto, basis: ?f32) ?f32 {
        return switch (v) {
            .length => |l| l,
            .percent => |p| if (basis) |b| b * p else null,
            .auto => null,
        };
    }
    pub fn resolveOrZero(v: LengthPercentageAuto, basis: ?f32) f32 {
        return v.resolve(basis) orelse 0;
    }
    pub fn isAuto(v: LengthPercentageAuto) bool {
        return v == .auto;
    }
};

/// 尺寸：长度、百分比、auto，以及固有尺寸关键字（只有支持它们的算法单独处理，其余场合当 auto）
pub const Dimension = union(enum) {
    length: f32,
    percent: f32,
    auto,
    min_content,
    max_content,
    /// 只对 flex-basis 有意义：按内容定基准（忽略主轴尺寸）；其他地方当 auto
    content,
    /// fit-content(长度)；null 是不带参数的 fit-content（按拉伸尺寸量）
    fit_content: ?LengthPercentage,
    stretch,

    pub fn resolve(v: Dimension, basis: ?f32) ?f32 {
        return switch (v) {
            .length => |l| l,
            .percent => |p| if (basis) |b| b * p else null,
            else => null,
        };
    }
    pub fn resolveOrZero(v: Dimension, basis: ?f32) f32 {
        return v.resolve(basis) orelse 0;
    }
    pub fn isAuto(v: Dimension) bool {
        return v == .auto;
    }
    pub fn isStretch(v: Dimension) bool {
        return v == .stretch;
    }
    pub fn isSizingKeyword(v: Dimension) bool {
        return switch (v) {
            .min_content, .max_content, .fit_content, .stretch => true,
            else => false,
        };
    }
};

/// 逐分量解析：Size 的宽对 basis 的宽、高对高
pub fn resolveSize(s: anytype, basis: Size(?f32)) Size(?f32) {
    return .{ .width = s.width.resolve(basis.width), .height = s.height.resolve(basis.height) };
}

/// 四边都对同一个基准解析（padding、border、margin 的百分比都按包含块的宽）
pub fn resolveRectOrZero(r: anytype, basis: ?f32) Rect(f32) {
    return .{ .left = r.left.resolveOrZero(basis), .right = r.right.resolveOrZero(basis), .top = r.top.resolveOrZero(basis), .bottom = r.bottom.resolveOrZero(basis) };
}

// ─── 样式 ───

pub const Display = enum { flex, none, block, grid };
pub const Position = enum {
    static,
    relative,
    absolute,

    pub fn isOutOfFlow(p: Position) bool {
        return p == .absolute;
    }
};
pub const BoxSizing = enum { border_box, content_box };
pub const Direction = enum {
    ltr,
    rtl,

    pub fn isRtl(d: Direction) bool {
        return d == .rtl;
    }
};
pub const Overflow = enum {
    visible,
    clip,
    hidden,
    scroll,

    pub fn isScrollContainer(o: Overflow) bool {
        return o == .hidden or o == .scroll;
    }
    /// 滚动容器作为弹性项目时自动最小尺寸是 0
    pub fn automaticMinSize(o: Overflow) ?f32 {
        return if (o.isScrollContainer()) 0 else null;
    }
};

pub const FlexDirection = enum {
    row,
    column,
    row_reverse,
    column_reverse,

    pub fn isRow(d: FlexDirection) bool {
        return d == .row or d == .row_reverse;
    }
    pub fn isColumn(d: FlexDirection) bool {
        return d == .column or d == .column_reverse;
    }
    pub fn isReverse(d: FlexDirection) bool {
        return d == .row_reverse or d == .column_reverse;
    }
    pub fn mainAxis(d: FlexDirection) AbsoluteAxis {
        return if (d.isRow()) .horizontal else .vertical;
    }
    pub fn crossAxis(d: FlexDirection) AbsoluteAxis {
        return if (d.isRow()) .vertical else .horizontal;
    }
    /// 只要了一个方向的尺寸、而且正好是主轴
    pub fn mainAxisIsRequestedAxis(d: FlexDirection, axis: RequestedAxis) bool {
        return switch (axis) {
            .horizontal => d.isRow(),
            .vertical => d.isColumn(),
            .both => false,
        };
    }
};

pub const FlexWrap = enum {
    no_wrap,
    wrap,
    wrap_reverse,

    pub fn isMultiLine(w: FlexWrap) bool {
        return w != .no_wrap;
    }
    pub fn isReverse(w: FlexWrap) bool {
        return w == .wrap_reverse;
    }
};

pub const AlignmentSafety = enum { default, safe, unsafe };

pub const AlignItemsKeyword = enum { normal, start, end, flex_start, flex_end, self_start, self_end, center, baseline, stretch };

/// align-items / align-self / justify-items / justify-self：关键字 + 溢出时安不安全
pub const AlignItems = struct {
    keyword: AlignItemsKeyword,
    safety: AlignmentSafety = .default,

    pub const normal: AlignItems = .{ .keyword = .normal };
    pub const start: AlignItems = .{ .keyword = .start };
    pub const end: AlignItems = .{ .keyword = .end };
    pub const flex_start: AlignItems = .{ .keyword = .flex_start };
    pub const flex_end: AlignItems = .{ .keyword = .flex_end };
    pub const center: AlignItems = .{ .keyword = .center };
    pub const baseline: AlignItems = .{ .keyword = .baseline };
    pub const stretch: AlignItems = .{ .keyword = .stretch };

    pub fn eql(a: AlignItems, b: AlignItems) bool {
        return a.keyword == b.keyword and a.safety == b.safety;
    }
};
pub const AlignSelf = AlignItems;

pub const AlignContentKeyword = enum { normal, start, end, flex_start, flex_end, center, stretch, space_between, space_evenly, space_around };

/// align-content / justify-content
pub const AlignContent = struct {
    keyword: AlignContentKeyword,
    safety: AlignmentSafety = .default,

    pub const normal: AlignContent = .{ .keyword = .normal };
    pub const flex_start: AlignContent = .{ .keyword = .flex_start };
    pub const stretch: AlignContent = .{ .keyword = .stretch };
};
pub const JustifyContent = AlignContent;

pub const Style = struct {
    display: Display = .flex,
    box_sizing: BoxSizing = .border_box,
    direction: Direction = .ltr,
    overflow: Point(Overflow) = .{ .x = .visible, .y = .visible },
    /// overflow 为 scroll 时给滚动条留的宽度
    scrollbar_width: f32 = 0,
    position: Position = .relative,
    inset: Rect(LengthPercentageAuto) = .splat(.auto),
    size: Size(Dimension) = .splat(.auto),
    min_size: Size(LengthPercentageAuto) = .splat(.auto),
    max_size: Size(LengthPercentageAuto) = .splat(.auto),
    /// 宽 / 高
    aspect_ratio: ?f32 = null,
    margin: Rect(LengthPercentageAuto) = .splat(.zero),
    padding: Rect(LengthPercentage) = .splat(.zero),
    border: Rect(LengthPercentage) = .splat(.zero),
    align_items: AlignItems = .normal,
    /// null 跟随父节点的 align-items
    align_self: ?AlignSelf = null,
    align_content: AlignContent = .normal,
    justify_content: JustifyContent = .normal,
    gap: Size(LengthPercentage) = .splat(.zero),
    flex_direction: FlexDirection = .row,
    flex_wrap: FlexWrap = .no_wrap,
    flex_basis: Dimension = .auto,
    flex_grow: f32 = 0,
    flex_shrink: f32 = 1,

    pub const default: Style = .{};
};

// ─── 排版的输入输出 ───

pub const RunMode = enum {
    /// 算出这个节点和子树的完整布局
    perform_layout,
    /// 只要尺寸，能跳过的步骤跳过
    compute_size,
    /// 祖先是 display: none，整棵子树置零
    perform_hidden_layout,
};

pub const SizingMode = enum {
    /// 只看内容
    content_size,
    /// 还要看自身的尺寸样式
    inherent_size,
};

pub const RequestedAxis = enum {
    horizontal,
    vertical,
    both,

    pub fn fromAbsolute(a: AbsoluteAxis) RequestedAxis {
        return if (a == .horizontal) .horizontal else .vertical;
    }
};

/// 父节点给子节点的约束
pub const LayoutInput = struct {
    run_mode: RunMode,
    sizing_mode: SizingMode,
    axis: RequestedAxis,
    /// 定下来的尺寸（"假设宽是 W，高是多少"）
    known_dimensions: Size(?f32),
    /// 定下来的尺寸是不是确定的（由子节点自己的内容推出来的不算，见 CSS flexbox §9.8）
    known_dimensions_are_definite: Size(bool) = .{ .width = true, .height = true },
    /// 百分比的基准
    parent_size: Size(?f32),
    /// 给边框盒的可用空间（父节点已经减掉了外边距）
    available_space: Size(AvailableSpace),

    pub const hidden: LayoutInput = .{
        .run_mode = .perform_hidden_layout,
        .sizing_mode = .inherent_size,
        .axis = .both,
        .known_dimensions = none_size,
        .parent_size = none_size,
        .available_space = max_content_size,
    };
};

pub const Baselines = struct {
    first: ?f32 = null,
    last: ?f32 = null,

    pub const none: Baselines = .{};
};

/// 排版算法的结果
pub const LayoutOutput = struct {
    size: Size(f32),
    /// 内容（子孙的边框盒）占到的范围，滚动区用它算可滚动尺寸
    content_size: Size(f32) = zero_size,
    baselines: Baselines = .none,

    pub const hidden: LayoutOutput = .{ .size = zero_size };

    pub fn fromOuterSize(size: Size(f32)) LayoutOutput {
        return .{ .size = size };
    }
};

/// 一个节点的最终布局（相对父节点的边框盒）
pub const Layout = struct {
    /// 叠放次序（大的画在上面）
    order: u32 = 0,
    location: Point(f32) = zero_point,
    size: Size(f32) = zero_size,
    content_size: Size(f32) = zero_size,
    scrollbar_size: Size(f32) = zero_size,
    border: Rect(f32) = zero_rect,
    padding: Rect(f32) = zero_rect,
    margin: Rect(f32) = zero_rect,

    pub fn withOrder(order: u32) Layout {
        return .{ .order = order };
    }
};

test "maybe 运算：左边没值结果没值，右边没值不参与" {
    const t = std.testing;
    try t.expectEqual(@as(?f32, 3), maybeMin(@as(?f32, 3), @as(?f32, null)));
    try t.expectEqual(@as(?f32, null), maybeAdd(@as(?f32, null), @as(?f32, 3)));
    try t.expectEqual(@as(f32, 5), maybeMax(@as(f32, 5), @as(?f32, null)));
    try t.expectEqual(AvailableSpace{ .definite = 4 }, maybeMin(@as(AvailableSpace, .max_content), @as(f32, 4)));
    try t.expectEqual(AvailableSpace.min_content, maybeSub(@as(AvailableSpace, .min_content), @as(f32, 4)));
    const s = maybeAdd(Size(?f32){ .width = 1, .height = null }, Size(f32){ .width = 2, .height = 3 });
    try t.expectEqual(@as(?f32, 3), s.width);
    try t.expectEqual(@as(?f32, null), s.height);
    try t.expectEqual(@as(?f32, 7), maybeClamp(@as(?f32, 10), @as(?f32, 2), @as(?f32, 7)));
}
