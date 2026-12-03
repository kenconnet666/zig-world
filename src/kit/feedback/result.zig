//! 结果页：操作完成后的整块反馈（提交成功、支付失败、权限不足）。大图标 + 标题 + 说明 + 操作，居中排列。
//! 对照 vue-tsx-pro feedback/Result。
//!
//!   var r = g.result(.{ .tone = .success, .title = "提交成功", .description = "审核结果会通过邮件通知你。" });
//!   defer r.end();
//!   ...说明之后的内容（错误详情）...
//!   r.action();  _ = g.button("返回列表", .{});      操作区：居中、换行、间距 sm
//!   var r = g.result(.{ .status = .not_found });           常见状态：图标、色调、状态码、标题与说明都有默认值
//!
//! 外观同对面：竖排居中、间距 sm、上下 xl 左右 lg（同 Empty）；图标 4em、色调的文字色；状态码 2.5em 粗体次要色、
//! 对读屏隐藏；标题大一号（1.29em）半粗；说明次要色、最宽 36em；操作区上方多留 md。只是展示，不带角色。
//!
//! 和 vue-tsx-pro 的不同：操作区是作用域上开的段；状态是枚举（forbidden / not_found / server_error）。
//! 图标第一次显示时一笔画出（draw，默认开；0.5 秒 enter 缓动，减少动效时直接画好，同对面）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const icon_mod = @import("../base/icon.zig");
const Gui = kit.Gui;
const empty = @import("empty.zig");
const alert = @import("alert.zig");

pub const Part = enum {
    root,
    icon,
    code,
    title,
    description,
    action,
    pub const component = "result";
};

pub const Tone = enum { success, danger, warning, info };
pub const Status = enum { forbidden, not_found, server_error };
pub const Size = empty.Size;
pub const Look = struct { size: Size = .inherit };

pub const Own = struct {
    size: ?Size = null,
    /// 常见状态（403、404、500）：给出图标、色调、状态码与默认的标题、说明，显式写的优先
    status: ?Status = null,
    /// 色调，默认 success（写了 status 时按状态）
    tone: ?Tone = null,
    /// 图标；不写时按色调（或状态）选
    icon: ?*const ui.Vector = null,
    /// 不显示图标
    no_icon: ?bool = null,
    /// 图标第一次显示时一笔画出，默认 true
    draw: ?bool = null,
    title: ?[]const u8 = null,
    description: ?[]const u8 = null,
};

pub const docs = .{
    .size = "字号档位，内部尺寸随之缩放",
    .status = "常见状态：forbidden 403、not_found 404、server_error 500；给出图标、色调、状态码与默认文案，显式写的优先",
    .tone = "色调：success（默认）、danger、warning、info，决定图标与颜色",
    .icon = "图标；不写时按色调选",
    .no_icon = "不显示图标",
    .draw = "图标第一次显示时一笔画出（0.5 秒），默认 true；减少动效时直接画好",
    .title = "标题",
    .description = "说明",
};

pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = empty.recipe.base.root,
        .icon = .{ .layout = .{ .margin = .{ .bottom = .sm } }, .look = .{ .stroke = .sm }, .raw = .{ .width_em = 4, .height_em = 4 }, .a11y = .{ .hidden = .on } },
        // 状态码：大号、次要色、等宽数字，压在标题上方；标题已经说明了状态，对读屏隐藏
        .code = .{ .look = .{ .foreground = .text_muted }, .text = .{ .weight = .bold, .line_height = .none, .tabular = .on }, .a11y = .{ .hidden = .on }, .raw = .{ .font_scale = 2.5 } },
        .title = .{ .text = .{ .weight = .semibold, .line_height = .tight, .letter_spacing = .tight }, .raw = .{ .font_scale = 1.29 } },
        .description = .{ .look = .{ .foreground = .text_muted }, .raw = .{ .max_width_em = 36 } },
        .action = .{ .layout = .{ .direction = .row, .wrap = .on, .justify = .center, .gap = .sm, .margin = .{ .top = .md } } },
    },
    .variants = .{ .size = ui.axisTable(Part, .root, "text", "size", Size) },
};

const Self = @This();

