//! LSP 客户端（通用协议插件，用户 2026-12-04 定；docs/design/ide.md）：一个 Client 对一个语言服务器子进程（ZLS）。
//! 语言插件按自己的配置起 Client，每帧 `poll` 一次（取消息、给请求回调、记下服务器推来的诊断）。
//!
//!   const c = try lsp.Client.start(gpa, &.{zls}, "C:/code/zig-world", .{ .notify = platform.wake });
//!   try c.didOpen("src/main.zig", "zig", text);
//!   try c.request("textDocument/hover", lsp.TextPosition.at(c, path, pos), .of(self, onHover));
//!   c.poll();                                            // 每帧
//!   for (c.diagnosticsFor(path)) |d| ...
//!
//! 自己定的：位置和服务器商定成 UTF-8 字节（positionEncodings，ZLS 支持），和编辑器的字节偏移一致；文档同步用整篇；
//! initialize 答复前要发的消息先排队；服务器发来的请求（workspace/configuration、进度……）一律答 null。
const std = @import("std");
const Allocator = std.mem.Allocator;
const rpc = @import("devtools").rpc;
const Value = std.json.Value;

/// 空对象 `{}`（`.{}` 是空元组，会序列化成 `[]`，ZLS 解析不了）
const Empty = struct {};

pub const Position = struct { line: u32, character: u32 };
pub const Range = struct { start: Position, end: Position };
pub const Severity = enum(u8) { err = 1, warning = 2, information = 3, hint = 4 };
pub const Diagnostic = struct { range: Range, severity: Severity = .err, message: []const u8 };

/// 一个请求的答复：result 和消息正文的解析结果只在回调里有效
pub const Response = struct { result: Value = .null, err: ?[]const u8 = null };

pub const Callback = struct {
    ptr: *anyopaque,
    f: *const fn (*anyopaque, Response) void,

    pub fn of(ptr: anytype, comptime f: fn (@TypeOf(ptr), Response) void) Callback {
        const P = @TypeOf(ptr);
        return .{ .ptr = @ptrCast(ptr), .f = struct {
            fn call(p: *anyopaque, r: Response) void {
                f(@as(P, @ptrCast(@alignCast(p))), r);
            }
        }.call };
    }
};

/// 文件路径 → file 的 URI（Windows 的盘符、反斜杠换成 /，空格和非 ASCII 按 %XX）
pub fn uriFromPath(a: Allocator, path: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "file:///");
    const start: usize = if (path.len > 0 and path[0] == '/') 1 else 0;
    for (path[start..]) |c| switch (c) {
        '\\' => try out.append(a, '/'),
        'A'...'Z', 'a'...'z', '0'...'9', '-', '.', '_', '~', '/' => try out.append(a, c),
        ':' => try out.appendSlice(a, "%3A"),
        else => try out.print(a, "%{X:0>2}", .{c}),
    };
    return out.items;
}

/// file 的 URI → 文件路径（反向；%XX 解码，Windows 的 /C:/ 去掉开头的 /）
pub fn pathFromUri(a: Allocator, uri: []const u8) Allocator.Error![]u8 {
    const rest = if (std.mem.startsWith(u8, uri, "file://")) uri[7..] else uri;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        if (rest[i] == '%' and i + 2 < rest.len) {
            if (std.fmt.parseInt(u8, rest[i + 1 .. i + 3], 16)) |b| {
                try out.append(a, b);
                i += 2;
                continue;
            } else |_| {}
        }
        try out.append(a, rest[i]);
    }
    const s = out.items;
    // /C:/x → C:/x
    if (s.len >= 3 and s[0] == '/' and s[2] == ':') return s[1..];
    return s;
}

pub const Options = struct {
    notify: ?*const fn () void = null,
    /// initialize 里的 initializationOptions（服务器自己的配置，如 ZLS 的 zig_exe_path）
    initialization: ?Value = null,
};

