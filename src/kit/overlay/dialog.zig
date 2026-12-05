//! 模态对话框：居中显示，下面一层遮罩，外面的界面不能点、Tab 只在对话框里循环。对照 vue-tsx-pro overlay/Dialog、ModalCore、AlertDialog。
//!
//!   if (g.dialog("编辑资料", &app.editing, .{ .description = "改完点保存", .confirm = true, .confirm_text = "保存" })) |d| {
//!       defer d.end();
//!       ...正文...
//!       if (d.confirmed) save();                 // 点了确认（随后自动关闭）
//!   }
//!   if (g.alertDialog("删除这个项目？", &app.deleting, .{ .description = "删除后无法恢复。", .tone = .danger, .confirm_text = "删除" })) |d| {
//!       defer d.end();
//!       if (d.confirmed) remove();
//!   }
//!
//! 行为同对面：打开时焦点移到第一个可聚焦的元素（同原生 dialog，一般是右上角的关闭按钮；AlertDialog 落在“取消”上，
//! 误按 Enter 不会执行破坏性操作），关闭后焦点回到打开它的元素；Esc、点遮罩、关闭按钮、取消都关闭（dismissible = false 时点遮罩不关）；
//! pending（确认要等接口）时确认按钮加载中、关不掉。AlertDialog 是 role alertdialog，没有关闭按钮，点遮罩不关。
//! 外观：浮起的表面、1px 描边、阴影、圆角 xl，宽度按档位（xs 30rem 默认～xl 80rem），进场从 96% 放大淡入（200 ms），
//! 关闭后缩回、淡出 120 ms（exit 缓动，遮罩一起淡出；这期间不能交互、也不再挡住背后；减少动效时直接消失）；
//! 标题行上 / 左右内边距 xl，正文上下 lg 左右 xl，页脚靠结束边、下 / 左右 xl。
//!
//! 和 vue-tsx-pro 的不同：作用域写法，页脚用 `d.footer()` 开（确认 / 取消两个按钮在 end 里放在它后面）；确认的结果是这一帧的 `confirmed`，
//! 不是回调（异步提交时调用方自己设 pending、成功后关）。
//! 高度最多到视口减 2em，内容长时只滚正文（标题、页脚固定）。
//! draggable：按住标题栏把对话框挪开（看被挡住的内容），不超出窗口，每次打开回到正中；标题栏上的关闭按钮照常点（同对面）。
//! 命令式的确认（useConfirm）是 overlay/confirmer.zig 的 Confirmer。
//! 未做（记下）：阴影 xl 档（现在用 lg）、命令式的 useDialog、窄窗口时不超出视口（100vw - 2em）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const button_mod = @import("../base/button.zig");

pub const Part = enum {
    root,
    header,
    title,
    close,
    description,
    body,
    footer,
    cancel,
    confirm,
    pub const component = "dialog";
};

pub const Size = enum { xs, sm, md, lg, xl };
pub const Tone = enum { neutral, accent, info, success, warning, danger };
pub const Look = struct { size: Size = .xs };

pub const Own = struct {
    size: ?Size = null,
    /// 标题下的说明（读屏打开时一并念出）
    description: ?[]const u8 = null,
    /// 标题行右侧的关闭按钮，默认 true（AlertDialog 没有）
    closable: ?bool = null,
    /// 点遮罩关闭，默认 true（AlertDialog 是 false；Esc 仍可关闭）
    dismissible: ?bool = null,
    /// 页脚放“取消 / 确认”两个按钮（AlertDialog 总有）
    confirm: ?bool = null,
    /// 确认按钮的文字，默认“确定”
    confirm_text: ?[]const u8 = null,
    /// 取消按钮的文字，默认“取消”
    cancel_text: ?[]const u8 = null,
    /// 确认按钮的色调，默认 accent；删除、驳回这类破坏性操作用 danger
    tone: ?Tone = null,
    /// 确认要等接口：确认按钮加载中，取消、Esc、遮罩、关闭按钮暂不可用
    pending: ?bool = null,
    /// 关闭前问调用方（同对面 beforeClose）：Esc、点遮罩、关闭按钮、取消不直接关，这一帧的 `close_requested` 给出原因，
    /// 调用方同意就 `d.close()`（有没保存的改动时先弹确认）；确认按钮不问
    ask_before_close: ?bool = null,
    /// 可以拖动：按住标题栏把对话框挪开，不超出窗口；每次打开回到正中
    draggable: ?bool = null,
};

