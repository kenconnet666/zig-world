//! 组件登记表：主题的结构（ui/meta.zig 的 ThemeOf）和 Ui 上的方法都从这里来。新组件在这里加一行。
pub const button = @import("button.zig");
pub const button_group = @import("button_group.zig");
pub const card = @import("card.zig");
pub const text_field = @import("text_field.zig");
pub const collapsible = @import("collapsible.zig");
pub const virtual_list = @import("virtual_list.zig");
pub const data_table = @import("data_table.zig");
pub const property_grid = @import("property_grid.zig");
pub const text = @import("text.zig");

/// 能在主题里定制的组件：有配方的都要登记，漏了编译不过（内核按组件名取主题定制）
pub const components = .{ button, button_group, card, text_field, collapsible, text, virtual_list, data_table, property_grid };

/// 组件库自己的界面文字
pub const Msg = enum { clear, loading, expand, collapse, empty, sort_ascending, sort_descending };

pub const zh_cn: @import("../ui/root.zig").KitLang = .init(.{
    .clear = "清除",
    .loading = "加载中",
    .expand = "展开",
    .collapse = "收起",
    .empty = "暂无数据",
    .sort_ascending = "升序",
    .sort_descending = "降序",
});

pub const en_us: @import("../ui/root.zig").KitLang = .init(.{
    .clear = "Clear",
    .loading = "Loading",
    .expand = "Expand",
    .collapse = "Collapse",
    .empty = "No data",
    .sort_ascending = "Ascending",
    .sort_descending = "Descending",
});
