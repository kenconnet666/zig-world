//! 内置插件：agent 和 IDE 的配合（用户 2026-12-04 定：IDE 开着时要看得到 agent 的操作；agent 改到的文件正好开着时写进编辑器缓冲并保存）。
//! 工具仍在 mat 里执行（docs/design/agent.md 阶段 6），IDE 经宿主的控制端口提供它独有的东西：
//! - ide_documents：开着的文档（绝对路径、改没改、没保存的内容），mat 读文件时优先用它；
//! - ide_apply：把一个开着的文件整篇换成新内容（编辑器里当作一步修改、能撤销）并存盘，切到那个标签、跳到改动的第一行；
//! - ide_diagnostics：语言插件登记的问题来源（Registry.addProblems）现在报的问题，它们看得到没保存的修改；
//! - ide_reveal：打开文件并跳到行列；
//! - ide_activity：记一条 agent 的操作，底部“Agent”工具窗口列出来（点一条跳过去）；跟随打开时也跳到那里。
//! 这些在界面线程里做（宿主的 Ui.controlCall），不用加锁。
const std = @import("std");
const kit = @import("kit");
const kernel = @import("core").kernel;
const ide = @import("ide");

pub const name = "ide.agent";
pub const inject = .{ide.Registry};
pub const Service = Log;

/// 一条 agent 的操作
const Entry = struct {
    tool: []u8,
    summary: []u8,
    ok: bool,
    ms: u32,
    path: ?[]u8 = null,
    line: u32 = 0,
};

const keep = 500;

pub const Log = struct {
    gpa: std.mem.Allocator,
    reg: *ide.Registry,
    entries: std.ArrayList(Entry) = .empty,
    /// 跟着 agent 打开它读、改的地方
    follow: bool = true,
    /// 工作目录（绝对路径）：文档的相对路径按它换算。realPathFileAlloc 给的带 0 结尾，释放时也要按它（存成 []u8 会少释放一个字节）
    cwd: [:0]const u8 = "",

    fn add(l: *Log, e: Entry) void {
        if (l.entries.items.len >= keep) freeEntry(l.gpa, l.entries.orderedRemove(0));
        l.entries.append(l.gpa, e) catch freeEntry(l.gpa, e);
    }
};

fn freeEntry(gpa: std.mem.Allocator, e: Entry) void {
    gpa.free(e.tool);
    gpa.free(e.summary);
    if (e.path) |p| gpa.free(p);
}

pub fn init(self: *Log, ctx: kernel.Ctx(@This()), _: struct {}) !void {
    const gpa = ctx.gpa();
    self.* = .{ .gpa = gpa, .reg = ctx.get(ide.Registry) };
    self.cwd = std.Io.Dir.cwd().realPathFileAlloc(io(), ".", gpa) catch try gpa.dupeSentinel(u8, ".", 0);
    try self.reg.addView(ctx.scope, .{ .id = "agent", .title = "Agent", .location = .bottom, .icon = &kit.lucide.bot, .hotkey = .parse("Alt+8"), .draw = .of(self, draw) });
}

pub fn deinit(self: *Log, _: kernel.Ctx(@This())) void {
    for (self.entries.items) |e| freeEntry(self.gpa, e);
    self.entries.deinit(self.gpa);
    self.gpa.free(self.cwd);
}

fn io() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

