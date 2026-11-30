//! 弹性盒排版（CSS Flexbox Level 1，规范 §9 的算法），移植自 Taffy 0.16 `compute/flexbox.rs`（MIT）。
//!
//! 树的接口（`tree: anytype`，传指针）：
//! - `childCount(node) usize`、`childAt(node, i) NodeId`、`style(node) *const Style`
//! - `setUnroundedLayout(node, Layout) void`
//! - `computeChildLayout(node, LayoutInput) Error!LayoutOutput`（缓存、按 display 分派由树负责，见 tree.zig）
//! - `allocator() std.mem.Allocator`：算法的临时数组从这里分配（界面内核给帧 arena）
//!
//! 和 Taffy 不同（自己定的）：
//! - 绝对定位子节点由父弹性容器自己排（包含块总是父节点：界面里每个节点都是它的绝对定位子节点的包含块，
//!   和 Taffy 测试用的基础样式里所有 div 都是 position: relative 一致），不走 Taffy 0.16 的"候选上浮到包含块"那一套。
//! - 没有 contain、flex-wrap: balance / flex-line-count、visibility: collapse。
const std = @import("std");
const types = @import("types.zig");
const Size = types.Size;
const Rect = types.Rect;
const Point = types.Point;
const AvailableSpace = types.AvailableSpace;
const Style = types.Style;
const FlexDirection = types.FlexDirection;
const AlignSelf = types.AlignSelf;
const AlignItems = types.AlignItems;
const AlignContent = types.AlignContent;
const LayoutInput = types.LayoutInput;
const LayoutOutput = types.LayoutOutput;
const Layout = types.Layout;
const maybeMin = types.maybeMin;
const maybeMax = types.maybeMax;
const maybeAdd = types.maybeAdd;
const maybeSub = types.maybeSub;
const maybeClamp = types.maybeClamp;

pub const NodeId = u32;
pub const Error = error{OutOfMemory};

const inf = std.math.inf(f32);

/// 一个弹性项目的中间结果
const FlexItem = struct {
    node: NodeId,
    /// 在兄弟里的次序
    order: u32,
    /// 尺寸样式解析出的值（含 box-sizing 调整）
    size: Size(?f32),
    /// 原始尺寸样式（认尺寸关键字用）
    size_style: Size(types.Dimension),
    min_size: Size(?f32),
    max_size: Size(?f32),
    aspect_ratio: ?f32,
    align_self: AlignSelf,
    overflow: Point(types.Overflow),
    scrollbar_width: f32,
    flex_shrink: f32,
    flex_grow: f32,
    /// 用到的 flex 基准是不是确定的（不是从内容推出来的）
    flex_basis_is_definite: bool = false,
    /// 考虑了基于内容的自动最小尺寸之后的最小主轴尺寸
    resolved_minimum_main_size: f32 = 0,
    /// position: relative 的偏移，换算到容器坐标的（宽、高）
    relative_inset: Size(f32),
    margin: Rect(f32),
    margin_is_auto: Rect(bool),
    padding: Rect(f32),
    border: Rect(f32),
    box_sizing: types.BoxSizing,
    flex_basis: f32 = 0,
    inner_flex_basis: f32 = 0,
    violation: f32 = 0,
    frozen: bool = false,
    /// max- 或 min-content 的 flex 分数（§9.9.1）
    content_flex_fraction: f32 = 0,
    hypothetical_inner_size: Size(f32) = types.zero_size,
    hypothetical_outer_size: Size(f32) = types.zero_size,
    target_size: Size(f32) = types.zero_size,
    outer_target_size: Size(f32) = types.zero_size,
    baseline: f32 = 0,
    /// 相对自然位置的偏移（定位偏移、对齐），不含外边距 / 内边距 / 边框
    offset_main: f32 = 0,
    offset_cross: f32 = 0,

    fn boxSizingAdjustment(item: *const FlexItem) Size(f32) {
        return if (item.box_sizing == .content_box) item.padding.add(item.border).sumAxes() else types.zero_size;
    }
    fn isScrollContainer(item: *const FlexItem) bool {
        return item.overflow.x.isScrollContainer() or item.overflow.y.isScrollContainer();
    }
    /// 交叉尺寸被拉伸到行的交叉尺寸：交叉尺寸是 stretch，或 auto + align-self: stretch，且交叉方向两侧外边距都不是 auto
    fn isStretched(item: *const FlexItem, dir: FlexDirection) bool {
        const cross_size = item.size_style.cross(dir);
        return !item.margin_is_auto.crossStart(dir) and !item.margin_is_auto.crossEnd(dir) and
            (cross_size.isStretch() or (item.align_self.eql(.stretch) and cross_size.isAuto()));
    }
    /// 参加基线对齐：align-self: baseline，交叉方向两侧外边距都不是 auto
    fn participatesInBaselineAlignment(item: *const FlexItem, dir: FlexDirection) bool {
        return item.align_self.eql(.baseline) and !item.margin_is_auto.crossStart(dir) and !item.margin_is_auto.crossEnd(dir);
    }
};

const FlexLine = struct {
    items: []FlexItem,
    cross_size: f32 = 0,
    offset_cross: f32 = 0,
};

/// 算法里反复用到的量
const Constants = struct {
    dir: FlexDirection,
    layout_direction: types.Direction,
    is_row: bool,
    is_column: bool,
    is_wrap: bool,
    is_wrap_reverse: bool,
    min_size: Size(?f32),
    max_size: Size(?f32),
    border: Rect(f32),
    /// 内容盒到边框盒：内边距 + 边框 + 滚动条槽
    content_box_inset: Rect(f32),
    /// 内边距盒外面的一圈：边框 + 滚动条槽
    padding_box_inset: Rect(f32),
    scrollbar_gutter: Point(f32),
    /// 自己的内边距（算可滚动溢出用）
    padding: Rect(f32),
    is_scroll_container: bool,
    gap: Size(f32),
    align_items: AlignItems,
    align_content: AlignContent,
    justify_content: types.JustifyContent,
    node_outer_size: Size(?f32),
    node_inner_size: Size(?f32),
    /// 已知的主轴尺寸是不是确定的（父节点按这个节点自己的内容给的尺寸不算确定）
    known_main_size_is_definite: bool,
    has_definite_main_size: bool,
    has_definite_cross_size: bool,
    /// 不拉伸的项目按 fit-content 放进去的交叉方向空间是不是确定的
    cross_axis_available_space_is_definite: bool,
    container_size: Size(f32) = types.zero_size,
    inner_container_size: Size(f32) = types.zero_size,

    /// 主轴 / 交叉轴反向换成物理方向的滚动原点（含 RTL 的行内方向）
    fn scrollOriginReversed(c: *const Constants) Point(bool) {
        const main = c.dir.isReverse();
        const cross = c.is_wrap_reverse;
        const x = if (c.is_column) cross else main;
        return .{ .x = x != c.layout_direction.isRtl(), .y = if (c.is_column) main else cross };
    }

    /// 内边距盒的尺寸：边框盒减边框和滚动条槽
    fn paddingBoxSize(c: *const Constants) Size(f32) {
        return .{ .width = c.container_size.width - c.border.horizontalSum() - c.scrollbar_gutter.x, .height = c.container_size.height - c.border.verticalSum() - c.scrollbar_gutter.y };
    }
};

// ─── 子节点排版的便捷调用 ───

fn measureChildSize(tree: anytype, node: NodeId, known: Size(?f32), parent: Size(?f32), available: Size(AvailableSpace), sizing_mode: types.SizingMode, axis: types.AbsoluteAxis) Error!f32 {
    const out = try tree.computeChildLayout(node, .{ .known_dimensions = known, .parent_size = parent, .available_space = available, .sizing_mode = sizing_mode, .axis = .fromAbsolute(axis), .run_mode = .compute_size });
    return out.size.get(axis);
}

fn measureChildSizeBoth(tree: anytype, node: NodeId, known: Size(?f32), parent: Size(?f32), available: Size(AvailableSpace), sizing_mode: types.SizingMode) Error!Size(f32) {
    const out = try tree.computeChildLayout(node, .{ .known_dimensions = known, .parent_size = parent, .available_space = available, .sizing_mode = sizing_mode, .axis = .both, .run_mode = .compute_size });
    return out.size;
}

fn performChildLayout(tree: anytype, node: NodeId, known: Size(?f32), parent: Size(?f32), available: Size(AvailableSpace), sizing_mode: types.SizingMode) Error!LayoutOutput {
    return tree.computeChildLayout(node, .{ .known_dimensions = known, .parent_size = parent, .available_space = available, .sizing_mode = sizing_mode, .axis = .both, .run_mode = .perform_layout });
}

fn performChildLayoutDefiniteness(tree: anytype, node: NodeId, known: Size(?f32), definite: Size(bool), parent: Size(?f32), available: Size(AvailableSpace), sizing_mode: types.SizingMode) Error!LayoutOutput {
    return tree.computeChildLayout(node, .{ .known_dimensions = known, .known_dimensions_are_definite = definite, .parent_size = parent, .available_space = available, .sizing_mode = sizing_mode, .axis = .both, .run_mode = .perform_layout });
}

// ─── 尺寸关键字 ───

const KeywordResolution = union(enum) {
    /// 在这个可用空间约束下量出来
    measure: AvailableSpace,
    /// 直接就是这个尺寸
    exact: f32,
};

