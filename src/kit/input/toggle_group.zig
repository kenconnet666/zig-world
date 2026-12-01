//! 切换按钮组（分段控件）：单选像视图切换、对齐方式，多选像字形按钮（加粗、斜体）。对照 vue-tsx-pro input/choice/ToggleGroup。
//!
//!   var grp = g.toggleGroup("视图", .{});
//!   defer grp.end();
//!   _ = grp.option("列表", &app.view, .list, .{ .icon = &kit.lucide.list });     // 单选：值是任意类型
//!   _ = grp.option("看板", &app.view, .board, .{ .icon = &kit.lucide.columns_3 });
//!
//!   var fmt = g.toggleGroup("字形", .{});
//!   defer fmt.end();
//!   _ = fmt.toggle("加粗", &style.bold, .{ .icon = &kit.lucide.bold, .icon_only = true });   // 多选：每项各自开关
//!
//! 同对面：组是浅底（fill）、内边距和间距 xs、圆角 md、按内容宽；项是按钮，没按下是 ghost 中性色，按下是 accent 的浅底加描边、圆角 sm。
//! 整组一个 Tab 位置（按下的项，没有时第一项），方向键按排列方向在组里移动、到头绕回，不改选择；Enter / 空格按下或弹起。
//! 单选时再点已按下的项：值是可空类型且没写 required 时弹起（值变 null），否则保留（分段控件）。
//! 在 Field 里时沿用它的不可用、只读；只读时按下的照常显示、能聚焦，点了不切换。
//!
//! 和 vue-tsx-pro 的不同：一组里的项自己说是单选（option，绑一个值）还是开关（toggle，绑一个 bool），不用 selectionMode。
//! 未做（记下）：单选时选中底色滑过去的动画（现在直接画在按下的项上）、放进 Toolbar 时把焦点交给工具栏、折行（wrap）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const button = @import("../base/button.zig");
const field_mod = @import("field.zig");

pub const Part = enum {
    root,
    item,
    pub const component = "toggle_group";
};

pub const Orientation = enum { horizontal, vertical };
pub const Size = enum { inherit, xs, sm, md, lg, xl };
pub const Look = struct { orientation: Orientation = .horizontal, size: Size = .inherit };

pub const Own = struct {
    orientation: ?Orientation = null,
    size: ?Size = null,
    /// 单选必须有选中项：按下的项再点不弹起
    required: ?bool = null,
    disabled: ?bool = null,
    /// 只读：按下的照常显示、能聚焦，点了不切换
    readonly: ?bool = null,
};

pub const docs = .{
    .orientation = "方向：horizontal 横排（默认，左右键移动），vertical 竖排（上下键）",
    .size = "字号档位，按钮随之缩放",
    .required = "单选必须有选中项：按下的项再点不弹起（分段控件）",
    .disabled = "整组不可用",
    .readonly = "整组只读：按下的照常显示、能聚焦，点了不切换",
};

pub const managed = .{ .root = .{ .a11y = .{.role} } };
/// 每一项是 Button
pub const sub = .{ .item = button };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .direction = .row, .gap = .xs, .padding = .{ .all = .xs }, .align_self = .start },
            .look = .{ .background = .fill, .radius = .{ .all = .md } },
            .input = .{ .arrow_loop = .on },
            .a11y = .{ .role = .group },
        },
        .item = .{},
    },
    .variants = .{
        .orientation = .{
            .horizontal = .{ .root = .{ .input = .{ .arrow_nav = .horizontal } } },
            .vertical = .{ .root = .{ .layout = .{ .direction = .column }, .input = .{ .arrow_nav = .vertical } } },
        },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
    },
};

const Self = @This();

/// 一项的选项
pub const Item = struct {
    icon: ?*const ui.Vector = null,
    /// 只显示图标（方形按钮，名称只给读屏）
    icon_only: bool = false,
    disabled: bool = false,
};

