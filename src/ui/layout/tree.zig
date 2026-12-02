//! 排版树的公共部分：每个节点的结果缓存、按 display 分派（弹性 / 网格 / 叶子 / 隐藏）、根节点入口、取整到像素。
//! 移植自 Taffy 0.16 `tree/cache.rs`、`compute/mod.rs`、`compute/leaf.rs`、`tree/taffy_tree.rs` 的分派部分。
//!
//! 树要提供（`tree: anytype`，传指针）：
//! - flex.zig 要的那些（childCount、childAt、style、setUnroundedLayout、computeChildLayout、allocator）
//! - `cache(node) *Cache`
//! - `measureLeaf(node, LayoutInput) LayoutOutput`：没有子节点的节点（文字、图片）怎么量；一般在里面调 `computeLeaf`）
//! - 可选 `measuresChildren(node) bool`：为真的节点有孩子也走 measureLeaf（界面的行内段落：自己量、自己给孩子设布局）
//! - 取整：`unroundedLayout(node) Layout`、`setFinalLayout(node, Layout)`
//!
//! 树的 `computeChildLayout` 一般直接转给 `computeCachedLayout`。
const std = @import("std");
const types = @import("types.zig");
const flex = @import("flex.zig");
const grid = @import("grid/root.zig");
const Size = types.Size;
const AvailableSpace = types.AvailableSpace;
const LayoutInput = types.LayoutInput;
const LayoutOutput = types.LayoutOutput;
/// 节点号（树自己定义的下标）
pub const NodeId = u32;
/// 排版只会因为分配临时数组失败
pub const Error = error{OutOfMemory};

// ─── 缓存 ───

/// 每个节点的量尺寸缓存条数
const cache_size = 9;

const inf_bits: u32 = @bitCast(std.math.inf(f32));
const neg_inf_bits: u32 = @bitCast(-std.math.inf(f32));
const sign_bit_1: u64 = 1 << 63;
const sign_bit_2: u64 = 1 << 31;
const both_sign_bits: u64 = sign_bit_1 | sign_bit_2;
const x_axis_mask: u64 = @as(u64, std.math.maxInt(u32)) << 32;

fn optionKey(v: ?f32) u32 {
    return if (v) |x| @bitCast(x) else inf_bits;
}

fn availableKey(a: AvailableSpace) u32 {
    return switch (a) {
        .definite => |v| @bitCast(-v),
        .min_content => neg_inf_bits,
        .max_content => inf_bits,
    };
}

fn mixedKey(kd: ?f32, a: AvailableSpace) u32 {
    return if (kd) |x| @bitCast(x) else availableKey(a);
}

/// 两个 f32 塞进一个 u64；尺寸都非负，符号位拿来编码要的是哪个方向
const CacheKey = struct {
    kd_available_space: u64,
    parent_size: u64,
    /// 没有已知尺寸的方向总是 true
    definite: Size(bool),

    fn from(input: *const LayoutInput) CacheKey {
        const extra: u64 = switch (input.axis) {
            .horizontal => sign_bit_1,
            .vertical => sign_bit_2,
            .both => both_sign_bits,
        };
        const kd = input.known_dimensions;
        const ps = input.parent_size;
        return .{
            .kd_available_space = (@as(u64, mixedKey(kd.width, input.available_space.width)) << 32) | mixedKey(kd.height, input.available_space.height),
            .parent_size = (((@as(u64, optionKey(ps.width)) << 32) | optionKey(ps.height)) & ~both_sign_bits) | extra,
            .definite = .{ .width = input.known_dimensions_are_definite.width or kd.width == null, .height = input.known_dimensions_are_definite.height or kd.height == null },
        };
    }
    fn eql(a: CacheKey, b: CacheKey) bool {
        return a.kd_available_space == b.kd_available_space and a.parent_size == b.parent_size and a.definite.width == b.definite.width and a.definite.height == b.definite.height;
    }
    fn xAxisParentSize(k: CacheKey) u64 {
        return k.parent_size & (x_axis_mask & ~both_sign_bits);
    }
    fn axisBits(k: CacheKey) u64 {
        return k.parent_size & both_sign_bits;
    }
    /// 只量了一个方向的条目另一个方向的值是垃圾，只能给同方向（或两个方向都量了的）用
    fn sizeValidFor(k: CacheKey, other: CacheKey) bool {
        const a = k.axisBits();
        return a == both_sign_bits or a == other.axisBits();
    }
};

