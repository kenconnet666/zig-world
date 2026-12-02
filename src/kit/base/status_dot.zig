//! 状态色点：比 Badge 轻的小圆点，标出未读、新到、退回、图例。对照 vue-tsx-pro base/StatusDot。
//!
//!   g.statusDot(.{ .tone = .success });                 装饰：旁边的文字已经说了是什么
//!   g.statusDot(.{ .tone = .danger, .label = "未读" });  点本身就是信息：读屏念 label
//!   g.statusDot(.{ .color = 0x8e4ec6ff, .size = .md });  任意颜色（图表的系列色、图例）
//!
//! 色调与 Badge 同名（neutral 是次要文字色），默认 accent；大小 sm 0.5rem（默认）、md 0.625rem。
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;

pub const Part = enum {
    root,
    pub const component = "status_dot";
};

pub const Tone = enum {
    neutral,
    accent,
    info,
    success,
    warning,
    danger,

    /// 状态图例与色点使用相同的填充色。
    pub fn fill(tone: Tone) ui.Color {
        return switch (tone) {
            .neutral => .text_muted,
            inline else => |v| @field(ui.Color, @tagName(v)),
        };
    }
};
pub const Size = enum { sm, md };
pub const Look = struct { tone: Tone = .accent, size: Size = .sm };

pub const Own = struct {
    tone: ?Tone = null,
    size: ?Size = null,
    /// 任意颜色（RGBA）；写了时不看 tone
    color: ?u32 = null,
    /// 读屏念的含义；不写时色点只是装饰
    label: ?[]const u8 = null,
};

pub const docs = .{
    .tone = "色调，与 Badge 同名（neutral 是次要文字色），默认 accent",
    .size = "大小：sm 0.5rem（默认）、md 0.625rem",
    .color = "任意颜色（RGBA）；写了时不看 tone",
    .label = "读屏念的含义；不写时色点只是装饰（对读屏隐藏）",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label, .hidden } } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{ .root = .{ .layout = .{ .shrink = .off }, .look = .{ .radius = .{ .all = .full } }, .a11y = .{ .hidden = .on } } },
    .variants = .{
        .tone = .{
            .neutral = .{ .root = .{ .look = .{ .background = Tone.neutral.fill() } } },
            .accent = .{ .root = .{ .look = .{ .background = Tone.accent.fill() } } },
            .info = .{ .root = .{ .look = .{ .background = Tone.info.fill() } } },
            .success = .{ .root = .{ .look = .{ .background = Tone.success.fill() } } },
            .warning = .{ .root = .{ .look = .{ .background = Tone.warning.fill() } } },
            .danger = .{ .root = .{ .look = .{ .background = Tone.danger.fill() } } },
        },
        .size = .{
            .sm = .{ .root = .{ .raw = .{ .width_px = 8, .height_px = 8 } } },
            .md = .{ .root = .{ .raw = .{ .width_px = 10, .height_px = 10 } } },
        },
    },
};

pub fn statusDot(g: *Gui, o: Props) void {
    const m = g.resolve(@This(), o);
    // label 只给读屏（写在 a11y 上）：不能当节点的文字，叶子的文字会画出来
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    if (m.color) |c| el.patchRoot(&.{ .raw = .{ .background_rgba = c } });
    if (m.label) |l| el.patchRoot(&.{ .a11y = .{ .hidden = .off, .role = .image, .label = l } });
}
