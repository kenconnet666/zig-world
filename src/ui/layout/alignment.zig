//! 对齐的公共规则（弹性盒和网格共用），移植自 Taffy 0.16 `compute/common/alignment.rs` 等（MIT）。
const types = @import("types.zig");
const AlignItems = types.AlignItems;
const AlignContent = types.AlignContent;

/// self-start / self-end 换成相对容器方向的 start / end（只有行内方向会因方向不同而翻转）
pub fn resolveSelfRelative(a: AlignItems, item_direction: types.Direction, container_direction: types.Direction, axis_is_inline: bool) AlignItems {
    const flip = axis_is_inline and item_direction != container_direction;
    return .{ .keyword = switch (a.keyword) {
        .self_start => if (flip) .end else .start,
        .self_end => if (flip) .start else .end,
        else => |k| k,
    }, .safety = a.safety };
}

/// safe 对齐在溢出时退回 start
pub fn resolveSelfAlignmentSafety(a: AlignItems, overflows: bool) types.AlignItemsKeyword {
    return if (a.safety == .safe and overflows) .start else a.keyword;
}

/// 分布式对齐（stretch、space-*）在只有一项或溢出时的退回，以及 safe 的退回
pub fn applyAlignmentFallback(free_space: f32, num_items: usize, mode: AlignContent) types.AlignContentKeyword {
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
pub fn computeAlignmentOffset(free_space: f32, num_items: usize, gap: f32, mode: types.AlignContentKeyword, flex_reversed: bool, is_first: bool) f32 {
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
pub fn childFirstBaseline(first: ?f32, height: f32, overflow_y: types.Overflow) ?f32 {
    if (overflow_y.isScrollContainer()) return @max(@min(first orelse height, height), 0);
    return first;
}
