//! 重构用的语言服务器（同 Rust 版 mat 的 refactor/lsp.rs）：按（语言、根目录）常驻，第一次用时起、之后复用
//!（TS 7 的 `tsc --lsp`、rust-analyzer 起一次要几秒到几十秒）；断了下次重起。
//!
//! 和 IDE 用的 lsp.Client（每帧 poll、回调）不同，这里是同步的：一次请求在调用的线程里发出、取消息、等到自己的答复
//!（同一个服务器的请求排队，一次一个）。分帧和子进程复用 rpc.Transport。
//! 服务器反过来发的请求当场回：配置给 null（zls 给它要的设置，TS 给改名偏好），`workspace/applyEdit` 记下来交给调用方改。
//! 文件不保持打开：每次操作前把磁盘上变了的文件用 `workspace/didChangeWatchedFiles` 告诉服务器，要看的文件临时 didOpen、
//! 用完 didClose——服务器看到的始终是磁盘上的样子。位置用 LSP 默认的 UTF-16（edit.zig 换算）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const rpc = @import("devtools").rpc;
const lsp = @import("lsp");
const toolchain = @import("devtools").toolchain;
const walk = @import("../files/walk.zig");
const text_mod = @import("../files/text.zig");
const path = std.Io.Dir.path;

pub const Lang = enum {
    /// TypeScript 7+ 的 `tsc --lsp`（也管 js、json）
    typescript,
    rust,
    /// zls（和项目的 zig 版本配套的那个，见 zig_toolchain.locate）
    zig,

    pub fn of(p: []const u8) ?Lang {
        const ext = path.extension(p);
        if (ext.len < 2) return null;
        const e = ext[1..];
        for ([_][]const u8{ "ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs" }) |x| if (std.ascii.eqlIgnoreCase(e, x)) return .typescript;
        if (std.ascii.eqlIgnoreCase(e, "rs")) return .rust;
        if (std.ascii.eqlIgnoreCase(e, "zig") or std.ascii.eqlIgnoreCase(e, "zon")) return .zig;
        return null;
    }

    pub fn name(l: Lang) []const u8 {
        return switch (l) {
            .typescript => "TypeScript",
            .rust => "rust-analyzer",
            .zig => "zls",
        };
    }

    /// 文件变化要告诉这个服务器的（源码与配置）
    pub fn watches(l: Lang, p: []const u8) bool {
        const ext = path.extension(p);
        const base = path.basename(p);
        return switch (l) {
            .typescript => Lang.of(p) == .typescript or std.ascii.eqlIgnoreCase(ext, ".json"),
            .rust => std.ascii.eqlIgnoreCase(ext, ".rs") or std.mem.eql(u8, base, "Cargo.toml"),
            .zig => Lang.of(p) == .zig,
        };
    }

    pub fn languageId(p: []const u8) []const u8 {
        const ext = path.extension(p);
        const table = [_]struct { []const u8, []const u8 }{
            .{ ".ts", "typescript" },  .{ ".mts", "typescript" }, .{ ".cts", "typescript" }, .{ ".tsx", "typescriptreact" },
            .{ ".jsx", "javascriptreact" }, .{ ".js", "javascript" }, .{ ".mjs", "javascript" }, .{ ".cjs", "javascript" },
            .{ ".json", "json" },     .{ ".rs", "rust" },        .{ ".zig", "zig" },        .{ ".zon", "zig" },
        };
        for (table) |t| if (std.ascii.eqlIgnoreCase(ext, t[0])) return t[1];
        return "plaintext";
    }
};

// ───────────── 路径和 uri ─────────────

/// 路径 → file uri
pub fn toUri(a: Allocator, p: []const u8) Allocator.Error![]const u8 {
    return lsp.uriFromPath(a, p);
}

/// file uri → 路径（Windows 的反斜杠、盘符大写）
pub fn fromUri(a: Allocator, uri: []const u8) Allocator.Error![]u8 {
    const p = try lsp.pathFromUri(a, uri);
    std.mem.replaceScalar(u8, p, '/', '\\');
    if (p.len >= 2 and p[1] == ':') p[0] = std.ascii.toUpper(p[0]);
    return p;
}

/// 比较 uri 用：转回路径再小写（服务器可能把盘符写成小写、把冒号编码成 %3A）
fn uriKey(a: Allocator, uri: []const u8) Allocator.Error![]const u8 {
    return std.ascii.allocLowerString(a, try fromUri(a, uri));
}

// ───────────── JSON 小工具 ─────────────

pub fn get(v: Value, key: []const u8) Value {
    return switch (v) {
        .object => |o| o.get(key) orelse .null,
        else => .null,
    };
}

