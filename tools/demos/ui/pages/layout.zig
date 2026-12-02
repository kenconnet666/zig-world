//! Flex 布局与文字页：Flex、Separator、ScrollArea、Heading、Text 的示例。
const std = @import("std");
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            {
                const s = site.section(g, "Flex 一维布局", "方向、对齐、分布、换行、间距都写在 layout 里；grow 占满剩余空间并允许缩到比内容窄。");
                defer s.end();
                inline for (.{ .start, .center, .end, .between, .around, .evenly }) |j| {
                    const r = g.flex(.{ .layout = .{ .justify = j, .align_items = .center, .gap = .sm, .padding = .{ .all = .xs } }, .look = .{ .background = .fill, .radius = .{ .all = .sm } } });
                    defer r.end();
                    _ = g.small(@tagName(j), .{ .tone = .muted });
                    _ = g.button("一", .{ .size = .sm, .variant = .soft });
                    _ = g.button("二", .{ .size = .sm, .variant = .soft });
                }
                {
                    const r = g.flex(.{ .layout = .{ .gap = .sm, .align_items = .center } });
                    defer r.end();
                    g.icon(&kit.lucide.file_text, .{});
                    {
                        const grow = g.flex(.{ .grow = true, .layout = .{ .direction = .column } });
                        defer grow.end();
                        _ = g.text("grow 的这一块占满剩下的宽度", .{});
                    }
                    _ = g.button("打开", .{ .size = .sm });
                }
            }
            {
                const s = site.section(g, "Separator 分隔线", "默认是装饰性的（对读屏隐藏）；横线可以带文字，文字的位置有 start、center、end。");
                defer s.end();
                _ = g.text("上面一段", .{});
                g.separator(.{});
                _ = g.text("下面一段", .{});
                g.separator(.{ .label = "或者" });
                g.separator(.{ .label = "更改后", .label_align = .start });
                {
                    const r = g.flex(.{ .layout = .{ .gap = .md, .align_items = .center } });
                    defer r.end();
                    _ = g.text("左", .{});
                    g.separator(.{ .orientation = .vertical });
                    _ = g.text("右", .{});
                }
            }
        }
        {
            const col = site.column(g);
            defer col.end();
            {
                const s = site.section(g, "ScrollArea 滚动区域", "浮层滚动条：指针移上来或滚动时出现，停下 0.6 秒后淡出；能拖滑块、点轨道翻页。高度由使用方给。");
                defer s.end();
                const area = g.scrollArea(.{ .layout = .{ .gap = .xs }, .raw = .{ .height_px = 160 }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted }, .radius = .{ .all = .sm } } });
                defer area.end();
                for (0..30) |i| _ = g.key(i).text(g.fmt("第 {d} 行：滚动区域里的内容", .{i + 1}), .{ .layout = .{ .padding = .{ .x = .sm } } });
            }
            {
                const s = site.section(g, "Heading 与 Text", "标题按级别取默认字号（1 级 30px 到 6 级 13px），字重 semibold；正文的属性都继承上下文，Strong、Small 各有默认值。");
                defer s.end();
                inline for (1..7) |lv| _ = g.heading(lv, std.fmt.comptimePrint("{d} 级标题", .{lv}), .{});
                {
                    const r = g.flex(.{ .layout = .{ .gap = .md, .align_items = .baseline } });
                    defer r.end();
                    _ = g.text("正文", .{});
                    _ = g.strong("Strong", .{});
                    _ = g.small("Small", .{});
                    _ = g.text("muted", .{ .tone = .muted });
                    _ = g.text("danger", .{ .tone = .danger });
                    _ = g.text("success", .{ .tone = .success });
                }
            }
        }
    }
    {
        const s = site.section(g, "Grid 与 AspectRatio", "网格按可用宽度换列。每个预览随列宽缩放，下面的说明始终紧跟预览；列表把三种比例交给读屏。");
        defer s.end();
        const grid = g.grid(.{ .layout = .{ .gap = .lg, .align_items = .start }, .raw = .{ .min_item_em = 10 }, .a11y = .{ .role = .list, .label = "预览比例" } });
        defer grid.end();
        for ([_][]const u8{ "16 / 9（默认）", "4 / 3", "1" }, [_]f32{ 16.0 / 9.0, 4.0 / 3.0, 1 }) |label, ratio| {
            const col = g.key(label).flex(.{ .layout = .{ .direction = .column, .gap = .xs }, .a11y = .{ .role = .listitem } });
            defer col.end();
            {
                const frame = g.aspectRatio(.{ .raw = .{ .aspect_ratio = ratio }, .look = .{ .radius = .{ .all = .md } } });
                defer frame.end();
                const body = g.flex(.{ .layout = .{ .align_items = .center, .justify = .center }, .look = .{ .background = .fill } });
                defer body.end();
                _ = g.text("任意内容", .{ .tone = .muted });
            }
            _ = g.small(g.fmt("ratio：{s}", .{label}), .{ .tone = .muted });
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.flex, "Flex");
    site.propsTable(g, kit.grid, "Grid");
    site.propsTable(g, kit.aspect_ratio, "AspectRatio");
    site.propsTable(g, kit.separator, "Separator");
    site.propsTable(g, kit.scroll_area, "ScrollArea");
    site.propsTable(g, kit.heading, "Heading");
    site.propsTable(g, kit.text, "Text");
}
