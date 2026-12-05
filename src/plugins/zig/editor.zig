//! Zig 文档的编辑器（Zig 插件登记的 Editor，认 .zig / .zon）：代码编辑器加上 ZLS 的诊断、补全、悬停、跳到定义、语义高亮。
//! 语义高亮：版本变了且没有请求在路上时问 semanticTokens/full，答复的版本对得上才用（词法高亮先顶着）。
//! 文字一变就发 didChange（整篇）；补全按“光标前那个词的起点”缓存，起点变了再问 ZLS，答复来之前先给空的
//!（编辑器列表开着时每帧都问来源，答复到了就出来）。改名的对话框也画在这里（当前文档的编辑器每帧都画）。
const std = @import("std");
const kit = @import("kit");
const ui = @import("ui");
const ide = @import("ide");
const lsp = @import("lsp");
const text_mod = @import("text.zig");
const plugin = @import("root.zig");
const run_mod = @import("run.zig");
const assist = @import("assist.zig");
const CE = kit.code_editor;

pub const Doc = struct {
    state: *plugin.State,
    /// 相对工作区、用 / 的路径（和标签一致）
    path: []u8,
    text: std.ArrayList(u8) = .empty,
    lang: CE.Lang,
    /// 文字改过几次（大纲按它刷新）
    version: u64 = 0,
    /// 上一帧的光标（字节）：改名、找引用用
    caret: u32 = 0,
    /// 悬停：问过的位置、答复的文字
    hover_asked: ?u32 = null,
    hover_at: u32 = 0,
    hover_text: std.ArrayList(u8) = .empty,
    /// 悬停的说明（Markdown 里代码围栏外的文字）；hover_text 是围栏里的签名
    hover_doc: std.ArrayList(u8) = .empty,
    /// 悬停处的定义在哪个文件（给人看的路径，浮层底下显示）
    hover_location: std.ArrayList(u8) = .empty,
    /// Ctrl+Q 打开的快速文档在哪里（光标的字节）：光标一动就关
    quick_doc: ?u32 = null,
    /// 补全：问过的词起点和版本、答复的候选（在自己的 arena 里）
    cmp_asked: ?[2]u64 = null,
    cmp_arena: std.heap.ArenaAllocator,
    cmp_items: []const CE.Completion.Item = &.{},
    /// 语义着色：ZLS 的语义标记换成的字节范围和颜色、对应的版本；有请求在路上时不再发（打字快时不堆积）
    sem_tokens: std.ArrayList(CE.Token) = .empty,
    sem_version: ?u64 = null,
    sem_pending: bool = false,
    /// 外面换的整篇内容（replace）：下一次画时交给编辑器
    pending: ?[]u8 = null,
    /// 行号栏的运行标记（顶层的 test 和 main）：文字变了再扫（在自己的 arena 里）
    targets_arena: std.heap.ArenaAllocator,
    targets: []const run_mod.Target = &.{},
    targets_version: ?u64 = null,
    /// 参数信息（Ctrl+P、打了开括号时）：开没开、上次问时的光标（光标动了再问）、答复（在 sig_arena 里）和调用的开括号在哪
    sig_open: bool = false,
    sig_asked: ?u32 = null,
    sig: ?assist.Signature = null,
    sig_at: u32 = 0,
    sig_arena: std.heap.ArenaAllocator,
    /// 用法高亮：上次问时的光标和版本、答复（在 usage_arena 里，版本对得上、光标在其中一处上才用）
    usage_asked: ?[2]u64 = null,
    usage_version: ?u64 = null,
    usages: []const CE.Usage = &.{},
    usage_arena: std.heap.ArenaAllocator,
    /// 意图动作（Alt+Enter）：答复对应的光标（光标走开就收）、动作（在 act_arena 里）
    actions_at: ?u32 = null,
    actions: []const assist.Action = &.{},
    act_arena: std.heap.ArenaAllocator,

    fn deinit(d: *Doc, gpa: std.mem.Allocator) void {
        if (d.pending) |p| gpa.free(p);
        d.targets_arena.deinit();
        d.sig_arena.deinit();
        d.usage_arena.deinit();
        d.act_arena.deinit();
        d.text.deinit(gpa);
        d.sem_tokens.deinit(gpa);
        d.hover_text.deinit(gpa);
        d.hover_doc.deinit(gpa);
        d.hover_location.deinit(gpa);
        d.cmp_arena.deinit();
        gpa.free(d.path);
    }
};

fn langOf(path: []const u8) CE.Lang {
    return if (std.mem.endsWith(u8, path, ".zig") or std.mem.endsWith(u8, path, ".zon")) .zig else .plain;
}