/// 开着的组：`defer grp.end()`；项是它的方法
pub const ToggleGroup = struct {
    g: *Gui,
    el: ui.El(Self),
    required: bool,
    disabled: bool,
    readonly: bool,
    count: u32 = 0,

    /// 单选的一项：按下时 value == v；点了把 value 设成 v（可空且不 required 时再点弹起）。返回这一帧改了没有
    pub fn option(grp: *ToggleGroup, label: []const u8, value: anytype, v: anytype, o: Item) bool {
        const C = @typeInfo(@TypeOf(value)).pointer.child;
        const T = switch (@typeInfo(C)) {
            .optional => |op| op.child,
            else => C,
        };
        const cur: ?T = value.*;
        const pressed = if (cur) |c| std.meta.eql(c, @as(T, v)) else false;
        if (grp.item(label, pressed, o)) {
            if (!pressed) {
                value.* = v;
                return true;
            }
            if (@typeInfo(C) == .optional and !grp.required) {
                value.* = null;
                return true;
            }
        }
        return false;
    }

    /// 开关的一项（多选）：点了切换 on；返回这一帧切换了没有
    pub fn toggle(grp: *ToggleGroup, label: []const u8, on: *bool, o: Item) bool {
        if (grp.item(label, on.*, o)) {
            on.* = !on.*;
            return true;
        }
        return false;
    }

    /// 一项：按钮（按下是 accent 浅底加描边，否则 ghost 中性色）；整组一个 Tab 位置；返回这一帧点了没有（只读时总是 false）
    fn item(grp: *ToggleGroup, label: []const u8, pressed: bool, o: Item) bool {
        const g = grp.g;
        grp.count += 1;
        _ = g.core.key(@as(u64, grp.count));
        var p = grp.el.sub(.item, .{
            .variant = if (pressed) .surface else .ghost,
            .tone = if (pressed) .accent else .neutral,
            .radius = .sm,
            .icon = if (o.icon_only) null else o.icon,
            .disabled = grp.disabled or o.disabled,
        });
        p.a11y.checked = if (pressed) .yes else .no;
        // 只读、没按下的：不像能点（悬停也不出底色）
        if (grp.readonly and !pressed) {
            p.input.cursor = .default;
            p.states.hover.background = .transparent;
        }
        const r = if (o.icon_only and o.icon != null) button.iconButton(g, label, o.icon.?, p) else g.button(label, p);
        return r.clicked and !grp.readonly;
    }

    /// 整组一个 Tab 位置（漫游焦点）：焦点在组里就是焦点所在的项（方向键移到哪，Tab 出去再回来就在哪），
    /// 否则是第一个按下的项，都没有就是第一项；其余的不进 Tab 顺序
    pub fn end(grp: ToggleGroup) void {
        const core = &grp.g.core;
        const nodes = core.nodes.items;
        const root = grp.el.index;
        const focused = core.input.focused;
        var stop: ?usize = null;
        var pressed: ?usize = null;
        var first: ?usize = null;
        for (nodes[root + 1 ..], root + 1..) |n, i| {
            if (n.parent != root) continue;
            if (first == null) first = i;
            if (focused != 0 and n.id == focused) stop = i;
            if (pressed == null and n.props.a11y.checked == .yes) pressed = i;
        }
        const keep = stop orelse pressed orelse first;
        for (nodes[root + 1 ..], root + 1..) |*n, i| {
            if (n.parent != root or i == keep) continue;
            const d = core.arena().create(ui.Div) catch @panic("OOM");
            d.* = n.props.*;
            d.input.tab_stop = .skip;
            n.props = d;
        }
        grp.el.close();
    }
};

pub fn toggleGroup(g: *Gui, label: []const u8, o: Props) ToggleGroup {
    const m = g.resolve(@This(), o);
    const fs = field_mod.stateOf(g);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    return .{
        .g = g,
        .el = el,
        .required = m.required orelse fs.required,
        .disabled = m.disabled orelse fs.disabled,
        .readonly = m.readonly orelse fs.readonly,
    };
}

// ───────────── 测试 ─────────────

test "切换按钮组：单选点了切换、required 时再点不弹起、可空时弹起；多选各自开关；整组一个 Tab 位置、方向键移动不改选择" {
    const View = enum { list, board, grid };
    const D = struct {
        view: View = .board,
        period: ?u8 = 1,
        bold: bool = true,
        italic: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
            defer col.end();
            {
                var grp = g.toggleGroup("视图", .{ .required = true });
                defer grp.end();
                _ = grp.option("列表", &d.view, View.list, .{});
                _ = grp.option("看板", &d.view, View.board, .{});
                _ = grp.option("卡片", &d.view, View.grid, .{});
            }
            {
                var grp = g.toggleGroup("时间", .{});
                defer grp.end();
                _ = grp.option("日", &d.period, @as(u8, 0), .{});
                _ = grp.option("周", &d.period, @as(u8, 1), .{});
            }
            var fmt = g.toggleGroup("字形", .{});
            defer fmt.end();
            _ = fmt.toggle("加粗", &d.bold, .{ .icon = &kit.lucide.bold, .icon_only = true });
            _ = fmt.toggle("斜体", &d.italic, .{ .icon = &kit.lucide.italic, .icon_only = true });
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 300 });
    const t = std.testing;
    try h.frame();
    const board = try h.get(.{ .component = "button", .text = "看板" });
    try t.expectEqual(ui.Color.accent_soft, board.node.props.look.background);
    try t.expectEqual(ui.Tri.yes, board.node.props.a11y.checked);
    try h.click(.{ .component = "button", .text = "卡片" });
    try t.expectEqual(View.grid, d.view);
    // required：再点不弹起
    try h.click(.{ .component = "button", .text = "卡片" });
    try t.expectEqual(View.grid, d.view);
    // 可空、不 required：再点弹起
    try h.click(.{ .component = "button", .text = "周" });
    try t.expect(d.period == null);
    // 多选
    try h.click(.{ .component = "button", .text = "斜体" });
    try t.expect(d.italic and d.bold);
    // Tab：第一组只停在按下的“卡片”上；→ 绕回“列表”且不改选择
    try h.click(.{ .component = "button", .text = "卡片" });
    try h.press(.shift_tab);
    try h.press(.tab);
    try t.expectEqual((try h.get(.{ .component = "button", .text = "卡片" })).id(), h.input.focused);
    try h.press(.right);
    try t.expectEqual((try h.get(.{ .component = "button", .text = "列表" })).id(), h.input.focused);
    try t.expectEqual(View.grid, d.view);
    try h.press(.tab);
    // 下一个 Tab 位置是第二组（没有按下的项：第一项）
    try t.expectEqual((try h.get(.{ .component = "button", .text = "日" })).id(), h.input.focused);
}
