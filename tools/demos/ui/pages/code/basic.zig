// 行内代码：句子里的命令、文件名、标识符用 code；文案写在数据里（配置、接口返回、表格的说明列）时用 codeText，
// 反引号里的是行内代码，不用拆成多个节点
const kit = @import("kit");
pub const source = @embedFile("basic.zig");

const tips = [_][]const u8{
    "`where` 里写数组就是 AND，要 OR 用 `or(a, b)`。",
    "开发时运行 `pnpm dev`，提交前运行 `pnpm check`。",
    "环境变量写在 `.env.local` 里，这个文件不提交。",
};

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        const p = g.paragraph(.{});
        defer p.end();
        _ = g.text("运行 ", .{});
        g.code("pnpm add @zerodep-dev/vue-tsx-pro-ui", .{});
        _ = g.text(" 安装，然后在 ", .{});
        g.code("main.ts", .{});
        _ = g.text(" 里调用 ", .{});
        g.code("app.use(createUi())", .{});
        _ = g.text("。", .{});
    }
    var list = g.list(.{});
    defer list.end();
    for (tips) |tip| {
        const item = list.item(.{});
        defer item.end();
        g.codeText(tip);
    }
}