pub fn open(ctx: *anyopaque, gpa: std.mem.Allocator, path: []const u8, bytes: []const u8) anyerror!*anyopaque {
    const s: *plugin.State = @ptrCast(@alignCast(ctx));
    const d = try gpa.create(Doc);
    errdefer gpa.destroy(d);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const rel = try text_mod.relativize(arena.allocator(), s.root, path);
    d.* = .{ .state = s, .path = try gpa.dupe(u8, rel), .lang = langOf(path), .cmp_arena = .init(gpa), .targets_arena = .init(gpa), .sig_arena = .init(gpa), .usage_arena = .init(gpa), .act_arena = .init(gpa) };
    errdefer d.deinit(gpa);
    try d.text.appendSlice(gpa, bytes);
    try s.docs.put(gpa, d.path, d);
    if (s.client) |c| c.didOpen(d.path, "zig", d.text.items) catch {};
    return d;
}

pub fn close(ctx: *anyopaque, gpa: std.mem.Allocator, state: *anyopaque) void {
    const s: *plugin.State = @ptrCast(@alignCast(ctx));
    const d: *Doc = @ptrCast(@alignCast(state));
    if (s.client) |c| c.didClose(d.path) catch {};
    _ = s.docs.remove(d.path);
    d.deinit(gpa);
    gpa.destroy(d);
}

/// 外面把整篇换成 bytes（agent 的修改）：下一次画时当作一步用户修改
pub fn replace(_: *anyopaque, gpa: std.mem.Allocator, state: *anyopaque, bytes: []const u8) void {
    const d: *Doc = @ptrCast(@alignCast(state));
    if (d.pending) |p| gpa.free(p);
    d.pending = gpa.dupe(u8, bytes) catch null;
}

pub fn contents(_: *anyopaque, state: *anyopaque) []const u8 {
    const d: *Doc = @ptrCast(@alignCast(state));
    // 外面换了、还没画到编辑器里的算数
    return d.pending orelse d.text.items;
}

/// 补全的来源：词起点或版本变了就问 ZLS；先给缓存的（编辑器按光标前的词筛）
fn completionSource(ptr: ?*anyopaque, a: std.mem.Allocator, cx: CE.Completion.Context) []const CE.Completion.Item {
    const d: *Doc = @ptrCast(@alignCast(ptr.?));
    const key: [2]u64 = .{ cx.from, if (cx.explicit) 1 else 0 };
    if (d.cmp_asked == null or d.cmp_asked.?[0] != key[0] or (key[1] == 1 and d.cmp_asked.?[1] == 0)) {
        d.cmp_asked = key;
        d.state.ask(.completion, d.path, cx.caret, d.text.items);
    }
    return a.dupe(CE.Completion.Item, d.cmp_items) catch &.{};
}