/// 一个节点的排版结果缓存：一条最终布局 + 若干条量尺寸的结果（最近用过的给第二次机会）
pub const Cache = struct {
    final_entry: ?struct { key: CacheKey, out: LayoutOutput } = null,
    // 空缓存只记计数，首次填充按顺序占槽；第十次起按原来的第二次机会策略替换。
    measure: [cache_size]struct { key: CacheKey, size: Size(f32) } = undefined,
    measure_count: u8 = 0,
    recently_used: u16 = 0,
    next: u8 = 0,
    is_empty: bool = true,
    /// 所有条目都是在这个尺寸模式下算的（模式由父节点的算法决定，一般不变）
    inherent: bool = false,

    pub fn get(c: *Cache, input: *const LayoutInput) ?LayoutOutput {
        if (c.inherent != (input.sizing_mode == .inherent_size)) return null;
        const key = CacheKey.from(input);
        switch (input.run_mode) {
            .perform_layout => if (c.final_entry) |e| if (e.key.eql(key)) return e.out,
            .compute_size => for (c.measure[0..c.measure_count], 0..) |e, i| {
                if (e.key.kd_available_space == key.kd_available_space and e.key.definite.width == key.definite.width and e.key.definite.height == key.definite.height and
                    e.key.xAxisParentSize() == key.xAxisParentSize() and e.key.sizeValidFor(key))
                {
                    c.recently_used |= @as(u16, 1) << @intCast(i);
                    return .fromOuterSize(e.size);
                }
            },
            .perform_hidden_layout => {},
        }
        return null;
    }

    pub fn store(c: *Cache, input: *const LayoutInput, out: LayoutOutput) void {
        if (input.run_mode == .perform_hidden_layout) return;
        const inherent = input.sizing_mode == .inherent_size;
        if (c.inherent != inherent) {
            c.clear();
            c.inherent = inherent;
        }
        const key = CacheKey.from(input);
        c.is_empty = false;
        if (input.run_mode == .perform_layout) {
            c.final_entry = .{ .key = key, .out = out };
            return;
        }
        for (c.measure[0..c.measure_count], 0..) |*e, i| if (e.key.eql(key)) {
            e.size = out.size;
            c.recently_used |= @as(u16, 1) << @intCast(i);
            return;
        };
        while (c.recently_used & (@as(u16, 1) << @intCast(c.next)) != 0) {
            c.recently_used &= ~(@as(u16, 1) << @intCast(c.next));
            c.next = (c.next + 1) % cache_size;
        }
        if (c.next == c.measure_count) c.measure_count += 1;
        c.measure[c.next] = .{ .key = key, .size = out.size };
        c.recently_used |= @as(u16, 1) << @intCast(c.next);
        c.next = (c.next + 1) % cache_size;
    }

    pub fn clear(c: *Cache) void {
        if (c.is_empty) return;
        c.* = .{ .inherent = c.inherent };
    }
};

// ─── 分派 ───

/// 先查缓存，没有再按 display 和有没有子节点分派到算法，结果存进缓存
pub fn computeCachedLayout(tree: anytype, node: NodeId, inputs: LayoutInput) Error!LayoutOutput {
    // 祖先是 display: none：不管自己的 display，整棵子树置零
    if (inputs.run_mode == .perform_hidden_layout) return computeHiddenLayout(tree, node);
    const c = tree.cache(node);
    if (c.get(&inputs)) |hit| return hit;
    const style = tree.style(node);
    const out: LayoutOutput = if (style.display == .none)
        try computeHiddenLayout(tree, node)
    else if (tree.childCount(node) > 0 and !measuresChildren(tree, node)) switch (style.display) {
        .grid => try grid.compute(tree, node, inputs),
        else => try flex.compute(tree, node, inputs),
    } else tree.measureLeaf(node, inputs);
    tree.cache(node).store(&inputs, out);
    return out;
}

/// 树可以声明某些有孩子的节点自己量、自己排孩子（界面的行内段落）：这些节点走 measureLeaf，孩子的布局由树在里面设好
fn measuresChildren(tree: anytype, node: NodeId) bool {
    const T = @typeInfo(@TypeOf(tree)).pointer.child;
    return @hasDecl(T, "measuresChildren") and tree.measuresChildren(node);
}

/// 隐藏的节点和整棵子树：清缓存、尺寸和位置置零
pub fn computeHiddenLayout(tree: anytype, node: NodeId) Error!LayoutOutput {
    tree.cache(node).clear();
    tree.setUnroundedLayout(node, .withOrder(0));
    for (0..tree.childCount(node)) |i| _ = try tree.computeChildLayout(tree.childAt(node, i), LayoutInput.hidden);
    return .hidden;
}

