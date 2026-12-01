//! 复制按钮：点击把 value 放进剪贴板，图标换成对勾，2 秒后复原。外观同 IconButton（默认 ghost、中性色）。
//! 对照 vue-tsx-pro base/CopyButton。
//!
//!   _ = g.copyButton(api_key, .{});
//!   _ = kit.copy_button.copyButtonNamed(g, source, "复制源码", .{ .size = .sm });   读屏名称自己给
//!
//! 剪贴板由宿主写（`Core.copyText` → 宿主画完一帧后 `takeCopy` 交给平台层），组件库不碰平台层。
//! 和 vue-tsx-pro 的不同：value 只收现成的文字（按需加载的内容由使用方先取好）；没有异步取值时的转圈。
//! 没做（记下）：读屏播报“已复制”（等全局的播报区，现在只把读屏名称换成“已复制”）、对勾的弹出动画、复制失败的提示
//!（写剪贴板失败只在宿主的日志里，组件不知道）。
const std = @import("std");
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;
const button = @import("button.zig");
const lucide = @import("lucide.zig");

/// 对勾保持多久（秒）后复原（vue-tsx-pro useClipboard 的默认 2000 毫秒）
pub const copied_seconds = 2.0;

pub const Own = struct {
    /// 读屏名称，默认“复制”
    label: ?[]const u8 = null,
};

/// 外观参数同按钮（样式、色调、尺寸、圆角、不可用）
pub const Props = button.Props;

/// 复制按钮；返回的 clicked 为真时这一帧复制了
pub fn copyButton(g: *Gui, value: []const u8, o: Props) ui.Response {
    return copyButtonNamed(g, value, null, o);
}

/// 同 copyButton，读屏名称自己给（“复制源码”“复制链接”）
pub fn copyButtonNamed(g: *Gui, value: []const u8, label: ?[]const u8, o: Props) ui.Response {
    // 复制的时刻按位置存：图标要在建按钮之前定
    const copied_at = g.state(f64, g.core.scopeId(0xc0b1), -std.math.inf(f64));
    const now = g.core.input.time;
    const copied = now - copied_at.* < copied_seconds;
    if (copied) g.core.wakeAt(copied_at.* + copied_seconds);
    const name = if (copied) g.t(.copied) else label orelse g.t(.copy);
    const r = g.iconButton(name, if (copied) &lucide.check else &lucide.copy, o);
    if (r.clicked) {
        g.core.copyText(value);
        copied_at.* = now;
        g.core.wakeAt(now + copied_seconds);
    }
    return r;
}

// ───────────── 测试 ─────────────

const kit = @import("../root.zig");
const testing = std.testing;

const Demo = struct {
    fn build(g: *Gui, _: *Demo) void {
        _ = g.copyButton("const x = 1;", .{});
    }
};

const test_theme: kit.Theme = .{};

test "复制按钮：点了请求宿主复制、图标换成对勾、读屏名称换成已复制，2 秒后复原" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    const q: ui.Query = .{ .component = "button", .part = "root" };
    try testing.expectEqualStrings("复制", (try h.get(q)).node.props.a11y.label.?);
    try h.click(q);
    try testing.expectEqualStrings("const x = 1;", g.core.copy_request.?);
    try h.advance(0.1);
    try testing.expectEqualStrings("已复制", (try h.get(q)).node.props.a11y.label.?);
    try testing.expect(g.core.wake_at != null);
    try h.advance(2.0);
    try testing.expectEqualStrings("复制", (try h.get(q)).node.props.a11y.label.?);
}