pub fn draw(ctx: *anyopaque, g: *kit.Gui, doc: *ide.Document) void {
    const s: *plugin.State = @ptrCast(@alignCast(ctx));
    const d: *Doc = @ptrCast(@alignCast(doc.state));
    const a = g.core.arena();
    // ZLS 的诊断换成字节范围
    var diags: []const CE.Diagnostic = &.{};
    if (s.client) |c| {
        const list = c.diagnosticsFor(a, d.path);
        const out = a.alloc(CE.Diagnostic, list.len) catch @panic("OOM");
        for (list, out) |x, *o| o.* = .{
            .start = text_mod.offsetOf(d.text.items, x.range.start),
            .end = text_mod.offsetOf(d.text.items, x.range.end),
            .severity = switch (x.severity) {
                .err => .err,
                .warning => .warning,
                else => .info,
            },
            .message = x.message,
        };
        diags = out;
    }
    const hover: ?CE.Hover = if (d.hover_text.items.len > 0 or d.hover_doc.items.len > 0) .{ .at = d.hover_at, .text = d.hover_text.items, .doc = d.hover_doc.items, .location = d.hover_location.items, .pinned = d.quick_doc != null } else null;
    // 行号栏：断点、程序停在的行，加上 .zig 文件里顶层的 test / main 的运行标记
    if (d.targets_version != d.version) {
        _ = d.targets_arena.reset(.retain_capacity);
        d.targets = if (std.mem.endsWith(u8, d.path, ".zig")) run_mod.targets(d.targets_arena.allocator(), d.text.items) else &.{};
        d.targets_version = d.version;
    }
    var markers: std.ArrayList(CE.Marker) = .empty;
    markers.appendSlice(a, s.markersFor(a, d.path)) catch @panic("OOM");
    for (d.targets) |t| markers.append(a, .{ .line = t.line, .kind = .run }) catch @panic("OOM");
    // 代码辅助的浮层和底色（assist.zig）
    const signature: ?CE.Signature = if (d.sig_open) if (d.sig) |sg| .{ .at = d.sig_at, .text = sg.text, .active = sg.active, .doc = sg.doc } else null else null;
    const usages: ?[]const CE.Usage = if (d.usage_version == d.version and caretOn(d.usages, d.caret)) d.usages else null;
    var actions: ?CE.Actions = null;
    if (d.actions_at) |at| {
        const titles = a.alloc([]const u8, d.actions.len) catch @panic("OOM");
        for (d.actions, titles) |act, *t| t.* = act.title;
        actions = .{ .at = at, .items = titles };
    }
    const r = g.codeEditor(doc.title, &d.text, .{
        .lang = d.lang,
        .fill = true,
        .readonly = doc.readonly,
        .diagnostics = diags,
        .hover = hover,
        .signature = signature,
        .usages = usages,
        .actions = actions,
        .markers = markers.items,
        .completion = if (s.client != null) .{ .ptr = d, .source = completionSource } else null,
        // 文字变了、新的还没回来时先显示词法的
        .tokens = if (d.sem_version == d.version) d.sem_tokens.items else null,
        .line_changes = s.reg.lineChanges(d.path, d.text.items),
        .replace_with = d.pending,
    });
    if (d.pending) |p| {
        g.gpa().free(p);
        d.pending = null;
    }
    d.caret = r.state.edit.caret;
    doc.line = @intCast(r.line);
    doc.column = @intCast(r.column);
    if (doc.takeGoto()) |p| r.goTo(p[0], p[1]);
    if (r.changed) {
        doc.dirty = true;
        d.version += 1;
        d.cmp_asked = null;
        if (s.client) |c| c.didChange(d.path, d.text.items) catch {};
    }
    // 快速文档：光标动了（或改了字）就关；Esc 关掉插件给的浮层（快速文档、参数信息、动作列表）
    if (d.quick_doc) |at| if (d.caret != at or r.changed or r.dismissed) closeQuickDoc(d);
    if (r.dismissed) {
        d.sig_open = false;
        d.actions_at = null;
    }
    // 参数信息：打了开括号就弹（同 IDEA 的自动弹出），开着时光标一动再问（ZLS 说不在调用里了就关）
    if (r.changed and d.caret > 0 and d.caret <= d.text.items.len and d.text.items[d.caret - 1] == '(') d.sig_open = true;
    if (d.sig_open and (d.sig_asked == null or d.sig_asked.? != d.caret or r.changed)) {
        d.sig_asked = d.caret;
        s.ask(.signature, d.path, d.caret, d.text.items);
    }
    if (!d.sig_open) d.sig = null;
    // 用法高亮：光标停在标识符上就问（换了位置或改了字再问）
    const usage_key = [2]u64{ d.caret, d.version };
    if (s.client != null and (d.usage_asked == null or !std.mem.eql(u64, &d.usage_asked.?, &usage_key))) {
        d.usage_asked = usage_key;
        if (onWord(d.text.items, d.caret)) s.ask(.highlight, d.path, d.caret, d.text.items);
    }
    // 意图动作：Alt+Enter 问 ZLS；选了一项套它的修改；光标走开或改了字就收
    if (r.actions_at) |at| s.ask(.code_action, d.path, at, d.text.items);
    if (r.action_picked) |k| if (k < d.actions.len) {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        if (std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), d.actions[k].edit, .{})) |edit| s.applyWorkspaceEdit(edit) else |_| {}
        d.actions_at = null;
    };
    if (d.actions_at) |at| if (at != d.caret or r.changed) {
        d.actions_at = null;
    };
    // 指针停在新的地方：问悬停；移开了就清掉旧的（快速文档开着时不动它）
    if (r.hover_at) |at| {
        if (d.hover_asked == null or d.hover_asked.? != at) {
            closeQuickDoc(d);
            d.hover_asked = at;
            s.ask(.hover, d.path, at, d.text.items);
            s.ask(.hover_location, d.path, at, d.text.items);
        }
    } else if (d.quick_doc == null) d.hover_asked = null;
    if (r.definition_at) |at| s.ask(.definition, d.path, at, d.text.items);
    if (s.client != null and !d.sem_pending and d.sem_version != d.version) {
        d.sem_pending = true;
        s.ask(.semantic, d.path, 0, d.text.items);
    }
    if (r.gutter_clicked) |line| s.toggleBreakpoint(d.path, line);
    if (r.run_clicked) |rc| for (d.targets) |t| if (t.line == rc.line) {
        s.run.runTarget(s, d.path, t, rc.debug);
        break;
    };
    s.renameDialog(g, d);
}