/// 尺寸样式是 min-content / max-content / fit-content / fit-content(...) / stretch 时怎么解析；
/// stretch_size 是拉满可用空间（减掉外边距）的尺寸。不是关键字或解析不了时返回 null（当 auto）
fn resolveSizingKeyword(style: types.Dimension, stretch_size: ?f32, percent_basis: ?f32) ?KeywordResolution {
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

// ─── 对齐 ───

/// self-start / self-end 换成相对容器方向的 start / end（只有行内方向会因方向不同而翻转）
fn resolveSelfRelative(a: AlignItems, item_direction: types.Direction, container_direction: types.Direction, axis_is_inline: bool) AlignItems {
    const flip = axis_is_inline and item_direction != container_direction;
    return .{ .keyword = switch (a.keyword) {
        .self_start => if (flip) .end else .start,
        .self_end => if (flip) .start else .end,
        else => |k| k,
    }, .safety = a.safety };
}

/// safe 对齐在溢出时退回 start
fn resolveSelfAlignmentSafety(a: AlignItems, overflows: bool) types.AlignItemsKeyword {
    return if (a.safety == .safe and overflows) .start else a.keyword;
}

/// 分布式对齐（stretch、space-*）在只有一项或溢出时的退回，以及 safe 的退回
fn applyAlignmentFallback(free_space: f32, num_items: usize, mode: AlignContent) types.AlignContentKeyword {
    var keyword = if (mode.keyword == .normal) types.AlignContentKeyword.stretch else mode.keyword;
    var is_safe = mode.safety == .safe;
    if (num_items <= 1 or free_space <= 0) {
        switch (keyword) {
            .stretch => keyword = .flex_start,
            .space_between => {
                keyword = .flex_start;
                is_safe = true;
            },
            .space_around, .space_evenly => {
                keyword = .center;
                is_safe = true;
            },
            else => {},
        }
    }
    if (free_space <= 0 and is_safe) keyword = .start;
    return keyword;
}

/// justify-content / align-content 的偏移：第一项是起始偏移，后面每项是和前一项的间距
fn computeAlignmentOffset(free_space: f32, num_items: usize, gap: f32, mode: types.AlignContentKeyword, flex_reversed: bool, is_first: bool) f32 {
    const n: f32 = @floatFromInt(num_items);
    if (is_first) return switch (mode) {
        .start => 0,
        .flex_start => if (flex_reversed) free_space else 0,
        .end => free_space,
        .flex_end => if (flex_reversed) 0 else free_space,
        .center => free_space / 2,
        .normal, .stretch, .space_between => 0,
        .space_around => if (free_space >= 0) (free_space / n) / 2 else free_space / 2,
        .space_evenly => if (free_space >= 0) free_space / (n + 1) else free_space / 2,
    };
    const fs = @max(free_space, 0);
    return gap + switch (mode) {
        .start, .flex_start, .end, .flex_end, .center, .normal, .stretch => 0,
        .space_between => fs / (n - 1),
        .space_around => fs / n,
        .space_evenly => fs / (n + 1),
    };
}

/// 滚动容器的基线由内容决定、夹在边框盒里；没有基线时用边框盒底边
fn childFirstBaseline(first: ?f32, height: f32, overflow_y: types.Overflow) ?f32 {
    if (overflow_y.isScrollContainer()) return @max(@min(first orelse height, height), 0);
    return first;
}

fn sumAxisGaps(gap: f32, num_items: usize) f32 {
    return if (num_items <= 1) 0 else gap * @as(f32, @floatFromInt(num_items - 1));
}

// ─── 入口 ───

/// 按弹性盒算法排一个容器和它的直接子节点
pub fn compute(tree: anytype, node: NodeId, inputs: LayoutInput) Error!LayoutOutput {
    const style = tree.style(node);
    const parent_size = inputs.parent_size;
    const padding = types.resolveRectOrZero(style.padding, parent_size.width);
    const border = types.resolveRectOrZero(style.border, parent_size.width);
    const padding_border_sum = padding.sumAxes();
    const pb = Size(f32){ .width = padding_border_sum.width + border.horizontalSum(), .height = padding_border_sum.height + border.verticalSum() };
    const box_sizing_adjustment = if (style.box_sizing == .content_box) pb else types.zero_size;

    const min_size = maybeAdd(types.applyAspectRatio(types.resolveSize(style.min_size, parent_size), style.aspect_ratio), box_sizing_adjustment);
    const max_size = maybeAdd(types.applyAspectRatio(types.resolveSize(style.max_size, parent_size), style.aspect_ratio), box_sizing_adjustment);
    const clamped_style_size: Size(?f32) = if (inputs.sizing_mode == .inherent_size)
        maybeClamp(maybeAdd(types.applyAspectRatio(types.resolveSize(style.size, parent_size), style.aspect_ratio), box_sizing_adjustment), min_size, max_size)
    else
        types.none_size;

    // 同一方向最小最大都给了而且最大 <= 最小：尺寸就是最小
    const min_max_definite = Size(?f32){
        .width = if (min_size.width != null and max_size.width != null and max_size.width.? <= min_size.width.?) min_size.width else null,
        .height = if (min_size.height != null and max_size.height != null and max_size.height.? <= min_size.height.?) min_size.height else null,
    };
    // 容器尺寸不小于内边距加边框
    const styled_known = types.orSize(inputs.known_dimensions, maybeMax(types.orSize(min_max_definite, clamped_style_size), Size(?f32){ .width = pb.width, .height = pb.height }));

    if (inputs.run_mode == .compute_size) {
        if (styled_known.width != null and styled_known.height != null) return .fromOuterSize(.{ .width = styled_known.width.?, .height = styled_known.height.? });
        if (inputs.axis == .horizontal) if (styled_known.width) |w| return .fromOuterSize(.{ .width = w, .height = 0 });
    }

    // 确定性标记只对父节点给的已知尺寸有意义；自己样式解析出来的总是确定的
    const definite = Size(bool){
        .width = inputs.known_dimensions_are_definite.width or inputs.known_dimensions.width == null,
        .height = inputs.known_dimensions_are_definite.height or inputs.known_dimensions.height == null,
    };
    var preliminary_inputs = inputs;
    preliminary_inputs.known_dimensions = styled_known;
    preliminary_inputs.known_dimensions_are_definite = definite;
    return computePreliminary(tree, node, preliminary_inputs);
}

/// 规范 §9 的主流程
fn computePreliminary(tree: anytype, node: NodeId, inputs: LayoutInput) Error!LayoutOutput {
    const known_dimensions = inputs.known_dimensions;
    var constants = computeConstants(tree.style(node), known_dimensions, inputs.known_dimensions_are_definite, inputs.parent_size, inputs.available_space);

    if (tree.childCount(node) == 0) return computeEmptyContainerLayout(tree, inputs, &constants);

    // 小容器（十几个子节点以内）的临时数组放栈上，放不下再向树要
    var stack_buf: [8 * 1024]u8 align(16) = undefined;
    var stack: std.heap.BufferFirstAllocator = .init(&stack_buf, tree.allocator());
    const gpa = stack.allocator();
    // 9.1 生成弹性项目
    const flex_items = try generateFlexItems(tree, gpa, node, &constants);
    defer gpa.free(flex_items);

    // 9.2 2. 主轴和交叉轴的可用空间
    const available_space = determineAvailableSpace(known_dimensions, inputs.available_space, &constants);
    // 3. 每个项目的 flex 基准尺寸和假设主轴尺寸
    try determineFlexBaseSize(tree, &constants, available_space, flex_items);

    // 9.3 5. 把项目收进弹性行
    const flex_lines = try collectFlexLines(gpa, &constants, available_space, flex_items);
    defer gpa.free(flex_lines);

    // 容器主轴尺寸没定时现在定，再按新尺寸解析百分比间距
    const dir = constants.dir;
    if (constants.node_inner_size.main(dir)) |inner_main| {
        constants.inner_container_size.setMain(dir, inner_main);
        constants.container_size.setMain(dir, inner_main + constants.content_box_inset.mainSum(dir));
    } else {
        try determineContainerMainSize(tree, available_space, flex_lines, &constants);
        constants.node_inner_size.setMain(dir, constants.inner_container_size.main(dir));
        constants.node_outer_size.setMain(dir, constants.container_size.main(dir));
        const inner_main = constants.inner_container_size.main(dir);
        constants.gap.setMain(dir, tree.style(node).gap.main(dir).resolve(inner_main) orelse 0);
    }

    // 只要主轴尺寸时到这里就够了（下面不会再改它），省得量每个项目的交叉尺寸
    if (inputs.run_mode == .compute_size and dir.mainAxisIsRequestedAxis(inputs.axis))
        return .fromOuterSize(types.zero_size.withMain(dir, constants.container_size.main(dir)));

    // 6. 解析弹性长度
    for (flex_lines) |*line| resolveFlexibleLengths(line, &constants);
    // 9.4 7. 假设交叉尺寸
    for (flex_lines) |*line| try determineHypotheticalCrossSize(tree, line, &constants, known_dimensions, available_space);
    try calculateChildrenBaselines(tree, known_dimensions, available_space, flex_lines, &constants);
    // 8. 每行的交叉尺寸
    calculateCrossSize(flex_lines, known_dimensions, &constants);
    // 9. align-content: stretch
    handleAlignContentStretch(flex_lines, known_dimensions, &constants);
    // 11. 每个项目的实际交叉尺寸
    determineUsedCrossSize(tree, flex_lines, &constants);
    // 9.5 12. 分配剩余空间
    distributeRemainingFreeSpace(flex_lines, &constants);
    // 9.6 13. 交叉方向的 auto 外边距（含 14）
    resolveCrossAxisAutoMargins(flex_lines, &constants);
    // 15. 容器的交叉尺寸
    const total_line_cross_size = determineContainerCrossSize(flex_lines, known_dimensions, &constants);

    if (inputs.run_mode == .compute_size) return .fromOuterSize(constants.container_size);

    // 16. 按 align-content 摆放各行
    alignFlexLinesPerAlignContent(flex_lines, &constants, total_line_cross_size);
    // 最后一遍：定下每个项目的布局
    const inflow_overflow = try finalLayoutPass(tree, flex_lines, &constants);
    // 绝对定位的子节点（包含块是这个容器）
    const absolute_overflow = try layoutAbsoluteChildren(tree, node, &constants);
    const scrollable_overflow = types.finalizeOverflow(types.unionRect(inflow_overflow, absolute_overflow), constants.paddingBoxSize(), constants.scrollOriginReversed(), constants.is_scroll_container);

    // display: none 的子节点置零
    const count = tree.childCount(node);
    for (0..count) |order| {
        const child = tree.childAt(node, order);
        if (tree.style(child).display == .none) {
            tree.setUnroundedLayout(child, .withOrder(@intCast(order)));
            _ = try tree.computeChildLayout(child, LayoutInput.hidden);
        }
    }

    // 8.5 容器的第一条基线：取视觉上最靠起始边的那一行（wrap-reverse 时是最后一行）
    var first_baseline: ?f32 = null;
    if (flex_lines.len > 0) {
        const line = if (constants.is_wrap_reverse) flex_lines[flex_lines.len - 1] else flex_lines[0];
        if (line.items.len > 0) {
            if (constants.is_column) {
                // 列容器取最靠起始边的项目（反向时是弹性次序里的最后一个）
                first_baseline = (if (dir.isReverse()) line.items[line.items.len - 1] else line.items[0]).baseline;
            } else {
                var chosen = &line.items[0];
                for (line.items) |*item| if (item.participatesInBaselineAlignment(dir)) {
                    chosen = item;
                    break;
                };
                first_baseline = chosen.baseline;
            }
        }
    }
    return .{ .size = constants.container_size, .scrollable_overflow = scrollable_overflow, .baselines = .{ .first = first_baseline } };
}

/// 没有子节点的容器：尺寸只由自己的样式和可用空间决定
fn computeEmptyContainerLayout(tree: anytype, inputs: LayoutInput, constants: *Constants) Error!LayoutOutput {
    const dir = constants.dir;
    const available_space = determineAvailableSpace(inputs.known_dimensions, inputs.available_space, constants);
    if (constants.node_inner_size.main(dir)) |inner_main| {
        constants.inner_container_size.setMain(dir, inner_main);
        constants.container_size.setMain(dir, inner_main + constants.content_box_inset.mainSum(dir));
    } else {
        try determineContainerMainSize(tree, available_space, &.{}, constants);
    }
    if (inputs.run_mode == .compute_size and dir.mainAxisIsRequestedAxis(inputs.axis))
        return .fromOuterSize(types.zero_size.withMain(dir, constants.container_size.main(dir)));
    _ = determineContainerCrossSize(&.{}, inputs.known_dimensions, constants);
    // 没有内容：RTL 时溢出区从右边起（滚动原点在右）
    const pbs = constants.paddingBoxSize();
    const rect: Rect(f32) = .{ .left = 0, .right = if (constants.layout_direction.isRtl()) @max(pbs.width, 0) else 0, .top = 0, .bottom = 0 };
    return .{ .size = constants.container_size, .scrollable_overflow = types.finalizeOverflow(rect, pbs, constants.scrollOriginReversed(), constants.is_scroll_container) };
}

/// normal 对弹性项目来说就是 stretch
fn resolveNormalAlignment(a: AlignItems) AlignItems {
    return if (a.keyword == .normal) .stretch else a;
}

fn computeConstants(style: *const Style, known_dimensions: Size(?f32), known_definite: Size(bool), parent_size: Size(?f32), available_space: Size(AvailableSpace)) Constants {
    const dir = style.flex_direction;
    const padding = types.resolveRectOrZero(style.padding, parent_size.width);
    const border = types.resolveRectOrZero(style.border, parent_size.width);
    const box_sizing_adjustment = if (style.box_sizing == .content_box) padding.add(border).sumAxes() else types.zero_size;

    const rtl = style.direction.isRtl();
    // overflow: scroll 时留滚动条槽；方向要转置：竖着滚的要占横向空间
    const gutter = Point(f32){
        .x = if (style.overflow.y == .scroll) style.scrollbar_width else 0,
        .y = if (style.overflow.x == .scroll) style.scrollbar_width else 0,
    };
    var content_box_inset = padding.add(border);
    content_box_inset.bottom += gutter.y;
    if (rtl) content_box_inset.left += gutter.x else content_box_inset.right += gutter.x;
    const padding_box_inset = border.add(.{ .left = if (rtl) gutter.x else 0, .right = if (rtl) 0 else gutter.x, .top = 0, .bottom = gutter.y });

    const node_inner_size = maybeSub(known_dimensions, content_box_inset.sumAxes());
    const has_definite_cross_size = known_definite.cross(dir) and known_dimensions.cross(dir) != null;
    const gap_basis = types.unwrapOrSize(node_inner_size, types.zero_size);
    return .{
        .dir = dir,
        .layout_direction = style.direction,
        .is_row = dir.isRow(),
        .is_column = dir.isColumn(),
        .is_wrap = style.flex_wrap.isMultiLine(),
        .is_wrap_reverse = style.flex_wrap.isReverse(),
        .min_size = maybeAdd(types.applyAspectRatio(types.resolveSize(style.min_size, parent_size), style.aspect_ratio), box_sizing_adjustment),
        .max_size = maybeAdd(types.applyAspectRatio(types.resolveSize(style.max_size, parent_size), style.aspect_ratio), box_sizing_adjustment),
        .border = border,
        .content_box_inset = content_box_inset,
        .padding_box_inset = padding_box_inset,
        .scrollbar_gutter = gutter,
        .padding = padding,
        .is_scroll_container = style.overflow.x.isScrollContainer() or style.overflow.y.isScrollContainer(),
        .gap = .{ .width = style.gap.width.resolveOrZero(gap_basis.width), .height = style.gap.height.resolveOrZero(gap_basis.height) },
        .align_items = resolveNormalAlignment(style.align_items),
        // normal 对弹性容器是 stretch；主轴上 stretch 等于 flex-start
        .align_content = if (style.align_content.keyword == .normal) .stretch else style.align_content,
        .justify_content = if (style.justify_content.keyword == .normal) .flex_start else style.justify_content,
        .node_outer_size = known_dimensions,
        .node_inner_size = node_inner_size,
        .known_main_size_is_definite = known_definite.main(dir),
        .has_definite_main_size = known_definite.main(dir) and known_dimensions.main(dir) != null,
        .has_definite_cross_size = has_definite_cross_size,
        .cross_axis_available_space_is_definite = has_definite_cross_size or available_space.cross(dir) == .definite,
    };
}

/// position: relative 的偏移换算成容器主轴 / 交叉轴上的一个偏移（考虑弹性方向和书写方向）
fn resolveRelativeInset(inset: Rect(?f32), constants: *const Constants) Size(f32) {
    const dir = constants.dir;
    const rtl = constants.layout_direction.isRtl();
    const main = if (dir.isRow() and rtl)
        inset.mainEnd(dir) orelse (if (inset.mainStart(dir)) |p| -p else 0)
    else
        inset.mainStart(dir) orelse (if (inset.mainEnd(dir)) |p| -p else 0);
    const cross = if (dir.isColumn() and rtl)
        (if (inset.crossEnd(dir)) |p| -p else inset.crossStart(dir) orelse 0)
    else
        inset.crossStart(dir) orelse (if (inset.crossEnd(dir)) |p| -p else 0);
    var out = types.zero_size;
    out.setMain(dir, main);
    out.setCross(dir, cross);
    return out;
}

/// 9.1 生成弹性项目（绝对定位和 display: none 的不算）
fn generateFlexItems(tree: anytype, gpa: std.mem.Allocator, node: NodeId, constants: *const Constants) Error![]FlexItem {
    // 项目的百分比尺寸按容器内容盒解析，前提是那个尺寸是确定的
    const percent_basis = if (constants.known_main_size_is_definite) constants.node_inner_size else constants.node_inner_size.withMain(constants.dir, null);
    const count = tree.childCount(node);
    var items: std.ArrayList(FlexItem) = try .initCapacity(gpa, count);
    errdefer items.deinit(gpa);
    for (0..count) |index| {
        const child = tree.childAt(node, index);
        const cs = tree.style(child);
        if (cs.position.isOutOfFlow() or cs.display == .none) continue;
        const padding = types.resolveRectOrZero(cs.padding, constants.node_inner_size.width);
        const border = types.resolveRectOrZero(cs.border, constants.node_inner_size.width);
        const adj = if (cs.box_sizing == .content_box) padding.add(border).sumAxes() else types.zero_size;
        const inset: Rect(?f32) = .{
            .left = cs.inset.left.resolve(constants.node_inner_size.width),
            .right = cs.inset.right.resolve(constants.node_inner_size.width),
            .top = cs.inset.top.resolve(constants.node_inner_size.height),
            .bottom = cs.inset.bottom.resolve(constants.node_inner_size.height),
        };
        items.appendAssumeCapacity(.{
            .node = child,
            .order = @intCast(index),
            .size = maybeAdd(types.applyAspectRatio(types.resolveSize(cs.size, percent_basis), cs.aspect_ratio), adj),
            .size_style = cs.size,
            .min_size = maybeAdd(types.resolveSize(cs.min_size, percent_basis), adj),
            .max_size = maybeAdd(types.resolveSize(cs.max_size, percent_basis), adj),
            .aspect_ratio = cs.aspect_ratio,
            .relative_inset = if (cs.position == .relative) resolveRelativeInset(inset, constants) else types.zero_size,
            .margin = types.resolveRectOrZero(cs.margin, constants.node_inner_size.width),
            .margin_is_auto = .{ .left = cs.margin.left.isAuto(), .right = cs.margin.right.isAuto(), .top = cs.margin.top.isAuto(), .bottom = cs.margin.bottom.isAuto() },
            .padding = padding,
            .border = border,
            .box_sizing = cs.box_sizing,
            .align_self = resolveSelfRelative(resolveNormalAlignment(cs.align_self orelse constants.align_items), cs.direction, constants.layout_direction, constants.is_column),
            .overflow = cs.overflow,
            .scrollbar_width = cs.scrollbar_width,
            .flex_grow = cs.flex_grow,
            .flex_shrink = cs.flex_shrink,
        });
    }
    return items.toOwnedSlice(gpa);
}

/// 9.2 2. 可用空间：内容盒尺寸确定就用它，否则从外面给的可用空间减掉内边距、边框（外边距父节点已经减了）
fn determineAvailableSpace(known_dimensions: Size(?f32), outer: Size(AvailableSpace), constants: *const Constants) Size(AvailableSpace) {
    const h = constants.content_box_inset.horizontalSum();
    const v = constants.content_box_inset.verticalSum();
    return .{
        .width = if (known_dimensions.width) |w| .{ .definite = @max(w - h, 0) } else maybeMax(maybeSub(outer.width, h), @as(f32, 0)),
        .height = if (known_dimensions.height) |hh| .{ .definite = @max(hh - v, 0) } else maybeMax(maybeSub(outer.height, v), @as(f32, 0)),
    };
}

/// 9.2 3. flex 基准尺寸和假设主轴尺寸
fn determineFlexBaseSize(tree: anytype, constants: *const Constants, available_space: Size(AvailableSpace), items: []FlexItem) Error!void {
    const dir = constants.dir;
    for (items) |*child| {
        const child_style = tree.style(child.node);
        const cross_parent = constants.node_inner_size.cross(dir);
        const child_parent_size = types.none_size.withCross(dir, cross_parent);

        // 通过宽高比转过来的最小最大尺寸也要考虑（csswg-drafts#10997）
        const transferred_min = types.applyAspectRatio(child.min_size, child.aspect_ratio);
        const transferred_max = types.applyAspectRatio(child.max_size, child.aspect_ratio);
        const min_cross = transferred_min.cross(dir);
        const max_cross = transferred_max.cross(dir);

        // 交叉方向可用空间按最小最大夹住
        const cross_available: AvailableSpace = switch (available_space.cross(dir)) {
            .definite => |val| .{ .definite = maybeClamp(@max((cross_parent orelse val) - child.margin.crossSum(dir), 0), min_cross, max_cross) },
            .min_content => if (min_cross) |m| .{ .definite = m } else .min_content,
            .max_content => if (max_cross) |m| .{ .definite = m } else .max_content,
        };

        var cross_is_definite = child.size.cross(dir) != null;
        var known = child.size.withMain(dir, null);
        // 确定的交叉尺寸先按交叉方向最小最大夹住，宽高比转过去的尺寸才对
        known.setCross(dir, maybeClamp(known.cross(dir), min_cross, max_cross));
        if (child.align_self.eql(.stretch) and !child.margin_is_auto.crossStart(dir) and !child.margin_is_auto.crossEnd(dir) and known.cross(dir) == null) {
            known.setCross(dir, cross_available.toOption());
            // 容器交叉尺寸确定时拉伸项目的交叉尺寸也确定
            cross_is_definite = !constants.is_wrap and constants.has_definite_cross_size and cross_parent != null;
        }

        const box_adj = child.boxSizingAdjustment().main(dir);
        // 百分比 flex-basis 按容器内容盒的主轴尺寸解析，前提是它确定
        const percent_main: ?f32 = if (constants.known_main_size_is_definite) constants.node_inner_size.main(dir) else null;
        const basis_style = child_style.flex_basis;
        const flex_basis_resolved = maybeAdd(basis_style.resolve(percent_main), box_adj);

        child.flex_basis = blk: {
            const main_size = child.size.main(dir);
            const main_stretch_size = maybeMax(maybeSub(percent_main, child.margin.mainSum(dir)), @as(f32, 0));

            // A. 确定的 flex 基准就是 flex 基准尺寸；flex-basis 是尺寸关键字时代替主轴尺寸
            var keyword_available: ?AvailableSpace = null;
            if (basis_style == .content) {
                // flex-basis: content 按内容量（不看主轴尺寸），约束用下面的默认值
            } else if (basis_style.isSizingKeyword()) {
                if (resolveSizingKeyword(basis_style, main_stretch_size, percent_main)) |r| switch (r) {
                    .exact => |s| {
                        child.flex_basis_is_definite = true;
                        break :blk s;
                    },
                    .measure => |a| keyword_available = a,
                };
            } else {
                const from_size: ?f32 = if (basis_style.isAuto()) main_size else null;
                if (flex_basis_resolved orelse from_size) |b| {
                    child.flex_basis_is_definite = true;
                    break :blk b;
                }
                // 主轴尺寸是尺寸关键字：要么直接是尺寸，要么决定量的时候的约束
                if (basis_style.isAuto()) {
                    if (resolveSizingKeyword(child.size_style.main(dir), main_stretch_size, percent_main)) |r| switch (r) {
                        .exact => |s| {
                            child.flex_basis_is_definite = true;
                            break :blk s;
                        },
                        .measure => |a| keyword_available = a,
                    };
                }
            }

            // B. 有宽高比、交叉尺寸确定：flex 基准由交叉尺寸经宽高比算出，也是确定的
            if (cross_is_definite) if (child.aspect_ratio) |ratio| if (known.cross(dir)) |c| {
                child.flex_basis_is_definite = true;
                break :blk if (dir.isRow()) c * ratio else c / ratio;
            };

            // E. 否则在可用空间里量（content 当 max-content）；主轴在块方向又要交叉尺寸时交叉尺寸用 fit-content
            const main_available: AvailableSpace = keyword_available orelse (if (available_space.main(dir) == .min_content) .min_content else .max_content);
            const child_available = types.max_content_size.withMain(dir, main_available).withCross(dir, cross_available);
            break :blk try measureChildSize(tree, child.node, known, child_parent_size, child_available, .content_size, dir.mainAxis());
        };

        // flex 基准不小于内边距加边框（规范说内容盒不该在这里截到 0，但 Chrome 和 Firefox 都这么做）
        const pb_main = child.padding.mainSum(dir) + child.border.mainSum(dir);
        child.flex_basis = @max(child.flex_basis, pb_main);
        child.inner_flex_basis = child.flex_basis - pb_main;

        const pb_sums = child.padding.add(child.border).sumAxes();

        // 主轴方向的 parent_size 不能给：同方向的百分比尺寸不该参与 min-content 贡献（css-sizing-3 §5.2.1c）
        const overflow_min = Size(?f32){ .width = child.overflow.x.automaticMinSize(), .height = child.overflow.y.automaticMinSize() };
        const style_min_main = types.orSize(child.min_size, overflow_min).main(dir);
        child.resolved_minimum_main_size = style_min_main orelse auto_min: {
            // 4.5 弹性项目的自动最小尺寸
            const min_content_main = try measureChildSize(tree, child.node, known, child_parent_size, types.min_content_size.withCross(dir, cross_available), .content_size, dir.mainAxis());
            const clamped = maybeMin(maybeMin(min_content_main, child.size.main(dir)), transferred_max.main(dir));
            break :auto_min maybeMax(clamped, @as(?f32, pb_sums.main(dir)));
        };

        // 宽高比转过来的尺寸只夹假设主轴尺寸，不参与解析弹性长度和夹最终尺寸
        const hyp_min = maybeMax(maybeMax(child.resolved_minimum_main_size, transferred_min.main(dir)), @as(?f32, pb_sums.main(dir)));
        const hyp_inner = maybeClamp(child.flex_basis, @as(?f32, hyp_min), transferred_max.main(dir));
        child.hypothetical_inner_size.setMain(dir, hyp_inner);
        child.hypothetical_outer_size.setMain(dir, hyp_inner + child.margin.mainSum(dir));
    }
}
/// 9.3 5. 把项目收进弹性行（一行放不下就换行；第一个就放不下也单独占一行）
fn collectFlexLines(gpa: std.mem.Allocator, constants: *const Constants, available_space: Size(AvailableSpace), items: []FlexItem) Error![]FlexLine {
    const dir = constants.dir;
    // 换行要确定的主轴尺寸；容器主轴尺寸是从自己内容推出来的（不确定）时全放一行，和按 min/max-content 量它时一致
    if (!constants.is_wrap or !constants.known_main_size_is_definite) return single(gpa, items);
    const main_available: AvailableSpace = if (constants.max_size.main(dir)) |max_size| blk: {
        var available = available_space.main(dir).toOption() orelse max_size;
        // 主轴尺寸不确定时最多是最大尺寸，换行按最大尺寸而不是可用空间
        if (!constants.has_definite_main_size) available = @min(available, max_size);
        break :blk .{ .definite = maybeMax(available, constants.min_size.main(dir)) };
    } else if (!dir.isRow() and !constants.has_definite_main_size and available_space.main(dir) == .definite)
        // 列容器的自动主轴尺寸由内容决定，祖先给的确定可用空间不限制它在哪换行（行容器的自动宽度按可用空间算，所以会换）
        .max_content
    else
        available_space.main(dir);

    switch (main_available) {
        // max-content 约束下永远不换行
        .max_content => return single(gpa, items),
        // min-content 约束下每个换行机会都用上：一项一行
        .min_content => {
            const lines = try gpa.alloc(FlexLine, items.len);
            for (lines, 0..) |*l, i| l.* = .{ .items = items[i .. i + 1] };
            return lines;
        },
        .definite => |limit| {
            var lines: std.ArrayList(FlexLine) = .empty;
            errdefer lines.deinit(gpa);
            const gap = constants.gap.main(dir);
            var rest = items;
            while (rest.len > 0) {
                var line_length: f32 = 0;
                var index = rest.len;
                for (rest, 0..) |child, i| {
                    // 间距只在项目之间，第一项不算
                    line_length += child.hypothetical_outer_size.main(dir) + (if (i == 0) 0 else gap);
                    if (line_length > limit and i != 0) {
                        index = i;
                        break;
                    }
                }
                try lines.append(gpa, .{ .items = rest[0..index] });
                rest = rest[index..];
            }
            return lines.toOwnedSlice(gpa);
        },
    }
}

fn single(gpa: std.mem.Allocator, items: []FlexItem) Error![]FlexLine {
    const lines = try gpa.alloc(FlexLine, 1);
    lines[0] = .{ .items = items };
    return lines;
}

/// 给项目排版时它的已知尺寸算不算确定：主轴上容器主轴尺寸确定或项目的 flex 基准确定才算（§9.8）；
/// 交叉方向拉伸的、交叉尺寸样式确定的算；不拉伸的列容器项目宽度按 fit-content 放进确定空间里也算
fn itemKnownDimensionDefiniteness(constants: *const Constants, item: *const FlexItem) Size(bool) {
    const dir = constants.dir;
    const main_definite = constants.has_definite_main_size or item.flex_basis_is_definite;
    const cross_definite = item.isStretched(dir) or item.size.cross(dir) != null or (!dir.isRow() and constants.cross_axis_available_space_is_definite);
    return (Size(bool){ .width = true, .height = true }).withMain(dir, main_definite).withCross(dir, cross_definite);
}

/// 项目在容器主轴固有尺寸里占的长度：max(flex 基准, 最小主轴尺寸) + 外边距，不小于内边距加边框
fn itemMainLength(child: *const FlexItem, dir: FlexDirection) f32 {
    const pb = child.padding.add(child.border).mainSum(dir);
    return @max(maybeMax(child.flex_basis, child.min_size.main(dir)) + child.margin.mainSum(dir), pb);
}

/// 容器主轴尺寸（还没定的时候）
fn determineContainerMainSize(tree: anytype, available_space: Size(AvailableSpace), lines: []FlexLine, constants: *Constants) Error!void {
    const dir = constants.dir;
    const main_inset = constants.content_box_inset.mainSum(dir);
    const outer_main: f32 = constants.node_outer_size.main(dir) orelse switch (available_space.main(dir)) {
        .definite => |main_available| blk: {
            var longest: f32 = 0;
            for (lines) |line| {
                var total: f32 = sumAxisGaps(constants.gap.main(dir), line.items.len);
                for (line.items) |*c| total += itemMainLength(c, dir);
                longest = @max(longest, total);
            }
            const s = longest + main_inset;
            break :blk if (lines.len > 1) @max(s, main_available) else s;
        },
        .min_content => if (constants.is_wrap) blk: {
            var longest: f32 = 0;
            for (lines) |line| {
                var total: f32 = sumAxisGaps(constants.gap.main(dir), line.items.len);
                for (line.items) |*c| total += itemMainLength(c, dir);
                longest = @max(longest, total);
            }
            break :blk longest + main_inset;
        } else try intrinsicMainSize(tree, available_space, lines, constants),
        .max_content => try intrinsicMainSize(tree, available_space, lines, constants),
    };
    const clamped = @max(maybeClamp(outer_main, constants.min_size.main(dir), constants.max_size.main(dir)), main_inset - (if (dir.isRow()) constants.scrollbar_gutter.x else constants.scrollbar_gutter.y));
    const inner = @max(clamped - main_inset, 0);
    constants.container_size.setMain(dir, clamped);
    constants.inner_container_size.setMain(dir, inner);
    constants.node_inner_size.setMain(dir, inner);
}

/// min/max-content 约束下的容器主轴尺寸：每个项目的内容贡献换成 flex 分数，取各行之和的最大值（§9.9.1）
fn intrinsicMainSize(tree: anytype, available_space: Size(AvailableSpace), lines: []FlexLine, constants: *Constants) Error!f32 {
    const dir = constants.dir;
    var main_size: f32 = 0;
    for (lines) |line| {
        for (line.items) |*item| {
            const style_min = item.min_size.main(dir);
            const margin_sum = item.margin.mainSum(dir);
            const style_preferred = item.size.main(dir);
            const style_max = item.max_size.main(dir);

            // 行容器里夹紧的基准是 max(flex 基准, 首选尺寸)（和 Chrome、Firefox 一致，csswg-drafts#1435）；列容器只用 flex 基准
            const clamping_basis: ?f32 = if (constants.is_row) maybeMax(@as(?f32, item.flex_basis), style_preferred) else item.flex_basis;
            const basis_min: ?f32 = if (item.flex_shrink == 0) clamping_basis else null;
            const basis_max: ?f32 = if (item.flex_grow == 0) clamping_basis else null;
            const min_main = @max(maybeMax(style_min, basis_min) orelse basis_min orelse item.resolved_minimum_main_size, item.resolved_minimum_main_size);
            const max_main = maybeMin(style_max, basis_max) orelse basis_max orelse inf;

            const contribution: f32 = blk: {
                // 夹紧值让内容尺寸无关紧要时不用量
                if (style_preferred) |pref| if (max_main <= min_main or max_main <= pref) break :blk @max(@min(pref, max_main), min_main) + margin_sum;
                if (max_main <= min_main) break :blk min_main + margin_sum;
                if (item.isScrollContainer()) break :blk item.flex_basis + margin_sum;
                // 有确定首选主轴尺寸：内容贡献就是它（不小于内边距加边框），省掉量
                if (style_preferred) |pref| {
                    const inner_main = @max(pref, item.padding.mainSum(dir) + item.border.mainSum(dir));
                    break :blk if (constants.is_row) maybeClamp(inner_main + margin_sum, style_min, style_max) else maybeClamp(@max(inner_main, item.flex_basis) + margin_sum, style_min, style_max);
                }
                const cross_parent = constants.node_inner_size.cross(dir);
                const cross_available = maybeClamp(switch (available_space.cross(dir)) {
                    .definite => |val| AvailableSpace{ .definite = @max((cross_parent orelse val) - item.margin.crossSum(dir), 0) },
                    else => |o| o,
                }, item.min_size.cross(dir), item.max_size.cross(dir));
                const child_available = available_space.withCross(dir, cross_available);
                var known = item.size.withMain(dir, null);
                // 确定的交叉尺寸按交叉最小最大夹住（比最大宽度量得宽会少折行、少报高度）
                const t_min = types.applyAspectRatio(item.min_size, item.aspect_ratio);
                const t_max = types.applyAspectRatio(item.max_size, item.aspect_ratio);
                known.setCross(dir, maybeClamp(known.cross(dir), t_min.cross(dir), t_max.cross(dir)));
                if (item.align_self.eql(.stretch) and known.cross(dir) == null) known.setCross(dir, cross_available.toOption());
                const measured = try measureChildSize(tree, item.node, known, constants.node_inner_size, child_available, .content_size, dir.mainAxis());
                // 已知交叉尺寸经宽高比转过来，作为内容尺寸的下限
                const transferred: ?f32 = if (item.aspect_ratio) |ratio| (if (known.cross(dir)) |c| (if (constants.is_row) c * ratio else c / ratio) else null) else null;
                const inner_main = maybeMax(measured, transferred);
                // 行列不对称：块方向上的 flex 基准不收缩（Taffy 按浏览器结果试出来的）
                break :blk if (constants.is_row) maybeClamp(inner_main + margin_sum, style_min, style_max) else maybeClamp(@max(inner_main, item.flex_basis) + margin_sum, style_min, style_max);
            };
            const diff = contribution - margin_sum - item.flex_basis;
            item.content_flex_fraction = if (diff > 0) diff / @max(1, item.flex_grow) else if (diff < 0) diff / (@max(1, item.flex_shrink) * item.inner_flex_basis) else 0;
        }

        // 每项：flex 基准 + flex 因子 × flex 分数（规范要按行里最大的分数缩放，Chrome 和 Firefox 都没这么做，这里也不做）
        // 换行的行容器至少和最大的项目一样大（另一个项目有负外边距时有用；和 Chrome 一致）
        const floor_by_largest = constants.is_wrap and constants.is_row;
        var largest: f32 = 0;
        var sum: f32 = 0;
        for (line.items) |*item| {
            const fraction = item.content_flex_fraction;
            const contribution: f32 = if (fraction > 0) @max(1, item.flex_grow) * fraction else if (fraction < 0) blk: {
                const scaled = @max(1, item.flex_shrink) * item.inner_flex_basis;
                break :blk if (scaled == 0) 0 else scaled * fraction;
            } else 0;
            const s = item.flex_basis + contribution + item.margin.mainSum(dir);
            if (floor_by_largest) largest = @max(largest, s);
            sum += s;
        }
        main_size = @max(main_size, @max(largest, sum + sumAxisGaps(constants.gap.main(dir), line.items.len)));
    }
    return main_size + constants.content_box_inset.mainSum(dir);
}

/// 9.7 解析弹性长度：定下每个项目的目标主轴尺寸
fn resolveFlexibleLengths(line: *FlexLine, constants: *const Constants) void {
    const dir = constants.dir;
    const total_gap = sumAxisGaps(constants.gap.main(dir), line.items.len);
    const inner_main = constants.node_inner_size.main(dir);

    // 1. 用伸长还是收缩因子
    var total_hyp: f32 = 0;
    for (line.items) |c| total_hyp += c.hypothetical_outer_size.main(dir);
    const used_flex_factor = total_gap + total_hyp;
    const growing = used_flex_factor < (inner_main orelse 0);
    const shrinking = used_flex_factor > (inner_main orelse 0);
    const exactly_sized = !growing and !shrinking;

    // 2. 冻结不能伸缩的项目，目标尺寸就是假设主轴尺寸
    for (line.items) |*child| {
        const inner_target = child.hypothetical_inner_size.main(dir);
        child.target_size.setMain(dir, inner_target);
        if (exactly_sized or (child.flex_grow == 0 and child.flex_shrink == 0) or
            (growing and child.flex_basis > child.hypothetical_inner_size.main(dir)) or
            (shrinking and child.flex_basis < child.hypothetical_inner_size.main(dir)))
        {
            child.frozen = true;
            child.outer_target_size.setMain(dir, inner_target + child.margin.mainSum(dir));
        }
    }
    if (exactly_sized) return;

    // 3. 初始剩余空间
    var used_space: f32 = total_gap;
    for (line.items) |c| used_space += if (c.frozen) c.outer_target_size.main(dir) else c.flex_basis + c.margin.mainSum(dir);
    const initial_free_space = maybeSub(inner_main, used_space) orelse 0;

    // 4. 循环
    while (true) {
        // a. 全冻住了就结束；顺便算 b 要用的已用空间和未冻结项目的因子和
        var all_frozen = true;
        var items_space: f32 = 0;
        var sum_grow: f32 = 0;
        var sum_shrink: f32 = 0;
        for (line.items) |c| {
            if (c.frozen) {
                items_space += c.outer_target_size.main(dir);
            } else {
                all_frozen = false;
                items_space += c.flex_basis + c.margin.mainSum(dir);
                sum_grow += c.flex_grow;
                sum_shrink += c.flex_shrink;
            }
        }
        if (all_frozen) break;

        // b. 剩余空间；因子和小于 1 时按比例缩小
        const used = total_gap + items_space;
        const free_space: f32 = if (growing and sum_grow < 1)
            maybeMin(initial_free_space * sum_grow - total_gap, maybeSub(inner_main, used))
        else if (shrinking and sum_shrink < 1)
            maybeMax(initial_free_space * sum_shrink - total_gap, maybeSub(inner_main, used))
        else
            maybeSub(inner_main, used) orelse (used_flex_factor - used);

        // c. 按因子分配
        if (std.math.isNormal(free_space)) {
            if (growing and sum_grow > 0) {
                for (line.items) |*c| if (!c.frozen) c.target_size.setMain(dir, c.flex_basis + free_space * (c.flex_grow / sum_grow));
            } else if (shrinking and sum_shrink > 0) {
                var sum_scaled: f32 = 0;
                for (line.items) |c| if (!c.frozen) {
                    sum_scaled += c.inner_flex_basis * c.flex_shrink;
                };
                if (sum_scaled > 0) {
                    for (line.items) |*c| if (!c.frozen) c.target_size.setMain(dir, c.flex_basis + free_space * (c.inner_flex_basis * c.flex_shrink / sum_scaled));
                }
            }
        }

        // d. 修正最小最大违例（内容盒不小于 0）
        var total_violation: f32 = 0;
        for (line.items) |*c| if (!c.frozen) {
            const clamped = @max(maybeClamp(c.target_size.main(dir), @as(?f32, c.resolved_minimum_main_size), c.max_size.main(dir)), 0);
            c.violation = clamped - c.target_size.main(dir);
            c.target_size.setMain(dir, clamped);
            c.outer_target_size.setMain(dir, clamped + c.margin.mainSum(dir));
            total_violation += c.violation;
        };

        // e. 冻结过度伸缩的项目
        for (line.items) |*c| if (!c.frozen) {
            c.frozen = if (total_violation > 0) c.violation > 0 else if (total_violation < 0) c.violation < 0 else true;
        };
    }
}
/// 9.4 7. 假设交叉尺寸：用实际主轴尺寸和可用空间排一次，auto 当 fit-content
fn determineHypotheticalCrossSize(tree: anytype, line: *FlexLine, constants: *const Constants, node_size: Size(?f32), available_space: Size(AvailableSpace)) Error!void {
    const dir = constants.dir;
    // 单行、容器交叉尺寸确定时行的交叉尺寸就是它，和项目的假设交叉尺寸无关
    const line_cross_known = !constants.is_wrap and node_size.cross(dir) != null;
    for (line.items) |*child| {
        const pb = child.padding.add(child.border).crossSum(dir);
        // 要拉伸到已知行高的项目不用量：它的假设交叉尺寸行和项目都用不到
        if (line_cross_known and child.isStretched(dir) and !child.participatesInBaselineAlignment(dir)) continue;

        const available_main: AvailableSpace = .{ .definite = @max(constants.container_size.main(dir) - child.margin.mainSum(dir), 0) };
        // 宽高比转过来的尺寸夹假设交叉尺寸（csswg-drafts#10997）
        const t_min = types.applyAspectRatio(child.min_size, child.aspect_ratio).cross(dir);
        const t_max = types.applyAspectRatio(child.max_size, child.aspect_ratio).cross(dir);
        const child_cross = maybeMax(maybeClamp(child.size.cross(dir), t_min, t_max), @as(?f32, pb));
        var available_cross = maybeMax(maybeClamp(switch (available_space.cross(dir)) {
            .definite => |val| AvailableSpace{ .definite = @max(val - child.margin.crossSum(dir), 0) },
            else => |o| o,
        }, t_min, t_max), @as(?f32, pb));
        // 交叉尺寸是尺寸关键字时决定量的约束（stretch 不在这里，它拉伸到行，见 determineUsedCrossSize）
        const stretch_size = maybeMax(maybeSub(constants.node_inner_size.cross(dir), child.margin.crossSum(dir)), @as(f32, 0));
        if (resolveSizingKeyword(child.size_style.cross(dir), stretch_size, constants.node_inner_size.cross(dir))) |r| switch (r) {
            .measure => |a| available_cross = a,
            .exact => {},
        };

        const inner_cross = child_cross orelse blk: {
            const target_main: ?f32 = child.target_size.main(dir);
            const known: Size(?f32) = if (constants.is_row) .{ .width = target_main, .height = child_cross } else .{ .width = child_cross, .height = target_main };
            const avail: Size(AvailableSpace) = if (constants.is_row) .{ .width = available_main, .height = available_cross } else .{ .width = available_cross, .height = available_main };
            const out = try tree.computeChildLayout(child.node, .{
                .run_mode = .compute_size,
                .sizing_mode = .content_size,
                .axis = .fromAbsolute(dir.crossAxis()),
                .known_dimensions = known,
                .known_dimensions_are_definite = itemKnownDimensionDefiniteness(constants, child),
                .parent_size = constants.node_inner_size,
                .available_space = avail,
            });
            break :blk @max(maybeClamp(out.size.get(dir.crossAxis()), t_min, t_max), pb);
        };
        child.hypothetical_inner_size.setCross(dir, inner_cross);
        child.hypothetical_outer_size.setCross(dir, inner_cross + child.margin.crossSum(dir));
    }
}

/// 参加基线对齐的项目的基线（只有行容器：只支持交叉轴同时是行内方向时的基线对齐）
fn calculateChildrenBaselines(tree: anytype, node_size: Size(?f32), available_space: Size(AvailableSpace), lines: []FlexLine, constants: *const Constants) Error!void {
    if (!constants.is_row) return;
    const dir = constants.dir;
    for (lines) |line| {
        // 一行里参加基线对齐的不超过一个时基线对齐什么也不做
        var count: usize = 0;
        for (line.items) |*c| if (c.participatesInBaselineAlignment(dir)) {
            count += 1;
        };
        if (count <= 1) continue;
        for (line.items) |*child| {
            if (!child.participatesInBaselineAlignment(dir)) continue;
            const avail = maybeMax(maybeSub(Size(AvailableSpace){
                .width = .{ .definite = constants.container_size.width },
                .height = available_space.height.maybeSet(node_size.height),
            }, child.margin.sumAxes()), types.zero_size);
            const out = try tree.computeChildLayout(child.node, .{
                .run_mode = .perform_layout,
                .sizing_mode = .content_size,
                .axis = .both,
                .known_dimensions = .{ .width = child.target_size.width, .height = child.hypothetical_inner_size.height },
                .known_dimensions_are_definite = itemKnownDimensionDefiniteness(constants, child),
                .parent_size = constants.node_inner_size,
                .available_space = avail,
            });
            const h = out.size.height;
            child.baseline = (childFirstBaseline(out.baselines.first, h, child.overflow.y) orelse h) + child.margin.top;
        }
    }
}

/// 8. 每行的交叉尺寸
fn calculateCrossSize(lines: []FlexLine, node_size: Size(?f32), constants: *const Constants) void {
    const dir = constants.dir;
    const pb = constants.content_box_inset.crossSum(dir);
    const min_c = constants.min_size.cross(dir);
    const max_c = constants.max_size.cross(dir);
    // 单行、容器交叉尺寸确定：行的交叉尺寸就是容器的内容盒交叉尺寸
    if (!constants.is_wrap and node_size.cross(dir) != null) {
        lines[0].cross_size = maybeMax(maybeSub(maybeClamp(node_size.cross(dir), min_c, max_c), pb), @as(f32, 0)) orelse 0;
        return;
    }
    // 否则：参加基线对齐的项目按基线上下的最大距离之和，其余取最大外假设交叉尺寸，再和 0 取大
    for (lines) |*line| {
        var max_baseline: f32 = 0;
        for (line.items) |c| max_baseline = @max(max_baseline, c.baseline);
        var cross: f32 = 0;
        for (line.items) |*c| {
            const v = if (c.participatesInBaselineAlignment(dir)) max_baseline - c.baseline + c.hypothetical_outer_size.cross(dir) else c.hypothetical_outer_size.cross(dir);
            cross = @max(cross, v);
        }
        line.cross_size = cross;
    }
    // 单行时按容器的交叉最小最大夹住
    if (!constants.is_wrap) lines[0].cross_size = maybeClamp(lines[0].cross_size, maybeSub(min_c, pb), maybeSub(max_c, pb));
}

/// 9. align-content: stretch：各行加上相同的量，补满容器的内容盒交叉尺寸
fn handleAlignContentStretch(lines: []FlexLine, node_size: Size(?f32), constants: *const Constants) void {
    if (constants.align_content.keyword != .stretch or constants.align_content.safety != .default) return;
    const dir = constants.dir;
    const pb = constants.content_box_inset.crossSum(dir);
    const min_c = constants.min_size.cross(dir);
    const container_min_inner = maybeMax(maybeSub(maybeClamp(node_size.cross(dir) orelse min_c, min_c, constants.max_size.cross(dir)), pb), @as(f32, 0)) orelse 0;
    var total: f32 = sumAxisGaps(constants.gap.cross(dir), lines.len);
    for (lines) |l| total += l.cross_size;
    if (total < container_min_inner) {
        const addition = (container_min_inner - total) / @as(f32, @floatFromInt(lines.len));
        for (lines) |*l| l.cross_size += addition;
    }
}

/// 11. 项目的实际交叉尺寸：拉伸的取行的交叉尺寸（按最小最大夹住），其余取假设交叉尺寸
fn determineUsedCrossSize(tree: anytype, lines: []FlexLine, constants: *const Constants) void {
    const dir = constants.dir;
    for (lines) |line| {
        for (line.items) |*child| {
            if (child.isStretched(dir)) {
                // 这里的最大尺寸例外地不经宽高比转换（Chrome 和 Firefox 一致）
                const cs = tree.style(child.node);
                const max_ignoring_ratio = maybeAdd(types.resolveSize(cs.max_size, constants.node_inner_size), child.boxSizingAdjustment());
                child.target_size.setCross(dir, maybeClamp(@max(line.cross_size - child.margin.crossSum(dir), 0), child.min_size.cross(dir), max_ignoring_ratio.cross(dir)));
            } else {
                child.target_size.setCross(dir, child.hypothetical_inner_size.cross(dir));
            }
            child.outer_target_size.setCross(dir, child.target_size.cross(dir) + child.margin.crossSum(dir));
        }
    }
}

/// 9.5 12. 分配剩余空间：先给主轴 auto 外边距，再按 justify-content 对齐
fn distributeRemainingFreeSpace(lines: []FlexLine, constants: *const Constants) void {
    const dir = constants.dir;
    for (lines) |line| {
        var used: f32 = sumAxisGaps(constants.gap.main(dir), line.items.len);
        for (line.items) |c| used += c.outer_target_size.main(dir);
        var free_space = constants.inner_container_size.main(dir) - used;
        var num_auto: usize = 0;
        for (line.items) |c| {
            if (c.margin_is_auto.mainStart(dir)) num_auto += 1;
            if (c.margin_is_auto.mainEnd(dir)) num_auto += 1;
        }
        if (free_space > 0 and num_auto > 0) {
            const m = free_space / @as(f32, @floatFromInt(num_auto));
            for (line.items) |*c| {
                if (c.margin_is_auto.mainStart(dir)) {
                    if (constants.is_row) c.margin.left = m else c.margin.top = m;
                }
                if (c.margin_is_auto.mainEnd(dir)) {
                    if (constants.is_row) c.margin.right = m else c.margin.bottom = m;
                }
            }
            // auto 外边距吃掉了全部剩余空间，justify-content 没得分
            free_space = 0;
        }
        const n = line.items.len;
        const reverse = dir.isReverse();
        const mode = applyAlignmentFallback(free_space, n, constants.justify_content);
        for (0..n) |k| {
            const item = &line.items[if (reverse) n - 1 - k else k];
            item.offset_main = computeAlignmentOffset(free_space, n, constants.gap.main(dir), mode, reverse, k == 0);
        }
    }
}

/// 9.6 13. 交叉方向的 auto 外边距；没有的按 align-self 对齐（14）
fn resolveCrossAxisAutoMargins(lines: []FlexLine, constants: *const Constants) void {
    const dir = constants.dir;
    for (lines) |line| {
        var max_baseline: f32 = 0;
        var max_to_bottom: f32 = 0;
        for (line.items) |*c| {
            max_baseline = @max(max_baseline, c.baseline);
            if (c.participatesInBaselineAlignment(dir)) max_to_bottom = @max(max_to_bottom, c.outer_target_size.cross(dir) - c.baseline);
        }
        for (line.items) |*c| {
            const free_space = line.cross_size - c.outer_target_size.cross(dir);
            const start_auto = c.margin_is_auto.crossStart(dir);
            const end_auto = c.margin_is_auto.crossEnd(dir);
            if (start_auto and end_auto) {
                if (constants.is_row) {
                    c.margin.top = free_space / 2;
                    c.margin.bottom = free_space / 2;
                } else {
                    c.margin.left = free_space / 2;
                    c.margin.right = free_space / 2;
                }
            } else if (start_auto) {
                if (constants.is_row) c.margin.top = free_space else c.margin.left = free_space;
            } else if (end_auto) {
                if (constants.is_row) c.margin.bottom = free_space else c.margin.right = free_space;
            } else {
                c.offset_cross = alignAlongCrossAxis(c, free_space, max_baseline, max_to_bottom, constants);
            }
        }
    }
}

/// 14. 按 align-self 在交叉方向对齐
fn alignAlongCrossAxis(child: *const FlexItem, free_space: f32, max_baseline: f32, max_to_bottom: f32, constants: *const Constants) f32 {
    const reverse = constants.is_column and constants.layout_direction.isRtl();
    // safe 对齐在会溢出行时退回 start
    const keyword: types.AlignItemsKeyword = if (child.align_self.safety == .safe and free_space < 0) .start else child.align_self.keyword;
    const flip = constants.is_wrap_reverse != reverse;
    return switch (keyword) {
        .start => if (reverse) free_space else 0,
        .flex_start, .stretch => if (flip) free_space else 0,
        .end => if (reverse) 0 else free_space,
        .flex_end => if (flip) 0 else free_space,
        .center => free_space / 2,
        .baseline => if (constants.is_row)
            (if (constants.is_wrap_reverse)
                // wrap-reverse 时交叉轴翻转，基线对齐的那组贴着行的底边
                free_space + child.outer_target_size.cross(constants.dir) - max_to_bottom - child.baseline
            else
                max_baseline - child.baseline)
        else blk: {
            // 不支持竖排，列容器里的基线对齐当 flex-start
            const col_reverse = reverse and !constants.is_wrap;
            break :blk if (constants.is_wrap_reverse != col_reverse) free_space else 0;
        },
        // normal 已经换成 stretch，self-start / self-end 生成项目时已换成 start / end
        .normal, .self_start, .self_end => unreachable,
    };
}

/// 15. 容器的交叉尺寸：交叉尺寸确定就用它，否则用各行之和；都按最小最大夹住
fn determineContainerCrossSize(lines: []const FlexLine, node_size: Size(?f32), constants: *Constants) f32 {
    const dir = constants.dir;
    var total: f32 = 0;
    for (lines) |l| total += l.cross_size;
    const pb = constants.content_box_inset.crossSum(dir);
    const gutter = if (dir.isRow()) constants.scrollbar_gutter.y else constants.scrollbar_gutter.x;
    const outer = @max(maybeClamp(node_size.cross(dir) orelse (total + sumAxisGaps(constants.gap.cross(dir), lines.len) + pb), constants.min_size.cross(dir), constants.max_size.cross(dir)), pb - gutter);
    constants.container_size.setCross(dir, outer);
    constants.inner_container_size.setCross(dir, @max(outer - pb, 0));
    return total;
}

/// 16. 按 align-content 摆放各行
fn alignFlexLinesPerAlignContent(lines: []FlexLine, constants: *const Constants, total_cross_size: f32) void {
    const n = lines.len;
    const gap = constants.gap.cross(constants.dir);
    const free_space = constants.inner_container_size.cross(constants.dir) - total_cross_size - sumAxisGaps(gap, n);
    const mode = applyAlignmentFallback(free_space, n, constants.align_content);
    for (0..n) |k| {
        const line = &lines[if (constants.is_wrap_reverse) n - 1 - k else k];
        line.offset_cross = computeAlignmentOffset(free_space, n, gap, mode, constants.is_wrap_reverse, k == 0);
    }
}
/// 最后一遍：按定下的尺寸给每个项目排版、算位置。返回流内项目的可滚动溢出（内边距盒坐标）
fn finalLayoutPass(tree: anytype, lines: []FlexLine, constants: *const Constants) Error!Rect(f32) {
    const dir = constants.dir;
    const rtl = constants.layout_direction.isRtl();
    const container: types.OverflowContainer = .{ .parent_is_scroll_container = constants.is_scroll_container, .parent_size = constants.paddingBoxSize(), .reversed = constants.scrollOriginReversed(), .padding = constants.padding };
    var overflow = types.zero_rect;
    var total_offset_cross = if (constants.is_column and rtl) constants.container_size.width - constants.content_box_inset.crossEnd(dir) else constants.content_box_inset.crossStart(dir);
    for (0..lines.len) |k| {
        const line = &lines[if (constants.is_wrap_reverse) lines.len - 1 - k else k];
        var total_offset_main = if (rtl and dir.isRow()) constants.container_size.width - constants.content_box_inset.mainEnd(dir) else constants.content_box_inset.mainStart(dir);
        const is_rtl_column = rtl and dir.isColumn();
        if (is_rtl_column) total_offset_cross -= line.offset_cross + line.cross_size;
        const n = line.items.len;
        for (0..n) |i| {
            const item = &line.items[if (dir.isReverse()) n - 1 - i else i];
            overflow = types.unionRect(overflow, try layoutFlexItem(tree, item, &total_offset_main, total_offset_cross, line.offset_cross, constants, container));
        }
        if (!is_rtl_column) total_offset_cross += line.offset_cross + line.cross_size;
    }
    // RTL：滚动原点在右，溢出区至少到内边距盒的右边
    const client_w = @max(constants.container_size.width - constants.border.horizontalSum() - constants.scrollbar_gutter.x, 0);
    if (rtl) overflow = types.unionRect(overflow, .{ .left = 0, .right = client_w, .top = 0, .bottom = 0 });
    // 滚动容器自己的末端内边距属于滚动区
    if (constants.is_scroll_container) {
        const inset = constants.content_box_inset;
        overflow = types.unionRect(overflow, .{
            .left = if (rtl) @min(client_w - (inset.left - constants.border.left - constants.scrollbar_gutter.x), 0) else 0,
            .right = if (rtl) client_w else inset.right - constants.border.right - constants.scrollbar_gutter.x,
            .top = 0,
            .bottom = inset.bottom - constants.border.bottom - constants.scrollbar_gutter.y,
        });
    }
    return overflow;
}

/// 给一个项目做最终排版并记下它的位置；返回它对容器可滚动溢出的贡献
fn layoutFlexItem(tree: anytype, item: *FlexItem, total_offset_main: *f32, total_offset_cross: f32, line_offset_cross: f32, constants: *const Constants, container: types.OverflowContainer) Error!Rect(f32) {
    const dir = constants.dir;
    const avail = maybeSub(constants.container_size, item.margin.sumAxes());
    const out = try performChildLayoutDefiniteness(tree, item.node, .{ .width = item.target_size.width, .height = item.target_size.height }, itemKnownDimensionDefiniteness(constants, item), constants.node_inner_size, .{ .width = .{ .definite = @max(avail.width, 0) }, .height = .{ .definite = @max(avail.height, 0) } }, .content_size);
    const size = out.size;

    const rtl = constants.layout_direction.isRtl();
    const is_rtl_row = dir.isRow() and rtl;
    const is_rtl_column = dir.isColumn() and rtl;
    const main_inset = item.relative_inset.main(dir);
    const cross_inset = item.relative_inset.cross(dir);
    const line_cross = if (is_rtl_column) 0 else line_offset_cross;

    const offset_main = if (is_rtl_row)
        total_offset_main.* - item.offset_main - item.margin.mainEnd(dir) - main_inset - size.width
    else
        total_offset_main.* + item.offset_main + item.margin.mainStart(dir) + main_inset;
    const offset_cross = total_offset_cross + item.offset_cross + line_cross + item.margin.crossStart(dir) + cross_inset;

    const inner_baseline = childFirstBaseline(out.baselines.first, size.height, item.overflow.y) orelse size.height;
    item.baseline = if (dir.isRow())
        total_offset_cross + item.offset_cross + line_cross + item.margin.crossStart(dir) + inner_baseline
    else
        total_offset_main.* + item.offset_main + item.margin.mainStart(dir) + inner_baseline;

    const location: Point(f32) = if (dir.isRow()) .{ .x = offset_main, .y = offset_cross } else .{ .x = offset_cross, .y = offset_main };
    tree.setUnroundedLayout(item.node, .{
        .order = item.order,
        .size = size,
        .scrollable_overflow = out.scrollable_overflow,
        .scrollbar_size = .{ .width = if (item.overflow.y == .scroll) item.scrollbar_width else 0, .height = if (item.overflow.x == .scroll) item.scrollbar_width else 0 },
        .location = location,
        .padding = item.padding,
        .border = item.border,
        .margin = item.margin,
    });

    const advance = item.offset_main + item.margin.mainSum(dir) + size.main(dir);
    if (is_rtl_row) total_offset_main.* -= advance else total_offset_main.* += advance;
    const in_padding_box: Point(f32) = .{ .x = location.x - constants.padding_box_inset.left, .y = location.y - constants.padding_box_inset.top };
    return types.overflowContribution(in_padding_box, size, out.scrollable_overflow.rect, item.border, item.overflow, container, item.margin);
}

// ─── 绝对定位的子节点 ───

/// 静态位置里对齐到区域的哪一边（物理方向）
const Edge = enum { start, center, end };

/// 一个方向上的静态位置：对齐区域和对齐方式（safe 且溢出时用 fallback）
const StaticPosition = struct {
    start: f32,
    end: f32,
    edge: Edge,
    safe: bool = false,
    fallback: Edge = .start,
};

fn alignInLine(start: f32, end: f32, size: f32, edge: Edge) f32 {
    return switch (edge) {
        .start => start,
        .end => end - size,
        .center => (start + end - size) / 2,
    };
}

/// 绝对定位盒子自己在包含块里的对齐（align-self / justify-self 换算成相对包含块书写方向的）
const OofAlignment = enum {
    normal,
    stretch,
    start,
    center,
    end,

    fn fromResolved(a: AlignSelf) OofAlignment {
        return switch (a.keyword) {
            .normal => .normal,
            .stretch => .stretch,
            .center => .center,
            .end, .flex_end, .self_end => .end,
            // baseline 的退回对齐是 start
            .start, .flex_start, .self_start, .baseline => .start,
        };
    }
    fn physicalEdge(a: OofAlignment, reversed: bool) Edge {
        return switch (a) {
            .center => .center,
            .end => if (reversed) .start else .end,
            .normal, .stretch, .start => if (reversed) .end else .start,
        };
    }
};

/// 绝对定位模型（css-position-3 §4）在一个方向上的输入；坐标相对包含块的定位区域起点
const OofAxis = struct {
    cb_size: f32,
    inset_start: ?f32,
    inset_end: ?f32,
    margin_start: ?f32,
    margin_end: ?f32,
    static_position: StaticPosition,
    alignment: OofAlignment,
    safety: types.AlignmentSafety,
    is_inline: bool,
    /// 包含块的逻辑起始边是这个方向的物理末端（RTL 的行内方向）
    reversed: bool,
    is_scroll_axis: bool,

    fn startEdge(a: OofAxis) Edge {
        return if (a.reversed) .end else .start;
    }
    fn endEdge(a: OofAxis) Edge {
        return if (a.reversed) .start else .end;
    }

    /// 偏移修正后的包含块（IMCB）
    fn imcb(a: OofAxis) [2]f32 {
        var lo: f32 = 0;
        var hi: f32 = 0;
        var weaker: Edge = .end;
        if (a.inset_start != null and a.inset_end != null) {
            lo = a.inset_start.?;
            hi = a.cb_size - a.inset_end.?;
            weaker = a.endEdge();
        } else if (a.inset_start) |s| {
            // 单独一个 auto 偏移当 0，而且是弱的一边
            lo = s;
            hi = a.cb_size;
            weaker = .end;
        } else if (a.inset_end) |e| {
            lo = 0;
            hi = a.cb_size - e;
            weaker = .start;
        } else {
            // 两个偏移都是 auto：由静态位置区域和其中的对齐决定
            const sp = a.static_position;
            switch (sp.edge) {
                .start => {
                    lo = sp.start;
                    hi = a.cb_size;
                },
                .end => {
                    lo = 0;
                    hi = sp.end;
                },
                .center => {
                    // 以静态位置区域的中心为中心，受较近的包含块边限制
                    const center = (sp.start + sp.end) / 2;
                    const end_distance = a.cb_size - center;
                    if (@abs(center) <= @abs(end_distance)) {
                        lo = 0;
                        hi = 2 * center;
                    } else {
                        lo = a.cb_size - 2 * end_distance;
                        hi = a.cb_size;
                    }
                },
            }
            weaker = a.endEdge();
        }
        // 偏移过约束：弱的一边让步，让 IMCB 不小于 0
        if (hi < lo) {
            if (weaker == .start) lo = hi else hi = lo;
        }
        return .{ lo, hi };
    }

    /// 拉伸适配尺寸：IMCB 减掉非 auto 的外边距
    fn stretchFitSize(a: OofAxis) f32 {
        const r = a.imcb();
        return @max(r[1] - r[0] - (a.margin_start orelse 0) - (a.margin_end orelse 0), 0);
    }

    /// auto 尺寸是不是拉伸适配（两个偏移都不是 auto，对齐是 stretch 或 normal）
    fn isStretchSized(a: OofAxis) bool {
        return a.inset_start != null and a.inset_end != null and (a.alignment == .stretch or a.alignment == .normal);
    }

    /// 定下尺寸后解析 auto 外边距
    fn resolveMargins(a: OofAxis, size: f32) [2]f32 {
        const both = a.inset_start != null and a.inset_end != null;
        const r = a.imcb();
        const free_space = r[1] - r[0] - size;
        if (a.margin_start != null and a.margin_end != null) return .{ a.margin_start.?, a.margin_end.? };
        // 有一个偏移是 auto 时 auto 外边距是 0
        if (!both) return .{ a.margin_start orelse 0, a.margin_end orelse 0 };
        if (a.margin_start) |s| return .{ s, free_space - s };
        if (a.margin_end) |e| return .{ free_space - e, e };
        // 行内方向的负剩余空间全给末端外边距
        if (free_space < 0 and a.is_inline) return if (a.reversed) .{ free_space, 0 } else .{ 0, free_space };
        return .{ free_space / 2, free_space / 2 };
    }

    /// 边框盒的物理起点
    fn position(a: OofAxis, size: f32, margin: [2]f32) f32 {
        const r = a.imcb();
        const margin_box = size + margin[0] + margin[1];
        if (a.inset_start == null and a.inset_end == null) {
            // 静态对齐；safe 溢出按 IMCB 判断
            const sp = a.static_position;
            const off = if (sp.safe and margin_box > r[1] - r[0]) alignInLine(r[0], r[1], margin_box, a.startEdge()) else alignInLine(sp.start, sp.end, margin_box, sp.edge);
            return off + margin[0];
        }
        if (a.inset_end == null) return r[0] + margin[0];
        if (a.inset_start == null) return r[1] - size - margin[1];
        // auto 外边距已经吃掉了剩余空间
        if (a.margin_start == null or a.margin_end == null) return r[0] + margin[0];
        const imcb_size = r[1] - r[0];
        const edge = a.alignment.physicalEdge(a.reversed);
        const start = switch (a.safety) {
            .unsafe => alignInLine(r[0], r[1], margin_box, edge),
            .safe => alignInLine(r[0], r[1], margin_box, if (margin_box > imcb_size) a.startEdge() else edge),
            // 绝对定位盒子的默认溢出对齐（css-align-3 §4.4）
            .default => blk: {
                if (margin_box <= imcb_size or a.alignment == .normal) break :blk alignInLine(r[0], r[1], margin_box, edge);
                // 溢出限制区：IMCB 和包含块的外包围，滚动容器在可滚动方向上无限延伸
                var lim_lo = @min(r[0], 0);
                var lim_hi = @max(r[1], a.cb_size);
                if (a.is_scroll_axis) {
                    if (a.reversed) lim_lo = -inf else lim_hi = inf;
                }
                if (margin_box <= lim_hi - lim_lo) {
                    const s = alignInLine(r[0], r[1], margin_box, edge);
                    break :blk @max(@min(s, lim_hi - margin_box), lim_lo);
                }
                break :blk alignInLine(lim_lo, lim_hi, margin_box, a.startEdge());
            },
        };
        return start + margin[0];
    }
};

/// 排这个容器的绝对定位子节点：静态位置按弹性盒的对齐规则（justify-content / align-self），
/// 尺寸和位置按 css-position-3（Taffy `collect_oof_candidates` + `layout_oof_box`）。返回它们对可滚动溢出的贡献
fn layoutAbsoluteChildren(tree: anytype, node: NodeId, constants: *const Constants) Error!Rect(f32) {
    const dir = constants.dir;
    const rtl = constants.layout_direction.isRtl();
    const main_is_rtl = constants.is_row and rtl;
    const cross_is_rtl = !constants.is_row and rtl;
    const main_reversed = dir.isReverse() != main_is_rtl;
    const cross_reversed = constants.is_wrap_reverse != cross_is_rtl;
    const cs = constants.container_size;
    const inset = constants.content_box_inset;
    // 静态位置的区域是容器的内容盒
    const main_area = [2]f32{ inset.mainStart(dir), cs.main(dir) - inset.mainEnd(dir) };
    const cross_area = [2]f32{ inset.crossStart(dir), cs.cross(dir) - inset.crossEnd(dir) };
    // 偏移的解析区域：边框盒减掉边框和滚动条槽
    const area_size = Size(f32){ .width = cs.width - constants.padding_box_inset.horizontalSum(), .height = cs.height - constants.padding_box_inset.verticalSum() };
    const area_offset = Point(f32){ .x = constants.padding_box_inset.left, .y = constants.padding_box_inset.top };

    const container_style = tree.style(node);
    // 绝对定位盒子的溢出贡献：在定位区域坐标里，不加容器内边距
    const container: types.OverflowContainer = .{ .parent_is_scroll_container = constants.is_scroll_container, .parent_size = area_size, .reversed = if (constants.is_scroll_container) constants.scrollOriginReversed() else .{ .x = false, .y = false }, .padding = types.zero_rect };
    var overflow = types.zero_rect;
    if (rtl) overflow.right = @max(area_size.width, 0);
    for (0..tree.childCount(node)) |order| {
        const child = tree.childAt(node, order);
        const st = tree.style(child);
        if (st.display == .none or !st.position.isOutOfFlow()) continue;

        // 主轴静态位置（justify-content）。safe 在这里故意不生效：Chrome 对绝对定位弹性项目的 justify-content 不做 safe 退回
        const main_keyword = constants.justify_content.keyword;
        const main_edge: Edge = switch (main_keyword) {
            .start => if (main_is_rtl) .end else .start,
            .end => if (main_is_rtl) .start else .end,
            .space_between, .normal, .stretch, .flex_start => if (main_reversed) .end else .start,
            .flex_end => if (main_reversed) .start else .end,
            .space_evenly, .space_around, .center => .center,
        };
        // 交叉轴静态位置（align-self）：start / end / baseline 随书写方向翻转，不随 wrap-reverse；flex-start / flex-end / stretch 是弹性相对的
        const align_self = resolveSelfRelative(resolveNormalAlignment(st.align_self orelse constants.align_items), st.direction, constants.layout_direction, constants.is_column);
        const cross_edge = struct {
            fn f(k: types.AlignItemsKeyword, is_rtl: bool, reversed: bool) Edge {
                return switch (k) {
                    .start, .baseline => if (is_rtl) .end else .start,
                    .end => if (is_rtl) .start else .end,
                    // 绝对定位项目不拉伸（flexbox §4.1 例 3）
                    .stretch, .flex_start => if (reversed) .end else .start,
                    .flex_end => if (reversed) .start else .end,
                    .center => .center,
                    .normal, .self_start, .self_end => unreachable,
                };
            }
        }.f;
        const cross_sp: StaticPosition = .{
            .start = cross_area[0],
            .end = cross_area[1],
            .edge = cross_edge(align_self.keyword, cross_is_rtl, cross_reversed),
            .safe = align_self.safety == .safe,
            .fallback = cross_edge(resolveSelfAlignmentSafety(align_self, true), cross_is_rtl, cross_reversed),
        };
        const main_sp: StaticPosition = .{ .start = main_area[0], .end = main_area[1], .edge = main_edge };
        var sp_x = if (constants.is_row) main_sp else cross_sp;
        var sp_y = if (constants.is_row) cross_sp else main_sp;
        // 静态位置相对容器边框盒，换成相对定位区域
        sp_x.start -= area_offset.x;
        sp_x.end -= area_offset.x;
        sp_y.start -= area_offset.y;
        sp_y.end -= area_offset.y;

        const l = try layoutOofBox(tree, child, @intCast(order), st, area_size, area_offset, container_style.direction, container_style.overflow, sp_x, sp_y);
        overflow = types.unionRect(overflow, types.overflowContribution(.{ .x = l.location.x - area_offset.x, .y = l.location.y - area_offset.y }, l.size, l.scrollable_overflow.rect, l.border, st.overflow, container, types.zero_rect));
    }
    return overflow;
}

/// 按包含块给一个绝对定位盒子定尺寸和位置并记下布局（也返回它）
fn layoutOofBox(tree: anytype, child: NodeId, order: u32, st: *const Style, area_size: Size(f32), area_offset: Point(f32), direction: types.Direction, container_overflow: Point(types.Overflow), sp_x: StaticPosition, sp_y: StaticPosition) Error!Layout {
    const w = area_size.width;
    const h = area_size.height;
    const ratio = st.aspect_ratio;
    const margin: Rect(?f32) = .{ .left = st.margin.left.resolve(w), .right = st.margin.right.resolve(w), .top = st.margin.top.resolve(w), .bottom = st.margin.bottom.resolve(w) };
    const padding = types.resolveRectOrZero(st.padding, w);
    const border = types.resolveRectOrZero(st.border, w);
    const pb = padding.add(border).sumAxes();
    const adj = if (st.box_sizing == .content_box) pb else types.zero_size;
    const area_opt = Size(?f32){ .width = w, .height = h };

    const style_size = maybeAdd(types.applyAspectRatio(types.resolveSize(st.size, area_opt), ratio), adj);
    const min_size = maybeMax(types.orSize(maybeAdd(types.applyAspectRatio(types.resolveSize(st.min_size, area_opt), ratio), adj), .{ .width = pb.width, .height = pb.height }), pb);
    const max_size = maybeAdd(types.applyAspectRatio(types.resolveSize(st.max_size, area_opt), ratio), adj);
    var known = maybeClamp(style_size, min_size, max_size);

    // auto 对绝对定位盒子是 normal（不跟随包含块的 *-items）
    const justify_self = AlignSelf.normal;
    const align_self = resolveSelfRelative(st.align_self orelse .normal, st.direction, direction, false);
    const horizontal: OofAxis = .{
        .cb_size = w,
        .inset_start = st.inset.left.resolve(w),
        .inset_end = st.inset.right.resolve(w),
        .margin_start = margin.left,
        .margin_end = margin.right,
        .static_position = sp_x,
        .alignment = .fromResolved(justify_self),
        .safety = justify_self.safety,
        .is_inline = true,
        .reversed = direction.isRtl(),
        .is_scroll_axis = container_overflow.x.isScrollContainer(),
    };
    const vertical: OofAxis = .{
        .cb_size = h,
        .inset_start = st.inset.top.resolve(h),
        .inset_end = st.inset.bottom.resolve(h),
        .margin_start = margin.top,
        .margin_end = margin.bottom,
        .static_position = sp_y,
        .alignment = .fromResolved(align_self),
        .safety = align_self.safety,
        .is_inline = false,
        .reversed = false,
        .is_scroll_axis = container_overflow.y.isScrollContainer(),
    };
    const stretch_fit = Size(f32){ .width = horizontal.stretchFitSize(), .height = vertical.stretchFitSize() };
    const clamped_avail = maybeClamp(stretch_fit, min_size, max_size);
    const available_space = Size(AvailableSpace){ .width = .{ .definite = clamped_avail.width }, .height = .{ .definite = clamped_avail.height } };

    // 尺寸样式里的尺寸关键字；明确定了尺寸的方向优先于下面的自动尺寸
    if (st.size.width.isSizingKeyword() or st.size.height.isSizingKeyword()) {
        try resolveAbsoluteSizingKeywords(tree, child, &known, st.size, area_size, .{ .left = horizontal.inset_start, .right = horizontal.inset_end, .top = vertical.inset_start, .bottom = vertical.inset_end }, margin);
        known = maybeClamp(types.applyAspectRatio(known, ratio), min_size, max_size);
    }

    // 自动尺寸：两个偏移都不是 auto 且对齐是 stretch / normal 时是拉伸适配，否则 fit-content（下面量）。
    // 先定拉伸方向，好把另一边经宽高比转过去；块方向是依赖比例的方向
    const stretch_w = known.width == null and horizontal.isStretchSized();
    const stretch_h = known.height == null and vertical.isStretchSized();
    const both_explicit = horizontal.alignment == .stretch and vertical.alignment == .stretch;
    const stretch_ratio = if (stretch_w and stretch_h and both_explicit) null else ratio;
    if (stretch_w) {
        known.width = stretch_fit.width;
        known = maybeClamp(types.applyAspectRatio(known, stretch_ratio), min_size, max_size);
    }
    if (known.height == null and stretch_h) {
        known.height = stretch_fit.height;
        known = maybeClamp(types.applyAspectRatio(known, stretch_ratio), min_size, max_size);
    }

    const final_size = maybeClamp(if (known.width != null and known.height != null)
        Size(f32){ .width = known.width.?, .height = known.height.? }
    else blk: {
        const measured = try measureChildSizeBoth(tree, child, known, area_opt, available_space, .content_size);
        break :blk types.unwrapOrSize(known, measured);
    }, min_size, max_size);

    const out = try tree.computeChildLayout(child, .{ .known_dimensions = .{ .width = final_size.width, .height = final_size.height }, .parent_size = area_opt, .available_space = available_space, .sizing_mode = .content_size, .axis = .both, .run_mode = .perform_layout });

    const hm = horizontal.resolveMargins(final_size.width);
    const vm = vertical.resolveMargins(final_size.height);
    const layout: Layout = .{
        .order = order,
        .size = final_size,
        .scrollable_overflow = out.scrollable_overflow,
        .scrollbar_size = .{ .width = if (st.overflow.y == .scroll) st.scrollbar_width else 0, .height = if (st.overflow.x == .scroll) st.scrollbar_width else 0 },
        .location = .{ .x = horizontal.position(final_size.width, hm) + area_offset.x, .y = vertical.position(final_size.height, vm) + area_offset.y },
        .padding = padding,
        .border = border,
        .margin = .{ .left = hm[0], .right = hm[1], .top = vm[0], .bottom = vm[1] },
    };
    tree.setUnroundedLayout(child, layout);
    return layout;
}

/// 绝对定位盒子尺寸样式里的尺寸关键字：拉伸尺寸是包含块减掉偏移和外边距
fn resolveAbsoluteSizingKeywords(tree: anytype, node: NodeId, known: *Size(?f32), size_style: Size(types.Dimension), area_size: Size(f32), inset: Rect(?f32), margin: Rect(?f32)) Error!void {
    const stretch = Size(f32){
        .width = @max(area_size.width - (inset.left orelse 0) - (inset.right orelse 0) - (margin.left orelse 0) - (margin.right orelse 0), 0),
        .height = @max(area_size.height - (inset.top orelse 0) - (inset.bottom orelse 0) - (margin.top orelse 0) - (margin.bottom orelse 0), 0),
    };
    const area_opt = Size(?f32){ .width = area_size.width, .height = area_size.height };
    const kw = if (known.width == null) resolveSizingKeyword(size_style.width, stretch.width, area_size.width) else null;
    const kh = if (known.height == null) resolveSizingKeyword(size_style.height, stretch.height, area_size.height) else null;
    // 两个方向都要量时一次量完
    if (kw != null and kh != null and kw.? == .measure and kh.? == .measure) {
        const m = try measureChildSizeBoth(tree, node, types.none_size, area_opt, .{ .width = kw.?.measure, .height = kh.?.measure }, .content_size);
        known.* = .{ .width = m.width, .height = m.height };
        return;
    }
    if (kw) |r| known.width = switch (r) {
        .exact => |v| v,
        .measure => |a| try measureChildSize(tree, node, known.*, area_opt, .{ .width = a, .height = .{ .definite = stretch.height } }, .content_size, .horizontal),
    };
    if (kh) |r| known.height = switch (r) {
        .exact => |v| v,
        .measure => |a| try measureChildSize(tree, node, known.*, area_opt, .{ .width = .{ .definite = known.width orelse stretch.width }, .height = a }, .content_size, .vertical),
    };
}