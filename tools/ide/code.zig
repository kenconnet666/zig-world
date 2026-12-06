//! 内置插件：代码编辑器——什么文件都认（extensions 为空，是默认的编辑器），Zig / TypeScript / JSON / Markdown 按扩展名高亮；
//! 改了标 dirty，保存（Ctrl+S）由宿主用 contents 写盘。JSON 按文档里的 `$schema` 校验、悬停说明、补全键名和枚举值（src/plugins/json.zig）。
const std = @import("std");
const kit = @import("kit");
const kernel = @import("core").kernel;
const ide = @import("ide");
const json = @import("json");
const CE = kit.code_editor;

pub const name = "ide.code";
pub const inject = .{ide.Registry};

pub const State = struct { reg: *ide.Registry, json: json.Service };

const Doc = struct {
    text: std.ArrayList(u8),
    lang: kit.code_editor.Lang,
    caret: u32 = 0,
    /// Markdown 的视图（同 IDEA）：只看编辑器、左右分屏（默认）、只看预览
    view: enum { editor, split, preview } = .split,
    /// JSON：上一帧指针停的位置（这一帧拿它问悬停说明）；补全来源要的插件和文档路径（每帧画的时候设）
    hover_at: ?u32 = null,
    owner: ?*State = null,
    path: []const u8 = "",
    /// 外面换的整篇内容（replace）：下一次画时交给编辑器
    pending: ?[]u8 = null,
};

pub fn init(self: *State, ctx: kernel.Ctx(@This()), _: struct {}) !void {
    self.* = .{ .reg = ctx.get(ide.Registry), .json = .{ .gpa = ctx.gpa() } };
    try self.reg.addEditor(ctx.scope, .{ .id = "code", .ctx = self, .open = open, .draw = draw, .close = close, .contents = contents, .replace = replace });
    try self.reg.addStatus(ctx.scope, .{ .id = "code.status", .side = .right, .draw = .of(self, drawStatus) });
}

pub fn deinit(self: *State, _: kernel.Ctx(@This())) void {
    self.json.deinit();
}

/// 状态栏右边（同 IDEA）：当前文档是这个编辑器的时候画行:列、换行符、编码、语言
fn drawStatus(self: *State, g: *kit.Gui) void {
    const doc = self.reg.active orelse return;
    if (!std.mem.eql(u8, doc.editor, "code")) return;
    const d: *Doc = @ptrCast(@alignCast(doc.state));
    const row = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .md } });
    defer row.end();
    const t = d.text.items;
    const caret = @min(d.caret, t.len);
    const line_start = if (std.mem.findScalarLast(u8, t[0..caret], '\n')) |i| i + 1 else 0;
    const line = std.mem.countScalar(u8, t[0..line_start], '\n') + 1;
    const col = (std.unicode.utf8CountCodepoints(t[line_start..caret]) catch (caret - line_start)) + 1;
    _ = g.text(g.core.fmt("{d}:{d}", .{ line, col }), .{ .size = .sm, .tone = .muted });
    _ = g.text(if (doc.crlf) "CRLF" else "LF", .{ .size = .sm, .tone = .muted });
    _ = g.text("UTF-8", .{ .size = .sm, .tone = .muted });
    _ = g.text(switch (d.lang) {
        .zig => "Zig",
        .typescript => "TypeScript",
        .json => "JSON",
        .markdown => "Markdown",
        .plain => "纯文本",
    }, .{ .size = .sm, .tone = .muted });
}

fn langOf(path: []const u8) kit.code_editor.Lang {
    const ext = std.Io.Dir.path.extension(path);
    if (std.mem.eql(u8, ext, ".zig") or std.mem.eql(u8, ext, ".zon")) return .zig;
    if (std.mem.eql(u8, ext, ".ts") or std.mem.eql(u8, ext, ".tsx") or std.mem.eql(u8, ext, ".js")) return .typescript;
    if (std.mem.eql(u8, ext, ".json") or std.mem.eql(u8, ext, ".jsonc")) return .json;
    if (std.ascii.eqlIgnoreCase(ext, ".md") or std.ascii.eqlIgnoreCase(ext, ".markdown")) return .markdown;
    return .plain;
}

fn open(_: *anyopaque, gpa: std.mem.Allocator, path: []const u8, bytes: []const u8) anyerror!*anyopaque {
    const d = try gpa.create(Doc);
    errdefer gpa.destroy(d);
    d.* = .{ .text = .empty, .lang = langOf(path) };
    try d.text.appendSlice(gpa, bytes);
    return d;
}

