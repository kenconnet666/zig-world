const kit = @import("kit");
pub const source = @embedFile("group.zig");

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    const page = g.state(i32, g.core.scopeId(0), 3);
    const zoom = g.state(i32, g.core.scopeId(1), 100);
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        // 编辑器工具栏
        const bar = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on, .align_items = .center } });
        defer bar.end();
        const groups = .{
            .{ .{ "撤销", &L.undo_2 }, .{ "重做", &L.redo_2 } },
            .{ .{ "加粗", &L.bold }, .{ "斜体", &L.italic }, .{ "下划线", &L.underline } },
            .{ .{ "无序列表", &L.list }, .{ "有序列表", &L.list_ordered } },
            .{ .{ "左对齐", &L.align_left }, .{ "居中", &L.align_center }, .{ "右对齐", &L.align_right } },
        };
        inline for (groups) |items| {
            const grp = g.buttonGroup(.{ .variant = .surface, .tone = .neutral });
            defer grp.end();
            inline for (items) |it| _ = g.iconButton(it[0], it[1], .{});
        }
    }
    const row = g.flex(.{ .layout = .{ .gap = .lg, .wrap = .on, .align_items = .start } });
    defer row.end();
    {
        const left = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
        defer left.end();
        {
            const grp = g.buttonGroup(.{});
            defer grp.end();
            _ = g.button("合并请求", .{ .icon = &L.git_merge });
            _ = g.iconButton("更多合并方式", &L.chevron_down, .{ .variant = .solid });
        }
        {
            // 组上写的外观是组里按钮的默认值
            const grp = g.buttonGroup(.{ .variant = .outline, .tone = .neutral });
            defer grp.end();
            if (g.iconButton("上一页", &L.chevron_left, .{}).clicked) page.* = @max(1, page.* - 1);
            // 节点只借用文字：这一帧里要一直有效，放在帧 arena 上
            _ = g.button(g.core.arena().print("第 {d} 页", .{page.*}) catch "", .{});
            if (g.iconButton("下一页", &L.chevron_right, .{}).clicked) page.* += 1;
        }
        {
            const grp = g.buttonGroup(.{ .variant = .surface, .tone = .neutral, .size = .sm });
            defer grp.end();
            if (g.iconButton("缩小", &L.minus, .{}).clicked) zoom.* = @max(25, zoom.* - 25);
            if (g.button(g.core.arena().print("{d}%", .{zoom.*}) catch "", .{}).clicked) zoom.* = 100;
            if (g.iconButton("放大", &L.plus, .{}).clicked) zoom.* = @min(400, zoom.* + 25);
        }
    }
    {
        const grp = g.buttonGroup(.{ .orientation = .vertical, .variant = .outline, .tone = .neutral });
        defer grp.end();
        _ = g.button("导出 PDF", .{});
        _ = g.button("导出 Word", .{});
        _ = g.button("导出 Markdown", .{});
    }
}