/// 叶子节点（没有子节点）：内边距、边框、尺寸样式、宽高比由这里处理，内容尺寸交给 measure
/// （`measure(known_dimensions, available_space) Size(f32)`，给的是内容盒的可用空间）。
/// 可用空间是给边框盒的（父节点已经减了外边距）
pub fn computeLeaf(inputs: LayoutInput, style: *const types.Style, measure: anytype) LayoutOutput {
    const parent_size = inputs.parent_size;
    // 上下的百分比内边距 / 边框也按包含块的宽解析（CSS 就是这么定的）
    const padding = types.resolveRectOrZero(style.padding, parent_size.width);
    const border = types.resolveRectOrZero(style.border, parent_size.width);
    const pb = padding.add(border);
    const pb_sum = pb.sumAxes();
    const adj = if (style.box_sizing == .content_box) pb_sum else types.zero_size;

    // 只看内容时当作没有尺寸样式
    var node_size = inputs.known_dimensions;
    var min_size = types.none_size;
    var max_size = types.none_size;
    var aspect_ratio: ?f32 = null;
    if (inputs.sizing_mode == .inherent_size) {
        aspect_ratio = style.aspect_ratio;
        node_size = types.orSize(inputs.known_dimensions, types.maybeAdd(types.applyAspectRatio(types.resolveSize(style.size, parent_size), aspect_ratio), adj));
        min_size = types.maybeAdd(types.applyAspectRatio(types.resolveSize(style.min_size, parent_size), aspect_ratio), adj);
        max_size = types.maybeAdd(types.resolveSize(style.max_size, parent_size), adj);
    }

    // overflow: scroll 留滚动条槽（方向转置：竖着滚的占横向空间）
    var inset = pb;
    if (style.overflow.y == .scroll) inset.right += style.scrollbar_width;
    if (style.overflow.x == .scroll) inset.bottom += style.scrollbar_width;

    // 宽高都知道就不用量（弹性盒子里的叶子永远不会被"穿过"折叠外边距）
    if (inputs.run_mode == .compute_size) if (node_size.width != null and node_size.height != null) {
        const s = types.maybeMax(types.maybeClamp(Size(f32){ .width = node_size.width.?, .height = node_size.height.? }, min_size, max_size), Size(?f32){ .width = pb_sum.width, .height = pb_sum.height });
        return .fromOuterSize(s);
    };

    const avail = Size(AvailableSpace){
        .width = leafAvailable(inputs.known_dimensions.width, inputs.available_space.width, node_size.width, min_size.width, max_size.width, inset.horizontalSum()),
        .height = leafAvailable(inputs.known_dimensions.height, inputs.available_space.height, node_size.height, min_size.height, max_size.height, inset.verticalSum()),
    };
    const measured: Size(f32) = measure.measure(if (inputs.run_mode == .compute_size) inputs.known_dimensions else types.none_size, avail);
    const clamped = types.maybeClamp(types.unwrapOrSize(types.orSize(inputs.known_dimensions, node_size), .{ .width = measured.width + inset.horizontalSum(), .height = measured.height + inset.verticalSum() }), min_size, max_size);
    var size = Size(f32){ .width = clamped.width, .height = @max(clamped.height, if (aspect_ratio) |r| clamped.width / r else 0) };
    size = types.maybeMax(size, Size(?f32){ .width = pb_sum.width, .height = pb_sum.height });

    // 可滚动溢出：内容从起始内边距开始；滚动容器把末端内边距也算进去，非滚动容器不算
    const scroll = style.overflow.x.isScrollContainer() or style.overflow.y.isScrollContainer();
    const rtl = style.direction.isRtl();
    const gutter_x: f32 = if (style.overflow.y == .scroll) style.scrollbar_width else 0;
    const gutter_y: f32 = if (style.overflow.x == .scroll) style.scrollbar_width else 0;
    const client_w = @max(size.width - border.horizontalSum() - gutter_x, 0);
    const content_end = (if (rtl) padding.right else padding.left) + measured.width + (if (scroll) (if (rtl) padding.left else padding.right) else 0);
    const rect: types.Rect(f32) = .{
        .left = if (rtl) @min(client_w - content_end, 0) else 0,
        .right = if (rtl) client_w else content_end,
        .top = 0,
        .bottom = padding.top + measured.height + (if (scroll) padding.bottom else 0),
    };
    const padding_box = Size(f32){ .width = size.width - border.horizontalSum() - gutter_x, .height = size.height - border.verticalSum() - gutter_y };
    return .{ .size = size, .scrollable_overflow = types.finalizeOverflow(rect, padding_box, .{ .x = rtl, .y = false }, scroll) };
}

