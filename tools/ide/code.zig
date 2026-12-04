//! 内置插件：代码编辑器——什么文件都认（extensions 为空，是默认的编辑器），Zig / TypeScript / JSON / Markdown 按扩展名高亮；
//! 改了标 dirty，保存（Ctrl+S）由宿主用 contents 写盘。
const std = @import("std");
const kit = @import("kit");
const kernel = @import("core").kernel;
const ide = @import("ide");

pub const name = "ide.code";
pub const inject = .{ide.Registry};

pub const State = struct { reg: *ide.Registry };

const Doc = struct { text: std.ArrayList(u8), lang: kit.code_editor.Lang, caret: u32 = 0 };

pub fn init(self: *State, ctx: kernel.Ctx(@This()), _: struct {}) !void {
    self.* = .{ .reg = ctx.get(ide.Registry) };
    try self.reg.addEditor(ctx.scope, .{ .id = "code", .ctx = self, .open = open, .draw = draw, .close = close, .contents = contents });
    try self.reg.addStatus(ctx.scope, .{ .id = "code.status", .side = .right, .draw = .of(self, drawStatus) });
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
    const col = (std.unicode.utf8CountCodepoints(t[line_start..caret]) catch caret - line_start) + 1;
    _ = g.text(g.core.fmt("{d}:{d}", .{ line, col }), .{ .size = .sm, .tone = .muted });
    _ = g.text(if (std.mem.find(u8, t, "\r\n") != null) "CRLF" else "LF", .{ .size = .sm, .tone = .muted });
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
    const r = g.codeEditor(doc.title, &d.text, .{ .lang = d.lang, .fill = true, .line_changes = self.reg.lineChanges(doc.path, d.text.items) });
    d.caret = r.state.edit.caret;
    if (r.changed) doc.dirty = true;
}

fn close(_: *anyopaque, gpa: std.mem.Allocator, state: *anyopaque) void {
    const d: *Doc = @ptrCast(@alignCast(state));
    d.text.deinit(gpa);
    gpa.destroy(d);
}

fn contents(_: *anyopaque, state: *anyopaque) []const u8 {
    const d: *Doc = @ptrCast(@alignCast(state));
    return d.text.items;
}
