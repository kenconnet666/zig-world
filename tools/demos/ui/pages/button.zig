//! Button 按钮页：示例和 vue-tsx-pro 文档站 /components/button 同名的几节一致（截图并排比、zw ui compare 对照）。
//! 分两列（同对面写定的分法）：左边是样式、色调、尺寸，右边是不可用与加载中、图标按钮、按钮组；最后是 API。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    const L = kit.lucide;
    const variants = .{ .solid, .soft, .surface, .outline, .ghost, .link };
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            {
                const s = site.section(g, "样式", "六种样式对应不同的强调程度：solid 最醒目（一组操作里最多一个），link 像文字链接、放在句子中间。");
                defer s.end();
                const r = site.row(g, .{});
                defer r.end();
                inline for (variants) |v| _ = g.button(@tagName(v), .{ .variant = v });
            }
            {
                const s = site.section(g, "色调", "六种色调和六种样式任意组合，和 Badge、Alert 是同一套色调。");
                defer s.end();
                inline for (.{ .neutral, .accent, .info, .success, .warning, .danger }) |t| {
                    const r = site.row(g, .{});
                    defer r.end();
                    inline for (variants) |v| _ = g.button(@tagName(t), .{ .variant = v, .tone = t });
                }
            }
            {
                const s = site.section(g, "尺寸", "size 对应字号档位，内边距、图标随之按比例缩放；不写时继承所在文字的字号。IconButton 同样适用。");
                defer s.end();
                const r = site.row(g, .{});
                defer r.end();
                inline for (.{ .xs, .sm, .md, .lg, .xl }) |sz| _ = g.button(@tagName(sz), .{ .size = sz, .icon = &L.plus });
                inline for (.{ .xs, .sm, .md, .lg, .xl }) |sz| _ = g.iconButton("设置", &L.settings, .{ .size = sz, .variant = .soft });
            }
        }
        {
            const col = site.column(g);
            defer col.end();
            {
                const s = site.section(g, "不可用与加载中", "disabled 不能聚焦、点击无效；focusable_when_disabled 时仍可聚焦。加载中点击无效、读屏得知忙碌，转圈延迟 0.2 秒出现。");
                defer s.end();
                const r = site.row(g, .{});
                defer r.end();
                inline for (variants) |v| _ = g.button(@tagName(v), .{ .variant = v, .disabled = true });
                _ = g.button("提交", .{ .disabled = true, .focusable_when_disabled = true });
                _ = g.button("保存", .{ .loading = true });
                _ = g.button("下载", .{ .icon = &L.download, .icon_end = &L.chevron_down, .variant = .outline, .tone = .neutral });
            }
            {
                const s = site.section(g, "图标按钮", "IconButton 宽高相等，默认 ghost、中性色（一排图标不会满屏品牌色）；没有文字，读屏名称必填。");
                defer s.end();
                const r = site.row(g, .{});
                defer r.end();
                inline for (.{ &L.pencil_line, &L.copy, &L.settings, &L.ellipsis, &L.star, &L.trash_2 }) |v| _ = g.iconButton("图标", v, .{});
                _ = g.iconButton("编辑", &L.pencil_line, .{ .variant = .solid, .tone = .accent });
                _ = g.iconButton("删除", &L.trash_2, .{ .tone = .danger });
            }
            {
                const s = site.section(g, "按钮组", "ButtonGroup 把几个相关的按钮连成一条：相邻一侧没有圆角、边框叠成一条；组上写的外观是组里按钮的默认值。");
                defer s.end();
                const r = site.row(g, .{});
                defer r.end();
                {
                    const group = g.buttonGroup(.{ .variant = .outline, .tone = .neutral });
                    defer group.end();
                    _ = g.button("上一页", .{ .icon = &L.chevron_left });
                    _ = g.button("1", .{});
                    _ = g.button("2", .{});
                    _ = g.button("下一页", .{ .icon_end = &L.chevron_right });
                }
                {
                    const group = g.buttonGroup(.{});
                    defer group.end();
                    _ = g.button("合并请求", .{});
                    _ = g.iconButton("更多合并方式", &L.chevron_down, .{});
                }
            }
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.button, "Button / IconButton");
    site.propsTable(g, kit.button_group, "ButtonGroup");
}