fn leafAvailable(known: ?f32, available: AvailableSpace, node_size: ?f32, min: ?f32, max: ?f32, inset: f32) AvailableSpace {
    const base: AvailableSpace = (if (known) |k| AvailableSpace{ .definite = k } else available).maybeSet(known).maybeSet(node_size);
    return switch (base) {
        .definite => |v| .{ .definite = types.maybeClamp(v, min, max) - inset },
        else => base,
    };
}

// ─── 子节点排版的便捷调用 ───

pub fn measureChildSize(tree: anytype, node: NodeId, known: Size(?f32), parent: Size(?f32), available: Size(AvailableSpace), sizing_mode: types.SizingMode, axis: types.AbsoluteAxis) Error!f32 {
    const out = try tree.computeChildLayout(node, .{ .known_dimensions = known, .parent_size = parent, .available_space = available, .sizing_mode = sizing_mode, .axis = .fromAbsolute(axis), .run_mode = .compute_size });
    return out.size.get(axis);
}

pub fn measureChildSizeBoth(tree: anytype, node: NodeId, known: Size(?f32), parent: Size(?f32), available: Size(AvailableSpace), sizing_mode: types.SizingMode) Error!Size(f32) {
    const out = try tree.computeChildLayout(node, .{ .known_dimensions = known, .parent_size = parent, .available_space = available, .sizing_mode = sizing_mode, .axis = .both, .run_mode = .compute_size });
    return out.size;
}

pub fn performChildLayoutDefiniteness(tree: anytype, node: NodeId, known: Size(?f32), definite: Size(bool), parent: Size(?f32), available: Size(AvailableSpace), sizing_mode: types.SizingMode) Error!LayoutOutput {
    return tree.computeChildLayout(node, .{ .known_dimensions = known, .known_dimensions_are_definite = definite, .parent_size = parent, .available_space = available, .sizing_mode = sizing_mode, .axis = .both, .run_mode = .perform_layout });
}

// ─── 尺寸关键字 ───

pub const KeywordResolution = union(enum) {
    /// 在这个可用空间约束下量出来
    measure: AvailableSpace,
    /// 直接就是这个尺寸
    exact: f32,
};

/// 尺寸样式是 min-content / max-content / fit-content / fit-content(...) / stretch 时怎么解析；
/// stretch_size 是拉满可用空间（减掉外边距）的尺寸。不是关键字或解析不了时返回 null（当 auto）
pub fn resolveSizingKeyword(style: types.Dimension, stretch_size: ?f32, percent_basis: ?f32) ?KeywordResolution {
    return switch (style) {
        .min_content => .{ .measure = .min_content },
        .max_content => .{ .measure = .max_content },
        .fit_content => |arg| if (arg) |lp| switch (lp) {
            .length => |l| .{ .measure = .{ .definite = l } },
            .percent => |p| if (percent_basis) |b| .{ .measure = .{ .definite = b * p } } else null,
        } else if (stretch_size) |s| .{ .measure = .{ .definite = s } } else null,
        .stretch => if (stretch_size) |s| .{ .exact = s } else null,
        else => null,
    };
}

// ─── 根节点 ───