pub fn str(v: Value) ?[]const u8 {
    return if (v == .string) v.string else null;
}

pub fn int(v: Value) u32 {
    return switch (v) {
        .integer => |i| std.math.cast(u32, i) orelse 0,
        else => 0,
    };
}

pub fn items(v: Value) []const Value {
    return if (v == .array) v.array.items else &.{};
}

pub fn isTrue(v: Value) bool {
    return v == .bool and v.bool;
}

// ───────────── 怎么起 ─────────────

const Launch = struct { root: []const u8, argv: []const []const u8, settings: []const u8 = "null", note: ?[]const u8 = null };

fn isFile(io: std.Io, p: []const u8) bool {
    const st = std.Io.Dir.cwd().statFile(io, p, .{}) catch return false;
    return st.kind != .directory;
}

fn isDir(io: std.Io, p: []const u8) bool {
    const st = std.Io.Dir.cwd().statFile(io, p, .{}) catch return false;
    return st.kind == .directory;
}

fn majorVersion(a: Allocator, io: std.Io, package_json: []const u8) u32 {
    const t = std.Io.Dir.cwd().readFileAlloc(io, package_json, a, .limited(1 << 20)) catch return 0;
    const v = std.json.parseFromSliceLeaky(Value, a, t, .{}) catch return 0;
    const ver = str(get(v, "version")) orelse return 0;
    return std.fmt.parseInt(u32, ver[0 .. std.mem.findScalar(u8, ver, '.') orelse ver.len], 10) catch 0;
}

/// 根目录与启动命令。TS：从文件往上找 node_modules/typescript（7 以上），根目录是它所在的目录（monorepo 的顶层），没有就用全局的；
/// Rust：往上最外层的 Cargo.toml（工作区），用 PATH 里的 rust-analyzer；Zig：往上最近的 build.zig，用和项目 zig 版本配套的 zls
fn locate(a: Allocator, io: std.Io, lang: Lang, p: []const u8, why: *[]const u8) ?Launch {
    const start = if (isDir(io, p)) p else path.dirname(p) orelse p;
    switch (lang) {
        .typescript => {
            var d: ?[]const u8 = start;
            while (d) |cur| : (d = path.dirname(cur)) {
                const pkg = path.join(a, &.{ cur, "node_modules", "typescript" }) catch return null;
                const tsc = path.join(a, &.{ pkg, "bin", "tsc" }) catch return null;
                if (isFile(io, tsc) and majorVersion(a, io, path.join(a, &.{ pkg, "package.json" }) catch return null) >= 7)
                    return .{ .root = cur, .argv = a.dupe([]const u8, &.{ "node", tsc, "--lsp", "--stdio" }) catch return null };
            }
            // 项目里没有 TS 7：npm 全局的，根目录是最近的 tsconfig.json / package.json 所在
            const r = std.process.run(a, io, .{ .argv = &.{ "cmd.exe", "/d", "/s", "/c", "npm root -g" } }) catch null;
            if (r) |ran| {
                const pkg = path.join(a, &.{ std.mem.trim(u8, ran.stdout, " \r\n"), "typescript" }) catch return null;
                const tsc = path.join(a, &.{ pkg, "bin", "tsc" }) catch return null;
                if (isFile(io, tsc) and majorVersion(a, io, path.join(a, &.{ pkg, "package.json" }) catch return null) >= 7) {
                    var root = start;
                    var up: ?[]const u8 = start;
                    while (up) |cur| : (up = path.dirname(cur)) {
                        if (isFile(io, path.join(a, &.{ cur, "tsconfig.json" }) catch return null) or isFile(io, path.join(a, &.{ cur, "package.json" }) catch return null)) {
                            root = cur;
                            break;
                        }
                    }
                    return .{ .root = root, .argv = a.dupe([]const u8, &.{ "node", tsc, "--lsp", "--stdio" }) catch return null };
                }
            }
            why.* = a.print("{s} 往上找不到 TypeScript 7+ 的 node_modules/typescript，全局也没有（npm i -g typescript@next）", .{start}) catch "";
            return null;
        },
        .rust => {
            var root: ?[]const u8 = null;
            var d: ?[]const u8 = start;
            while (d) |cur| : (d = path.dirname(cur)) {
                if (isFile(io, path.join(a, &.{ cur, "Cargo.toml" }) catch return null)) root = cur;
            }
            // 不用它保存时跑 cargo check（这里只要重构）
            if (root) |r| return .{ .root = r, .argv = a.dupe([]const u8, &.{"rust-analyzer"}) catch return null, .settings = "{\"checkOnSave\":false}" };
            why.* = "往上找不到 Cargo.toml";
            return null;
        },
        .zig => {
            const root = toolchain.locate.projectRoot(a, io, start) orelse start;
            const zig = toolchain.locate.zigExe(a, io, root) catch {
                why.* = "找不到 zig";
                return null;
            };
            const zls = toolchain.locate.zlsExe(a, io, zig) catch {
                why.* = "找不到 zls：没有 MAT_ZLS，PATH 里没有，%LOCALAPPDATA%\\zls 下也没有";
                return null;
            };
            // 只要分析和重构：保存时不跑构建；类型提示都打开（read_many 的 hints 要）
            const settings = std.json.Stringify.valueAlloc(a, .{
                .zig_exe_path = zig,
                .enable_build_on_save = false,
                .enable_inlay_hints = true,
                .inlay_hints_show_variable_type_hints = true,
                .inlay_hints_show_struct_literal_field_type = true,
                .inlay_hints_show_parameter_name = true,
                .inlay_hints_show_builtin = true,
                .inlay_hints_exclude_single_argument = true,
                .inlay_hints_hide_redundant_param_names = true,
                .inlay_hints_hide_redundant_param_names_last_token = true,
                .warn_style = false,
            }, .{}) catch return null;
            return .{ .root = root, .argv = a.dupe([]const u8, &.{zls.path}) catch return null, .settings = settings, .note = zls.note };
        },
    }
}