/// 一个语义标记（解好的绝对位置）：kind 是服务器图例里的类型名（namespace、parameter、property……），
/// modifiers 是修饰位（用 Client.modifierMask 查）
pub const SemanticToken = struct { line: u32, character: u32, length: u32, kind: []const u8, modifiers: u32 };

/// 告诉服务器我们认得的语义标记类型和修饰（LSP 3.17 的标准名加 ZLS 的扩展）
const semantic_types = [_][]const u8{ "namespace", "type", "class", "enum", "interface", "struct", "typeParameter", "parameter", "variable", "property", "enumMember", "event", "function", "method", "macro", "keyword", "modifier", "comment", "string", "number", "regexp", "operator", "decorator", "escapeSequence", "errorTag", "builtin", "label", "keywordLiteral" };
const semantic_modifiers = [_][]const u8{ "declaration", "definition", "readonly", "static", "deprecated", "abstract", "async", "modification", "documentation", "defaultLibrary", "generic", "mutable" };

pub const Client = struct {
    gpa: Allocator,
    t: *rpc.Transport,
    root: []u8,
    next_id: i64 = 1,
    pending: std.AutoHashMapUnmanaged(i64, ?Callback) = .empty,
    /// initialize 答复了（之前要发的排在 backlog）
    ready: bool = false,
    backlog: std.ArrayList([]u8) = .empty,
    /// 服务器推来的诊断：路径 → 这个文件的一组（各自一个 arena）
    diagnostics: std.StringArrayHashMapUnmanaged(Diags) = .empty,
    /// 诊断变了就加一（问题列表按它刷新）
    diagnostics_revision: u64 = 0,
    /// 打开的文档的版本号（路径 → 版本）
    versions: std.StringHashMapUnmanaged(i32) = .empty,
    /// 语义标记的图例（initialize 的答复里：类型、修饰的名字，标记里用下标 / 位）；在 legend_arena 里
    legend_arena: std.heap.ArenaAllocator,
    token_types: []const []const u8 = &.{},
    token_modifiers: []const []const u8 = &.{},

    const Diags = struct { arena: std.heap.ArenaAllocator, items: []Diagnostic };

    /// 起语言服务器、发 initialize（root 是工作区的绝对路径）
    pub fn start(gpa: Allocator, argv: []const []const u8, root: []const u8, o: Options) !*Client {
        const c = try gpa.create(Client);
        errdefer gpa.destroy(c);
        const t = try rpc.Transport.spawn(gpa, argv, .{ .cwd = root, .notify = o.notify });
        errdefer t.deinit();
        c.* = .{ .gpa = gpa, .t = t, .root = try gpa.dupe(u8, root), .legend_arena = .init(gpa) };
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const uri = try uriFromPath(arena.allocator(), root);
        try c.send("initialize", .{
            .processId = null,
            .rootUri = uri,
            .workspaceFolders = .{.{ .uri = uri, .name = std.Io.Dir.path.basename(root) }},
            .initializationOptions = o.initialization,
            .capabilities = .{
                .general = .{ .positionEncodings = .{"utf-8"} },
                .textDocument = .{
                    .publishDiagnostics = Empty{},
                    // markdown 在前：服务器按先后挑，要代码围栏才分得出签名和说明（plaintext 是一整段）
                    .hover = .{ .contentFormat = .{ "markdown", "plaintext" } },
                    .completion = .{ .completionItem = .{ .snippetSupport = false } },
                    .signatureHelp = .{ .signatureInformation = .{ .documentationFormat = .{ "markdown", "plaintext" }, .parameterInformation = .{ .labelOffsetSupport = true } } },
                    .documentHighlight = Empty{},
                    .codeAction = .{ .codeActionLiteralSupport = .{ .codeActionKind = .{ .valueSet = .{ "quickfix", "refactor", "source" } } } },
                    .definition = Empty{},
                    .references = Empty{},
                    .rename = Empty{},
                    .documentSymbol = .{ .hierarchicalDocumentSymbolSupport = true },
                    .formatting = Empty{},
                    .semanticTokens = .{
                        .requests = .{ .full = true },
                        .tokenTypes = semantic_types,
                        .tokenModifiers = semantic_modifiers,
                        .formats = .{"relative"},
                    },
                },
            },
        }, .{ .ptr = c, .f = onInitialized }, true);
        return c;
    }

    pub fn deinit(c: *Client) void {
        c.notifyServer("exit", null) catch {};
        c.t.deinit();
        // 还在等答复的请求：告诉它们服务器停了（调用方在回调里释放请求的上下文）
        var waiting = c.pending.valueIterator();
        while (waiting.next()) |cb| if (cb.*) |f| f.f(f.ptr, .{ .err = "server stopped" });
        for (c.backlog.items) |m| c.gpa.free(m);
        c.backlog.deinit(c.gpa);
        c.pending.deinit(c.gpa);
        for (c.diagnostics.keys(), c.diagnostics.values()) |k, *v| {
            c.gpa.free(k);
            v.arena.deinit();
        }
        c.diagnostics.deinit(c.gpa);
        var it = c.versions.keyIterator();
        while (it.next()) |k| c.gpa.free(k.*);
        c.versions.deinit(c.gpa);
        c.legend_arena.deinit();
        c.gpa.free(c.root);
        c.gpa.destroy(c);
    }

    /// 服务器还在
    pub fn alive(c: *const Client) bool {
        return c.t.alive.load(.acquire);
    }

    fn onInitialized(p: *anyopaque, r: Response) void {
        const c: *Client = @ptrCast(@alignCast(p));
        c.ready = true;
        c.takeLegend(r.result);
        c.notifyServer("initialized", Empty{}) catch {};
        for (c.backlog.items) |m| {
            c.t.send(m) catch {};
            c.gpa.free(m);
        }
        c.backlog.clearRetainingCapacity();
    }

    /// initialize 答复里的 capabilities.semanticTokensProvider.legend
    fn takeLegend(c: *Client, result: Value) void {
        const Legend = struct { tokenTypes: []const []const u8 = &.{}, tokenModifiers: []const []const u8 = &.{} };
        const caps = (if (result == .object) result.object.get("capabilities") else null) orelse return;
        const provider = (if (caps == .object) caps.object.get("semanticTokensProvider") else null) orelse return;
        const legend = (if (provider == .object) provider.object.get("legend") else null) orelse return;
        const l = std.json.parseFromValueLeaky(Legend, c.legend_arena.allocator(), legend, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch return;
        c.token_types = l.tokenTypes;
        c.token_modifiers = l.tokenModifiers;
    }

    /// 修饰名在标记修饰位里的掩码（服务器不认这个修饰是 0）
    pub fn modifierMask(c: *const Client, name: []const u8) u32 {
        for (c.token_modifiers, 0..) |m, i| if (i < 32 and std.mem.eql(u8, m, name)) return @as(u32, 1) << @intCast(i);
        return 0;
    }

    /// 解 semanticTokens/full 的答复（data 是每 5 个数一组的相对编码：行差、列差、长度、类型下标、修饰位）。
    /// 列和长度是 UTF-8 字节（和服务器商定的）；类型名指向图例
    pub fn semanticTokens(c: *const Client, a: Allocator, result: Value) []SemanticToken {
        const data = (if (result == .object) result.object.get("data") else null) orelse return &.{};
        if (data != .array) return &.{};
        const nums = data.array.items;
        const out = a.alloc(SemanticToken, nums.len / 5) catch return &.{};
        var line: u32 = 0;
        var col: u32 = 0;
        var n: usize = 0;
        var i: usize = 0;
        while (i + 5 <= nums.len) : (i += 5) {
            var v: [5]u32 = undefined;
            for (&v, nums[i..][0..5]) |*x, y| x.* = if (y == .integer and y.integer >= 0) @intCast(@min(y.integer, std.math.maxInt(u32))) else 0;
            if (v[0] > 0) col = 0;
            line += v[0];
            col += v[1];
            if (v[3] >= c.token_types.len) continue;
            out[n] = .{ .line = line, .character = col, .length = v[2], .kind = c.token_types[v[3]], .modifiers = v[4] };
            n += 1;
        }
        return out[0..n];
    }

    /// 发一条；immediate 是 initialize 自己（不排队）
    fn send(c: *Client, method: []const u8, params: anytype, cb: ?Callback, immediate: bool) !void {
        const id = c.next_id;
        c.next_id += 1;
        const body = try std.json.Stringify.valueAlloc(c.gpa, .{ .jsonrpc = "2.0", .id = id, .method = method, .params = params }, .{});
        try c.pending.put(c.gpa, id, cb);
        try c.post(body, immediate);
    }

    fn post(c: *Client, body: []u8, immediate: bool) !void {
        if (immediate or c.ready) {
            defer c.gpa.free(body);
            return c.t.send(body);
        }
        try c.backlog.append(c.gpa, body);
    }

    /// 请求；答复在以后某帧的 poll 里回调（cb 是 null 就不要答复）
    pub fn request(c: *Client, method: []const u8, params: anytype, cb: ?Callback) !void {
        return c.send(method, params, cb, false);
    }

    /// 通知（不要答复）
    pub fn notifyServer(c: *Client, method: []const u8, params: anytype) !void {
        const body = try std.json.Stringify.valueAlloc(c.gpa, .{ .jsonrpc = "2.0", .method = method, .params = params }, .{ .emit_null_optional_fields = false });
        try c.post(body, std.mem.eql(u8, method, "initialized") or std.mem.eql(u8, method, "exit"));
    }

    /// 取消息、给答复回调、记诊断、答服务器的请求（每帧调）
    pub fn poll(c: *Client) void {
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        for (c.t.take(a)) |body| c.handle(a, body);
    }

    fn handle(c: *Client, a: Allocator, body: []const u8) void {
        const msg = std.json.parseFromSliceLeaky(Value, a, body, .{}) catch return;
        if (msg != .object) return;
        const obj = msg.object;
        const method = if (obj.get("method")) |m| (if (m == .string) m.string else null) else null;
        const id = obj.get("id");
        if (method) |m| {
            // 服务器发来的请求：一律答 null（我们不要配置、不显示进度）
            if (id) |raw| {
                const reply = std.json.Stringify.valueAlloc(c.gpa, .{ .jsonrpc = "2.0", .id = raw, .result = null }, .{}) catch return;
                c.post(reply, true) catch {};
                return;
            }
            if (std.mem.eql(u8, m, "textDocument/publishDiagnostics")) c.storeDiagnostics(a, obj.get("params") orelse return);
            return;
        }
        const key: i64 = switch (id orelse return) {
            .integer => |n| n,
            else => return,
        };
        const entry = c.pending.fetchRemove(key) orelse return;
        const cb = entry.value orelse return;
        var r: Response = .{ .result = obj.get("result") orelse .null };
        if (obj.get("error")) |e| if (e == .object) {
            r.err = if (e.object.get("message")) |s| (if (s == .string) s.string else "error") else "error";
        };
        cb.f(cb.ptr, r);
    }

    fn storeDiagnostics(c: *Client, a: Allocator, params: Value) void {
        if (params != .object) return;
        const uri = params.object.get("uri") orelse return;
        if (uri != .string) return;
        const path = pathFromUri(a, uri.string) catch return;
        const list = params.object.get("diagnostics") orelse return;
        if (list != .array) return;
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        const da = arena.allocator();
        const items = da.alloc(Diagnostic, list.array.items.len) catch {
            arena.deinit();
            return;
        };
        var n: usize = 0;
        for (list.array.items) |d| {
            const parsed = std.json.parseFromValueLeaky(struct { range: Range, severity: ?u8 = null, message: []const u8 }, da, d, .{ .ignore_unknown_fields = true }) catch continue;
            items[n] = .{ .range = parsed.range, .severity = std.enums.fromInt(Severity, parsed.severity orelse 1) orelse .err, .message = parsed.message };
            n += 1;
        }
        const gop = c.diagnostics.getOrPut(c.gpa, path) catch {
            arena.deinit();
            return;
        };
        if (gop.found_existing) gop.value_ptr.arena.deinit() else gop.key_ptr.* = c.gpa.dupe(u8, path) catch unreachable;
        gop.value_ptr.* = .{ .arena = arena, .items = items[0..n] };
        c.diagnostics_revision +%= 1;
    }

    /// 这个文件现在的诊断（绝对路径或相对工作区的都行）；下一次 poll 前有效
    pub fn diagnosticsFor(c: *const Client, a: Allocator, path: []const u8) []const Diagnostic {
        const abs = c.absolute(a, path) catch return &.{};
        for (c.diagnostics.keys(), c.diagnostics.values()) |k, v| if (samePath(k, abs)) return v.items;
        return &.{};
    }

    /// 路径换成绝对的（相对工作区）
    pub fn absolute(c: *const Client, a: Allocator, path: []const u8) Allocator.Error![]const u8 {
        if (std.Io.Dir.path.isAbsolute(path)) return path;
        return std.Io.Dir.path.join(a, &.{ c.root, path });
    }

    pub fn uriOf(c: *const Client, a: Allocator, path: []const u8) Allocator.Error![]u8 {
        return uriFromPath(a, try c.absolute(a, path));
    }

    /// 打开文档（语言 id 如 "zig"）
    pub fn didOpen(c: *Client, path: []const u8, language: []const u8, text: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const gop = try c.versions.getOrPut(c.gpa, path);
        if (!gop.found_existing) gop.key_ptr.* = try c.gpa.dupe(u8, path);
        gop.value_ptr.* = 1;
        try c.notifyServer("textDocument/didOpen", .{ .textDocument = .{ .uri = try c.uriOf(arena.allocator(), path), .languageId = language, .version = 1, .text = text } });
    }

    /// 文档改了：发整篇
    pub fn didChange(c: *Client, path: []const u8, text: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const v = c.versions.getPtr(path) orelse return;
        v.* += 1;
        try c.notifyServer("textDocument/didChange", .{ .textDocument = .{ .uri = try c.uriOf(arena.allocator(), path), .version = v.* }, .contentChanges = .{.{ .text = text }} });
    }

    pub fn didClose(c: *Client, path: []const u8) !void {
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        if (c.versions.fetchRemove(path)) |kv| c.gpa.free(kv.key);
        try c.notifyServer("textDocument/didClose", .{ .textDocument = .{ .uri = try c.uriOf(arena.allocator(), path) } });
    }
};

/// kernel 插件：管着各语言插件起的语言服务器，每帧给它们 poll（ide 的 Tick），插件停下时全部关掉。
/// 语言插件 inject 它：`const c = try servers.start(&.{zls}, root, initialization_options);`
pub const Servers = struct {
    gpa: Allocator,
    notify: ?*const fn () void = null,
    clients: std.ArrayList(*Client) = .empty,

    pub fn start(s: *Servers, argv: []const []const u8, root: []const u8, initialization: ?Value) !*Client {
        const c = try Client.start(s.gpa, argv, root, .{ .notify = s.notify, .initialization = initialization });
        errdefer c.deinit();
        try s.clients.append(s.gpa, c);
        return c;
    }

    /// 关掉一个（语言插件停下时）
    pub fn stop(s: *Servers, c: *Client) void {
        for (s.clients.items, 0..) |x, i| if (x == c) {
            _ = s.clients.swapRemove(i);
            c.deinit();
            return;
        };
    }

    pub fn pollAll(s: *Servers, _: void) void {
        for (s.clients.items) |c| c.poll();
    }
};

pub const Plugin = struct {
    const ide = @import("ide");
    const kernel = @import("core").kernel;
    pub const name = "lsp";
    pub const inject = .{ide.Registry};
    pub const Service = Servers;
    pub const Config = struct {};
    /// 叫醒界面的函数（IDE 启动前设成 platform.wake；这里不依赖平台层）
    pub var wake: ?*const fn () void = null;

    pub fn init(self: *Servers, ctx: kernel.Ctx(@This()), _: Config) !void {
        self.* = .{ .gpa = ctx.gpa(), .notify = wake };
        try ctx.get(ide.Registry).addTick(ctx.scope, .{ .id = "lsp.poll", .run = .of(self, Servers.pollAll) });
    }

    pub fn deinit(self: *Servers, _: kernel.Ctx(@This())) void {
        for (self.clients.items) |c| c.deinit();
        self.clients.deinit(self.gpa);
    }
};

/// Windows 的路径不分大小写、/ 和 \ 一样
fn samePath(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        const nx = if (x == '\\') '/' else std.ascii.toLower(x);
        const ny = if (y == '\\') '/' else std.ascii.toLower(y);
        if (nx != ny) return false;
    }
    return true;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "URI：Windows 路径来回、空格和中文按 %XX" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const uri = try uriFromPath(a, "C:\\code\\my dir\\中.zig");
    try testing.expectEqualStrings("file:///C%3A/code/my%20dir/%E4%B8%AD.zig", uri);
    try testing.expectEqualStrings("C:/code/my dir/中.zig", try pathFromUri(a, uri));
    try testing.expect(samePath("C:/Code/A.zig", "c:\\code\\a.zig"));
}