/// 排整棵树：根的包含块是初始包含块（尺寸是 available_space、在原点）。根按流内排（绝对定位的根也当流内）
pub fn computeRootLayout(tree: anytype, root: NodeId, available_space: Size(AvailableSpace)) Error!void {
    const style = tree.style(root);
    const parent = types.optionSize(available_space);
    // 给根的可用空间不含根的外边距
    const margin = types.resolveRectOrZero(style.margin, parent.width);
    const root_available = types.maybeMax(types.maybeSub(available_space, margin.sumAxes()), types.zero_size);
    const inputs: LayoutInput = .{ .known_dimensions = types.none_size, .parent_size = parent, .available_space = root_available, .sizing_mode = .inherent_size, .axis = .both, .run_mode = .perform_layout };
    const out = try tree.computeChildLayout(root, inputs);

    const st = tree.style(root);
    const padding = types.resolveRectOrZero(st.padding, parent.width);
    const border = types.resolveRectOrZero(st.border, parent.width);
    const rtl = st.direction.isRtl();
    // 根的外边距盒放在初始包含块的原点
    var location: types.Point(f32) = .{ .x = if (rtl and parent.width != null) parent.width.? - out.size.width - margin.right else margin.left, .y = margin.top };
    // 相对定位的根按偏移（对初始包含块解析）挪
    if (st.position == .relative) {
        const left = st.inset.left.resolve(parent.width);
        const right = st.inset.right.resolve(parent.width);
        const top = st.inset.top.resolve(parent.height);
        const bottom = st.inset.bottom.resolve(parent.height);
        location.x += if (rtl) (if (right) |r| -r else left orelse 0) else (left orelse if (right) |r| -r else 0);
        location.y += top orelse if (bottom) |b| -b else 0;
    }
    tree.setUnroundedLayout(root, .{
        .location = location,
        .size = out.size,
        .scrollable_overflow = out.scrollable_overflow,
        .scrollbar_size = .{ .width = if (st.overflow.y == .scroll) st.scrollbar_width else 0, .height = if (st.overflow.x == .scroll) st.scrollbar_width else 0 },
        .padding = padding,
        .border = border,
        .margin = margin,
    });
}

// ─── 取整 ───

/// 把浮点布局取整到像素：按累计坐标（相对视口）取整，宽高用取整后的边相减，免得出现 1 像素的缝
/// （Yoga 的做法，见 facebook/yoga@aa5b296）。读未取整的布局、写最终布局，不会对已取整的值再取整
pub fn roundLayout(tree: anytype, node: NodeId) void {
    roundInner(tree, node, 0, 0);
}

fn roundInner(tree: anytype, node: NodeId, cx: f32, cy: f32) void {
    const u = tree.unroundedLayout(node);
    var l = u;
    const x = cx + u.location.x;
    const y = cy + u.location.y;
    l.location = .{ .x = round(x) - round(cx), .y = round(y) - round(cy) };
    l.size = .{ .width = round(x + u.size.width) - round(x), .height = round(y + u.size.height) - round(y) };
    l.scrollbar_size = .{ .width = round(u.scrollbar_size.width), .height = round(u.scrollbar_size.height) };
    l.border = roundEdges(u.border, u.size, x, y);
    l.padding = roundEdges(u.padding, u.size, x, y);
    const o = u.scrollable_overflow.rect;
    l.scrollable_overflow.rect = .{ .left = round(x + o.left) - round(x), .right = round(x + o.right) - round(x), .top = round(y + o.top) - round(y), .bottom = round(y + o.bottom) - round(y) };
    tree.setFinalLayout(node, l);
    // 绝对定位子节点的包含块是父节点，位置也相对父节点，和流内子节点一样递归
    for (0..tree.childCount(node)) |i| roundInner(tree, tree.childAt(node, i), x, y);
}

/// 四舍五入取向上（-0.5 → 0），和 Taffy / 浏览器一致；@round 会把 -0.5 取成 -1
fn round(v: f32) f32 {
    return @floor(v + 0.5);
}

fn roundEdges(e: types.Rect(f32), size: Size(f32), x: f32, y: f32) types.Rect(f32) {
    return .{
        .left = round(x + e.left) - round(x),
        .right = round(x + size.width) - round(x + size.width - e.right),
        .top = round(y + e.top) - round(y),
        .bottom = round(y + size.height) - round(y + size.height - e.bottom),
    };
}

test "缓存：量尺寸的条目按方向区分，最近用过的给第二次机会" {
    var c: Cache = .{};
    const in = struct {
        fn f(w: f32) LayoutInput {
            return .{ .run_mode = .compute_size, .sizing_mode = .content_size, .axis = .both, .known_dimensions = .{ .width = w, .height = null }, .parent_size = types.none_size, .available_space = types.max_content_size };
        }
    }.f;
    for (0..cache_size) |i| c.store(&in(@floatFromInt(i)), .fromOuterSize(.{ .width = @floatFromInt(i), .height = 1 }));
    c.store(&in(cache_size), .fromOuterSize(.{ .width = cache_size, .height = 1 }));
    // 第 0 条最早被换掉（大家都刚用过，轮一圈后清了标记再换）
    try std.testing.expect(c.get(&in(0)) == null);
    try std.testing.expectEqual(@as(f32, 3), c.get(&in(3)).?.size.width);
    var h = in(3);
    h.axis = .horizontal;
    try std.testing.expect(c.get(&h) != null);
}