/// 用户要关闭的方式（同对面 OpenChangeReasons 里模态用到的几种）
pub const CloseReason = enum { escape, outside, close_button, cancel };

pub const docs = .{
    .size = "宽度档位：xs 30rem（默认）、sm 40rem、md 48rem、lg 64rem、xl 80rem",
    .description = "标题下的说明",
    .closable = "标题行右侧的关闭按钮，默认 true",
    .dismissible = "点遮罩关闭，默认 true；需要用户明确选择时设为 false（Esc 仍可关闭）",
    .confirm = "页脚放“取消 / 确认”两个按钮；点确认这一帧 confirmed 为真，随后关闭",
    .confirm_text = "确认按钮的文字，默认“确定”",
    .cancel_text = "取消按钮的文字，默认“取消”",
    .tone = "确认按钮的色调，默认 accent；破坏性操作用 danger",
    .pending = "确认要等接口：确认按钮加载中，这期间关不掉",
    .ask_before_close = "关闭前问调用方：Esc、点遮罩、关闭按钮、取消只在 close_requested 里给出原因，调用方同意就 close()（未保存的改动先确认）",
    .draggable = "可以拖动：按住标题栏把对话框挪开（看被挡住的内容），不超出窗口；每次打开回到正中",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label } } };
/// 关闭、取消、确认是 Button 组件（`.parts.confirm` 的类型就是 button.Props）
pub const sub = .{ .close = button_mod, .cancel = button_mod, .confirm = button_mod };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .layer = .overlay, .placement = .center, .direction = .column, .width = .fill },
            .look = .{ .background = .surface_raised, .foreground = .text, .radius = .{ .all = .xl }, .shadow = .lg, .border = .{ .width = .xxs, .color = .border } },
            // 文字属性全设一遍：对话框可能开在不折行的地方（标题栏的小部件里），不能继承那里的 wrap = off
            .text = .{ .line_height = .normal, .weight = .regular, .family = .ui, .@"align" = .start, .wrap = .on },
            .input = .{ .scope = .modal },
            .a11y = .{ .role = .dialog },
            .motion = .{ .enter = .scale, .duration = .normal, .easing = .enter },
        },
        .header = .{ .layout = .{ .direction = .row, .align_items = .start, .gap = .md, .padding = .{ .top = .xl, .x = .xl } } },
        .title = .{ .layout = .{ .grow = .on, .min_width = .none }, .text = .{ .size = .lg, .weight = .semibold, .line_height = .tight }, .a11y = .{ .role = .heading, .level = .h2 } },
        // 关闭按钮上下各收 xs、结束边收 sm（同对面 ModalCore 的负外边距）：不把标题行撑高、图标对齐内容的结束边
        .close = .{ .layout = .{ .shrink = .off }, .raw = .{ .margin_px = .{ -3.5, -7, -3.5, 0 } } },
        .description = .{ .layout = .{ .margin = .{ .top = .xs }, .padding = .{ .x = .xl } }, .look = .{ .foreground = .text_muted } },
        // 内容长时只滚正文，标题和页脚固定（同对面 ModalCore 的 Body 是 ScrollArea）
        .body = .{ .layout = .{ .direction = .column, .grow = .on, .min_height = .none, .padding = .{ .y = .lg, .x = .xl }, .overflow = .scroll_y } },
        .footer = .{ .layout = .{ .direction = .row, .justify = .end, .gap = .sm, .wrap = .on, .padding = .{ .bottom = .xl, .x = .xl } } },
    },
    .variants = .{ .size = .{
        .xs = .{ .root = .{ .layout = .{ .max_width = .page_xs } } },
        .sm = .{ .root = .{ .layout = .{ .max_width = .page_sm } } },
        .md = .{ .root = .{ .layout = .{ .max_width = .page_md } } },
        .lg = .{ .root = .{ .layout = .{ .max_width = .page_lg } } },
        .xl = .{ .root = .{ .layout = .{ .max_width = .page_xl } } },
    } },
};

