//! 内置插件：代码编辑器——什么文件都认（extensions 为空，是默认的编辑器），Zig / TypeScript / JSON / Markdown 按扩展名高亮；
//! 改了标 dirty，保存（Ctrl+S）由宿主用 contents 写盘。
const std = @import("std");
const kit = @import("kit");
const kernel = @import("core").kernel;
const ide = @import("ide");

pub const name = "ide.code";
pub const inject = .{ide.Registry};

pub const State = struct { reg: *ide.Registry };

const Doc = struct { text: std.ArrayList(u8), lang: kit.code_editor.Lang };

pub fn init(self: *State, ctx: kernel.Ctx(@This()), _: struct {}) !void {
    self.* = .{ .reg = ctx.get(ide.Registry) };
    try self.reg.addEditor(ctx.scope, .{ .id = "code", .ctx = self, .open = open, .draw = draw, .close = close, .contents = contents });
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