test "接 ZLS：initialize 之前的消息排队；打开有错的文件收到诊断；悬停有答复；语义标记按图例解出参数（没装 ZLS 时跳过）" {
    const gpa = testing.allocator;
    const local = testing.environ.getAlloc(gpa, "LOCALAPPDATA") catch return error.SkipZigTest;
    defer gpa.free(local);
    const zls = try std.Io.Dir.path.join(gpa, &.{ local, "zls", "0.17.0", "zls.exe" });
    defer gpa.free(zls);
    std.Io.Dir.cwd().access(testing.io, zls, .{}) catch return error.SkipZigTest;
    const root = try std.Io.Dir.cwd().realPathFileAlloc(testing.io, ".", gpa);
    defer gpa.free(root);
    const c = try Client.start(gpa, &.{zls}, root, .{});
    defer c.deinit();
    const path = "lsp_test_scratch.zig";
    // 文件不必存在：内容随 didOpen 发过去
    // 第 0 行是语法错（没开保存时构建时 ZLS 只报语法错，类型错要构建才报）
    try c.didOpen(path, "zig", "const x: u8 = ;\nfn add(a: i32, b: i32) i32 { return a + b; }\ntest { _ = x; _ = add(1, 2); }\n");
    const Hover = struct {
        got: bool = false,
        text: [256]u8 = undefined,
        len: usize = 0,
        fn on(h: *@This(), r: Response) void {
            h.got = true;
            if (r.result == .object) if (r.result.object.get("contents")) |v| if (v == .object) if (v.object.get("value")) |s| if (s == .string) {
                h.len = @min(s.string.len, h.text.len);
                @memcpy(h.text[0..h.len], s.string[0..h.len]);
            };
        }
    };
    var hover: Hover = .{};
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    try c.request("textDocument/hover", .{ .textDocument = .{ .uri = try c.uriOf(arena.allocator(), path) }, .position = Position{ .line = 1, .character = 3 } }, .of(&hover, Hover.on));
    var waited: u32 = 0;
    while (waited < 200 and (!hover.got or c.diagnosticsFor(arena.allocator(), path).len == 0)) : (waited += 1) {
        c.poll();
        try testing.io.sleep(.fromMilliseconds(50), .awake);
    }
    try testing.expect(c.ready);
    try testing.expect(hover.got);
    try testing.expect(std.mem.find(u8, hover.text[0..hover.len], "fn add") != null);
    const diags = c.diagnosticsFor(arena.allocator(), path);
    try testing.expect(diags.len >= 1);
    try testing.expectEqual(@as(u32, 0), diags[0].range.start.line);

    // 语义标记：图例从 initialize 的答复里来；第 1 行的参数 a（第 7 字节）是 parameter、带 declaration 修饰
    try testing.expect(c.token_types.len > 0);
    const Sem = struct {
        got: bool = false,
        arena: std.heap.ArenaAllocator,
        tokens: []const SemanticToken = &.{},
        client: *Client,
        fn on(h: *@This(), r: Response) void {
            h.got = true;
            h.tokens = h.client.semanticTokens(h.arena.allocator(), r.result);
        }
    };
    var sem: Sem = .{ .arena = .init(gpa), .client = c };
    defer sem.arena.deinit();
    try c.request("textDocument/semanticTokens/full", .{ .textDocument = .{ .uri = try c.uriOf(arena.allocator(), path) } }, .of(&sem, Sem.on));
    waited = 0;
    while (waited < 200 and !sem.got) : (waited += 1) {
        c.poll();
        try testing.io.sleep(.fromMilliseconds(50), .awake);
    }
    try testing.expect(sem.got);
    const param = for (sem.tokens) |t| {
        if (t.line == 1 and t.character == 7) break t;
    } else return error.TestExpectedEqual;
    try testing.expectEqualStrings("parameter", param.kind);
    try testing.expect(param.modifiers & c.modifierMask("declaration") != 0);
    try testing.expectEqual(@as(u32, 1), param.length);
}