/// 服务器要的配置（TS）：改名时连导出名一起改（不写成 `新名 as 旧名`）；类型提示都打开（read_many 的 hints 要）
const ts_preferences =
    \\{"preferences":{"useAliasesForRenames":false,"includeInlayParameterNameHints":"literals","includeInlayVariableTypeHints":true,
    \\"includeInlayFunctionLikeReturnTypeHints":true,"includeInlayPropertyDeclarationTypeHints":true,"includeInlayEnumMemberValueHints":true},
    \\"inlayHints":{"parameterNames":{"enabled":"literals"},"variableTypes":{"enabled":true},"functionLikeReturnTypes":{"enabled":true},
    \\"propertyDeclarationTypes":{"enabled":true},"enumMemberValues":{"enabled":true}}}
;

// ───────────── 服务器 ─────────────

/// 空对象 `{}`（匿名的 `.{}` 是空元组，写出来是 `[]`；zls 解析 initialize 时碰到它报 ParseError 退出）
const Empty = struct {};

pub const Server = struct {
    gpa: Allocator,
    lang: Lang,
    root: []const u8,
    t: *rpc.Transport,
    /// 一次一个请求（发出、取消息、等答复都在锁里）
    lock: std.Io.Mutex = .init,
    io: std.Io,
    next_id: i64 = 1,
    /// 长期的东西（capabilities、设置）
    arena: std.heap.ArenaAllocator,
    caps: Value = .null,
    settings: Value = .null,
    note: ?[]const u8 = null,
    /// 服务器让客户端改的（workspace/applyEdit 的 edit，JSON 文字），executeCommand 之后取走
    applied: std.ArrayList([]u8) = .empty,
    /// 推来的诊断：uri 的键 → diagnostics 数组的 JSON 文字
    diagnostics: std.StringHashMapUnmanaged([]u8) = .empty,
    /// 还在进行的进度（$/progress 的 token，JSON 文字）；rust-analyzer 建索引、zls 加载构建配置
    progress: std.ArrayList([]u8) = .empty,
    /// 见过进度开始（zls 第一次加载构建配置要等它开始）
    progress_seen: bool = false,
    /// rust-analyzer 的空闲状态（experimental/serverStatus）
    quiescent: ?bool = null,
    status_generation: u64 = 0,
    stale_since: ?u64 = null,
    /// 上次告诉服务器时各文件的修改时间（第一次 syncDisk 时建）
    snapshot: ?std.StringHashMapUnmanaged(i96) = null,

    fn start(gpa: Allocator, io: std.Io, lang: Lang, launch: Launch) !*Server {
        const s = try gpa.create(Server);
        errdefer gpa.destroy(s);
        s.* = .{ .gpa = gpa, .lang = lang, .root = undefined, .t = undefined, .io = io, .arena = .init(gpa) };
        errdefer s.arena.deinit();
        const sa = s.arena.allocator();
        s.root = try sa.dupe(u8, launch.root);
        if (launch.note) |n| s.note = try sa.dupe(u8, n);
        s.settings = try std.json.parseFromSliceLeaky(Value, sa, launch.settings, .{ .allocate = .alloc_always });
        s.t = try rpc.Transport.spawn(gpa, launch.argv, .{ .cwd = launch.root });
        errdefer s.t.deinit();
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const uri = try toUri(a, s.root);
        const kinds = [_][]const u8{ "", "quickfix", "refactor", "refactor.extract", "refactor.inline", "refactor.rewrite", "refactor.move", "source", "source.organizeImports", "source.fixAll" };
        const reply = try s.request(a, "initialize", .{
            .processId = null,
            .rootUri = uri,
            .workspaceFolders = .{.{ .uri = uri, .name = path.basename(s.root) }},
            .capabilities = .{
                .general = .{ .positionEncodings = .{"utf-16"} },
                .window = .{ .workDoneProgress = true },
                .workspace = .{
                    .applyEdit = true,
                    .configuration = true,
                    .workspaceFolders = true,
                    .workspaceEdit = .{ .documentChanges = true, .resourceOperations = .{ "create", "rename", "delete" } },
                    .fileOperations = .{ .willRename = true, .didRename = true },
                    .didChangeWatchedFiles = .{ .dynamicRegistration = false },
                },
                .textDocument = .{
                    .synchronization = .{ .didSave = true },
                    .rename = .{ .prepareSupport = true },
                    .publishDiagnostics = Empty{},
                    .codeAction = .{
                        .codeActionLiteralSupport = .{ .codeActionKind = .{ .valueSet = kinds } },
                        .resolveSupport = .{ .properties = .{"edit"} },
                        .dataSupport = true,
                        .isPreferredSupport = true,
                    },
                    .documentSymbol = .{ .hierarchicalDocumentSymbolSupport = true },
                    .inlayHint = Empty{},
                },
                .experimental = .{ .serverStatusNotification = true },
            },
            .initializationOptions = s.settings,
        }, 60_000);
        s.caps = try cloneValue(sa, get(reply, "capabilities"));
        try s.notify("initialized", Empty{});
        return s;
    }

    pub fn deinit(s: *Server) void {
        s.notify("exit", null) catch {};
        s.t.deinit();
        for (s.applied.items) |e| s.gpa.free(e);
        s.applied.deinit(s.gpa);
        for (s.progress.items) |e| s.gpa.free(e);
        s.progress.deinit(s.gpa);
        var it = s.diagnostics.iterator();
        while (it.next()) |e| {
            s.gpa.free(e.key_ptr.*);
            s.gpa.free(e.value_ptr.*);
        }
        s.diagnostics.deinit(s.gpa);
        if (s.snapshot) |*snap| {
            var si = snap.keyIterator();
            while (si.next()) |k| s.gpa.free(k.*);
            snap.deinit(s.gpa);
        }
        s.arena.deinit();
        s.gpa.destroy(s);
    }

    pub fn alive(s: *Server) bool {
        return s.t.alive.load(.acquire);
    }

    fn send(s: *Server, body: []const u8) !void {
        s.t.send(body) catch return error.ServerExited;
    }

    pub fn notify(s: *Server, method: []const u8, params: anytype) !void {
        const body = try std.json.Stringify.valueAlloc(s.gpa, .{ .jsonrpc = "2.0", .method = method, .params = params }, .{});
        defer s.gpa.free(body);
        try s.send(body);
    }

    /// 发请求等答复（结果在 a 里）；出错时 why 里是服务器给的说明
    pub fn request(s: *Server, a: Allocator, method: []const u8, params: anytype, timeout_ms: u64) !Value {
        var why: []const u8 = "";
        return s.requestWhy(a, method, params, timeout_ms, &why);
    }

    pub fn requestWhy(s: *Server, a: Allocator, method: []const u8, params: anytype, timeout_ms: u64, why: *[]const u8) !Value {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        if (!s.alive()) {
            why.* = try a.print("{s} 已经退出了", .{s.lang.name()});
            return error.ServerExited;
        }
        const id = s.next_id;
        s.next_id += 1;
        const body = try std.json.Stringify.valueAlloc(s.gpa, .{ .jsonrpc = "2.0", .id = id, .method = method, .params = params }, .{});
        defer s.gpa.free(body);
        try s.send(body);
        const t0 = std.Io.Clock.awake.now(s.io);
        while (true) {
            const seen = s.t.received.load(.acquire);
            if (try s.pump(a, id)) |reply| {
                if (get(reply, "error") != .null) {
                    why.* = try a.print("{s} 失败：{s}", .{ method, str(get(get(reply, "error"), "message")) orelse "没有说明" });
                    return error.RequestFailed;
                }
                return get(reply, "result");
            }
            if (!s.alive()) {
                why.* = try a.print("{s} 在处理 {s} 时退出了", .{ s.lang.name(), method });
                return error.ServerExited;
            }
            const elapsed: u64 = @intCast(@max(0, @divTrunc(t0.untilNow(s.io, .awake).nanoseconds, std.time.ns_per_ms)));
            if (elapsed >= timeout_ms) {
                why.* = try a.print("{s} {d} 秒内没回复 {s}", .{ s.lang.name(), timeout_ms / 1000, method });
                return error.Timeout;
            }
            s.t.waitMessage(seen, timeout_ms - elapsed);
        }
    }

    /// 处理到目前为止收到的消息（在锁里）；want 是在等的答复编号，收到了就返回它（在 a 里）
    fn pump(s: *Server, a: Allocator, want: ?i64) !?Value {
        var found: ?Value = null;
        for (s.t.take(a)) |raw| {
            const msg = std.json.parseFromSliceLeaky(Value, a, raw, .{}) catch continue;
            const method = str(get(msg, "method"));
            const id = get(msg, "id");
            if (method == null) {
                if (want != null and id == .integer and id.integer == want.?) found = msg;
                continue;
            }
            if (id != .null) {
                try s.answer(a, method.?, msg, id);
                continue;
            }
            try s.onNotification(a, method.?, get(msg, "params"));
        }
        return found;
    }

    /// 服务器发来的请求：当场回
    fn answer(s: *Server, a: Allocator, method: []const u8, msg: Value, id: Value) !void {
        var result: Value = .null;
        if (std.mem.eql(u8, method, "workspace/configuration")) {
            var list: std.json.Array = .init(a);
            for (items(get(get(msg, "params"), "items"))) |item| {
                const section = str(get(item, "section"));
                const v: Value = if (s.lang == .zig and section != null and std.mem.startsWith(u8, section.?, "zls"))
                    (if (std.mem.startsWith(u8, section.?, "zls.")) get(s.settings, section.?[4..]) else s.settings)
                else if (s.lang == .typescript and (section == null or std.mem.eql(u8, section.?, "typescript") or std.mem.eql(u8, section.?, "javascript")))
                    try std.json.parseFromSliceLeaky(Value, a, ts_preferences, .{})
                else
                    .null;
                try list.append(v);
            }
            result = .{ .array = list };
        } else if (std.mem.eql(u8, method, "workspace/applyEdit")) {
            try s.applied.append(s.gpa, try std.json.Stringify.valueAlloc(s.gpa, get(get(msg, "params"), "edit"), .{}));
            result = try std.json.parseFromSliceLeaky(Value, a, "{\"applied\":true}", .{});
        } else if (std.mem.eql(u8, method, "workspace/workspaceFolders")) {
            result = try std.json.parseFromSliceLeaky(Value, a, try std.json.Stringify.valueAlloc(a, .{.{ .uri = try toUri(a, s.root), .name = "root" }}, .{}), .{});
        }
        const body = try std.json.Stringify.valueAlloc(s.gpa, .{ .jsonrpc = "2.0", .id = id, .result = result }, .{});
        defer s.gpa.free(body);
        s.send(body) catch {};
    }

    fn onNotification(s: *Server, a: Allocator, method: []const u8, params: Value) !void {
        if (std.mem.eql(u8, method, "textDocument/publishDiagnostics")) {
            const uri = str(get(params, "uri")) orelse return;
            const key = try uriKey(a, uri);
            const json = try std.json.Stringify.valueAlloc(s.gpa, get(params, "diagnostics"), .{});
            const gop = try s.diagnostics.getOrPut(s.gpa, key);
            if (gop.found_existing) s.gpa.free(gop.value_ptr.*) else gop.key_ptr.* = try s.gpa.dupe(u8, key);
            gop.value_ptr.* = json;
        } else if (std.mem.eql(u8, method, "$/progress")) {
            const token = try std.json.Stringify.valueAlloc(a, get(params, "token"), .{});
            const kind = str(get(get(params, "value"), "kind")) orelse "";
            const at = for (s.progress.items, 0..) |t, i| {
                if (std.mem.eql(u8, t, token)) break i;
            } else null;
            if (std.mem.eql(u8, kind, "begin")) {
                s.progress_seen = true;
                if (at == null) try s.progress.append(s.gpa, try s.gpa.dupe(u8, token));
            } else if (std.mem.eql(u8, kind, "end")) {
                if (at) |i| s.gpa.free(s.progress.orderedRemove(i));
            }
        } else if (std.mem.eql(u8, method, "experimental/serverStatus")) {
            s.quiescent = if (get(params, "quiescent") == .bool) get(params, "quiescent").bool else null;
            s.status_generation += 1;
        }
    }

    /// 处理积压的消息（不发请求），直到 cond.done(s) 或过了 ms（在锁里）
    fn idle(s: *Server, a: Allocator, ms: u64, cond: anytype) void {
        const t0 = std.Io.Clock.awake.now(s.io);
        while (true) {
            const seen = s.t.received.load(.acquire);
            _ = s.pump(a, null) catch {};
            if (cond.done(s) or !s.alive()) return;
            const elapsed: u64 = @intCast(@max(0, @divTrunc(t0.untilNow(s.io, .awake).nanoseconds, std.time.ns_per_ms)));
            if (elapsed >= ms) return;
            s.t.waitMessage(seen, @min(ms - elapsed, 200));
        }
    }

    /// rust-analyzer 建好索引之前查出来的不全：等它说空闲（最多 ms）。TS 的服务器收到请求时自己会等项目加载完
    pub fn waitReady(s: *Server, ms: u64) void {
        if (s.lang != .rust) return;
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        // 刚告诉过它文件变了：它从磁盘重读是异步的，手里的“空闲”是旧的。先等一个新的状态（最多 3 秒）
        if (s.stale_since) |since| {
            s.stale_since = null;
            s.idle(arena.allocator(), 3000, struct {
                gen: u64,
                fn done(c: @This(), x: *Server) bool {
                    return x.status_generation > c.gen;
                }
            }{ .gen = since });
        }
        s.idle(arena.allocator(), ms, struct {
            fn done(_: @This(), x: *Server) bool {
                return x.quiescent == true;
            }
        }{});
    }

    /// zls：打开文件后它在后台跑构建脚本取模块配置（$/progress “Loading build configuration”），配置没好时
    /// 跨文件的引用查不到（zls 的 references.zig：`.unresolved => return .empty`）。等进度结束；第一次先等它开始（最多 3 秒）
    pub fn settle(s: *Server, ms: u64) void {
        if (s.lang != .zig) return;
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        if (!s.progress_seen) s.idle(arena.allocator(), 3000, struct {
            fn done(_: @This(), x: *Server) bool {
                return x.progress_seen;
            }
        }{});
        s.idle(arena.allocator(), ms, struct {
            fn done(_: @This(), x: *Server) bool {
                return x.progress.items.len == 0;
            }
        }{});
    }

    fn markStale(s: *Server) void {
        if (s.stale_since == null) s.stale_since = s.status_generation;
    }

    /// 磁盘上变了的文件告诉服务器（别的工具、用户改过的；第一次只记下现状）
    pub fn syncDisk(s: *Server) void {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const now = scan(a, s.io, s.lang, s.root);
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        if (s.snapshot) |*old| {
            const Change = struct { uri: []const u8, type: u8 };
            var changes: std.ArrayList(Change) = .empty;
            var it = now.iterator();
            while (it.next()) |e| {
                const prev = old.get(e.key_ptr.*);
                if (prev == null or prev.? != e.value_ptr.*) changes.append(a, .{ .uri = toUri(a, e.key_ptr.*) catch continue, .type = if (prev == null) 1 else 2 }) catch {};
            }
            var oi = old.keyIterator();
            while (oi.next()) |k| if (!now.contains(k.*)) changes.append(a, .{ .uri = toUri(a, k.*) catch continue, .type = 3 }) catch {};
            if (changes.items.len > 0) {
                s.markStale();
                s.notify("workspace/didChangeWatchedFiles", .{ .changes = changes.items }) catch {};
            }
            var ki = old.keyIterator();
            while (ki.next()) |k| s.gpa.free(k.*);
            old.clearRetainingCapacity();
        } else s.snapshot = .empty;
        var it = now.iterator();
        while (it.next()) |e| {
            const k = s.gpa.dupe(u8, e.key_ptr.*) catch continue;
            s.snapshot.?.put(s.gpa, k, e.value_ptr.*) catch s.gpa.free(k);
        }
    }

    /// 我们改了文件（磁盘上已经是新的）：告诉服务器、记进快照
    pub fn changed(s: *Server, a: Allocator, changes: []const FileChange) void {
        const Change = struct { uri: []const u8, type: u8 };
        var list: std.ArrayList(Change) = .empty;
        for (changes) |c| if (s.lang.watches(c.path)) list.append(a, .{ .uri = toUri(a, c.path) catch continue, .type = @intFromEnum(c.kind) }) catch {};
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        if (list.items.len > 0) {
            s.markStale();
            s.notify("workspace/didChangeWatchedFiles", .{ .changes = list.items }) catch {};
        }
        if (s.snapshot) |*snap| for (changes) |c| {
            if (c.kind == .deleted) {
                if (snap.fetchRemove(c.path)) |kv| s.gpa.free(kv.key);
            } else if (std.Io.Dir.cwd().statFile(s.io, c.path, .{})) |st| {
                const gop = snap.getOrPut(s.gpa, c.path) catch continue;
                if (!gop.found_existing) gop.key_ptr.* = s.gpa.dupe(u8, c.path) catch {
                    _ = snap.remove(c.path);
                    continue;
                };
                gop.value_ptr.* = st.mtime.nanoseconds;
            } else |_| {}
        };
    }

    pub const Doc = struct { uri: []const u8, text: []const u8 };

    /// 临时打开一个文件（磁盘上的内容；用完 close）
    pub fn open(s: *Server, a: Allocator, p: []const u8) !Doc {
        var why: []const u8 = "";
        const tf = text_mod.read(a, s.io, p, &why) catch return error.Unreadable;
        const uri = try toUri(a, p);
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        if (s.diagnostics.fetchRemove(try uriKey(a, uri))) |kv| {
            s.gpa.free(kv.key);
            s.gpa.free(kv.value);
        }
        try s.notify("textDocument/didOpen", .{ .textDocument = .{ .uri = uri, .languageId = Lang.languageId(p), .version = 1, .text = tf.text } });
        return .{ .uri = uri, .text = tf.text };
    }

    pub fn close(s: *Server, doc: Doc) void {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        s.notify("textDocument/didClose", .{ .textDocument = .{ .uri = doc.uri } }) catch {};
    }

    /// 把根目录下的 .zig 都临时打开（不含 except，最多 limit 个）：zls 不扫描工作区，只在打开过的文档里找引用
    pub fn openProject(s: *Server, a: Allocator, except: []const u8, limit: usize) []const Doc {
        const files = scan(a, s.io, s.lang, s.root);
        var paths: std.ArrayList([]const u8) = .empty;
        var it = files.keyIterator();
        while (it.next()) |k| if (std.ascii.endsWithIgnoreCase(k.*, ".zig") and !std.ascii.eqlIgnoreCase(k.*, except)) paths.append(a, k.*) catch {};
        std.mem.sort([]const u8, paths.items, {}, struct {
            fn lt(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.order(u8, x, y) == .lt;
            }
        }.lt);
        var docs: std.ArrayList(Doc) = .empty;
        for (paths.items[0..@min(paths.items.len, limit)]) |p| docs.append(a, s.open(a, p) catch continue) catch {};
        return docs.items;
    }

    /// 等一个打开的文件的诊断推过来，最多 ms；没推就是空（结果在 a 里）
    pub fn diagnosticsOf(s: *Server, a: Allocator, uri: []const u8, ms: u64) []const Value {
        const key = uriKey(a, uri) catch return &.{};
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        s.idle(a, ms, struct {
            k: []const u8,
            fn done(c: @This(), x: *Server) bool {
                return x.diagnostics.contains(c.k);
            }
        }{ .k = key });
        const json = s.diagnostics.get(key) orelse return &.{};
        const v = std.json.parseFromSliceLeaky(Value, a, json, .{}) catch return &.{};
        return items(v);
    }

    /// 取走服务器在执行命令时让客户端改的（在 a 里）
    pub fn takeApplied(s: *Server, a: Allocator) []const Value {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        var out: std.ArrayList(Value) = .empty;
        for (s.applied.items) |e| {
            out.append(a, std.json.parseFromSliceLeaky(Value, a, e, .{}) catch .null) catch {};
            s.gpa.free(e);
        }
        s.applied.clearRetainingCapacity();
        return out.items;
    }
};

