//! Zig 插件（用户 2026-12-04 定；docs/design/ide.md）：用通用的 LSP 插件接 ZLS，给 .zig / .zon 文件登记编辑器
//!（诊断、补全、悬停、跳到定义、断点标记），问题 / 引用两个底部视图、大纲一个左侧视图，改名（F2）、
//! 格式化（Shift+Alt+F）、找引用（Shift+F12）、重启 ZLS 几个命令。构建和调试在同一个插件里接着做。
//!
//! 请求的答复异步到达：每个请求带一份上下文（哪个文档、什么请求、在哪里），回调里按路径找文档（文档关了就丢掉答复）。
const std = @import("std");
const kit = @import("kit");
const kernel = @import("core").kernel;
const ide = @import("ide");
const lsp = @import("lsp");
const editor = @import("editor.zig");
const text_mod = @import("text.zig");
const toolchain = @import("devtools").toolchain;
const build_task = toolchain.build_task;
const dap = @import("dap");
const debug_mod = @import("debug.zig");
const run_mod = @import("run.zig");
const CE = kit.code_editor;

pub const name = "zig";
pub const inject = .{ ide.Registry, lsp.Servers, dap.Sessions };

pub const Config = struct {
    /// zls.exe 的路径（宿主用 zig_toolchain.locate 找和 zig 配套的）；空的就没有语言功能，只是普通编辑
    zls: []const u8 = "",
    /// zig.exe 的路径（宿主用 zig_toolchain.locate 按项目要求的版本找）；空的就用 PATH 里的 zig
    zig: []const u8 = "",
    /// 构建命令跑的步骤（`zig build <步骤>`）；空的是默认步骤
    build_step: []const u8 = "",
    /// codelldb.exe 的路径（宿主按 %LOCALAPPDATA%\my-agent-tools\adapters\codelldb 填）；空的就不能调试
    codelldb: []const u8 = "",
    /// 调试时编译的步骤（只编译不运行的 build-<名字>），“调试”视图里还能改
    debug_step: []const u8 = "",
};

const Symbol = struct { name: []const u8, detail: []const u8, line: u32, col: u32, depth: u32 };
const Ref = struct { path: []const u8, line: u32, col: u32 };