const Self = @This();

/// 跨帧的状态：打开它之前焦点在哪（关闭后还回去）、上一帧的取消 / 确认按钮的 id、是不是开着
/// 拖动（draggable）时还记着：上一帧的标题栏和根的 id、现在的位移、按下时的位移和能挪的范围（逻辑像素，x0 x1 y0 y1）
const State = struct {
    open: bool = false,
    return_to: u64 = 0,
    cancel: u64 = 0,
    confirm: u64 = 0,
    closing: ?f64 = null,
    header: u64 = 0,
    root: u64 = 0,
    offset: [2]f32 = .{ 0, 0 },
    drag_from: ?[2]f32 = null,
    drag_range: [4]f32 = .{ 0, 0, 0, 0 },
};

/// 离场时长（秒）：同对面离场用 exit 缓动和更短的 sm 时长
const leave_s: f32 = 0.12;

/// 打开着的对话框：正文写在作用域里，`defer d.end()`
pub const Dialog = Modal(Self);

/// 模态面板的内核（Dialog、AlertDialog、Drawer 共用，同 vue-tsx-pro ModalCore）：C 是组件，部件同本文件的 Part、
/// 参数里有本文件 Own 的那些字段；各自只给外观（居中或贴边）
pub fn Modal(comptime C: type) type {
    return struct {
        g: *Gui,
        el: ui.El(C),
        m: C.Props,
        s: *State,
        open: *bool,
        alert: bool,
        /// 这一帧点了确认（随后关闭）
        confirmed: bool,
        /// 已经关了、正在离场（照常画内容，但不能交互）
        leaving: bool = false,
        /// ask_before_close 时这一帧用户要关闭（没关）：调用方同意就 `close()`
        close_requested: ?CloseReason = null,
        /// 现在开着的段（正文 / 页脚）
        section: ?ui.El(C),

        const M = @This();

        /// 开页脚（靠结束边排列）；确认 / 取消按钮在 end 里放在页脚最后
        pub fn footer(d: *M) void {
            if (d.section) |sec| sec.close();
            _ = d.g.core.key(0xF007);
            d.section = d.el.child(.footer, "");
        }

        /// 从里面关掉（“保存”按钮成功后）
        pub fn close(d: M) void {
            d.open.* = false;
        }

        pub fn end(d: M) void {
            d.finish();
            d.el.close();
        }

        /// 收尾（关掉正文 / 页脚、放确认 / 取消按钮），根还开着：组件在根里再放自己的东西（抽屉的拖动手柄）后关根
        pub fn finish(d: M) void {
            const g = d.g;
            const pending = d.m.pending orelse false;
            const with_buttons = d.alert or (d.m.confirm orelse false);
            var footer_el = d.section;
            if (with_buttons) {
                if (footer_el == null or !std.mem.eql(u8, footer_el.?.node().part, "footer")) {
                    if (footer_el) |sec| sec.close();
                    _ = g.core.key(0xF007);
                    footer_el = d.el.child(.footer, "");
                }
                _ = g.core.key(0xCA2C);
                d.s.cancel = g.button(d.m.cancel_text orelse g.t(.cancel), d.el.sub(.cancel, .{ .variant = .soft, .tone = .neutral, .disabled = pending })).id;
                const tone: kit.button.Tone = switch (d.m.tone orelse .accent) {
                    inline else => |t| @field(kit.button.Tone, @tagName(t)),
                };
                _ = g.core.key(0xC0F1);
                d.s.confirm = g.button(d.m.confirm_text orelse g.t(.confirm), d.el.sub(.confirm, .{ .tone = tone, .loading = pending })).id;
                // AlertDialog 刚打开：焦点落在“取消”上（误按 Enter 不会执行破坏性操作）
                if (d.alert and !d.s.open and !d.leaving) g.core.requestFocus(d.s.cancel);
            }
            if (footer_el) |sec| sec.close();
            // 这一帧开着（这一帧里关掉的，下一帧才知道刚关上、把焦点还回去）
            if (!d.leaving) d.s.open = true;
        }
    };
}