fn draw(ctx: *anyopaque, g: *kit.Gui, doc: *ide.Document) void {
    const self: *State = @ptrCast(@alignCast(ctx));
    const d: *Doc = @ptrCast(@alignCast(doc.state));
    if (d.lang != .markdown) return editor(self, g, doc, d);
    // Markdown：右上角三个按钮切换编辑器 / 分屏 / 预览（同 IDEA）
    const col = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_height = .none } });
    defer col.end();
    {
        const bar = g.flex(.{ .layout = .{ .direction = .row, .justify = .end, .gap = .xxs, .padding = .{ .x = .xs, .y = .xxs }, .shrink = .off } });
        defer bar.end();
        const Btn = struct { @TypeOf(d.view), []const u8, @TypeOf(&kit.lucide.code) };
        for ([_]Btn{ .{ .editor, "只显示编辑器", &kit.lucide.code }, .{ .split, "编辑器和预览", &kit.lucide.columns_2 }, .{ .preview, "只显示预览", &kit.lucide.eye } }) |b| {
            const on = d.view == b[0];
            const r = g.iconButton(b[1], b[2], .{ .variant = if (on) .soft else .ghost, .tone = if (on) .accent else .neutral, .size = .sm });
            g.tooltip(r, b[1], .{});
            if (r.clicked) d.view = b[0];
        }
    }
    const row = g.flex(.{ .layout = .{ .direction = .row, .grow = .on, .min_height = .none, .align_items = .stretch } });
    defer row.end();
    if (d.view != .preview) {
        // 分屏时各占一半（不按内容宽分：编辑器的内容宽是最长的一行）
        const left = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none, .min_height = .none }, .raw = .{ .width_pct = if (d.view == .split) 50 else null } });
        defer left.end();
        editor(self, g, doc, d);
    }
    if (d.view != .editor) {
        const right = g.scrollArea(.{ .layout = .{ .grow = .on, .min_width = .none, .min_height = .none }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .left } }, .raw = .{ .width_pct = if (d.view == .split) 50 else null } });
        defer right.end();
        const pad = g.flex(.{ .layout = .{ .direction = .column, .padding = .{ .x = .lg, .y = .md } } });
        defer pad.end();
        // 站内链接：按文档所在的目录打开那个文件（#锚点先不管）
        if (g.markdown(d.text.items, .{})) |target| if (target.len > 0 and target[0] != '#') {
            const path = target[0 .. std.mem.findScalar(u8, target, '#') orelse target.len];
            const dir = std.Io.Dir.path.dirname(doc.path) orelse "";
            const full = if (dir.len > 0) std.Io.Dir.path.join(g.core.arena(), &.{ dir, path }) catch path else path;
            self.reg.requestOpen(full);
        };
    }
}

fn editor(self: *State, g: *kit.Gui, doc: *ide.Document, d: *Doc) void {
    const is_json = d.lang == .json;
    d.owner = self;
    d.path = doc.path;
    const hover: ?CE.Hover = if (is_json) if (d.hover_at) |at| self.json.hover(g.core.arena(), doc.path, d.text.items, at) else null else null;
    const r = g.codeEditor(doc.title, &d.text, .{
        .lang = d.lang,
        .fill = true,
        .readonly = doc.readonly,
        .line_changes = self.reg.lineChanges(doc.path, d.text.items),
        .diagnostics = if (is_json) self.json.diagnostics(doc.path, d.text.items) else null,
        .hover = hover,
        .completion = if (is_json) .{ .ptr = d, .source = jsonCompletion } else null,
        .replace_with = d.pending,
    });
    if (d.pending) |p| {
        g.gpa().free(p);
        d.pending = null;
    }
    if (doc.takeGoto()) |p| r.goTo(p[0], p[1]);
    d.caret = r.state.edit.caret;
    doc.line = @intCast(r.line);
    doc.column = @intCast(r.column);
    d.hover_at = r.hover_at;
    if (r.changed) doc.dirty = true;
}

/// JSON 的补全来源：键名和枚举值（同步算，不走语言服务器）
fn jsonCompletion(ptr: ?*anyopaque, a: std.mem.Allocator, cx: CE.Completion.Context) []const CE.Completion.Item {
    const d: *Doc = @ptrCast(@alignCast(ptr.?));
    const s = d.owner orelse return &.{};
    return s.json.complete(a, d.path, cx.text, cx.caret, cx.from);
}

fn replace(_: *anyopaque, gpa: std.mem.Allocator, state: *anyopaque, bytes: []const u8) void {
    const d: *Doc = @ptrCast(@alignCast(state));
    if (d.pending) |p| gpa.free(p);
    d.pending = gpa.dupe(u8, bytes) catch null;
}

fn close(_: *anyopaque, gpa: std.mem.Allocator, state: *anyopaque) void {
    const d: *Doc = @ptrCast(@alignCast(state));
    if (d.pending) |p| gpa.free(p);
    d.text.deinit(gpa);
    gpa.destroy(d);
}

fn contents(_: *anyopaque, state: *anyopaque) []const u8 {
    const d: *Doc = @ptrCast(@alignCast(state));
    // 外面换了、还没画到编辑器里的算数
    return d.pending orelse d.text.items;
}
