//! 加载中的旋转指示：lucide 的 loader-circle 匀速转（0.8 秒一圈，减少动效时 1.6 秒，不停），默认跟随所在文字的大小和颜色。
//! 对照 vue-tsx-pro base/Spinner。表示"一个操作正在进行"（按钮家族、Alert、Tree 展开……）；内容还没来时的占位用 Skeleton。
//!
//!   ui.spinner(.{});                          装饰性：旁边已经有"加载中"之类的文字
//!   ui.spinner(.{ .label = "正在加载订单" }); 单独出现：读屏念出 label（role status）
const ui = @import("ui");
const Context = @import("../root.zig").Context;
const icon = @import("icon.zig");
const lucide = @import("lucide.zig");

pub const Part = enum {
    root,
    icon,
    pub const component = "spinner";
};

pub const Look = struct { size: icon.Size = .inherit };

pub const Own = struct {
    size: ?icon.Size = null,
    /// 读屏念的说明；给了是 role status，不给是装饰性的
    label: ?[]const u8 = null,
};

pub const docs = .{
    .size = "字号档位，不写时 1em、跟随所在文字",
    .label = "读屏念的说明；给了就是 role status，不给就是装饰性的（对读屏隐藏）",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label, .live } } };

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .row, .shrink = .off } },
        .icon = merged: {
            var d = icon.box;
            d.motion.spin = .on;
            break :merged d;
        },
    },
    .variants = .{ .size = ui.axisTable(Part, .root, "text", "size", icon.Size) },
};

const status: ui.KitDiv = .{ .a11y = .{ .role = .status, .live = .polite } };

pub fn spinner(u: *Context, o: Props) void {
    const m = u.resolve(@This(), o);
    const el = u.open(@This(), m.label orelse "", &m, u.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    if (m.label) |l| {
        var d = status;
        d.a11y.label = l;
        el.patchRoot(&d);
    }
    el.vectorLeaf(.icon, &lucide.loader_circle, null);
}
