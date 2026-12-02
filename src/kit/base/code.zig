//! 行内代码：命令、文件名、标识符；等宽字体、浅底，字号是周围文字的 0.9 倍。对照 vue-tsx-pro base/Code。
//! 在段落（Paragraph、prose）里是行内的：长了能折行，底色每行一段、圆角和左右内边距只在首尾；在弹性布局里是一个普通的块。
//! 多行代码用 CodeBlock。
//!
//!   g.code("zig build", .{});
//!
//! 和 vue-tsx-pro 的不同：等宽字体本来就不开连字（不用另关）；长内容按换行机会折（对面是 overflow-wrap: break-word，任意位置断）。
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
