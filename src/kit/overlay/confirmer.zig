//! 命令式确认（同 vue-tsx-pro overlay/AlertDialog 的 useConfirm）：在任何地方问一句“确定吗”，不用自己放对话框和开关。
//! 调用方持有 `kit.Confirmer`；外壳（或页面）每帧调一次 `g.confirmHost(&confirmer)`，把排着的确认一个一个弹出来；结果按票号取。
//!
//!   const t = app.confirms.ask(gpa, .{ .title = "删除这个项目？", .description = "删除后无法恢复。", .tone = .danger, .confirm_text = "删除" });
//!   ...
//!   g.confirmHost(&app.confirms);                                   // 每帧，一般在外壳里
//!   if (app.confirms.take(gpa, t)) |a| if (a == .confirmed) remove();
//!
//! 要填理由：`.reason = .{ .label = "驳回理由", .required = true, .max_length = 200 }`，对话框里多一个多行输入框（焦点先进它），
//! `a.confirmed` 里是填的理由（去掉首尾空白）；必填没填时点确认不关、字段提示“必填”（点过一次才提示，之后随输入更新）。
//! `initial` 是一开始填好的文字（改名时的原名），`single_line` 时是单行输入框（名字这类）。
//! 取消、Esc 得到 cancelled。外观和焦点同 AlertDialog（没有理由时焦点在“取消”上）。
//!
//! 和 vue-tsx-pro 的不同：不是 Promise，按票号取结果；没有异步的 onConfirm（确认后要等接口的，调用方自己放 AlertDialog 用 pending）。
//! 同时只弹一个，后问的排队（对面每次挂一个新的，会叠在一起）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const dialog = @import("dialog.zig");

/// 确认时要填的理由
pub const Reason = struct {
    /// 输入框的标签（“驳回理由”）
    label: []const u8,
    /// 必填：空着点确认时提示“必填”、不关闭
    required: bool = false,
    placeholder: ?[]const u8 = null,
    /// 输入框下的说明（“申请人会收到这段理由”）
    description: ?[]const u8 = null,
    /// 最多几个字，显示字数
    max_length: ?u32 = null,
    /// 一开始填好的文字（改名、编辑提交消息时是原来的）
    initial: ?[]const u8 = null,
    /// 单行输入框（分支名、标记名这类）；默认多行
    single_line: bool = false,
};

pub const Options = struct {
    title: []const u8,
    description: ?[]const u8 = null,
    /// 确认按钮的色调；破坏性操作用 danger
    tone: dialog.Tone = .accent,
    confirm_text: ?[]const u8 = null,
    cancel_text: ?[]const u8 = null,
    reason: ?Reason = null,
};

pub const Ticket = enum(u32) { _ };

/// 结果：确认（带填的理由，没有理由时是空串；到下一次 take 或 deinit 前有效）或取消
pub const Answer = union(enum) { confirmed: []const u8, cancelled };

/// 一次确认：选项里的文字复制在自己的 arena 里（调用方的缓冲可以马上重用）
const Request = struct {
    arena: std.heap.ArenaAllocator,
    ticket: Ticket,
    o: Options,
    open: bool = true,
    /// 要过几次焦点（前两帧要）
    focus_frames: u8 = 0,
    confirmed: bool = false,
    tried: bool = false,
    text: std.ArrayList(u8) = .empty,

    fn destroy(r: *Request, gpa: std.mem.Allocator) void {
        r.text.deinit(gpa);
        r.arena.deinit();
        gpa.destroy(r);
    }
};

const Done = struct { request: *Request, answer: Answer };

