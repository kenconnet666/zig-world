//! 指针交互：按上一帧的排版结果做命中测试，产生下一帧的 `Input`（悬停、按下、点击、焦点、滚轮）。
//! 即时模式的惯例：这一帧的界面代码看到的是上一帧画面上的命中结果。
//!
//! 命中规则：先序里最后一个（画在最上面的）包含指针的节点；再往上找最近的"可交互"祖先（可聚焦，或者设了光标），
//! 悬停 / 点击落在它上面（按钮的文字部件被盖在按钮上，悬停的应该是按钮）。设了 passthrough 的节点不参与命中。
const std = @import("std");
const core_mod = @import("core.zig");
const arrange_mod = @import("arrange.zig");
const Core = core_mod.Core;

/// 命中测试：返回指针下的可交互节点的 id（没有返回 0）
pub fn hitTest(core: *const Core, arranged: arrange_mod.Arranged, x: f32, y: f32) u64 {
    const nodes = core.nodes.items;
    var i = nodes.len;
    while (i > 0) {
        i -= 1;
        const b = arranged.boxes[i];
        if (nodes[i].props.input.passthrough == .on) continue;
        if (x < b.x or y < b.y or x >= b.x + b.w or y >= b.y + b.h) continue;
        // 找最近的可交互祖先（含自己）
        var j: u32 = @intCast(i);
        while (true) {
            const inp = nodes[j].props.input;
            if (inp.focusable == .on or inp.cursor != .unset) return nodes[j].id;
            if (nodes[j].parent == core_mod.no_parent) break;
            j = nodes[j].parent;
        }
        return 0;
    }
    return 0;
}

/// 跨帧的指针状态
pub const Interaction = struct {
    /// 按下时指针下的节点（松开时还在它上面就是一次点击）
    pressed: u64 = 0,
    focused: u64 = 0,

    pub const Pointer = struct {
        x: f32,
        y: f32,
        /// 主按钮现在是否按着
        down: bool,
        /// 这一帧之前主按钮是否按着
        was_down: bool,
        /// 滚轮（行数，向下为正）
        scroll: f32 = 0,
    };

    /// 用上一帧的排版和这一帧的指针、键盘输入算出这一帧的 Input
    pub fn next(s: *Interaction, core: *const Core, arranged: ?arrange_mod.Arranged, p: Pointer, typed: []const u8, enter: bool) core_mod.Input {
        const hovered = if (arranged) |a| hitTest(core, a, p.x, p.y) else 0;
        var clicked: u64 = 0;
        if (p.down and !p.was_down) {
            s.pressed = hovered;
            // 按下即聚焦（点空白处取消焦点）
            s.focused = hovered;
        }
        if (!p.down and p.was_down) {
            if (s.pressed != 0 and s.pressed == hovered) clicked = hovered;
            s.pressed = 0;
        }
        return .{ .hovered = hovered, .pressed = if (p.down) s.pressed else 0, .clicked = clicked, .focused = s.focused, .typed = typed, .enter = enter, .scroll = p.scroll };
    }
};

const recipe_mod = @import("style/recipe.zig");
const meta = @import("style/meta.zig");
const values = @import("style/values.zig");

/// 测试用：可聚焦的按钮样子的盒子，里面一个文字部件
const TestButton = struct {
    pub const Part = enum {
        root,
        label,
        pub const component = "test_button";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = meta.PropsOf(@This());
    pub const recipe: recipe_mod.Recipe(Part, Look) = .{ .base = .{
        .root = .{ .layout = .{ .padding = .{ .all = .lg } }, .input = .{ .focusable = .on, .cursor = .pointer } },
    } };
};

const NoText = struct {
    const gfx2d = @import("gfx2d");
    fn measure(_: *anyopaque, s: []const u8, font_px: f32, _: @import("style/tokens.zig").Weight, _: ?f32) @import("layout/root.zig").types.Size(f32) {
        return .{ .width = @as(f32, @floatFromInt(s.len)) * font_px * 0.5, .height = font_px };
    }
    fn draw(_: *anyopaque, _: *gfx2d.Canvas, _: []const u8, _: arrange_mod.Box, _: f32, _: @import("style/tokens.zig").Weight, _: gfx2d.Color) void {}
    var dummy: u8 = 0;
};

test "命中：悬停文字部件落到可交互的按钮上；按下、在同一个节点上松开才算点击" {
    var c: Core = .init(std.testing.allocator);
    defer c.deinit();
    var it: Interaction = .{};
    const m: values.Metrics = .{};
    const backend: arrange_mod.TextBackend = .{ .ctx = &NoText.dummy, .measure_fn = NoText.measure, .draw_fn = NoText.draw };
    var last: ?arrange_mod.Arranged = null;
    var clicked: u64 = 0;
    var button_id: u64 = 0;
    // 帧 0：没有排版；帧 1：指针在文字上按下；帧 2：松开
    const pointers = [_]Interaction.Pointer{
        .{ .x = -1, .y = -1, .down = false, .was_down = false },
        .{ .x = 20, .y = 20, .down = true, .was_down = false },
        .{ .x = 20, .y = 20, .down = false, .was_down = true },
    };
    for (pointers, 0..) |p, frame| {
        const input = it.next(&c, last, p, "", false);
        if (frame == 1) {
            try std.testing.expectEqual(button_id, input.hovered);
            try std.testing.expectEqual(button_id, input.pressed);
            try std.testing.expectEqual(@as(u64, 0), input.clicked);
        }
        if (frame == 2) clicked = input.clicked;
        c.beginFrame(input);
        const props_: TestButton.Props = .{};
        const el = c.open(TestButton, "确定", &props_, c.recipeParts(@TypeOf(TestButton.recipe), &TestButton.recipe, .{}));
        el.leaf(.label, "OK");
        button_id = el.id();
        el.close();
        c.endFrame();
        last = try arrange_mod.arrange(&c, .{ .width = 400, .height = 300 }, &m, backend);
    }
    try std.testing.expectEqual(button_id, clicked);
    try std.testing.expectEqual(button_id, it.focused);
}