fn draw(self: *Log, g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_height = .none } });
    defer col.end();
    {
        const bar = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .padding = .{ .x = .sm } } });
        defer bar.end();
        _ = g.checkbox("跟着 agent 打开它读、改的地方", &self.follow, .{});
        if (g.button("清空", .{ .variant = .ghost, .size = .sm }).clicked) {
            for (self.entries.items) |e| freeEntry(self.gpa, e);
            self.entries.clearRetainingCapacity();
        }
    }
    const area = g.scrollArea(.{ .layout = .{ .grow = .on, .min_height = .none } });
    defer area.end();
    if (self.entries.items.len == 0) {
        _ = g.text("agent（mat）的操作会列在这里：读了哪、改了哪、跑了什么", .{ .tone = .muted });
        return;
    }
    // 新的在上面
    var i = self.entries.items.len;
    while (i > 0) {
        i -= 1;
        const e = self.entries.items[i];
        _ = g.core.key(i);
        const at = if (e.path) |p| (if (e.line > 0) g.core.fmt("  {s}:{d}", .{ p, e.line }) else g.core.fmt("  {s}", .{p})) else "";
        const label = g.core.fmt("{s}{s}  {s}  {d} ms", .{ e.tool, at, e.summary, e.ms });
        const r = g.button(label, .{ .variant = .ghost, .size = .sm, .icon = if (e.ok) &kit.lucide.circle_check else &kit.lucide.circle_x, .tone = if (e.ok) .neutral else .danger, .layout = .{ .justify = .start, .width = .fill } });
        if (r.clicked) if (e.path) |p| self.reg.requestOpenAt(p, if (e.line > 0) .{ e.line, 1 } else null);
    }
}

// ───────────── 控制端口的工具 ─────────────

pub const control_tools =
    \\{"name":"ide_documents","title":"开着的文档","description":"Documents open in the IDE: absolute path, whether it has unsaved changes, and the unsaved text (only for dirty ones).","inputSchema":{"type":"object","properties":{},"required":[]}},
++
    \\{"name":"ide_apply","title":"改开着的文件","description":"Replace the whole content of a file that is open in the IDE (as one undoable edit) and save it; the tab is brought to front at the first changed line. Fails with not_open when the file is not open.","inputSchema":{"type":"object","properties":{"path":{"type":"string"},"text":{"type":"string","description":"The new file bytes"}},"required":["path","text"]}},
++
    \\{"name":"ide_diagnostics","title":"IDE 里的问题","description":"Problems the IDE's language servers report now (they see unsaved edits): absolute path, 1-based line/column, severity, message, source. Optional path filter.","inputSchema":{"type":"object","properties":{"path":{"type":["string","null"]}},"required":[]}},
++
    \\{"name":"ide_reveal","title":"打开并定位","description":"Open a file in the IDE and move the caret to line/column (1-based).","inputSchema":{"type":"object","properties":{"path":{"type":"string"},"line":{"type":["integer","null"]},"column":{"type":["integer","null"]}},"required":["path"]}},
++
    \\{"name":"ide_activity","title":"记一条 agent 操作","description":"Log one agent tool call in the IDE's Agent panel (and follow it to path:line when following is on).","inputSchema":{"type":"object","properties":{"tool":{"type":"string"},"summary":{"type":"string"},"ok":{"type":"boolean"},"ms":{"type":"integer"},"path":{"type":["string","null"]},"line":{"type":["integer","null"]}},"required":["tool","summary"]}}
;

pub const Result = struct { text: []const u8, is_error: bool = false };

/// 文档路径换成绝对的（相对的按工作目录）
fn absolute(a: std.mem.Allocator, cwd: []const u8, p: []const u8) []const u8 {
    if (std.Io.Dir.path.isAbsolute(p)) return p;
    return std.Io.Dir.path.join(a, &.{ cwd, p }) catch p;
}

fn samePath(x: []const u8, y: []const u8) bool {
    if (x.len != y.len) return false;
    for (x, y) |cx, cy| {
        const nx = if (cx == '/') '\\' else std.ascii.toLower(cx);
        const ny = if (cy == '/') '\\' else std.ascii.toLower(cy);
        if (nx != ny) return false;
    }
    return true;
}

/// 过滤用的路径对得上：整个一样，或者是完整路径从某个分隔符起的后半截（相对工作区的路径、光写文件名都行）；
/// 不分大小写、/ 和 \ 一样
fn pathMatches(full: []const u8, query: []const u8) bool {
    const q = std.mem.trimStart(u8, query, "./\\");
    if (samePath(full, query)) return true;
    if (q.len == 0 or q.len >= full.len) return false;
    const sep = full[full.len - q.len - 1];
    return (sep == '/' or sep == '\\') and samePath(full[full.len - q.len ..], q);
}