fn openDialog(g: *Gui, title: []const u8, open: *bool, o: Props, alert: bool) ?Dialog {
    var m = g.resolve(@This(), o);
    // 高度上限：视口高减 2em（四周各留 1em，同对面 calc(100dvh - 2em)；正文字号 14），超出的滚正文
    const md = g.core.media;
    if (m.raw.max_height_px == null and std.math.isFinite(md.viewport_px[1])) m.raw.max_height_px = @max(0, md.viewport_px[1] / md.scale - 2 * 14);
    if (alert) {
        m.closable = false;
        if (m.dismissible == null) m.dismissible = false;
    }
    return openModal(Self, g, title, open, m, ui.lookOf(Look, m), alert);
}

/// 打开模态面板（m 是已经合并好的参数，look 是 C 的档位）；关着时返回 null（刚关上的那一帧把焦点还回去）
pub fn openModal(comptime C: type, g: *Gui, title: []const u8, open: *bool, m_in: C.Props, look: C.Look, alert: bool) ?Modal(C) {
    var m = m_in;
    const s = g.state(State, std.hash.Wyhash.hash(0x0D1A_1061, title) ^ @intFromPtr(open), .{});
    const in = g.input();
    const pending = m.pending orelse false;
    // 离场：关上后再画 120 ms，进场效果反着放（对话框缩回、抽屉滑出、遮罩淡出），不能交互；减少动效时直接消失
    var leave: ?f32 = null;
    if (!open.*) {
        if (s.open) {
            // 刚关上：焦点回到打开它的元素
            if (s.return_to != 0) g.core.requestFocus(s.return_to);
            s.open = false;
            s.closing = if (g.core.reduced_motion) null else in.time;
        }
        const since = s.closing orelse return null;
        const k: f32 = @floatCast((in.time - since) / leave_s);
        if (k >= 1) {
            s.closing = null;
            return null;
        }
        g.core.wakeAt(since + leave_s);
        leave = ui.ease(.exit, k);
    } else s.closing = null;
    const just_opened = !s.open and leave == null;
    if (just_opened) s.return_to = in.focused;
    if (leave) |l| {
        const el = g.open(C, title, &m, g.recipeParts(@TypeOf(C.recipe), &C.recipe, look));
        el.patchRoot(&.{ .a11y = .{ .role = if (alert) .alertdialog else .dialog, .label = title }, .input = .{ .inert = .on }, .raw = .{ .leave = l } });
        // 后面建的孩子按父节点的 flags 继承“不能交互”（建根时还没有 inert）
        el.node().flags.inert = true;
        if (s.offset[0] != 0 or s.offset[1] != 0) el.patchRoot(&.{ .raw = .{ .translate_px = s.offset } });
        _ = buildHeader(C, g, el, title, m, true, false);
        _ = g.core.key(0xB0D1);
        return .{ .g = g, .el = el, .m = m, .s = s, .open = open, .alert = alert, .confirmed = false, .leaving = true, .section = el.child(.body, "") };
    }
    // 用户要关闭：等确认时不关；ask_before_close 时只记下原因，由调用方定（同对面 requestClose）
    var requested: ?CloseReason = null;
    const ask = m.ask_before_close orelse false;
    // 上一帧的按钮：确认、取消
    const confirmed = !pending and s.confirm != 0 and in.clicked == s.confirm;
    if (!pending and s.cancel != 0 and in.clicked == s.cancel) requested = .cancel;
    if (confirmed) open.* = false;

    // 拖动：按住上一帧的标题栏移动；按下时算好还能往四边挪多少（拖到哪都不超出窗口）；每次打开回到正中
    const draggable = @hasField(C.Props, "draggable") and (if (@hasField(C.Props, "draggable")) m.draggable orelse false else false);
    if (just_opened) s.offset = .{ 0, 0 };
    if (draggable) dragStep(g, s);
    const el = g.open(C, title, &m, g.recipeParts(@TypeOf(C.recipe), &C.recipe, look));
    el.patchRoot(&.{ .a11y = .{ .role = if (alert) .alertdialog else .dialog, .label = title } });
    if (s.offset[0] != 0 or s.offset[1] != 0) el.patchRoot(&.{ .raw = .{ .translate_px = s.offset } });
    const id = el.id();
    s.root = id;
    if (just_opened and !alert) g.core.focusFirstIn(id);
    // Esc、点遮罩（dismissible）关闭；等确认时关不掉
    if (g.core.takeEscape(id) and !pending) requested = .escape;
    // 按在更高一层上（顶层的通知）不算点在外面（同对面把通知移进模态）
    if ((m.dismissible orelse true) and !pending and !just_opened and g.core.pressedOutside(&.{id}) and !g.core.pressedAbove(.overlay)) requested = .outside;
    const head = buildHeader(C, g, el, title, m, pending, draggable);
    s.header = head.header;
    if (head.clicked) requested = .close_button;
    if (requested != null and !ask) open.* = false;
    _ = g.core.key(0xB0D1);
    const body = el.child(.body, "");
    return .{ .g = g, .el = el, .m = m, .s = s, .open = open, .alert = alert, .confirmed = confirmed, .close_requested = if (ask) requested else null, .section = body };
}

