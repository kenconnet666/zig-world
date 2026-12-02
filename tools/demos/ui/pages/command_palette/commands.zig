// 命令与页面：选项按 group 分组，可以带图标、说明、不可用；快捷键换成 Ctrl+J（本站的搜索占了 Ctrl+K）
const kit = @import("kit");
pub const source = @embedFile("commands.zig");

const L = kit.lucide;
const commands = [_]kit.ListOption([]const u8){
    .{ .value = "home", .label = "概览", .icon = &L.house, .group = "页面" },
    .{ .value = "orders", .label = "订单", .description = "全部订单、退款与售后", .icon = &L.shopping_cart, .group = "页面" },
    .{ .value = "products", .label = "商品", .icon = &L.package, .group = "页面" },
    .{ .value = "customers", .label = "客户", .icon = &L.users, .group = "页面" },
    .{ .value = "reports", .label = "报表", .description = "销售、库存、流量", .icon = &L.chart_line, .group = "页面" },
    .{ .value = "new-product", .label = "新建商品", .icon = &L.file_plus, .group = "操作" },
    .{ .value = "invite", .label = "邀请成员", .icon = &L.user_plus, .group = "操作" },
    .{ .value = "theme", .label = "切换暗色模式", .icon = &L.moon, .group = "操作" },
    .{ .value = "settings", .label = "设置", .icon = &L.settings, .group = "操作" },
    .{ .value = "logout", .label = "退出登录", .icon = &L.log_out, .group = "操作", .disabled = true },
};

const State = struct { open: bool = false, last: ?[]const u8 = null };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
    defer col.end();
    if (g.commandPalette(&s.open, &commands, .{ .hotkey = .{ .key = 'J', .ctrl = true }, .label = "命令", .placeholder = "输入命令或页面名称" }).picked) |v| {
        s.last = for (commands) |c| {
            if (std.mem.eql(u8, c.value, v)) break c.label;
        } else null;
    }
    const line = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xxs, .wrap = .on }, .text = .{ .size = .sm } });
    defer line.end();
    _ = g.small("也可以按", .{ .tone = .muted });
    g.kbd("Ctrl", .{});
    _ = g.small("+", .{ .tone = .muted });
    g.kbd("J", .{});
    _ = g.small("打开。", .{ .tone = .muted });
    if (s.last) |l| _ = g.small(g.core.fmt("执行了：{s}", .{l}), .{ .tone = .muted });
}

const std = @import("std");
