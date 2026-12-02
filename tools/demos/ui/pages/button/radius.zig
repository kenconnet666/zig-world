// 圆角档和 Badge、Card、输入框共用一套（ui.Radius），对应主题的 radius，随字号缩放
const kit = @import("kit");
pub const source = @embedFile("radius.zig");

const radii = .{ .none, .xs, .sm, .md, .lg, .xl, .full };

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on, .align_items = .center } });
        defer row.end();
        inline for (radii) |r| _ = g.button(@tagName(r), .{ .radius = r });
    }
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on, .align_items = .center } });
        defer row.end();
        inline for (radii) |r| _ = g.button(@tagName(r), .{ .radius = r, .variant = .outline, .icon = &kit.lucide.plus });
    }
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on, .align_items = .center } });
        defer row.end();
        inline for (radii) |r| _ = g.iconButton("收藏（" ++ @tagName(r) ++ "）", &kit.lucide.heart, .{ .radius = r, .variant = .soft, .tone = .danger });
    }
}