pub const Confirmer = struct {
    queue: std.ArrayList(*Request) = .empty,
    done: std.ArrayList(Done) = .empty,
    /// 上一次 take 给出的（它的理由文字到下一次 take 前有效）
    taken: ?*Request = null,
    next: u32 = 1,

    /// 排一个确认，返回票号（下一次 confirmHost 就弹出来，前面有排着的就等它们）
    pub fn ask(c: *Confirmer, gpa: std.mem.Allocator, o: Options) Ticket {
        const r = gpa.create(Request) catch @panic("OOM");
        r.* = .{ .arena = .init(gpa), .ticket = @enumFromInt(c.next), .o = o };
        c.next += 1;
        const a = r.arena.allocator();
        const dup = struct {
            fn s(al: std.mem.Allocator, v: []const u8) []const u8 {
                return al.dupe(u8, v) catch @panic("OOM");
            }
            fn opt(al: std.mem.Allocator, v: ?[]const u8) ?[]const u8 {
                return if (v) |x| s(al, x) else null;
            }
        };
        r.o.title = dup.s(a, o.title);
        r.o.description = dup.opt(a, o.description);
        r.o.confirm_text = dup.opt(a, o.confirm_text);
        r.o.cancel_text = dup.opt(a, o.cancel_text);
        if (o.reason) |rs| {
            r.o.reason.?.label = dup.s(a, rs.label);
            r.o.reason.?.placeholder = dup.opt(a, rs.placeholder);
            r.o.reason.?.description = dup.opt(a, rs.description);
            r.o.reason.?.initial = null;
            if (rs.initial) |t| r.text.appendSlice(gpa, t) catch @panic("OOM");
        }
        c.queue.append(gpa, r) catch @panic("OOM");
        return r.ticket;
    }

    /// 取结果：还没答是 null；取过一次就没了
    pub fn take(c: *Confirmer, gpa: std.mem.Allocator, t: Ticket) ?Answer {
        for (c.done.items, 0..) |d, i| if (d.request.ticket == t) {
            if (c.taken) |old| old.destroy(gpa);
            c.taken = d.request;
            _ = c.done.orderedRemove(i);
            return d.answer;
        };
        return null;
    }

    /// 还有几个没答（开着的和排队的）
    pub fn pending(c: *const Confirmer) usize {
        return c.queue.items.len;
    }

    pub fn deinit(c: *Confirmer, gpa: std.mem.Allocator) void {
        for (c.queue.items) |r| r.destroy(gpa);
        for (c.done.items) |d| d.request.destroy(gpa);
        if (c.taken) |r| r.destroy(gpa);
        c.queue.deinit(gpa);
        c.done.deinit(gpa);
        c.* = .{};
    }
};

/// 把排着的确认弹出来（每帧调一次）：一次一个 AlertDialog，关上、离场完就记下结果、弹下一个
pub fn confirmHost(g: *Gui, c: *Confirmer) void {
    if (c.queue.items.len == 0) return;
    const r = c.queue.items[0];
    const gpa = g.gpa();
    _ = g.core.key(0xC0F1_0000 + @as(u64, @intFromEnum(r.ticket)));
    const d = g.alertDialog(r.o.title, &r.open, .{ .description = r.o.description, .tone = r.o.tone, .confirm_text = r.o.confirm_text, .cancel_text = r.o.cancel_text }) orelse {
        // 关上了（离场也完了）：记下结果
        _ = c.queue.orderedRemove(0);
        const answer: Answer = if (r.confirmed) .{ .confirmed = std.mem.trim(u8, r.text.items, " \t\r\n") } else .cancelled;
        c.done.append(gpa, .{ .request = r, .answer = answer }) catch @panic("OOM");
        g.core.wakeAt(g.input().time);
        return;
    };
    defer d.end();
    if (d.leaving) return;
    const missing = if (r.o.reason) |rs| rs.required and std.mem.trim(u8, r.text.items, " \t\r\n").len == 0 else false;
    if (d.confirmed) {
        r.tried = true;
        // 必填没填：不关（确认那一帧已经把 open 放下了，这里放回去）
        if (missing) r.open = true else r.confirmed = true;
    }
    const rs = r.o.reason orelse return;
    const f = g.field(rs.label, .{ .required = rs.required, .description = rs.description, .err = if (r.tried and missing) g.t(.form_required) else null });
    defer f.end();
    const input_id = if (rs.single_line)
        g.textField(rs.label, &r.text, .{ .placeholder = rs.placeholder, .max_length = rs.max_length }).id
    else
        g.textarea(rs.label, &r.text, .{ .placeholder = rs.placeholder, .max_length = rs.max_length, .show_count = rs.max_length != null }).id;
    // 要填理由时焦点先进输入框（同对面）。焦点请求按上一帧的树找：弹出来的第一帧输入框还不在，第二帧再要一次
    if (r.focus_frames < 2) {
        g.core.focusFirstIn(input_id);
        r.focus_frames += 1;
    }
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "命令式确认：单行的名字输入框带上一开始的文字、焦点在里面，打字接在后面" {
    const D = struct {
        confirms: Confirmer = .{},
        fn build(g: *Gui, d: *@This()) void {
            confirmHost(g, &d.confirms);
        }
    };
    const gpa = testing.allocator;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.confirms.deinit(gpa);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 800, .height = 600 });
    const t = d.confirms.ask(gpa, .{ .title = "重命名分支", .reason = .{ .label = "新名字", .required = true, .single_line = true, .initial = "main" } });
    for (0..3) |_| try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "text_field", .part = "root" }));
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "textarea", .part = "root" }));
    try h.press(.end);
    try h.typeText("-2");
    try h.frame();
    try h.click(.{ .component = "button", .part = "root", .text = "确定" });
    try h.frame();
    try h.advance(0.3);
    try testing.expectEqualStrings("main-2", d.confirms.take(gpa, t).?.confirmed);
}

