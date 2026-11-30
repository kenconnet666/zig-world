//! 文字块：只有一个根部件的叶子组件。
//!
//!   _ = ui.text("资源加载完成", .{ .tone = .muted });
const ui = @import("../ui/root.zig");

pub const Part = enum {
    root,
    pub const component = "text";
};

pub const Tone = enum { normal, muted, accent, danger };
pub const Look = struct { tone: Tone = .normal, size: ui.TextSize = .md };

pub const Options = struct {
    tone: ?Tone = null,
    size: ?ui.TextSize = null,
    sx: ui.Sx = .{},

    pub const docs = .{
        .tone = "文字色调",
        .size = "字号档位",
        .sx = "改样式",
    };
};

pub const recipe: ui.Recipe(Part, Look) = .{
    .variants = .{
        .tone = .{
            .normal = .{ .root = .{ .base = .{ .foreground = .text } } },
            .muted = .{ .root = .{ .base = .{ .foreground = .text_muted } } },
            .accent = .{ .root = .{ .base = .{ .foreground = .accent_text } } },
            .danger = .{ .root = .{ .base = .{ .foreground = .danger_text } } },
        },
        .size = ui.axisTable(Part, .root, "text_size", ui.TextSize),
    },
};

pub fn text(u: *ui.Ui, s: []const u8, o: Options) ui.Response {
    const look = ui.resolveLook(Look, o, &.{u.themeDefaults(@This())});
    const el = u.open(Part, s, u.recipeParts(@TypeOf(recipe), &recipe, look), o.sx, .{});
    el.close();
    return el.response();
}