test "问题的路径过滤：绝对路径、相对路径、文件名都对得上，半个名字对不上" {
    const full = "c:/code/w/src/plugins/zig/assist.zig";
    try std.testing.expect(pathMatches(full, "C:\\code\\w\\src\\plugins\\zig\\assist.zig"));
    try std.testing.expect(pathMatches(full, "src/plugins/zig/assist.zig"));
    try std.testing.expect(pathMatches(full, "./src\\plugins\\zig\\assist.zig"));
    try std.testing.expect(pathMatches(full, "assist.zig"));
    try std.testing.expect(!pathMatches(full, "sist.zig"));
    try std.testing.expect(!pathMatches(full, "other.zig"));
}

/// 打开文件用的路径：在工作目录下的写成相对路径（和资源管理器打开的一样，标签不重复）
fn openPath(a: std.mem.Allocator, cwd: []const u8, p: []const u8) []const u8 {
    if (!std.Io.Dir.path.isAbsolute(p)) return p;
    const c = std.mem.trimEnd(u8, cwd, "\\/");
    if (p.len > c.len + 1 and samePath(p[0..c.len], c) and (p[c.len] == '\\' or p[c.len] == '/')) {
        const rel = a.dupe(u8, p[c.len + 1 ..]) catch return p;
        std.mem.replaceScalar(u8, rel, '/', '\\');
        return rel;
    }
    return p;
}

fn findDoc(shell: *ide.Shell, a: std.mem.Allocator, cwd: []const u8, p: []const u8) ?usize {
    for (shell.docs.items, 0..) |d, i| if (samePath(absolute(a, cwd, d.path), p)) return i;
    return null;
}

/// 两段文字第一处不同在第几行（从 1 起）
fn firstChangedLine(old: []const u8, new: []const u8) u32 {
    const n = @min(old.len, new.len);
    var i: usize = 0;
    while (i < n and old[i] == new[i]) i += 1;
    return @intCast(std.mem.countScalar(u8, new[0..@min(i, new.len)], '\n') + 1);
}