pub const State = struct {
    gpa: std.mem.Allocator,
    reg: *ide.Registry,
    servers: *lsp.Servers,
    client: ?*lsp.Client = null,
    zls: []const u8 = "",
    /// 工作区的绝对路径（realPathFileAlloc 给的带 0 结尾，释放时也要按它）
    root: [:0]u8,
    /// 打开的 Zig 文档（路径 → 文档）：答复按路径找
    docs: std.StringHashMapUnmanaged(*editor.Doc) = .empty,
    /// 大纲：哪个文档的哪个版本、符号（在自己的 arena 里）
    outline_for: ?[2]u64 = null,
    outline_arena: std.heap.ArenaAllocator,
    outline: []const Symbol = &.{},
    /// 文件结构（Ctrl+F12）要的符号还在路上：答复来了就弹跳转框
    structure_pending: bool = false,
    /// 引用的结果
    refs_arena: std.heap.ArenaAllocator,
    refs: []const Ref = &.{},
    refs_title: []const u8 = "",
    /// 改名：对话框开着、新名字、对哪个文档的哪里
    rename_open: bool = false,
    rename_text: std.ArrayList(u8) = .empty,
    rename_at: u32 = 0,
    /// 断点：路径 → 行（从 0 起）的集合；调试时交给调试器，程序停在哪里由调试插件设
    breakpoints: std.ArrayList(Breakpoint) = .empty,
    stopped_at: ?Breakpoint = null,
    /// 构建：正在跑 / 上一次的任务、用的 zig 和步骤
    task: ?*build_task.Task = null,
    zig: []const u8 = "zig",
    build_step: []const u8 = "",
    build_started: f64 = 0,
    /// 调试（debug.zig）、运行配置和运行（run.zig）
    debug: debug_mod.Debug,
    run: run_mod.Run,
    /// 叫醒界面的函数（后台构建有输出时）
    wake: ?*const fn () void = null,
    /// 登记的外部库的字串（要活得比登记久）
    lib_arena: std.heap.ArenaAllocator,

    pub const Breakpoint = struct { path: []const u8, line: u32 };

    /// 请求的种类和上下文（堆上一份，回调里释放）
    /// hover_location：悬停时顺便问定义在哪，浮层底下显示文件（同 IDEA）
    /// signature / highlight / code_action：参数信息、用法高亮、意图动作（assist.zig）
    const Kind = enum { hover, hover_location, completion, definition, references, rename, format, symbols, semantic, signature, highlight, code_action };
    const Req = struct { s: *State, kind: Kind, path: []u8, at: u32, version: u64 = 0 };

    /// 对文档 path 的 at 处发一个请求（text 是文档现在的字，换算行列用）
    pub fn ask(s: *State, kind: Kind, path: []const u8, at: u32, text: []const u8) void {
        const c = s.client orelse return;
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const uri = c.uriOf(a, path) catch return;
        const req = s.gpa.create(Req) catch return;
        req.* = .{ .s = s, .kind = kind, .path = s.gpa.dupe(u8, path) catch {
            s.gpa.destroy(req);
            return;
        }, .at = at };
        if (s.docs.get(path)) |d| req.version = d.version;
        const pos = text_mod.positionOf(text, at);
        const doc = .{ .uri = uri };
        const cb: lsp.Callback = .of(req, onResponse);
        const sent = switch (kind) {
            .hover => c.request("textDocument/hover", .{ .textDocument = doc, .position = pos }, cb),
            .completion => c.request("textDocument/completion", .{ .textDocument = doc, .position = pos }, cb),
            .definition, .hover_location => c.request("textDocument/definition", .{ .textDocument = doc, .position = pos }, cb),
            .references => c.request("textDocument/references", .{ .textDocument = doc, .position = pos, .context = .{ .includeDeclaration = true } }, cb),
            .rename => c.request("textDocument/rename", .{ .textDocument = doc, .position = pos, .newName = s.rename_text.items }, cb),
            .format => c.request("textDocument/formatting", .{ .textDocument = doc, .options = .{ .tabSize = 4, .insertSpaces = true } }, cb),
            .symbols => c.request("textDocument/documentSymbol", .{ .textDocument = doc }, cb),
            .semantic => c.request("textDocument/semanticTokens/full", .{ .textDocument = doc }, cb),
            .signature => c.request("textDocument/signatureHelp", .{ .textDocument = doc, .position = pos }, cb),
            .highlight => c.request("textDocument/documentHighlight", .{ .textDocument = doc, .position = pos }, cb),
            // ZLS 自己跑 ast-check 找要修的，不看请求里的诊断（筛光标处的在 assist.actions）
            .code_action => c.request("textDocument/codeAction", .{ .textDocument = doc, .range = .{ .start = pos, .end = pos }, .context = .{ .diagnostics = [0]u32{} } }, cb),
        };
        sent catch {
            s.gpa.free(req.path);
            s.gpa.destroy(req);
        };
    }

    fn onResponse(req: *Req, r: lsp.Response) void {
        const s = req.s;
        defer {
            s.gpa.free(req.path);
            s.gpa.destroy(req);
        }
        const d = s.docs.get(req.path);
        if (req.kind == .semantic) if (d) |doc| {
            doc.sem_pending = false;
        };
        if (r.err != null) return;
        switch (req.kind) {
            .semantic => if (d) |doc| if (s.client) |c| editor.takeSemantic(doc, c, req.version, r.result),
            .hover => if (d) |doc| editor.takeHover(doc, s.gpa, req.at, r.result),
            .hover_location => if (d) |doc| s.takeHoverLocation(doc, req.at, r.result),
            .completion => if (d) |doc| editor.takeCompletion(doc, r.result),
            .definition => s.jump(r.result),
            .references => s.takeRefs(r.result),
            .symbols => if (d) |doc| s.takeSymbols(doc, r.result),
            .format => if (d) |doc| if (r.result == .array) s.applyEdits(doc, r.result),
            .rename => s.applyWorkspaceEdit(r.result),
            .signature => if (d) |doc| editor.takeSignature(doc, req.at, r.result),
            .highlight => if (d) |doc| editor.takeUsages(doc, req.version, req.at, r.result),
            .code_action => if (d) |doc| editor.takeActions(doc, req.version, req.at, r.result),
        }
    }

    /// 跳到定义：Location / Location[] / LocationLink[] 的第一个
    fn jump(s: *State, result: std.json.Value) void {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const loc = locationOf(arena.allocator(), s.root, switch (result) {
            .array => |arr| if (arr.items.len > 0) arr.items[0] else return,
            else => result,
        }) orelse return;
        s.reg.requestOpenAt(loc.path, .{ loc.line + 1, loc.col + 1 });
    }

    /// 悬停处的定义在哪个文件：工作区里的写相对路径，外部库里的写“库名/路径”；就在这个文件里的不写
    fn takeHoverLocation(s: *State, d: *editor.Doc, at: u32, result: std.json.Value) void {
        if (d.hover_asked == null or d.hover_asked.? != at) return;
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const loc = locationOf(a, s.root, switch (result) {
            .array => |arr| if (arr.items.len > 0) arr.items[0] else return,
            else => result,
        }) orelse return;
        // 两边都是 relativize 过的（工作区里相对、用 /）
        if (std.mem.eql(u8, loc.path, d.path)) return;
        const shown = s.reg.libraryPath(a, loc.path) orelse loc.path;
        d.hover_location.clearRetainingCapacity();
        d.hover_location.appendSlice(s.gpa, shown) catch {};
    }

    fn takeRefs(s: *State, result: std.json.Value) void {
        if (result != .array) return;
        _ = s.refs_arena.reset(.retain_capacity);
        const a = s.refs_arena.allocator();
        var out: std.ArrayList(Ref) = .empty;
        for (result.array.items) |v| if (locationOf(a, s.root, v)) |loc| out.append(a, loc) catch break;
        s.refs = out.items;
        s.refs_title = a.print("{d} 处引用", .{out.items.len}) catch "";
    }

    fn takeSymbols(s: *State, d: *editor.Doc, result: std.json.Value) void {
        if (result != .array) return;
        _ = s.outline_arena.reset(.retain_capacity);
        const a = s.outline_arena.allocator();
        var out: std.ArrayList(Symbol) = .empty;
        flattenSymbols(a, &out, result.array.items, 0);
        s.outline = out.items;
        if (s.structure_pending) {
            s.structure_pending = false;
            s.showStructure(d);
        }
    }

    /// 文件结构的跳转框（同 IDEA 的 File Structure 弹窗）：每个符号一项，下面一行是它在哪个声明里、第几行
    fn showStructure(s: *State, d: *editor.Doc) void {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var places: std.ArrayList(ide.Place) = .empty;
        var parents: std.ArrayList([]const u8) = .empty;
        for (s.outline) |sym| {
            parents.shrinkRetainingCapacity(@min(parents.items.len, sym.depth));
            const owner = if (parents.items.len > 0) parents.items[parents.items.len - 1] else "";
            const detail = if (owner.len > 0) a.print("{s} · 第 {d} 行", .{ owner, sym.line + 1 }) catch "" else a.print("第 {d} 行", .{sym.line + 1}) catch "";
            places.append(a, .{ .label = sym.name, .detail = detail, .path = d.path, .line = sym.line + 1, .column = sym.col + 1, .icon = &kit.lucide.box }) catch return;
            parents.append(a, sym.name) catch return;
        }
        s.reg.pickPlace("文件结构", places.items);
    }

    fn applyEdits(s: *State, d: *editor.Doc, edits: std.json.Value) void {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const list = std.json.parseFromValueLeaky([]text_mod.Edit, arena.allocator(), edits, .{ .ignore_unknown_fields = true }) catch return;
        if (list.len == 0) return;
        // 当前文档：改好的整篇交给编辑器（replace_with），算一步用户修改：能撤销、改到的行闪一下，
        // 版本、didChange、有改动由编辑器那边跟上；别的开着的文档直接改（它们没在画）
        if (s.activeDoc() == d) {
            var next: std.ArrayList(u8) = .empty;
            next.appendSlice(s.gpa, d.text.items) catch return;
            text_mod.apply(s.gpa, &next, list) catch {
                next.deinit(s.gpa);
                return;
            };
            if (d.pending) |p| s.gpa.free(p);
            d.pending = next.toOwnedSlice(s.gpa) catch null;
            return;
        }
        text_mod.apply(s.gpa, &d.text, list) catch return;
        d.version += 1;
        d.cmp_asked = null;
        if (s.client) |c| c.didChange(d.path, d.text.items) catch {};
        if (s.reg.active) |doc| if (doc.state == @as(*anyopaque, @ptrCast(d))) {
            doc.dirty = true;
        };
    }

    /// 改名的结果（WorkspaceEdit）：开着的文档直接改（标成有改动），没开的文件先打开再改（下一帧到）
    pub fn applyWorkspaceEdit(s: *State, result: std.json.Value) void {
        if (result != .object) return;
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        if (result.object.get("changes")) |changes| if (changes == .object) {
            var it = changes.object.iterator();
            while (it.next()) |e| s.editFile(a, e.key_ptr.*, e.value_ptr.*);
        };
        if (result.object.get("documentChanges")) |dc| if (dc == .array) for (dc.array.items) |change| {
            if (change != .object) continue;
            const td = change.object.get("textDocument") orelse continue;
            if (td != .object) continue;
            const uri = td.object.get("uri") orelse continue;
            if (uri == .string) s.editFile(a, uri.string, change.object.get("edits") orelse continue);
        };
    }

    fn editFile(s: *State, a: std.mem.Allocator, uri: []const u8, edits: std.json.Value) void {
        const abs = lsp.pathFromUri(a, uri) catch return;
        const rel = text_mod.relativize(a, s.root, abs) catch return;
        if (s.docs.get(rel)) |d| return s.applyEdits(d, edits);
        // 没开着：直接改磁盘上的文件（自己定的：改名要一次改完全部引用，不等文件打开）
        const io = std.Io.Threaded.global_single_threaded.io();
        const bytes = std.Io.Dir.cwd().readFileAlloc(io, abs, a, .limited(16 << 20)) catch return;
        var text: std.ArrayList(u8) = .empty;
        text.appendSlice(a, bytes) catch return;
        const list = std.json.parseFromValueLeaky([]text_mod.Edit, a, edits, .{ .ignore_unknown_fields = true }) catch return;
        text_mod.apply(a, &text, list) catch return;
        std.Io.Dir.cwd().writeFile(io, .{ .sub_path = abs, .data = text.items }) catch {};
    }

    /// 开关一个断点（在调试就告诉调试器）
    pub fn toggleBreakpoint(s: *State, path: []const u8, line: u32) void {
        defer s.debug.syncBreakpoints(s, path);
        for (s.breakpoints.items, 0..) |b, i| if (b.line == line and std.mem.eql(u8, b.path, path)) {
            s.gpa.free(b.path);
            _ = s.breakpoints.orderedRemove(i);
            return;
        };
        const owned = s.gpa.dupe(u8, path) catch return;
        s.breakpoints.append(s.gpa, .{ .path = owned, .line = line }) catch s.gpa.free(owned);
    }

    /// 输出里的一行带着 `路径:行:列` 就打开那里（工作区里的路径换成相对的，和标签一致）
    pub fn openLocation(s: *State, text: []const u8) void {
        const loc = toolchain.diagnostics.findLocation(text) orelse return;
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const rel = text_mod.relativize(arena.allocator(), s.root, loc.path) catch loc.path;
        s.reg.requestOpenAt(rel, .{ loc.line, @max(loc.col, 1) });
    }

    /// 这个文档的行号栏标记：断点和程序停在的行
    pub fn markersFor(s: *State, a: std.mem.Allocator, path: []const u8) []const CE.Marker {
        var out: std.ArrayList(CE.Marker) = .empty;
        for (s.breakpoints.items) |b| if (std.mem.eql(u8, b.path, path)) out.append(a, .{ .line = b.line, .kind = .breakpoint }) catch break;
        if (s.stopped_at) |p| if (std.mem.eql(u8, p.path, path)) out.append(a, .{ .line = p.line, .kind = .current }) catch {};
        return out.items;
    }

    /// 改名的对话框（当前 Zig 文档的编辑器每帧画）
    pub fn renameDialog(s: *State, g: *kit.Gui, d: *editor.Doc) void {
        if (!s.rename_open) return;
        if (g.dialog("改名", &s.rename_open, .{ .description = "把这个名字和它的所有引用换成：", .confirm = true, .confirm_text = "改名" })) |dlg| {
            defer dlg.end();
            _ = g.textField("新名字", &s.rename_text, .{});
            if (dlg.confirmed and s.rename_text.items.len > 0) s.ask(.rename, d.path, s.rename_at, d.text.items);
        }
    }

    fn activeDoc(s: *State) ?*editor.Doc {
        const doc = s.reg.active orelse return null;
        var it = s.docs.valueIterator();
        while (it.next()) |d| if (@as(*anyopaque, @ptrCast(d.*)) == doc.state) return d.*;
        return null;
    }

    // ─── 命令 ───

    fn cmdRename(s: *State, _: void) void {
        const d = s.activeDoc() orelse return;
        const w = @import("ui").text_edit.wordAt(d.text.items, d.caret);
        s.rename_text.clearRetainingCapacity();
        s.rename_text.appendSlice(s.gpa, d.text.items[w[0]..w[1]]) catch return;
        s.rename_at = d.caret;
        s.rename_open = true;
    }
    fn cmdFormat(s: *State, _: void) void {
        const d = s.activeDoc() orelse return;
        s.ask(.format, d.path, 0, d.text.items);
    }
    fn cmdReferences(s: *State, _: void) void {
        const d = s.activeDoc() orelse return;
        s.ask(.references, d.path, d.caret, d.text.items);
    }
    /// 构建：跑 `zig build [步骤]`（还在跑的先停掉），把构建面板切出来
    fn cmdBuild(s: *State, _: void) void {
        if (s.task) |t| t.deinit();
        s.task = null;
        const argv: []const []const u8 = if (s.build_step.len > 0) &.{ s.zig, "build", s.build_step } else &.{ s.zig, "build" };
        s.task = build_task.Task.start(s.gpa, argv, s.root, lsp.Plugin.wake) catch |err| blk: {
            std.log.warn("zig build: {t}", .{err});
            break :blk null;
        };
        s.reg.revealView("zig.build");
    }

    /// Ctrl+F12：文件结构（先问一遍符号，答复来了再弹框）
    fn cmdFileStructure(s: *State, _: void) void {
        const d = s.activeDoc() orelse return;
        s.structure_pending = true;
        s.ask(.symbols, d.path, 0, d.text.items);
    }
    fn cmdNextError(s: *State, _: void) void {
        s.jumpToProblem(true);
    }
    fn cmdPrevError(s: *State, _: void) void {
        s.jumpToProblem(false);
    }
    /// F2 / Shift+F2：光标跳到当前文件里下一个 / 上一个问题（错误优先，没有错误时是警告；到头了绕回来，同 IDEA）
    fn jumpToProblem(s: *State, forward: bool) void {
        const doc = s.reg.active orelse return;
        _ = s.activeDoc() orelse return;
        const c = s.client orelse return;
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const all = c.diagnosticsFor(arena.allocator(), doc.path);
        const has_err = for (all) |x| {
            if (x.severity == .err) break true;
        } else false;
        const here = [2]u32{ doc.line - 1, doc.column - 1 };
        var best: ?[2]u32 = null;
        var wrap: ?[2]u32 = null;
        for (all) |x| {
            if (has_err and x.severity != .err) continue;
            const at = [2]u32{ x.range.start.line, x.range.start.character };
            const after = at[0] > here[0] or (at[0] == here[0] and at[1] > here[1]);
            const before = at[0] < here[0] or (at[0] == here[0] and at[1] < here[1]);
            const less = struct {
                fn f(p: [2]u32, q: [2]u32) bool {
                    return p[0] < q[0] or (p[0] == q[0] and p[1] < q[1]);
                }
            }.f;
            if (forward) {
                if (after and (best == null or less(at, best.?))) best = at;
                if (wrap == null or less(at, wrap.?)) wrap = at;
            } else {
                if (before and (best == null or less(best.?, at))) best = at;
                if (wrap == null or less(wrap.?, at)) wrap = at;
            }
        }
        const to = best orelse wrap orelse return;
        doc.goto = .{ to[0] + 1, to[1] + 1 };
    }

    /// Ctrl+B：光标处跳到声明
    fn cmdGotoDeclaration(s: *State, _: void) void {
        const d = s.activeDoc() orelse return;
        s.ask(.definition, d.path, d.caret, d.text.items);
    }
    /// Ctrl+Q：光标处的快速文档（和悬停是同一个弹层，光标一动就关）
    fn cmdQuickDoc(s: *State, _: void) void {
        const d = s.activeDoc() orelse return;
        d.quick_doc = d.caret;
        d.hover_asked = d.caret;
        d.hover_text.clearRetainingCapacity();
        d.hover_doc.clearRetainingCapacity();
        d.hover_location.clearRetainingCapacity();
        s.ask(.hover, d.path, d.caret, d.text.items);
        s.ask(.hover_location, d.path, d.caret, d.text.items);
    }
    /// Ctrl+P：光标处的参数信息（不在调用里时 ZLS 答 null，什么也不显示）
    fn cmdParameterInfo(s: *State, _: void) void {
        const d = s.activeDoc() orelse return;
        d.sig_open = true;
        d.sig_asked = null;
    }
    /// 显示意图动作（菜单里的入口；编辑器里按 Alt+Enter 是同一件事）
    fn cmdShowActions(s: *State, _: void) void {
        const d = s.activeDoc() orelse return;
        s.ask(.code_action, d.path, d.caret, d.text.items);
    }
    /// Ctrl+F8：开关光标所在行的断点
    fn cmdToggleBreakpoint(s: *State, _: void) void {
        const d = s.activeDoc() orelse return;
        s.toggleBreakpoint(d.path, text_mod.positionOf(d.text.items, d.caret).line);
    }
    fn cmdRun(s: *State, _: void) void {
        s.run.run(s);
    }
    fn cmdEditConfig(s: *State, _: void) void {
        if (s.run.current() != null) s.run.edit_open = true;
    }
    fn cmdDebugStart(s: *State, _: void) void {
        s.debug.start(s);
    }
    fn cmdRerun(s: *State, _: void) void {
        s.debug.rerun(s);
    }
    fn cmdResume(s: *State, _: void) void {
        s.debug.@"resume"();
    }
    /// Ctrl+F2：停掉调试和运行
    fn cmdStop(s: *State, _: void) void {
        s.debug.stop(s);
        s.run.stop();
    }
    fn cmdDebugPause(s: *State, _: void) void {
        s.debug.pause();
    }
    fn cmdStepOver(s: *State, _: void) void {
        s.debug.step(.next);
    }
    fn cmdStepIn(s: *State, _: void) void {
        s.debug.step(.stepIn);
    }
    fn cmdStepOut(s: *State, _: void) void {
        s.debug.step(.stepOut);
    }
    fn tickDebug(s: *State, _: void) void {
        s.run.tick(s);
        s.debug.tick(s);
    }
    fn drawDebug(s: *State, g: *kit.Gui) void {
        s.debug.drawWindow(s, g);
    }
    fn drawRun(s: *State, g: *kit.Gui) void {
        s.run.drawView(s, g);
    }
    fn drawRunWidget(s: *State, g: *kit.Gui) void {
        s.run.drawWidget(s, g);
    }
    /// 状态栏右边（同 IDEA）：行:列、换行符、编码、语言服务器的状态
    fn drawStatus(s: *State, g: *kit.Gui) void {
        const row = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .md } });
        defer row.end();
        // 当前文档不是 Zig 的（通用编辑器自己显示）就不画
        const d = s.activeDoc() orelse return;
        {
            const t = d.text.items;
            const caret = @min(d.caret, t.len);
            const line_start = if (std.mem.findScalarLast(u8, t[0..caret], '\n')) |i| i + 1 else 0;
            const line = std.mem.countScalar(u8, t[0..line_start], '\n') + 1;
            const col = (std.unicode.utf8CountCodepoints(t[line_start..caret]) catch (caret - line_start)) + 1;
            _ = g.text(g.core.fmt("{d}:{d}", .{ line, col }), .{ .size = .sm, .tone = .muted });
            _ = g.text(if (s.reg.active != null and s.reg.active.?.crlf) "CRLF" else "LF", .{ .size = .sm, .tone = .muted });
            _ = g.text("UTF-8", .{ .size = .sm, .tone = .muted });
        }
        _ = g.text(if (s.client == null) "Zig（没有 ZLS）" else "Zig · ZLS", .{ .size = .sm, .tone = .muted });
    }

    fn cmdRestart(s: *State, _: void) void {
        s.stopServer();
        s.startServer();
    }

    fn startServer(s: *State) void {
        if (s.zls.len == 0) return;
        // 告诉 ZLS 用哪个 zig：不给它就去 PATH 里找，这台机器 PATH 里没有 zig（从桌面启动时一定没有），
        // 找不到就没有标准库、跑不了 build.zig 拿模块表：@import("ui") 这类是 unknown、跳不到定义
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        var config: std.json.ObjectMap = .empty;
        if (s.zig.len > 0) config.put(arena.allocator(), "zig_exe_path", .{ .string = s.zig }) catch {};
        s.client = s.servers.start(&.{s.zls}, s.root, .{ .object = config }) catch |err| blk: {
            std.log.warn("zls: {t}", .{err});
            break :blk null;
        };
        // 重启后已经开着的文档重新打开
        if (s.client) |c| {
            var it = s.docs.valueIterator();
            while (it.next()) |d| c.didOpen(d.*.path, "zig", d.*.text.items) catch {};
        }
    }

    fn stopServer(s: *State) void {
        if (s.client) |c| s.servers.stop(c);
        s.client = null;
    }

    // ─── 视图 ───

    /// 问题：所有文件的诊断，点一条跳过去
    fn drawProblems(s: *State, g: *kit.Gui) void {
        const c = s.client orelse {
            _ = g.text(if (s.zls.len == 0) "没有找到 ZLS，Zig 的语言功能不可用" else "ZLS 没有启动", .{ .tone = .muted, .size = .sm });
            return;
        };
        const area = g.scrollArea(.{ .layout = .{ .grow = .on, .min_height = .none } });
        defer area.end();
        const a = g.core.arena();
        var n: usize = 0;
        for (c.diagnostics.keys(), c.diagnostics.values()) |abs, v| for (v.items, 0..) |d, k| {
            n += 1;
            const rel = text_mod.relativize(a, s.root, abs) catch continue;
            _ = g.core.key(std.hash.Wyhash.hash(k, abs));
            const label = g.core.fmt("{s}:{d}:{d}  {s}", .{ rel, d.range.start.line + 1, d.range.start.character + 1, d.message });
            const icon = if (d.severity == .err) &kit.lucide.circle_x else &kit.lucide.triangle_alert;
            if (g.button(label, .{ .variant = .ghost, .size = .sm, .icon = icon, .tone = if (d.severity == .err) .danger else .neutral, .layout = .{ .justify = .start, .width = .fill } }).clicked)
                s.reg.requestOpenAt(rel, .{ d.range.start.line + 1, d.range.start.character + 1 });
        };
        if (n == 0) _ = g.text("没有问题", .{ .tone = .muted, .size = .sm });
    }

    /// 给 agent 的（ide_diagnostics）：ZLS 推来的诊断
    fn collectProblems(s: *State, q: ide.ProblemQuery) void {
        const c = s.client orelse return;
        for (c.diagnostics.keys(), c.diagnostics.values()) |abs, v| for (v.items) |d| {
            q.out.append(q.a, .{
                .path = abs,
                .line = d.range.start.line + 1,
                .column = d.range.start.character + 1,
                .severity = switch (d.severity) {
                    .err => .err,
                    .warning => .warning,
                    else => .info,
                },
                .message = d.message,
                .source = "zls",
            }) catch return;
        };
    }

    /// 大纲：当前 Zig 文档的符号（文档或版本变了再问），按层级缩进，点了跳过去
    fn drawOutline(s: *State, g: *kit.Gui) void {
        const d = s.activeDoc() orelse {
            _ = g.text("打开一个 Zig 文件看它的大纲", .{ .tone = .muted, .size = .sm });
            return;
        };
        const key: [2]u64 = .{ std.hash.Wyhash.hash(0, d.path), d.version };
        if (s.outline_for == null or s.outline_for.?[0] != key[0] or s.outline_for.?[1] != key[1]) {
            s.outline_for = key;
            s.ask(.symbols, d.path, 0, d.text.items);
        }
        const area = g.scrollArea(.{ .layout = .{ .grow = .on, .min_height = .none } });
        defer area.end();
        for (s.outline, 0..) |sym, i| {
            _ = g.core.key(i);
            const row = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center } });
            if (sym.depth > 0) g.flex(.{ .raw = .{ .width_px = @as(f32, @floatFromInt(sym.depth)) * 12 } }).end();
            const clicked = g.button(sym.name, .{ .variant = .ghost, .size = .sm, .tone = .neutral, .layout = .{ .grow = .on, .justify = .start } }).clicked;
            row.end();
            if (clicked) s.reg.requestOpenAt(d.path, .{ sym.line + 1, sym.col + 1 });
        }
    }

    /// 构建：状态（在跑 / 成功 / 失败）、编译错误（点一条跳过去）、输出的最后几十行
    fn drawBuild(s: *State, g: *kit.Gui) void {
        const t = s.task orelse {
            _ = g.text("按 Ctrl+Shift+B 跑 zig build", .{ .tone = .muted, .size = .sm });
            return;
        };
        const a = g.core.arena();
        const finished = t.done();
        if (!finished) g.core.wakeAt(g.input().time + 0.25);
        const status = if (!finished) "正在构建……" else if (t.exit == 0) "构建成功" else g.core.fmt("构建失败（退出码 {d}）", .{t.exit orelse 255});
        _ = g.text(status, .{ .size = .sm, .weight = .medium, .tone = if (!finished) .muted else if (t.exit == 0) .success else .danger });
        const log = t.output(a);
        const area = g.scrollArea(.{ .layout = .{ .grow = .on, .min_height = .none } });
        defer area.end();
        for (build_task.errors(a, log), 0..) |e, i| {
            _ = g.core.key(i);
            const rel = text_mod.relativize(a, s.root, e.path) catch continue;
            const label = g.core.fmt("{s}:{d}:{d}  {s}", .{ rel, e.line, e.col, e.message });
            if (g.button(label, .{ .variant = .ghost, .size = .sm, .icon = if (e.kind == .err) &kit.lucide.circle_x else &kit.lucide.info, .tone = if (e.kind == .err) .danger else .neutral, .layout = .{ .justify = .start, .width = .fill } }).clicked)
                s.reg.requestOpenAt(rel, .{ e.line, e.col });
        }
        // 输出的最后 60 行（等宽）
        var start: usize = log.len;
        var lines: usize = 0;
        while (start > 0 and lines < 60) {
            start -= 1;
            if (log[start] == '\n') lines += 1;
        }
        if (log.len > 0) _ = g.text(std.mem.trim(u8, log[start..], "\r\n"), .{ .size = .sm, .tone = .muted, .text = .{ .family = .mono } });
    }

    /// 引用：上一次找引用的结果，点一条跳过去
    fn drawReferences(s: *State, g: *kit.Gui) void {
        if (s.refs_title.len == 0) {
            _ = g.text("在一个名字上按 Shift+F12 找它的引用", .{ .tone = .muted, .size = .sm });
            return;
        }
        _ = g.text(s.refs_title, .{ .size = .sm, .tone = .muted });
        const area = g.scrollArea(.{ .layout = .{ .grow = .on, .min_height = .none } });
        defer area.end();
        for (s.refs, 0..) |r, i| {
            _ = g.core.key(i);
            if (g.button(g.core.fmt("{s}:{d}:{d}", .{ r.path, r.line + 1, r.col + 1 }), .{ .variant = .ghost, .size = .sm, .tone = .neutral, .layout = .{ .justify = .start, .width = .fill } }).clicked)
                s.reg.requestOpenAt(r.path, .{ r.line + 1, r.col + 1 });
        }
    }
};