/// 我们对文件做的变化（告诉语言服务器用；值同 LSP 的 FileChangeType）
pub const FileChange = struct {
    path: []const u8,
    kind: Kind,
    pub const Kind = enum(u8) { created = 1, changed = 2, deleted = 3 };
};

/// 根目录下这个服务器关心的文件与修改时间（守 .gitignore，跳过 node_modules、target、.zig-cache、zig-out）
fn scan(a: Allocator, io: std.Io, lang: Lang, root: []const u8) std.StringHashMapUnmanaged(i96) {
    var out: std.StringHashMapUnmanaged(i96) = .empty;
    const found = walk.collect(a, io, root, .{ .exclude = &.{ "node_modules", "target", ".zig-cache", "zig-out" } }) catch return out;
    for (found.files) |f| {
        if (!lang.watches(f.path)) continue;
        const st = std.Io.Dir.cwd().statFile(io, f.path, .{}) catch continue;
        out.put(a, f.path, st.mtime.nanoseconds) catch {};
    }
    return out;
}

/// 深拷贝一个 JSON 值（进长期的 arena）
fn cloneValue(a: Allocator, v: Value) !Value {
    const json = try std.json.Stringify.valueAlloc(a, v, .{});
    return std.json.parseFromSliceLeaky(Value, a, json, .{ .allocate = .alloc_always });
}