/// 关掉快速文档 / 悬停的答复（下次停住再问）
fn closeQuickDoc(d: *Doc) void {
    d.quick_doc = null;
    d.hover_asked = null;
    d.hover_text.clearRetainingCapacity();
    d.hover_doc.clearRetainingCapacity();
    d.hover_location.clearRetainingCapacity();
}

/// 光标在一个标识符上（或紧挨着它的结尾）
fn onWord(t: []const u8, caret: u32) bool {
    const isWord = struct {
        fn f(c: u8) bool {
            return std.ascii.isAlphanumeric(c) or c == '_' or c == '@';
        }
    }.f;
    return (caret < t.len and isWord(t[caret])) or (caret > 0 and caret <= t.len and isWord(t[caret - 1]));
}

/// 光标在其中一处用法上（含结尾）：移到别的地方、新的答复还没来时不显示旧的
fn caretOn(usages: []const CE.Usage, caret: u32) bool {
    for (usages) |u| if (caret >= u.start and caret <= u.end) return true;
    return false;
}

/// 参数信息的答复（问的时候的光标还是最后问的那个才收）；不在调用里就关掉
pub fn takeSignature(d: *Doc, at: u32, result: std.json.Value) void {
    if (!d.sig_open or d.sig_asked == null or d.sig_asked.? != at) return;
    _ = d.sig_arena.reset(.retain_capacity);
    d.sig = assist.signature(d.sig_arena.allocator(), result);
    if (d.sig == null) {
        d.sig_open = false;
        return;
    }
    d.sig_at = assist.callStart(d.text.items, at);
}

/// 用法高亮的答复（版本和光标都还是问的时候的才收）
pub fn takeUsages(d: *Doc, version: u64, at: u32, result: std.json.Value) void {
    if (version != d.version or d.usage_asked == null or d.usage_asked.?[0] != at) return;
    _ = d.usage_arena.reset(.retain_capacity);
    d.usages = assist.usages(d.usage_arena.allocator(), d.text.items, result);
    d.usage_version = version;
}

/// 意图动作的答复（版本和光标都还是问的时候的才收）：筛成光标处的，编辑器在光标下面列出来
pub fn takeActions(d: *Doc, version: u64, at: u32, result: std.json.Value) void {
    if (version != d.version or d.caret != at) return;
    _ = d.act_arena.reset(.retain_capacity);
    d.actions = assist.actions(d.act_arena.allocator(), d.text.items, at, result);
    d.actions_at = at;
}

/// 悬停的答复：MarkupContent / 字符串 / MarkedString 的数组。Markdown 里代码围栏中的是签名（hover_text），
/// 围栏外的是说明（hover_doc）；没有围栏时整段算签名
pub fn takeHover(d: *Doc, gpa: std.mem.Allocator, at: u32, result: std.json.Value) void {
    if (d.hover_asked == null or d.hover_asked.? != at) return;
    d.hover_text.clearRetainingCapacity();
    d.hover_doc.clearRetainingCapacity();
    d.hover_at = at;
    const contents_v = if (result == .object) result.object.get("contents") orelse return else return;
    const raw: []const u8 = switch (contents_v) {
        .string => |x| x,
        .object => |o| if (o.get("value")) |v| (if (v == .string) v.string else return) else return,
        .array => |arr| if (arr.items.len > 0 and arr.items[0] == .string) arr.items[0].string else return,
        else => return,
    };
    const fenced = std.mem.find(u8, raw, "```") != null;
    var in_code = !fenced;
    var lines = std.mem.splitScalar(u8, raw, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (std.mem.startsWith(u8, std.mem.trim(u8, line, " "), "```")) {
            in_code = !in_code;
            continue;
        }
        if (in_code) {
            if (d.hover_text.items.len > 0) d.hover_text.append(gpa, '\n') catch return;
            d.hover_text.appendSlice(gpa, line) catch return;
            continue;
        }
        // 说明是 Markdown：ZLS 的“Go to [T](file:///…)”是给能点链接的客户端的，不要；链接只留文字，行内代码去掉反引号
        if (std.mem.startsWith(u8, std.mem.trim(u8, line, " "), "Go to [")) continue;
        if (d.hover_doc.items.len > 0) d.hover_doc.append(gpa, '\n') catch return;
        text_mod.appendPlainMarkdown(gpa, &d.hover_doc, line) catch return;
    }
    // 开头结尾的空行
    for ([_]*std.ArrayList(u8){ &d.hover_text, &d.hover_doc }) |l| {
        const trimmed = std.mem.trim(u8, l.items, "\n ");
        @memmove(l.items[0..trimmed.len], trimmed);
        l.shrinkRetainingCapacity(trimmed.len);
    }
}

