//! Icon 图标页：示例和 vue-tsx-pro 文档站 /components/icon 的"基础用法""尺寸与线宽""色调"一致；加载指示 Spinner 也在这页。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    const L = kit.lucide;
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            {
                const s = site.section(g, "基础用法", "图标数据是编译期常量（kit.lucide，和 vue-tsx-pro 用同一版 lucide）；默认 1em 见方，跟随所在文字的大小和颜色。");
                defer s.end();
                const r = site.row(g, .{});
                defer r.end();
                inline for (.{ &L.search, &L.bell, &L.settings, &L.house, &L.user, &L.download, &L.star, &L.trash_2, &L.copy, &L.eye, &L.circle_check, &L.triangle_alert, &L.loader_circle, &L.x }) |v| g.icon(v, .{});
            }
            {
                const s = site.section(g, "色调", "不写 tone 时跟随文字颜色；状态图标用 success、warning、danger 等色调，和提示条、标记的颜色一致。");
                defer s.end();
                const r = site.row(g, .{});
                defer r.end();
                inline for (.{ .neutral, .muted, .accent, .success, .warning, .danger, .info }) |t| g.icon(&L.circle_check, .{ .tone = t, .size = .lg });
            }
        }
        {
            const col = site.column(g);
            defer col.end();
            {
                const s = site.section(g, "尺寸与线宽", "不写 size 时是 1em、跟随所在文字；stroke 调线宽（图标 24 格画布上的单位，xs 1 到 xl 3）。");
                defer s.end();
                {
                    const r = site.row(g, .{});
                    defer r.end();
                    inline for (.{ .xs, .sm, .md, .lg, .xl }) |sz| g.icon(&L.star, .{ .size = sz });
                    _ = g.text("星标", .{ .size = .xl });
                }
                {
                    const r = site.row(g, .{ .text = .{ .size = .xxl } });
                    defer r.end();
                    inline for (.{ .xs, .sm, .md, .lg, .xl }) |st| g.icon(&L.star, .{ .stroke = st });
                }
            }
            {
                const s = site.section(g, "加载指示", "Spinner：lucide 的 loader-circle 匀速转，0.8 秒一圈（减少动效时 1.6 秒，不停）；给 label 时读屏念出来。");
                defer s.end();
                const r = site.row(g, .{});
                defer r.end();
                g.spinner(.{});
                g.spinner(.{ .size = .lg });
                g.spinner(.{ .label = "正在加载" });
            }
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.icon, "Icon");
    site.propsTable(g, kit.spinner, "Spinner");
}
