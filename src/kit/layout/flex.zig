//! 一维布局（弹性盒）。对照 vue-tsx-pro layout/Flex：不拆 Stack / Group，竖排写 direction = column。
//!
//!   const f = ui.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
//!   defer f.end();
//!
//! 和 vue-tsx-pro 的不同（写法）：方向、对齐、分布、换行、间距不另设参数，直接写在 `layout` 分组里——每个盒子本来就是弹性盒，
//! 参数和 Div 是同一套；默认值同 vue-tsx-pro（横排、交叉轴拉伸、主轴靠起点）。
//! 只留一个自己的参数 grow：占满剩余空间，并允许缩到比内容窄（最小宽高为 0，里面的列表、文字才能自己滚动 / 截断）。
//! 不做 inline（桌面界面里没有行内排版）、FlexList（读屏的列表角色用到时再加）。
const ui = @import("ui");
const Context = @import("../root.zig").Context;

pub const Part = enum {
    root,
    pub const component = "flex";
};

pub const Look = struct {};

pub const Own = struct {
    grow: ?bool = null,
};

pub const docs = .{
    .grow = "在父级的弹性布局里占满剩余空间，并允许缩到比内容窄（里面的文字才能截断、列表才能自己滚动）",
};

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{ .root = .{ .layout = .{ .direction = .row } } } };

/// grow：占满剩余、最小宽高为 0（同 vue-tsx-pro flexStyles.grow）
const grow: ui.KitDiv = .{ .layout = .{ .grow = .on, .min_width = .none, .min_height = .none } };

pub fn flex(u: *Context, o: Props) ui.Scope(@This()) {
    const m = u.resolve(@This(), o);
    const el = u.open(@This(), "", &m, u.recipeParts(@TypeOf(recipe), &recipe, .{}));
    if (m.grow orelse false) el.patchRoot(&grow);
    return el.scope();
}
