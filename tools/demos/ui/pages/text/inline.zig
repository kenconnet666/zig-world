const kit = @import("kit");
pub const source = @embedFile("inline.zig");

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const p = g.paragraph(.{});
        defer p.end();
        _ = g.text("在任意页面按 ", .{});
        g.kbd("Ctrl", .{});
        _ = g.text(" + ", .{});
        g.kbd("K", .{});
        _ = g.text(" 打开搜索，输入 ", .{});
        g.code("button", .{});
        _ = g.text(" 就能找到", .{});
        _ = g.mark("Button 按钮", .{});
        _ = g.text("与它的全部示例。", .{});
        _ = g.strong("Strong", .{});
        _ = g.text(" 表示重要，", .{});
        _ = g.em("Em", .{});
        _ = g.text(" 表示语气上的强调，", .{});
        _ = g.small("Small 用于附注与版权信息", .{});
        _ = g.text("。", .{});
    }
    {
        const p = g.paragraph(.{});
        defer p.end();
        _ = g.text("仓库面积 860 m", .{});
        _ = g.sup("2", .{});
        _ = g.text("，冷却液的主要成分是 H", .{});
        _ = g.sub("2", .{});
        _ = g.text("O；", .{});
        _ = g.abbr("SLA", "服务等级协议", .{});
        _ = g.text(" 承诺可用率 99.9%。会员价 ", .{});
        _ = g.strike("¥199", .{ .tone = .muted });
        _ = g.text(" ¥149。交期从 ", .{});
        _ = g.del("10 月 20 日", .{});
        _ = g.text(" 改到 ", .{});
        _ = g.ins("11 月 5 日", .{});
        _ = g.text("。", .{});
    }
    const q = g.blockquote(.{ .source = "Zig 文档" });
    defer q.end();
    g.prose("一门通用的编程语言和工具链，用来维护健壮、最优、可复用的软件。", .{});
}
