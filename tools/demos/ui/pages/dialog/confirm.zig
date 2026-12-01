// 确认操作：AlertDialog 焦点先落在取消上、点遮罩不关；确认要等接口时设 pending，完成后再关
const kit = @import("kit");
pub const source = @embedFile("confirm.zig");

const State = struct { open: bool = false, removing_since: ?f64 = null, result: []const u8 = "还没有操作" };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const now = g.input().time;
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
    defer col.end();
    if (g.button("删除项目", .{ .variant = .soft, .tone = .danger, .icon = &kit.lucide.trash_2 }).clicked) s.open = true;
    _ = g.text(s.result, .{ .size = .sm, .tone = .muted });
    // 删除要等 1 秒（模拟接口）：这期间确认按钮加载中、关不掉，完成后关闭
    if (s.removing_since) |t| {
        if (now - t >= 1) {
            s.removing_since = null;
            s.open = false;
            s.result = "项目“官网改版”已删除";
        } else g.core.wakeAt(t + 1);
    }
    const d = g.alertDialog("删除项目“官网改版”？", &s.open, .{
        .description = "项目里的 48 个文件和全部评论会一起删除，无法恢复。",
        .tone = .danger,
        .confirm_text = "删除",
        .pending = s.removing_since != null,
    }) orelse return;
    defer d.end();
    if (d.confirmed) {
        // 先不关：等“接口”回来
        s.open = true;
        s.removing_since = now;
    }
}
