const kit = @import("kit");
pub const source = @embedFile("links.zig");

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const p = g.paragraph(.{});
        defer p.end();
        _ = g.text("正文里的链接默认带下划线：", .{});
        _ = g.link("按钮", .{});
        _ = g.text("、", .{});
        _ = g.link("主题定制", .{});
        _ = g.text("，不只靠颜色和周围的文字区分。去别的站点写 ", .{});
        _ = g.link("Zig 文档", .{ .url = "https://ziglang.org/documentation/master/" });
        _ = g.text("：用系统浏览器打开，带图标，读屏会念出“在浏览器中打开”。", .{});
    }
    const row = g.flex(.{ .layout = .{ .gap = .lg, .wrap = .on }, .text = .{ .size = .sm } });
    defer row.end();
    _ = g.link("悬停时才有下划线", .{ .underline = .hover });
    _ = g.link("导航里的次要链接", .{ .underline = .none, .tone = .muted });
    _ = g.link("注销账户", .{ .tone = .danger });
}