test "接 ZLS：给了 zig_exe_path，跳到定义能进标准库的源码（没装 ZLS / zig 时跳过）" {
    const gpa = testing.allocator;
    const local = testing.environ.getAlloc(gpa, "LOCALAPPDATA") catch return error.SkipZigTest;
    defer gpa.free(local);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const zls = try std.Io.Dir.path.join(a, &.{ local, "zls", "0.17.0", "zls.exe" });
    const zig = try std.Io.Dir.path.join(a, &.{ local, "zig", "0.17.1", "zig.exe" });
    std.Io.Dir.cwd().access(testing.io, zls, .{}) catch return error.SkipZigTest;
    std.Io.Dir.cwd().access(testing.io, zig, .{}) catch return error.SkipZigTest;
    const root = try std.Io.Dir.cwd().realPathFileAlloc(testing.io, ".", a);
    var config: std.json.ObjectMap = .empty;
    try config.put(a, "zig_exe_path", .{ .string = zig });
    const c = try Client.start(gpa, &.{zls}, root, .{ .initialization = .{ .object = config } });
    defer c.deinit();
    const path = "lsp_test_definition.zig";
    try c.didOpen(path, "zig", "const std = @import(\"std\");\ntest { _ = std.mem.eql(u8, \"a\", \"b\"); }\n");
    const Def = struct {
        got: bool = false,
        uri: [512]u8 = undefined,
        len: usize = 0,
        fn on(h: *@This(), r: Response) void {
            h.got = true;
            const loc = switch (r.result) {
                .array => |arr| if (arr.items.len > 0) arr.items[0] else return,
                else => r.result,
            };
            if (loc != .object) return;
            const u = loc.object.get("uri") orelse loc.object.get("targetUri") orelse return;
            if (u != .string) return;
            h.len = @min(u.string.len, h.uri.len);
            @memcpy(h.uri[0..h.len], u.string[0..h.len]);
        }
    };
    var def: Def = .{};
    // 第 1 行的 eql（第 19 字节）
    try c.request("textDocument/definition", .{ .textDocument = .{ .uri = try c.uriOf(a, path) }, .position = Position{ .line = 1, .character = 20 } }, .of(&def, Def.on));
    var waited: u32 = 0;
    while (waited < 400 and !def.got) : (waited += 1) {
        c.poll();
        try testing.io.sleep(.fromMilliseconds(50), .awake);
    }
    try testing.expect(def.got);
    try testing.expect(std.mem.endsWith(u8, def.uri[0..def.len], "/lib/std/mem.zig"));
}