/// 语义标记的答复（请求时的版本还是现在的才收）：按 ZLS 的类型和修饰换成颜色令牌、行列换成字节偏移
pub fn takeSemantic(d: *Doc, c: *const lsp.Client, version: u64, result: std.json.Value) void {
    if (version != d.version) return;
    const gpa = d.state.gpa;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const tokens = c.semanticTokens(arena.allocator(), result);
    const doc_mask = c.modifierMask("documentation");
    d.sem_tokens.clearRetainingCapacity();
    // 行首偏移按顺序往下找（标记是按位置排好的）
    const t = d.text.items;
    var line: u32 = 0;
    var line_start: usize = 0;
    for (tokens) |tk| {
        while (line < tk.line) : (line += 1) {
            line_start = (std.mem.findScalarPos(u8, t, line_start, '\n') orelse break) + 1;
        }
        if (line != tk.line) break;
        const color = colorOf(tk.kind, tk.modifiers & doc_mask != 0) orelse continue;
        const start = @min(line_start + tk.character, t.len);
        const end = @min(start + tk.length, t.len);
        if (end > start) d.sem_tokens.append(gpa, .{ .start = @intCast(start), .end = @intCast(end), .color = color }) catch return;
    }
    d.sem_version = version;
}

/// ZLS 的语义标记类型 → 颜色令牌（对照 IDEA 配色方案的 DEFAULT_* 类别）；不着色的是 null（沿用词法的）
fn colorOf(kind: []const u8, documentation: bool) ?ui.Color {
    const Pair = struct { []const u8, ui.Color };
    const table = [_]Pair{
        .{ "namespace", .code_namespace },  .{ "type", .code_type },           .{ "class", .code_type },
        .{ "enum", .code_type },            .{ "interface", .code_type },      .{ "struct", .code_type },
        .{ "typeParameter", .code_type },   .{ "parameter", .code_parameter }, .{ "variable", .code_local },
        .{ "property", .code_field },       .{ "enumMember", .code_enum_member }, .{ "errorTag", .code_enum_member },
        .{ "function", .code_function },    .{ "method", .code_function },     .{ "builtin", .code_builtin },
        .{ "macro", .code_builtin },        .{ "decorator", .code_builtin },   .{ "keyword", .code_keyword },
        .{ "keywordLiteral", .code_constant }, .{ "string", .code_string },    .{ "escapeSequence", .code_escape },
        .{ "number", .code_number },        .{ "operator", .code_operator },   .{ "label", .code_label },
    };
    if (std.mem.eql(u8, kind, "comment")) return if (documentation) .code_doc_comment else .code_comment;
    for (table) |p| if (std.mem.eql(u8, kind, p[0])) return p[1];
    return null;
}

/// 补全的答复：CompletionList 或数组；种类按 LSP 的 CompletionItemKind
pub fn takeCompletion(d: *Doc, result: std.json.Value) void {
    const items_v = switch (result) {
        .array => result,
        .object => |o| o.get("items") orelse return,
        else => return,
    };
    if (items_v != .array) return;
    _ = d.cmp_arena.reset(.retain_capacity);
    const a = d.cmp_arena.allocator();
    var out: std.ArrayList(CE.Completion.Item) = .empty;
    for (items_v.array.items) |it| {
        if (it != .object) continue;
        const label = it.object.get("label") orelse continue;
        if (label != .string) continue;
        const str = struct {
            fn of(o: std.json.ObjectMap, k: []const u8) ?[]const u8 {
                const v = o.get(k) orelse return null;
                return if (v == .string) v.string else null;
            }
        }.of;
        const kind: CE.Completion.Kind = if (it.object.get("kind")) |k| switch (if (k == .integer) k.integer else 0) {
            2, 3, 4 => .function,
            5, 10 => .property,
            6 => .variable,
            7, 8, 13, 22, 25 => .type,
            9 => .module,
            14 => .keyword,
            20, 21 => .constant,
            15 => .snippet,
            else => .text,
        } else .text;
        out.append(a, .{
            .label = a.dupe(u8, label.string) catch continue,
            .insert = if (str(it.object, "insertText")) |x| (a.dupe(u8, x) catch null) else null,
            .detail = if (str(it.object, "detail")) |x| (a.dupe(u8, x) catch null) else null,
            .kind = kind,
        }) catch break;
    }
    d.cmp_items = out.items;
}