/// 标题行（标题、关闭按钮）和说明；disabled 时关闭按钮不可用（等确认、离场中）；draggable 时标题栏是把手（移动指针、按下不抢焦点）。
/// 返回这一帧点了关闭按钮没有、标题栏的 id
fn buildHeader(comptime C: type, g: *Gui, el: ui.El(C), title: []const u8, m: C.Props, disabled: bool, draggable: bool) struct { clicked: bool, header: u64 } {
    var clicked = false;
    var header: u64 = 0;
    {
        const h = el.childWith(.header, "", if (draggable) &.{ .input = .{ .cursor = .move, .focus_on_press = .off } } else null);
        defer h.close();
        header = h.id();
        h.leaf(.title, title);
        if (m.closable orelse true) clicked = g.closeButton(el.sub(.close, .{ .disabled = disabled })).clicked;
    }
    if (m.description) |desc| el.leaf(.description, desc);
    return .{ .clicked = clicked, .header = header };
}

/// 拖动一帧：按着标题栏时按指针移了多少挪（夹在按下时算好的范围里），松开就停
fn dragStep(g: *Gui, s: *State) void {
    const core = &g.core;
    const in = core.input;
    if (s.header == 0 or in.pressed != s.header) {
        s.drag_from = null;
        return;
    }
    const k = core.media.scale;
    if (s.drag_from == null) {
        s.drag_from = s.offset;
        const rect = core.lastRect(s.root) orelse return;
        const vw = core.media.viewport_px[0];
        const vh = core.media.viewport_px[1];
        s.drag_range = .{
            s.offset[0] - rect[0] / k,
            s.offset[0] + (vw - rect[0] - rect[2]) / k,
            s.offset[1] - rect[1] / k,
            s.offset[1] + (vh - rect[1] - rect[3]) / k,
        };
    }
    const from = s.drag_from.?;
    const r = s.drag_range;
    s.offset = .{
        std.math.clamp(from[0] + (in.pointer[0] - in.press_point[0]) / k, @min(r[0], r[1]), @max(r[0], r[1])),
        std.math.clamp(from[1] + (in.pointer[1] - in.press_point[1]) / k, @min(r[2], r[3]), @max(r[2], r[3])),
    };
}

