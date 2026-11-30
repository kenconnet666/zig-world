//! 触摸屏的捏合缩放（WM_GESTURE 的 GID_ZOOM）：同一个手势里相邻两次的手指距离之比就是这一步的缩放倍数。
//! 精确式触控板的捏合系统会翻成 Ctrl+滚轮，走 `scroll` 事件，由界面层解释。移植自 world_engine `platform/windows/gesture.rs`。
const std = @import("std");
const win = @import("win32.zig");

pub const Pinch = struct {
    /// 上一次的手势序号和手指距离
    previous: ?struct { sequence: u32, distance: u32 } = null,

    /// 这一步的缩放倍数；手势开始、换了手势、距离没变时没有
    pub fn sample(p: *Pinch, sequence: u32, distance: u32, flags: u32) ?f32 {
        const prior = p.previous;
        p.previous = if (flags & win.GF_END == 0 and distance > 0) .{ .sequence = sequence, .distance = distance } else null;
        const before = prior orelse return null;
        if (before.sequence != sequence or flags & win.GF_BEGIN != 0 or distance == 0 or before.distance == distance) return null;
        return @as(f32, @floatFromInt(distance)) / @as(f32, @floatFromInt(before.distance));
    }

    pub const Read = union(enum) {
        /// 不是缩放手势：交回 DefWindowProc（句柄由系统关）
        not_zoom,
        /// 缩放手势（句柄已关）；factor 为 null 时这一步不出事件
        zoom: struct { x: i32, y: i32, factor: ?f32 },
    };

    /// 读 WM_GESTURE；坐标是屏幕坐标
    pub fn read(p: *Pinch, lparam: win.LPARAM) Read {
        const handle: win.HGESTUREINFO = @ptrFromInt(@as(usize, @bitCast(lparam)));
        var info: win.GESTUREINFO = .{};
        if (win.GetGestureInfo(handle, &info) == 0 or info.dwID != win.GID_ZOOM) return .not_zoom;
        _ = win.CloseGestureInfoHandle(handle);
        return .{ .zoom = .{ .x = info.ptsLocation.x, .y = info.ptsLocation.y, .factor = p.sample(info.dwSequenceID, @truncate(info.ullArguments), info.dwFlags) } };
    }
};

test "捏合倍率取同一手势里相邻两次的距离之比" {
    var p: Pinch = .{};
    try std.testing.expectEqual(null, p.sample(3, 100, win.GF_BEGIN));
    try std.testing.expectEqual(1.25, p.sample(3, 125, 0));
    try std.testing.expectEqual(0.8, p.sample(3, 100, win.GF_END));
    try std.testing.expectEqual(null, p.sample(4, 75, 0));
    try std.testing.expectEqual(null, p.sample(5, 150, win.GF_BEGIN));
}
