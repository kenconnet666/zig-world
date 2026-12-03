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
//! 单选（option）时选中底色是组里的滑块（indicator 部件，压在项下面），换选中项时位置和宽高 0.2 秒标准缓动滑过去
//!（同对面 useActiveIndicator）；滑块按上一帧按下的项的位置画，还没有位置时（第一帧）按下的项自己画底色。
//! 未做（记下）：放进 Toolbar 时把焦点交给工具栏、折行（wrap）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const button = @import("../base/button.zig");
const field_mod = @import("field.zig");
const toolbar = @import("../navigation/toolbar.zig");
const tween = @import("../motion/tween.zig");

pub const Part = enum {
    root,
    item,
    /// 单选时选中项下面滑动的块
    indicator,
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
        // 同按钮的 surface accent：浅品牌底、品牌色描边、圆角 sm；位置和宽高由组件写
        .indicator = .{
            .look = .{ .background = .accent_soft, .border = .{ .width = .xxs, .color = .accent_border }, .radius = .{ .all = .sm } },
            .input = .{ .passthrough = .on },
            .a11y = .{ .hidden = .on },
        },
    },
    .variants = .{
        // 方向键的范围由组件设（在工具栏里时不设，并入工具栏）
        .orientation = .{
            .horizontal = .{},
            .vertical = .{ .root = .{ .layout = .{ .direction = .column } } },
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
    /// 在工具栏里：方向键和 Tab 位置交给工具栏
    in_toolbar: bool,
    count: u32 = 0,
    slide: *Slide,
    /// 这一帧画了滑块：按下的单选项不再画底色
    sliding: bool,
    /// 这一帧按下的单选项（下一帧滑块按它的位置画）
    pressed_option: u64 = 0,

    /// 单选的一项：按下时 value == v；点了把 value 设成 v（可空且不 required 时再点弹起）。返回这一帧改了没有
    pub fn option(grp: *ToggleGroup, label: []const u8, value: anytype, v: anytype, o: Item) bool {
        const C = @typeInfo(@TypeOf(value)).pointer.child;
        const T = switch (@typeInfo(C)) {
            .optional => |op| op.child,
            else => C,
        };
        const cur: ?T = value.*;
        const pressed = if (cur) |c| std.meta.eql(c, @as(T, v)) else false;
        const r = grp.item(label, pressed, grp.sliding, o);
        if (pressed) grp.pressed_option = r.id;
        if (r.clicked and !grp.readonly) {
            // 滑块这一帧就记下新的一项（不等下一帧重建）
            if (!pressed) {
                value.* = v;
                grp.pressed_option = r.id;
                return true;
            }
            if (@typeInfo(C) == .optional and !grp.required) {
                value.* = null;
                grp.pressed_option = 0;
                return true;
            }
        }
        return false;
    }

    /// 开关的一项（多选）：点了切换 on；返回这一帧切换了没有
    pub fn toggle(grp: *ToggleGroup, label: []const u8, on: *bool, o: Item) bool {
        if (grp.item(label, on.*, false, o).clicked and !grp.readonly) {
            on.* = !on.*;
            return true;
        }
        return false;
    }

    /// 一项：按钮（按下是 accent 浅底加描边——有滑块时底色由滑块画，否则 ghost 中性色）；整组一个 Tab 位置
    fn item(grp: *ToggleGroup, label: []const u8, pressed: bool, slid: bool, o: Item) ui.Response {
        const g = grp.g;
        grp.count += 1;
        _ = g.core.key(@as(u64, grp.count));
        var p = grp.el.sub(.item, .{
            .variant = if (pressed and !slid) .surface else .ghost,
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
        return if (o.icon_only and o.icon != null) button.iconButton(g, label, o.icon.?, p) else g.button(label, p);
    }

    /// 整组一个 Tab 位置（漫游焦点）：焦点在组里就是焦点所在的项（方向键移到哪，Tab 出去再回来就在哪），
    /// 否则是第一个按下的项，都没有就是第一项；在工具栏里时交给工具栏统一管
    pub fn end(grp: ToggleGroup) void {
        if (!grp.in_toolbar) {
            const core = &grp.g.core;
            const nodes = core.nodes.items;
            const root = grp.el.index;
            var pressed: ?u64 = null;
            var i: usize = root + 1;
            while (i < nodes.len and nodes[i].depth > nodes[root].depth) : (i += 1) {
                if (nodes[i].props.a11y.checked == .yes) {
                    pressed = nodes[i].id;
                    break;
                }
            }
            _ = toolbar.rovingStops(core, root, pressed);
        }
        grp.slide.target = grp.pressed_option;
        grp.el.close();
    }
};

/// 滑块跨帧记的：上一帧按下的单选项、上一次画在哪一项上、位置和宽高的过渡
const Slide = struct {
    target: u64 = 0,
    shown: u64 = 0,
    box: [4]tween.State = @splat(.{}),
};

/// 在上一帧按下的单选项下面画滑块（相对组的位置、逻辑像素）；换了一项就缓过去，同一项（字体、宽度变了）直接对齐。
/// 返回画了没有
fn indicator(g: *Gui, el: ui.El(Self), s: *Slide) bool {
    if (s.target == 0) return false;
    const item = g.core.lastRect(s.target) orelse return false;
    const root = g.core.lastRect(el.id()) orelse return false;
    const sc = g.core.media.scale;
    const target = [4]f32{ (item[0] - root[0]) / sc, (item[1] - root[1]) / sc, item[2] / sc, item[3] / sc };
    const moved = s.shown != 0 and s.shown != s.target;
    s.shown = s.target;
    var box: [4]f32 = undefined;
    for (&s.box, target, &box) |*st, v, *out| {
        if (!moved and (!st.init or st.to != v)) st.* = .{ .from = v, .to = v, .init = true };
        out.* = @floatCast(tween.step(g, st, v, .{}));
    }
    _ = g.core.key(0x511DE);
    el.leafWith(.indicator, "", &.{ .raw = .{ .left_pct = 0, .top_pct = 0, .translate_px = .{ box[0], box[1] }, .width_px = box[2], .height_px = box[3] } });
    return true;
}

pub fn toggleGroup(g: *Gui, label: []const u8, o: Props) ToggleGroup {
    const m = g.resolve(@This(), o);
    const fs = field_mod.stateOf(g);
    const look = ui.lookOf(Look, m);
    const in_toolbar = g.core.inject(toolbar.InToolbar) != null;
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    el.patchRoot(&.{
        .a11y = .{ .label = label },
        .input = .{ .arrow_nav = if (in_toolbar) .unset else if (look.orientation == .vertical) .vertical else .horizontal },
    });
    const slide = g.state(Slide, el.id() ^ 0x511DE, .{});
    return .{
        .slide = slide,
        .sliding = indicator(g, el, slide),
        .in_toolbar = in_toolbar,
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
    var g = kit.testGui();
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

test "切换按钮组：单选的选中底色是滑块，压在按下的项下面；换一项时位置和宽度 0.2 秒缓过去" {
    const View = enum { list, board, grid };
    const D = struct {
        view: View = .list,
        fn build(g: *Gui, d: *@This()) void {
            var grp = g.toggleGroup("视图", .{ .required = true });
            defer grp.end();
            _ = grp.option("列表", &d.view, View.list, .{});
            _ = grp.option("看板视图", &d.view, View.board, .{});
            _ = grp.option("卡片", &d.view, View.grid, .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 200 });
    const t = std.testing;
    try h.frame();
    try h.frame();
    const list = try h.get(.{ .component = "button", .text = "列表" });
    var ind = try h.get(.{ .component = "toggle_group", .part = "indicator" });
    // 滑块盖住按下的项，按下的项自己不画底色；滑块在项前面（先画，压在下面）
    try t.expectApproxEqAbs(list.box.x, ind.box.x, 0.5);
    try t.expectApproxEqAbs(list.box.y, ind.box.y, 0.5);
    try t.expectApproxEqAbs(list.box.w, ind.box.w, 0.5);
    try t.expect(list.node.props.look.background != ui.Color.accent_soft);
    try t.expect(ind.index < list.index);
    try h.click(.{ .component = "button", .text = "看板视图" });
    try h.frame();
    const board = try h.get(.{ .component = "button", .text = "看板视图" });
    // 滑到一半：在两项之间、宽度也在两者之间
    try h.advance(0.1);
    ind = try h.get(.{ .component = "toggle_group", .part = "indicator" });
    try t.expect(ind.box.x > list.box.x + 1 and ind.box.x < board.box.x - 1);
    try t.expect(ind.box.w > list.box.w + 1 and ind.box.w < board.box.w - 1);
    try h.advance(0.2);
    ind = try h.get(.{ .component = "toggle_group", .part = "indicator" });
    try t.expectApproxEqAbs(board.box.x, ind.box.x, 0.5);
    try t.expectApproxEqAbs(board.box.w, ind.box.w, 0.5);
}