pub fn dialog(g: *Gui, title: []const u8, open: *bool, o: Props) ?Dialog {
    return openDialog(g, title, open, o, false);
}

/// 确认对话框（role alertdialog）：确认 / 取消两个按钮，焦点先落在取消上，没有关闭按钮，点遮罩不关
pub fn alertDialog(g: *Gui, title: []const u8, open: *bool, o: Props) ?Dialog {
    return openDialog(g, title, open, o, true);
}

// ───────────── 测试 ─────────────

test "确认对话框：长说明在对话框里折行，不超出右边" {
    const D = struct {
        open: bool = true,
        fn build(g: *Gui, d: *@This()) void {
            // 开在不折行的地方（同 IDE 标题栏里的小部件）
            const bar = g.flex(.{ .text = .{ .wrap = .off } });
            defer bar.end();
            if (g.alertDialog("与父提交合并", &d.open, .{ .description = "把 2194915f 压缩进它的父提交 8771b986，合起来的提交用下面的消息。工作区的改动先收起、做完放回。这个提交已经推送，改了以后要强推。" })) |dlg| dlg.end();
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 1280, .height = 800 });
    try h.frame();
    try h.advance(0.3);
    const root = try h.get(.{ .component = "dialog", .part = "root" });
    const desc = try h.get(.{ .component = "dialog", .part = "description" });
    try t.expect(desc.box.x + desc.box.w <= root.box.x + root.box.w + 0.5);
    try t.expect(desc.box.h > 30); // 折成了两行以上
}

test "对话框拖动：按住标题栏挪开、不超出窗口；标题栏是移动指针；重新打开回到正中" {
    const D = struct {
        open: bool = true,
        fn build(g: *Gui, d: *@This()) void {
            if (g.dialog("编辑资料", &d.open, .{ .draggable = true })) |dlg| {
                defer dlg.end();
                _ = g.text("正文", .{});
            }
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 900, .height = 700 });
    try h.frame();
    try h.advance(0.3);
    const root = try h.get(.{ .component = "dialog", .part = "root" });
    const head = try h.get(.{ .component = "dialog", .part = "header" });
    try t.expectEqual(ui.Cursor.move, head.node.props.input.cursor);
    // 按住标题栏往右下挪 100、50
    h.pointer.x = head.box.x + 40;
    h.pointer.y = head.box.y + head.box.h / 2;
    h.pointer.down = true;
    try h.frame();
    h.pointer.x += 100;
    h.pointer.y += 50;
    try h.frame();
    try h.frame();
    const moved = try h.get(.{ .component = "dialog", .part = "root" });
    try t.expectApproxEqAbs(root.box.x + 100, moved.box.x, 1);
    try t.expectApproxEqAbs(root.box.y + 50, moved.box.y, 1);
    // 再往右拖很远：右边停在窗口边上
    h.pointer.x += 2000;
    try h.frame();
    try h.frame();
    const clamped = try h.get(.{ .component = "dialog", .part = "root" });
    try t.expectApproxEqAbs(@as(f32, 900), clamped.box.x + clamped.box.w, 1);
    h.pointer.down = false;
    try h.frame();
    // 关掉再打开：回到正中
    d.open = false;
    try h.advance(0.3);
    d.open = true;
    try h.advance(0.3);
    try t.expectApproxEqAbs(root.box.x, (try h.get(.{ .component = "dialog", .part = "root" })).box.x, 1);
}

