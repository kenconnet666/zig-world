// 停靠的工具条和状态栏：停在卡片的上边和下边，朝里的边画分隔线；空的 grow Flex 把后面的项推到结束边
const kit = @import("kit");
pub const source = @embedFile("docked.zig");

const L = kit.lucide;
const targets = [_]kit.ListOption([]const u8){ .{ .value = "Chrome", .label = "Chrome" }, .{ .value = "Firefox", .label = "Firefox" }, .{ .value = "Safari", .label = "Safari" } };
const State = struct { running: bool = false, target: []const u8 = "Chrome", edits: u32 = 3 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    var card = g.card(.{ .padding = .none, .variant = .outline });
    defer card.end();
    {
        const tb = g.toolbar("主工具栏", .{ .docked = .top, .variant = .surface });
        defer tb.end();
        _ = g.strong("场景编辑器", .{});
        _ = g.text("levels/forest.scene", .{ .tone = .muted, .text = .{ .truncate = .on } });
        g.separator(.{ .orientation = .vertical });
        if (g.iconButton("撤销", &L.undo_2, .{ .size = .sm, .disabled = s.edits == 0 }).clicked) s.edits -= 1;
        _ = g.iconButton("重做", &L.redo_2, .{ .size = .sm });
        if (g.iconButton("保存", &L.save, .{ .size = .sm }).clicked) s.edits = 0;
        g.flex(.{ .layout = .{ .grow = .on } }).end();
        _ = g.select("运行目标", &s.target, &targets, .{ .size = .sm, .raw = .{ .width_px = 9 * 16 } });
        if (g.iconButton(if (s.running) "停止" else "运行", if (s.running) &L.square else &L.play, .{ .size = .sm }).clicked) s.running = !s.running;
        _ = g.iconButton("调试", &L.bug, .{ .size = .sm });
    }
    {
        const stage = g.flex(.{ .layout = .{ .align_items = .center, .justify = .center }, .look = .{ .background = .fill }, .raw = .{ .min_height_px = 12 * 16 } });
        defer stage.end();
        _ = g.text(if (s.running) g.core.fmt("在 {s} 里运行中…", .{s.target}) else "视口", .{ .tone = .muted });
    }
    const tb = g.toolbar("状态栏", .{ .docked = .bottom, .variant = .surface, .size = .sm, .gap = .sm });
    defer tb.end();
    // 状态点（同对面 StatusDot 的 sm：0.5rem 的圆点）
    g.flex(.{ .layout = .{ .shrink = .off }, .look = .{ .background = if (s.running) .success else .text_muted, .radius = .{ .all = .full } }, .raw = .{ .width_px = 8, .height_px = 8 }, .a11y = .{ .hidden = .on } }).end();
    _ = g.text(if (s.edits > 0) g.core.fmt("{d} 处修改没保存", .{s.edits}) else "都保存了", .{ .tone = .muted, .text = .{ .truncate = .on } });
    g.flex(.{ .layout = .{ .grow = .on } }).end();
    _ = g.text("60 fps", .{ .tone = .muted, .text = .{ .tabular = .on } });
}