fn locationOf(a: std.mem.Allocator, root: []const u8, v: std.json.Value) ?Ref {
    if (v != .object) return null;
    const uri = v.object.get("uri") orelse v.object.get("targetUri") orelse return null;
    const range = v.object.get("range") orelse v.object.get("targetSelectionRange") orelse return null;
    if (uri != .string) return null;
    const r = std.json.parseFromValueLeaky(lsp.Range, a, range, .{ .ignore_unknown_fields = true }) catch return null;
    const abs = lsp.pathFromUri(a, uri.string) catch return null;
    return .{ .path = text_mod.relativize(a, root, abs) catch return null, .line = r.start.line, .col = r.start.character };
}

fn flattenSymbols(a: std.mem.Allocator, out: *std.ArrayList(Symbol), items: []const std.json.Value, depth: u32) void {
    for (items) |v| {
        if (v != .object) continue;
        const nm = v.object.get("name") orelse continue;
        if (nm != .string) continue;
        const sel = v.object.get("selectionRange") orelse v.object.get("range") orelse continue;
        const r = std.json.parseFromValueLeaky(lsp.Range, a, sel, .{ .ignore_unknown_fields = true }) catch continue;
        out.append(a, .{ .name = a.dupe(u8, nm.string) catch return, .detail = "", .line = r.start.line, .col = r.start.character, .depth = depth }) catch return;
        if (v.object.get("children")) |ch| if (ch == .array) flattenSymbols(a, out, ch.array.items, depth + 1);
    }
}

