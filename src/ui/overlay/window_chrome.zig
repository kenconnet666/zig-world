//! 把一个已挂载标题栏的排版换成系统非客户区。预览、滚动裁剪和盖在标题栏上面的浮层沿用界面命中顺序。
const std = @import("std");
const platform = @import("platform");
const node_tree = @import("../node_tree.zig");
const layout = @import("../frame/arrange.zig");
const Box = layout.Box;

/// 返回值借用当前构建帧；Window.setChrome 复制后可进入下一帧。只有指定根的子树能声明系统区域。
pub fn collect(core: *node_tree.Core, arranged: *const layout.Arranged, root: u32) error{OutOfMemory}!platform.Chrome {
    const nodes = core.nodes.items;
    if (nodes.len != arranged.boxes.len or root >= nodes.len or !arranged.reachable(nodes, root)) return .{};
    const root_box = layout.intersect(arranged.boxes[root], arranged.clips[root]);
    const arena = core.arena();
    var drag: std.ArrayList(platform.PhysicalRect) = .empty;
    var visible: std.ArrayList(Box) = .empty;
    var maximize: ?platform.PhysicalRect = null;
    for (nodes[root..], root..) |*node, index| {
        if (index != root and node.depth <= nodes[root].depth) break;
        const kind = node.props.input.window;
        if (kind != .drag and kind != .maximize_button) continue;
        if (node.flags.inert or node_tree.isDisabled(node) or node.props.input.passthrough == .on) continue;
        const i: u32 = @intCast(index);
        const bounds = layout.intersect(root_box, layout.intersect(arranged.boxes[i], arranged.clips[i]));
        if (bounds.w <= 0 or bounds.h <= 0) continue;
        visible.clearRetainingCapacity();
        try visible.append(arena, bounds);
        var it = arranged.hitOrder();
        while (it.next()) |j| {
            if (j == i or visible.items.len == 0) break;
            if (nodes[j].flags.inert or nodes[j].props.input.passthrough == .on or !arranged.reachable(nodes, j)) continue;
            const cover = layout.intersect(bounds, layout.intersect(arranged.boxes[j], arranged.clips[j]));
            if (cover.w <= 0 or cover.h <= 0 or inheritsRegion(nodes, j, i)) continue;
            try subtract(arena, &visible, cover);
        }
        for (visible.items) |box| {
            const rect: platform.PhysicalRect = .{ .x = box.x, .y = box.y, .width = box.w, .height = box.h };
            if (kind == .drag) try drag.append(arena, rect) else {
                // 系统接收一个最大化矩形。被浮层切开时，其余露出的部分仍是可点击的客户区按钮。
                if (maximize == null or rect.width * rect.height > maximize.?.width * maximize.?.height) maximize = rect;
            }
        }
    }
    return .{ .drag = drag.items, .maximize_button = maximize };
}

// 标题文字、图标跟随父区域；子控件、显式客户区及单独浮层有自己的命中行为。
fn inheritsRegion(nodes: []const node_tree.Node, index: u32, owner: u32) bool {
    var j = index;
    while (j != owner) {
        const node = &nodes[j];
        const input = node.props.input;
        if (input.window != .unset or input.focusable == .on or input.cursor != .unset or layout.Arranged.isOverlayRoot(node.props)) return false;
        if (node.parent == node_tree.no_parent or node.depth <= nodes[owner].depth) return false;
        j = node.parent;
    }
    return true;
}

fn subtract(arena: std.mem.Allocator, boxes: *std.ArrayList(Box), cover: Box) !void {
    var left = boxes.items.len;
    while (left > 0) {
        left -= 1;
        const b = boxes.items[left];
        const hole = layout.intersect(b, cover);
        if (hole.w <= 0 or hole.h <= 0) continue;
        _ = boxes.swapRemove(left);
        const right = hole.x + hole.w;
        const bottom = hole.y + hole.h;
        const pieces = [_]Box{
            .{ .x = b.x, .y = b.y, .w = b.w, .h = hole.y - b.y },
            .{ .x = b.x, .y = bottom, .w = b.w, .h = b.y + b.h - bottom },
            .{ .x = b.x, .y = hole.y, .w = hole.x - b.x, .h = hole.h },
            .{ .x = right, .y = hole.y, .w = b.x + b.w - right, .h = hole.h },
        };
        for (pieces) |piece| if (piece.w > 0 and piece.h > 0) try boxes.append(arena, piece);
    }
}