// ───────────── 服务器表 ─────────────

/// 开着的语言服务器（共享服务）：（语言、根目录）→ 服务器
pub const Servers = struct {
    gpa: Allocator,
    io: std.Io,
    lock: std.Io.Mutex = .init,
    list: std.ArrayList(*Server) = .empty,

    pub fn init(gpa: Allocator, io: std.Io) Servers {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(s: *Servers) void {
        for (s.list.items) |x| x.deinit();
        s.list.deinit(s.gpa);
    }

    /// 管 p 的语言服务器：已经开着的复用，没有或断了就起一个；起不来时 why 里是原因
    pub fn get(s: *Servers, a: Allocator, lang: Lang, p: []const u8, why: *[]const u8) ?*Server {
        const launch = locate(a, s.io, lang, p, why) orelse return null;
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        var i: usize = 0;
        while (i < s.list.items.len) {
            const x = s.list.items[i];
            if (x.lang == lang and std.ascii.eqlIgnoreCase(x.root, launch.root)) {
                if (x.alive()) return x;
                _ = s.list.orderedRemove(i);
                x.deinit();
                continue;
            }
            i += 1;
        }
        const server = Server.start(s.gpa, s.io, lang, launch) catch |e| {
            why.* = a.print("起不来 {s}（{s}）：{t}", .{ launch.argv[0], lang.name(), e }) catch "";
            return null;
        };
        s.list.append(s.gpa, server) catch {
            server.deinit();
            return null;
        };
        return server;
    }

    /// 已经开着的（不起新的、不等锁）：类型提示这种顺带的请求不该为等启动卡住
    pub fn running(s: *Servers, a: Allocator, lang: Lang, p: []const u8) ?*Server {
        var why: []const u8 = "";
        const launch = locate(a, s.io, lang, p, &why) orelse return null;
        if (!s.lock.tryLock()) return null;
        defer s.lock.unlock(s.io);
        for (s.list.items) |x| if (x.lang == lang and std.ascii.eqlIgnoreCase(x.root, launch.root) and x.alive()) return x;
        return null;
    }

    /// 在后台把语言服务器起起来，下次要用时就有
    pub fn warmUp(s: *Servers, lang: Lang, p: []const u8) void {
        const copy = s.gpa.dupe(u8, p) catch return;
        const th = std.Thread.spawn(.{}, warmThread, .{ s, lang, copy }) catch {
            s.gpa.free(copy);
            return;
        };
        th.detach();
    }

    fn warmThread(s: *Servers, lang: Lang, p: []const u8) void {
        defer s.gpa.free(p);
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        var why: []const u8 = "";
        if (s.get(arena.allocator(), lang, p, &why)) |server| server.syncDisk();
    }

    /// mat_info 用
    pub fn summary(s: *Servers, a: Allocator) []const []const u8 {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        var out: std.ArrayList([]const u8) = .empty;
        for (s.list.items) |x| if (x.alive()) {
            out.append(a, a.print("语言服务器 {s}：{s}{s}{s}", .{ x.lang.name(), x.root, if (x.note != null) "；" else "", x.note orelse "" }) catch continue) catch {};
        };
        return out.items;
    }
};

test "uri 和路径来回换、语言按扩展名" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = "C:\\Users\\x\\项目 a\\b.ts";
    const uri = try toUri(a, p);
    try t.expectEqualStrings(p, try fromUri(a, uri));
    try t.expectEqualStrings(p, try fromUri(a, "file:///c%3A/Users/x/%E9%A1%B9%E7%9B%AE%20a/b.ts"));
    try t.expectEqualStrings(try uriKey(a, "file:///C:/A/b.zig"), try uriKey(a, "file:///c%3A/a/B.zig"));
    try t.expect(Lang.of("a/b.tsx") == .typescript and Lang.of("x.rs") == .rust and Lang.of("build.zig.zon") == .zig and Lang.of("a.css") == null);
    try t.expect(Lang.typescript.watches("tsconfig.json") and Lang.rust.watches("C:\\x\\Cargo.toml"));
}
