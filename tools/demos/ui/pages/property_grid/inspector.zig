// 编辑器的检查器：一个实体的几个组件，每个组件是可以收起的一节，标题栏结束边是去掉它的按钮；节里是这个组件的
// PropertyGrid（普通结构体，propertyGridOf）。下面的菜单把没加的组件加回来
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("inspector.zig");

const Transform = struct {
    position: [3]f32 = .{ 0, 1.5, 0 },
    scale: [3]f32 = .{ 1, 1, 1 },
    pub const property = .{ .position = .{ .label = "位置" }, .scale = .{ .label = "缩放" } };
};
const Light = struct {
    color: [4]f32 = .{ 1, 0.85, 0.6, 1 },
    intensity: f32 = 3,
    shadow: bool = true,
    pub const property = .{ .color = .{ .label = "颜色", .color = true, .linear = true }, .intensity = .{ .label = "强度", .min = 0, .step = 0.1 }, .shadow = .{ .label = "投阴影" } };
};
const Audio = struct {
    volume: f32 = 0.8,
    loop: bool = false,
    pub const property = .{ .volume = .{ .label = "音量", .min = 0, .max = 1, .step = 0.05 }, .loop = .{ .label = "循环" } };
};

const Kind = enum { transform, light, audio };
const names = std.enums.EnumArray(Kind, []const u8).init(.{ .transform = "变换", .light = "灯光", .audio = "声源" });

const State = struct {
    transform: ?Transform = .{},
    light: ?Light = .{},
    audio: ?Audio = null,
    open: std.enums.EnumArray(Kind, bool) = .initFill(true),
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    var card = g.card(.{ .padding = .sm, .raw = .{ .max_width_em = 26 * 16.0 / 14.0 }, .layout = .{ .width = .fill }, .text = .{ .size = .sm } });
    defer card.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    _ = g.text("Lamp · 3 个子实体", .{ .tone = .muted, .size = .sm });
    if (s.transform == null and s.light == null and s.audio == null) g.empty(.{ .size = .sm, .description = "没有组件" }).end();
    inline for (.{ Kind.transform, Kind.light, Kind.audio }) |k| if (@field(s, @tagName(k))) |*comp| {
        _ = g.core.key(@intFromEnum(k) + 1);
        const title = names.get(k);
        const open = s.open.getPtr(k);
        // 标题栏：点标题收起 / 展开，结束边是去掉它的按钮
        const bar = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center, .justify = .between } });
        const head = g.button(title, .{ .size = .sm, .variant = .ghost, .tone = .neutral, .icon_end = &kit.lucide.chevron_down, .parts = &.{ .icon_end = .{ .look = .{ .rotate = if (open.*) .half else .none } } } });
        const remove = g.iconButton(g.fmt("去掉{s}", .{title}), &kit.lucide.x, .{ .size = .sm, .variant = .ghost, .tone = .neutral }).clicked;
        bar.end();
        if (g.collapsible(head, open, .{})) |sec| {
            defer sec.end();
            _ = g.propertyGridOf(title, comp, .{});
        }
        if (remove) @field(s, @tagName(k)) = null;
    };
    const add = g.button("加组件", .{ .size = .sm, .variant = .soft, .tone = .neutral, .icon = &kit.lucide.plus, .layout = .{ .align_self = .start } });
    if (g.menu(add, .{})) |m| {
        defer m.end();
        inline for (.{ Kind.transform, Kind.light, Kind.audio }) |k| if (@field(s, @tagName(k)) == null) {
            if (m.item(names.get(k), .{})) @field(s, @tagName(k)) = .{};
        };
    }
}
