//! 行内代码：命令、文件名、标识符；等宽字体、浅底，字号是周围文字的 0.9 倍。对照 vue-tsx-pro base/Code。
//! 在段落（Paragraph、prose）里是行内的：长了能折行，底色每行一段、圆角和左右内边距只在首尾；在弹性布局里是一个普通的块。
//! 多行代码用 CodeBlock。
//!
//!   g.code("zig build", .{});
//!   g.codeText("开发时运行 `zig build`，提交前运行 `zig build test`。");   文案写在数据里时：反引号里的是行内代码
//!
//! 和 vue-tsx-pro 的不同：等宽字体的连字由内核整形时关掉（ui/shaped_text.zig，不用每处另关）；长内容按换行机会折（对面是 overflow-wrap: break-word，任意位置断）。
const std = @import("std");
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

pub const Part = enum {
    root,
    pub const component = "code";
};

pub const Look = struct {};
pub const Own = struct {};
pub const docs = .{};
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{
    .root = .{
        .layout = .{ .padding = .{ .x = .xs } },
        .look = .{ .background = .fill, .foreground = .text, .radius = .{ .all = .sm } },
        .text = .{ .family = .mono, .size = .code },
    },
} };

pub fn code(g: *Gui, s: []const u8, o: Props) void {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), s, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    el.close();
}

/// 写在数据里的文案（配置、接口返回、表格的说明列）：一个段落，成对的反引号包着的是行内代码，其余是文字
///（同 vue-tsx-pro CodeText：只认成对的反引号，不是 Markdown；落单的反引号原样显示）
pub fn codeText(g: *Gui, s: []const u8) void {
    const p = g.paragraph(.{});
    defer p.end();
    var rest = s;
    while (std.mem.findScalar(u8, rest, '`')) |a| {
        const b = std.mem.findScalarPos(u8, rest, a + 1, '`') orelse break;
        if (a > 0) _ = g.text(rest[0..a], .{});
        code(g, rest[a + 1 .. b], .{});
        rest = rest[b + 1 ..];
    }
    if (rest.len > 0) _ = g.text(rest, .{});
}

test "文案里的行内代码：成对的反引号是代码，落单的原样显示" {
    const kit = @import("../root.zig");
    const D = struct {
        fn build(g: *Gui, _: *@This()) void {
            codeText(g, "运行 `zig build`，再运行 `test` 和 ` 单个");
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{});
    try h.frame();
    const codes = try h.all(.{ .component = "code" });
    try std.testing.expectEqual(@as(usize, 2), codes.len);
    try std.testing.expectEqualStrings("zig build", codes[0].node.text);
    try std.testing.expectEqualStrings("test", codes[1].node.text);
    try std.testing.expect(h.find(.{ .text = " 和 ` 单个" }) != null);
}
