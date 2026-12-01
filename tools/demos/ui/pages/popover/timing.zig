// 显示的时机：delay = 0 的工具栏提示、可以关掉的提示、停一秒才出的说明、快开慢关的悬停卡片
const ui = @import("ui");
const kit = @import("kit");
pub const source = @embedFile("timing.zig");

const L = kit.lucide;
const marks = [_]struct { *const ui.Vector, []const u8, []const u8 }{
    .{ &L.bold, "加粗", "Ctrl+B" },
    .{ &L.italic, "斜体", "Ctrl+I" },
    .{ &L.underline, "下划线", "Ctrl+U" },
};

pub fn demo(g: *kit.Gui) void {
    const hints = g.state(bool, g.core.scopeId(0), true);
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg, .align_items = .start } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .md, .align_items = .center, .wrap = .on } });
        defer row.end();
        {
            const btns = g.flex(.{ .layout = .{ .gap = .xs } });
            defer btns.end();
            for (marks) |m| {
                const r = g.iconButton(m[1], m[0], .{ .variant = .ghost, .tone = .neutral });
                if (g.tooltipScope(r, m[1], .{ .delay = 0, .disabled = !hints.* })) |t| {
                    defer t.end();
                    _ = g.text(m[1], .{});
                    _ = g.kbd(m[2], .{});
                }
            }
        }
        _ = g.switch_("显示按钮提示", hints, .{});
    }
    const row = g.flex(.{ .layout = .{ .gap = .lg, .align_items = .center, .wrap = .on } });
    defer row.end();
    g.tooltip(g.button("停一秒才提示", .{ .variant = .outline, .tone = .neutral }), "不常用的说明可以等久一点，免得指针划过时到处弹出", .{ .delay = 1 });
    const line = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xs }, .text = .{ .size = .sm } });
    defer line.end();
    _ = g.text("作者", .{ .tone = .muted });
    const author = g.link("@周一航", .{});
    if (g.hoverCard(author, .{ .delay = 0.2, .close_delay = 0.6 })) |c| {
        defer c.end();
        const r = g.flex(.{ .layout = .{ .gap = .sm, .align_items = .center } });
        defer r.end();
        _ = g.avatar("周一航", .{});
        const t = g.flex(.{ .layout = .{ .direction = .column } });
        defer t.end();
        _ = g.strong("周一航", .{});
        _ = g.text("设计中心 · 高级交互设计师", .{ .size = .sm, .tone = .muted });
    }
    _ = g.text("发布于 3 天前", .{ .tone = .muted });
}
