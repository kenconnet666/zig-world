//! 引用：起始边一条竖线、次要文字色；可以带出处（引用下面一行，前面带破折号）。提示、警告用 Alert。对照 vue-tsx-pro base/Blockquote。
//!
//!   const q = g.blockquote(.{ .source = "Zig 文档" });
//!   defer q.end();
//!   g.prose("一门通用的编程语言和工具链。", .{});
//!
//! 外观同对面：起始边 md 粗的强调边框色竖线、左内边距 lg、上下 xs；出处小一号（sm）、和引用隔 xs、书名作者不用斜体。
//! 和 vue-tsx-pro 的不同：出处是文字参数（要链接时在引用里自己放）；没有给机器读的 cite 地址。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    /// 出处那一行（“— ”和名字）
    source,
    pub const component = "blockquote";
};

pub const Look = struct {};
pub const Own = struct {
    /// 出处：作者、书名、来源的名字，显示在引用下面一行
    source: ?[]const u8 = null,
};
pub const docs = .{ .source = "出处：作者、书名、来源的名字，显示在引用下面一行（前面带破折号）" };
pub const managed = .{ .root = .{ .a11y = .{.role} } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{
    .root = .{
        .layout = .{ .direction = .column, .padding = .{ .y = .xs, .left = .lg }, .min_width = .none },
        .look = .{ .foreground = .text_muted, .border = .{ .width = .md, .color = .border_strong, .sides = .left } },
        // UIA 没有引用这个控件类型（浏览器把 blockquote 报成 Group）
        .a11y = .{ .role = .group },
    },
    .source = .{ .layout = .{ .margin = .{ .top = .xs } }, .text = .{ .size = .sm } },
} };

const Self = @This();

/// 开着的引用：内容写完 `end`（出处在 end 里放到最后）
pub const Blockquote = struct {
    el: ui.El(Self),
    source: ?[]const u8,
    g: *Gui,

    pub fn end(q: Blockquote) void {
        if (q.source) |s| {
            _ = q.g.core.key(0x5C);
            q.el.leaf(.source, q.g.core.fmt("\u{2014} {s}", .{s}));
        }
        q.el.close();
    }
};

pub fn blockquote(g: *Gui, o: Props) Blockquote {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    return .{ .el = el, .source = m.source, .g = g };
}

test "引用：起始边竖线、次要文字色、读屏是一组；出处在最后一行、小一号、带破折号" {
    const D = struct {
        fn build(g: *Gui, _: *@This()) void {
            const q = g.blockquote(.{ .source = "Zig 文档" });
            defer q.end();
            g.prose("一门通用的编程语言。", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 300 });
    try h.frame();
    const t = std.testing;
    const root = try h.get(.{ .component = "blockquote", .part = "root" });
    try t.expectEqual(ui.Role.group, root.node.props.a11y.role);
    try t.expectEqual(ui.Color.text_muted, root.node.props.look.foreground);
    const src = try h.get(.{ .component = "blockquote", .part = "source" });
    try t.expectEqualStrings("\u{2014} Zig 文档", src.node.text);
    const para = try h.get(.{ .component = "paragraph" });
    try t.expect(src.box.y > para.box.y);
}