/// 打开着的结果页：作用域里先是说明之后的内容，`r.action()` 之后是操作；`defer r.end()`
pub const Result = struct {
    el: ui.El(Self),
    actions: ?ui.El(Self) = null,

    /// 开操作区（“返回”“重试”按钮）：居中、放不下换行
    pub fn action(r: *Result) void {
        if (r.actions == null) r.actions = r.el.child(.action, "");
    }

    pub fn end(r: Result) void {
        if (r.actions) |a| a.close();
        r.el.close();
    }
};

pub fn result(g: *Gui, o: Props) Result {
    const m = g.resolve(@This(), o);
    const preset: ?struct { icon: *const ui.Vector, tone: Tone, code: []const u8, title: []const u8, description: []const u8 } = if (m.status) |s| switch (s) {
        .forbidden => .{ .icon = &kit.lucide.shield_x, .tone = .warning, .code = "403", .title = g.t(.result_403_title), .description = g.t(.result_403_description) },
        .not_found => .{ .icon = &kit.lucide.file_question_mark, .tone = .info, .code = "404", .title = g.t(.result_404_title), .description = g.t(.result_404_description) },
        .server_error => .{ .icon = &kit.lucide.server_crash, .tone = .danger, .code = "500", .title = g.t(.result_500_title), .description = g.t(.result_500_description) },
    } else null;
    const tone = m.tone orelse if (preset) |p| p.tone else .success;
    const title = m.title orelse if (preset) |p| p.title else null;
    const description = m.description orelse if (preset) |p| p.description else null;
    const el = g.open(@This(), title orelse "", &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    if (!(m.no_icon orelse false)) {
        const v = m.icon orelse if (preset) |p| p.icon else alert.statusIcon(switch (tone) {
            inline else => |t| @field(alert.Tone, @tagName(t)),
        });
        // 第一次显示时一笔画出：第一帧记下开始的时刻
        const d = g.state(struct { start: ?f64 = null, seen: bool = false }, el.id() ^ 0xD8A3_0000, .{});
        if (!d.seen) {
            d.seen = true;
            if (m.draw orelse true) d.start = g.input().time;
        }
        el.vectorLeaf(.icon, v, &.{ .look = .{ .foreground = switch (tone) {
            inline else => |t| @field(ui.Color, @tagName(t) ++ "_text"),
        } }, .raw = .{ .draw_progress = icon_mod.drawProgress(g, &d.start) } });
    }
    if (preset) |p| el.leaf(.code, p.code);
    if (title) |t| el.leaf(.title, t);
    if (description) |d| el.leaf(.description, d);
    return .{ .el = el };
}

test "结果页：按色调选图标和颜色、居中竖排；状态 404 有状态码和默认文案、显式写的优先；操作区在最后" {
    const D = struct {
        fn build(g: *Gui, _: *u8) void {
            const col = g.flex(.{ .layout = .{ .direction = .column } });
            defer col.end();
            {
                var r = g.result(.{ .tone = .danger, .title = "支付失败" });
                defer r.end();
                r.action();
                _ = g.button("换一张卡", .{});
            }
            var r = g.result(.{ .status = .not_found });
            defer r.end();
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, D.build, .{ .width = 600, .height = 800 });
    const t = std.testing;
    try h.frame();
    const icon = try h.get(.{ .component = "result", .part = "icon" });
    try t.expectEqual(ui.Color.danger_text, icon.node.props.look.foreground);
    try t.expectApproxEqAbs(@as(f32, 56), icon.box.w, 0.5);
    // 第一次显示时一笔画出：从 0 开始，0.5 秒后画完
    try t.expectEqual(@as(f32, 0), icon.node.props.raw.draw_progress.?);
    try h.advance(0.25);
    const mid = (try h.get(.{ .component = "result", .part = "icon" })).node.props.raw.draw_progress.?;
    try t.expect(mid > 0 and mid < 1);
    try h.advance(0.3);
    try t.expect((try h.get(.{ .component = "result", .part = "icon" })).node.props.raw.draw_progress == null);
    const btn = try h.get(.{ .component = "button", .text = "换一张卡" });
    try t.expect(btn.box.y > icon.box.y + icon.box.h);
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "result", .part = "code", .text = "404" }));
    try t.expectEqual(@as(usize, 1), h.count(.{ .component = "result", .part = "title", .text = "找不到这个页面" }));
}