pub fn init(self: *State, ctx: kernel.Ctx(@This()), config: Config) !void {
    const gpa = ctx.gpa();
    const io = std.Io.Threaded.global_single_threaded.io();
    self.* = .{
        .gpa = gpa,
        .reg = ctx.get(ide.Registry),
        .servers = ctx.get(lsp.Servers),
        .zls = config.zls,
        .zig = if (config.zig.len > 0) config.zig else "zig",
        .build_step = config.build_step,
        .root = try std.Io.Dir.cwd().realPathFileAlloc(io, ".", gpa),
        .outline_arena = .init(gpa),
        .refs_arena = .init(gpa),
        .debug = .{ .sessions = ctx.get(dap.Sessions), .codelldb = config.codelldb },
        .run = .{ .arena = .init(gpa), .preferred = config.debug_step },
        .wake = lsp.Plugin.wake,
        .lib_arena = .init(gpa),
    };
    self.run.start(self);
    self.startServer();
    const reg = self.reg;
    // 外部库（项目树的“外部库”下列出来）：标准库和 build.zig.zon 取到了的依赖
    const la = self.lib_arena.allocator();
    for (toolchain.locate.libraries(la, io, self.zig, self.root)) |lib|
        try reg.addLibraryRoot(ctx.scope, .{ .id = try la.print("zig.lib.{s}", .{lib.name}), .title = lib.name, .path = lib.path });
    try reg.addEditor(ctx.scope, .{ .id = "zig", .extensions = &.{ "zig", "zon" }, .ctx = self, .open = editor.open, .draw = editor.draw, .close = editor.close, .contents = editor.contents, .replace = editor.replace });
    // 工具窗口：名字、位置和 Alt+数字同 IntelliJ IDEA
    try reg.addView(ctx.scope, .{ .id = "zig.outline", .title = "结构", .icon = &kit.lucide.list_tree, .hotkey = .parse("Alt+7"), .draw = .of(self, State.drawOutline) });
    try reg.addView(ctx.scope, .{ .id = "zig.references", .title = "查找", .location = .bottom, .icon = &kit.lucide.search, .hotkey = .parse("Alt+3"), .draw = .of(self, State.drawReferences) });
    try reg.addView(ctx.scope, .{ .id = "zig.run", .title = "运行", .location = .bottom, .icon = &kit.lucide.play, .hotkey = .parse("Alt+4"), .draw = .of(self, State.drawRun) });
    try reg.addView(ctx.scope, .{ .id = "zig.debug", .title = "调试", .location = .bottom, .icon = &kit.lucide.bug, .hotkey = .parse("Alt+5"), .draw = .of(self, State.drawDebug) });
    try reg.addView(ctx.scope, .{ .id = "zig.problems", .title = "问题", .location = .bottom, .icon = &kit.lucide.circle_alert, .hotkey = .parse("Alt+6"), .draw = .of(self, State.drawProblems) });
    try reg.addView(ctx.scope, .{ .id = "zig.build", .title = "构建", .location = .bottom, .icon = &kit.lucide.hammer, .draw = .of(self, State.drawBuild) });
    try reg.addToolbar(ctx.scope, .{ .id = "zig.run", .draw = .of(self, State.drawRunWidget) });
    try reg.addStatus(ctx.scope, .{ .id = "zig.status", .side = .right, .draw = .of(self, State.drawStatus) });
    try reg.addProblems(ctx.scope, .{ .id = "zig.zls", .collect = .of(self, State.collectProblems) });
    try reg.addTick(ctx.scope, .{ .id = "zig.debug", .run = .of(self, State.tickDebug) });
    // 命令：菜单和快捷键同 IntelliJ IDEA 的 Windows 默认键位
    const Cmd = struct { id: []const u8, label: []const u8, group: []const u8, key: ?[]const u8 = null, icon: ?*const @import("ui").Vector = null, run: fn (*State, void) void };
    inline for ([_]Cmd{
        .{ .id = "zig.references", .label = "查找用法", .group = "编辑", .key = "Alt+F7", .icon = &kit.lucide.search, .run = State.cmdReferences },
        .{ .id = "zig.quick_doc", .label = "快速文档", .group = "视图", .key = "Ctrl+Q", .icon = &kit.lucide.book_open, .run = State.cmdQuickDoc },
        .{ .id = "zig.parameter_info", .label = "参数信息", .group = "视图", .key = "Ctrl+P", .icon = &kit.lucide.parentheses, .run = State.cmdParameterInfo },
        .{ .id = "zig.show_actions", .label = "显示意图动作（Alt+Enter）", .group = "代码", .icon = &kit.lucide.lightbulb, .run = State.cmdShowActions },
        .{ .id = "zig.goto_declaration", .label = "声明或用法", .group = "导航", .key = "Ctrl+B", .run = State.cmdGotoDeclaration },
        .{ .id = "zig.file_structure", .label = "文件结构", .group = "导航", .key = "Ctrl+F12", .icon = &kit.lucide.list_tree, .run = State.cmdFileStructure },
        .{ .id = "zig.next_error", .label = "下一个问题", .group = "导航", .key = "F2", .run = State.cmdNextError },
        .{ .id = "zig.prev_error", .label = "上一个问题", .group = "导航", .key = "Shift+F2", .run = State.cmdPrevError },
        .{ .id = "zig.format", .label = "重新格式化代码", .group = "代码", .key = "Ctrl+Alt+L", .run = State.cmdFormat },
        .{ .id = "zig.rename", .label = "重命名…", .group = "重构", .key = "Shift+F6", .run = State.cmdRename },
        .{ .id = "zig.build", .label = "构建项目", .group = "构建", .key = "Ctrl+F9", .icon = &kit.lucide.hammer, .run = State.cmdBuild },
        .{ .id = "zig.run", .label = "运行", .group = "运行", .key = "Shift+F10", .icon = &kit.lucide.play, .run = State.cmdRun },
        .{ .id = "zig.debug.start", .label = "调试", .group = "运行", .key = "Shift+F9", .icon = &kit.lucide.bug, .run = State.cmdDebugStart },
        .{ .id = "zig.debug.rerun", .label = "重新运行调试", .group = "运行", .key = "Ctrl+F5", .icon = &kit.lucide.rotate_ccw, .run = State.cmdRerun },
        .{ .id = "zig.stop", .label = "停止", .group = "运行", .key = "Ctrl+F2", .icon = &kit.lucide.square, .run = State.cmdStop },
        .{ .id = "zig.debug.resume", .label = "继续程序", .group = "运行", .key = "F9", .run = State.cmdResume },
        .{ .id = "zig.debug.pause", .label = "暂停程序", .group = "运行", .icon = &kit.lucide.pause, .run = State.cmdDebugPause },
        .{ .id = "zig.debug.next", .label = "单步跳过", .group = "运行", .key = "F8", .run = State.cmdStepOver },
        .{ .id = "zig.debug.stepIn", .label = "单步进入", .group = "运行", .key = "F7", .run = State.cmdStepIn },
        .{ .id = "zig.debug.stepOut", .label = "单步跳出", .group = "运行", .key = "Shift+F8", .run = State.cmdStepOut },
        .{ .id = "zig.breakpoint", .label = "切换行断点", .group = "运行", .key = "Ctrl+F8", .run = State.cmdToggleBreakpoint },
        .{ .id = "zig.edit_config", .label = "编辑配置…", .group = "运行", .run = State.cmdEditConfig },
        .{ .id = "zig.restart", .label = "重启 ZLS", .group = "工具", .run = State.cmdRestart },
    }) |c| try reg.addCommand(ctx.scope, .{ .command = .{ .id = c.id, .label = c.label, .icon = c.icon, .hotkey = if (c.key) |k| .parse(k) else null, .group = c.group, .in_inputs = true }, .run = .of(self, c.run) });
}

pub fn deinit(self: *State, _: kernel.Ctx(@This())) void {
    self.stopServer();
    self.debug.deinit(self.gpa);
    self.run.deinit(self.gpa);
    if (self.task) |t| t.deinit();
    self.docs.deinit(self.gpa);
    self.outline_arena.deinit();
    self.refs_arena.deinit();
    self.rename_text.deinit(self.gpa);
    for (self.breakpoints.items) |b| self.gpa.free(b.path);
    self.breakpoints.deinit(self.gpa);
    self.gpa.free(self.root);
    self.lib_arena.deinit();
}

test {
    _ = text_mod;
    _ = @import("assist.zig");
    _ = debug_mod;
    _ = run_mod;
}
