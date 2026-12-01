//! 文字块：只有一个根部件的叶子组件。
//!
//!   _ = ui.text("资源加载完成", .{ .tone = .muted });
const ui = @import("ui");
const Ui = @import("../root.zig").Ui;

pub const Part = enum {
    root,
    pub const component = "text";
};

pub const Tone = enum { normal, muted, accent, danger };
pub const Look = struct { tone: Tone = .normal, size: ui.TextSize = .md };

pub const Own = struct {
    tone: ?Tone = null,
    size: ?ui.TextSize = null,
};

pub const docs = .{
    .tone = "文字色调",
    .size = "字号档位",
};

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .variants = .{
        .tone = .{
            .normal = .{ .root = .{ .look = .{ .foreground = .text } } },
            .muted = .{ .root = .{ .look = .{ .foreground = .text_muted } } },
            .accent = .{ .root = .{ .look = .{ .foreground = .accent_text } } },
            .danger = .{ .root = .{ .look = .{ .foreground = .danger_text } } },
        },
        .size = ui.axisTable(Part, .root, "text", "size", ui.TextSize),
    },
};

pub fn text(u: *Ui, s: []const u8, o: Props) ui.Response {
    const m = u.resolve(@This(), o);
    const el = u.open(@This(), s, &m, u.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    el.close();
    return el.response();
}