const Demo = struct {
    open: bool = false,
    deleting: bool = false,
    saved: u32 = 0,
    removed: u32 = 0,

    fn build(g: *Gui, d: *Demo) void {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
        defer col.end();
        if (g.button("编辑", .{}).clicked) d.open = true;
        if (g.button("删除", .{}).clicked) d.deleting = true;
        _ = g.button("背后的按钮", .{});
        if (g.dialog("编辑资料", &d.open, .{ .description = "改完点保存", .confirm = true, .confirm_text = "保存" })) |dlg| {
            defer dlg.end();
            _ = g.text("正文", .{});
            if (dlg.confirmed) d.saved += 1;
        }
        if (g.alertDialog("删除这个项目？", &d.deleting, .{ .tone = .danger, .confirm_text = "删除" })) |dlg| {
            defer dlg.end();
            if (dlg.confirmed) d.removed += 1;
        }
    }
};

fn harness(g: *Gui, d: *Demo) ui.Harness(Gui, *Demo) {
    return .init(g, d, Demo.build, .{ .width = 800, .height = 600 });
}

test "对话框：居中、模态（背后点不到、Tab 只在里面循环）、打开时焦点到关闭按钮；确认执行并关闭、焦点回到触发器" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = harness(&g, &d);
    try h.frame();
    try h.click(.{ .component = "button", .text = "编辑" });
    try h.frame();
    const root = try h.get(.{ .component = "dialog", .part = "root" });
    try std.testing.expectEqual(ui.Role.dialog, root.node.props.a11y.role);
    try std.testing.expectApproxEqAbs(@as(f32, 400), root.box.x + root.box.w / 2, 1);
    try std.testing.expectApproxEqAbs(@as(f32, 300), root.box.y + root.box.h / 2, 1);
    // 焦点在关闭按钮上（第一个可聚焦的）
    try std.testing.expectEqual((try h.get(.{ .component = "button", .text = "关闭" })).id(), h.input.focused);
    // Tab 循环：关闭 → 取消 → 保存 → 关闭（背后的按钮不在里面）
    try h.press(.tab);
    try h.press(.tab);
    try h.press(.tab);
    try std.testing.expectEqual((try h.get(.{ .component = "button", .text = "关闭" })).id(), h.input.focused);
    // 背后的按钮点不到
    try h.click(.{ .component = "button", .text = "背后的按钮" });
    try std.testing.expect(!d.open); // 点遮罩关闭
    try h.click(.{ .component = "button", .text = "编辑" });
    try h.frame();
    try h.click(.{ .component = "button", .text = "保存" });
    try std.testing.expectEqual(@as(u32, 1), d.saved);
    try std.testing.expect(!d.open);
    try h.frame();
    try h.frame();
    try std.testing.expectEqual((try h.get(.{ .component = "button", .text = "编辑" })).id(), h.input.focused);
}

test "对话框离场：关了以后再画 120 ms（缩回、淡出、不能交互、不再模态：背后马上能点），之后没有了；减少动效时直接没有" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = harness(&g, &d);
    try h.frame();
    try h.click(.{ .component = "button", .text = "编辑" });
    try h.frame();
    try h.press(.escape);
    try h.frame();
    try h.advance(0.05);
    const leaving = try h.get(.{ .component = "dialog", .part = "root" });
    try std.testing.expect(leaving.node.props.raw.leave.? > 0);
    try std.testing.expect(leaving.node.flags.inert);
    try std.testing.expect((try h.get(.{ .component = "button", .text = "保存" })).node.flags.inert);
    try std.testing.expect(h.arranged.?.modal == null);
    try h.click(.{ .component = "button", .text = "删除" });
    try std.testing.expect(d.deleting);
    try h.advance(0.2);
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "dialog", .part = "root", .text = "编辑资料" }));

    var g2 = kit.testGui();
    defer g2.deinit();
    var d2: Demo = .{};
    var h2 = ui.Harness(Gui, *Demo).init(&g2, &d2, Demo.build, .{ .width = 800, .height = 600, .reduced_motion = true });
    try h2.frame();
    try h2.click(.{ .component = "button", .text = "编辑" });
    try h2.frame();
    try h2.press(.escape);
    try h2.frame();
    try std.testing.expectEqual(@as(usize, 0), h2.count(.{ .component = "dialog", .part = "root" }));
}