test "命令式确认：排队一个一个弹；确认 / 取消按票号取；必填理由没填时确认不关、填了拿到去掉空白的理由" {
    const D = struct {
        confirms: Confirmer = .{},
        fn build(g: *Gui, d: *@This()) void {
            confirmHost(g, &d.confirms);
        }
    };
    const gpa = testing.allocator;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.confirms.deinit(gpa);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 800, .height = 600 });
    var title_buf = "删除这个项目？".*;
    const t1 = d.confirms.ask(gpa, .{ .title = &title_buf, .tone = .danger, .confirm_text = "删除" });
    // 调用方的缓冲马上可以改：确认里存的是副本
    @memset(&title_buf, 'x');
    const t2 = d.confirms.ask(gpa, .{ .title = "驳回申请？", .reason = .{ .label = "驳回理由", .required = true } });
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "dialog", .part = "root" }));
    try testing.expect(h.find(.{ .component = "dialog", .part = "title", .text = "删除这个项目？" }) != null);
    try h.click(.{ .component = "button", .part = "root", .text = "删除" });
    try h.frame();
    try h.advance(0.3);
    try testing.expectEqualStrings("", d.confirms.take(gpa, t1).?.confirmed);
    try testing.expectEqual(@as(?Answer, null), d.confirms.take(gpa, t1));
    // 第二个弹出来：焦点在理由输入框；空着点确定不关、提示必填
    try h.frame();
    try testing.expect(h.find(.{ .component = "dialog", .part = "title", .text = "驳回申请？" }) != null);
    try h.click(.{ .component = "button", .part = "root", .text = "确定" });
    try h.frame();
    try h.advance(0.3);
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "dialog", .part = "root" }));
    try testing.expect(h.find(.{ .component = "field", .part = "err_text", .text = "必填" }) != null);
    try testing.expectEqual(@as(?Answer, null), d.confirms.take(gpa, t2));
    try h.click(.{ .component = "textarea", .part = "input" });
    try h.typeText("  材料不全 ");
    try h.click(.{ .component = "button", .part = "root", .text = "确定" });
    try h.frame();
    try h.advance(0.3);
    try testing.expectEqualStrings("材料不全", d.confirms.take(gpa, t2).?.confirmed);
    try testing.expectEqual(@as(usize, 0), d.confirms.pending());
    try h.frame();
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "dialog", .part = "root" }));
}