/// 宿主的 Ui.controlCall 转过来的；不认的工具返回 null
pub fn controlCall(log: *Log, shell: *ide.Shell, a: std.mem.Allocator, tool: []const u8, args_json: []const u8) ?Result {
    const Value = std.json.Value;
    const args = std.json.parseFromSliceLeaky(Value, a, args_json, .{}) catch Value{ .object = .empty };
    const str = struct {
        fn f(v: Value, key: []const u8) ?[]const u8 {
            const x = (if (v == .object) v.object.get(key) else null) orelse return null;
            return if (x == .string) x.string else null;
        }
        fn int(v: Value, key: []const u8) ?u32 {
            const x = (if (v == .object) v.object.get(key) else null) orelse return null;
            return if (x == .integer) std.math.cast(u32, x.integer) else null;
        }
    };
    const reg = log.reg;
    if (std.mem.eql(u8, tool, "ide_documents")) {
        const Doc = struct { path: []const u8, dirty: bool, text: ?[]const u8 };
        var list: std.ArrayList(Doc) = .empty;
        for (shell.docs.items) |d| {
            const e = reg.editor(d.editor);
            const raw: ?[]const u8 = if (d.dirty) (if (e) |ed| (if (ed.contents) |c| c(ed.ctx, d.state) else null) else null) else null;
            // mat 要的是磁盘上的样子（CRLF 的文件换回 CRLF）
            const text: ?[]const u8 = if (raw) |r| (d.toDisk(a, r) catch return null) else null;
            list.append(a, .{ .path = absolute(a, log.cwd, d.path), .dirty = d.dirty, .text = text }) catch return null;
        }
        return .{ .text = std.json.Stringify.valueAlloc(a, .{ .root = log.cwd, .documents = list.items }, .{}) catch "{}" };
    }
    if (std.mem.eql(u8, tool, "ide_apply")) {
        const p = str.f(args, "path") orelse return .{ .text = "要给 path", .is_error = true };
        const new = str.f(args, "text") orelse return .{ .text = "要给 text", .is_error = true };
        const i = findDoc(shell, a, log.cwd, p) orelse return .{ .text = "not_open", .is_error = true };
        const d = &shell.docs.items[i];
        const e = reg.editor(d.editor) orelse return .{ .text = "not_open", .is_error = true };
        const replace = e.replace orelse return .{ .text = "not_open", .is_error = true };
        const old = if (e.contents) |c| a.dupe(u8, c(e.ctx, d.state)) catch "" else "";
        std.Io.Dir.cwd().writeFile(io(), .{ .sub_path = absolute(a, log.cwd, d.path), .data = new }) catch |err|
            return .{ .text = a.print("写不进 {s}：{t}", .{ p, err }) catch "写不进", .is_error = true };
        // 磁盘上照给的写；编辑器里是 LF（见 Document.crlf）
        const lf = ide.lfOnly(a, new) catch null;
        d.crlf = lf != null;
        replace(e.ctx, shell.gpa, d.state, lf orelse new);
        d.saved_externally = true;
        // IDE 看得到 agent 的修改：切到这个标签、跳到改动的第一行
        shell.active = i;
        d.goto = .{ firstChangedLine(old, lf orelse new), 1 };
        return .{ .text = "applied" };
    }
    if (std.mem.eql(u8, tool, "ide_diagnostics")) {
        const all = reg.problems(a);
        const only = str.f(args, "path");
        var list: std.ArrayList(ide.Problem) = .empty;
        for (all) |p| if (only == null or pathMatches(p.path, only.?)) list.append(a, p) catch return null;
        return .{ .text = std.json.Stringify.valueAlloc(a, .{ .problems = list.items }, .{}) catch "{}" };
    }
    if (std.mem.eql(u8, tool, "ide_reveal")) {
        const p = str.f(args, "path") orelse return .{ .text = "要给 path", .is_error = true };
        const line = str.int(args, "line") orelse 0;
        reg.requestOpenAt(openPath(a, log.cwd, p), if (line > 0) .{ line, str.int(args, "column") orelse 1 } else null);
        return .{ .text = "ok" };
    }
    if (std.mem.eql(u8, tool, "ide_activity")) {
        const gpa = log.gpa;
        const p: ?[]const u8 = str.f(args, "path");
        const ok = if (args == .object) (if (args.object.get("ok")) |v| v != .bool or v.bool else true) else true;
        const entry: Entry = .{
            .tool = gpa.dupe(u8, str.f(args, "tool") orelse "?") catch return null,
            .summary = gpa.dupe(u8, str.f(args, "summary") orelse "") catch return null,
            .ok = ok,
            .ms = str.int(args, "ms") orelse 0,
            .path = if (p) |x| gpa.dupe(u8, openPath(a, log.cwd, x)) catch null else null,
            .line = str.int(args, "line") orelse 0,
        };
        log.add(entry);
        if (log.follow) if (entry.path) |x| reg.requestOpenAt(x, if (entry.line > 0) .{ entry.line, 1 } else null);
        return .{ .text = "ok" };
    }
    return null;
}

test "路径换算：工作目录下的写成相对路径；第一处改动在第几行" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("src\\a.zig", openPath(a, "C:\\w", "c:/w/src/a.zig"));
    try t.expectEqualStrings("D:\\x.zig", openPath(a, "C:\\w", "D:\\x.zig"));
    try t.expect(samePath(absolute(a, "C:\\w", "src\\a.zig"), "c:/w/src/a.zig"));
    try t.expectEqual(@as(u32, 2), firstChangedLine("a\nb\nc\n", "a\nB\nc\n"));
    try t.expectEqual(@as(u32, 1), firstChangedLine("", "x"));
}