test "对话框：内容长时高度到视口减 2em 为止，只滚正文、标题和页脚留在里面" {
    const D = struct {
        open: bool = true,
        fn build(g: *Gui, d: *@This()) void {
            if (g.dialog("条款", &d.open, .{ .confirm = true })) |dlg| {
                defer dlg.end();
                for (0..60) |i| {
                    _ = g.key(i);
                    _ = g.text("第几条条款的内容", .{});
                }
            }
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 800, .height = 500 });
    try h.frame();
    try h.frame();
    const root = try h.get(.{ .component = "dialog", .part = "root" });
    try t.expectApproxEqAbs(@as(f32, 500 - 28), root.box.h, 1);
    const body = try h.get(.{ .component = "dialog", .part = "body" });
    try t.expect(body.node.props.layout.overflow == .scroll_y);
    const confirm = try h.get(.{ .component = "button", .part = "root", .text = "确定" });
    try t.expect(confirm.box.y + confirm.box.h <= root.box.y + root.box.h);
}

test "对话框 ask_before_close：Esc、点遮罩、关闭按钮、取消不直接关，close_requested 给出原因；调用方 close() 才关；确认不问" {
    const D = struct {
        open: bool = true,
        allow: bool = false,
        last: ?CloseReason = null,
        fn build(g: *Gui, d: *@This()) void {
            if (g.dialog("编辑", &d.open, .{ .confirm = true, .ask_before_close = true })) |dlg| {
                defer dlg.end();
                if (dlg.close_requested) |r| {
                    d.last = r;
                    if (d.allow) dlg.close();
                }
            }
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 800, .height = 600 });
    try h.frame();
    try h.frame();
    try h.press(.escape);
    try t.expectEqual(CloseReason.escape, d.last.?);
    try t.expect(d.open);
    try h.click(.{ .component = "button", .part = "root", .text = "关闭" });
    try t.expectEqual(CloseReason.close_button, d.last.?);
    try h.click(.{ .component = "button", .part = "root", .text = "取消" });
    try t.expectEqual(CloseReason.cancel, d.last.?);
    try t.expect(d.open);
    // 调用方同意：这次就关
    d.allow = true;
    h.pointer.x = 5;
    h.pointer.y = 5;
    h.pointer.down = true;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try t.expectEqual(CloseReason.outside, d.last.?);
    try t.expect(!d.open);
    // 确认不问
    d.open = true;
    d.allow = false;
    d.last = null;
    try h.advance(0.2);
    try h.click(.{ .component = "button", .part = "root", .text = "确定" });
    try t.expect(!d.open);
    try t.expect(d.last == null);
}

test "确认对话框：role alertdialog、焦点在取消上、点遮罩不关、Esc 关闭；确认执行" {
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = harness(&g, &d);
    try h.frame();
    try h.click(.{ .component = "button", .text = "删除" });
    try h.frame();
    try h.frame();
    try std.testing.expectEqual(ui.Role.alertdialog, (try h.get(.{ .component = "dialog", .part = "root" })).node.props.a11y.role);
    try std.testing.expectEqual((try h.get(.{ .component = "button", .text = "取消" })).id(), h.input.focused);
    try std.testing.expectEqual(@as(usize, 0), h.count(.{ .component = "button", .text = "关闭" }));
    try h.click(.{ .component = "button", .text = "背后的按钮" });
    try std.testing.expect(d.deleting);
    try h.press(.escape);
    try std.testing.expect(!d.deleting);
    try h.frame(); // 关闭从下一帧开始（这一帧遮罩还在）
    try h.click(.{ .component = "button", .text = "删除" });
    try h.frame();
    try h.click(.{ .component = "button", .part = "root", .text = "删除", .nth = 1 });
    try std.testing.expectEqual(@as(u32, 1), d.removed);
}
