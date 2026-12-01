// 开关：立即生效的设置；每行标题、说明在左，开关在右
const kit = @import("kit");
pub const source = @embedFile("settings.zig");

const State = struct { notify: bool = true, digest: bool = false, dark: bool = true, sync: bool = false };

fn row(g: *kit.Gui, title: []const u8, description: []const u8, on: *bool, o: kit.choice.Props) void {
    const r = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between, .gap = .lg } });
    defer r.end();
    {
        const t = g.flex(.{ .grow = true, .layout = .{ .direction = .column } });
        defer t.end();
        _ = g.text(title, .{ .weight = .medium });
        _ = g.text(description, .{ .size = .sm, .tone = .muted });
    }
    // 读屏名称是标题（开关自己不显示文字）
    var opts = o;
    opts.a11y.label = title;
    _ = g.switch_("", on, opts);
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    var card = g.card(.{});
    defer card.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    row(g, "接收通知", "订单状态变化时推送", &s.notify, .{});
    _ = g.separator(.{});
    row(g, "每周摘要", "每周一早上发送上周数据", &s.digest, .{ .disabled = !s.notify });
    _ = g.separator(.{});
    row(g, "暗色模式", "轨道里可以放图标或文字", &s.dark, .{});
    _ = g.separator(.{});
    row(g, "云端同步", "在所有设备上保持一致", &s.sync, .{ .tone = .success });
}
