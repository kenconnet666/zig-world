//! 工具的登记：一个工具是名字、界面上的中文名、说明、参数类型和执行函数。参数的 JSON Schema 从 Zig 类型在编译期得出
//!（字段的说明写在参数类型的 `docs` 表里，同组件的写法），调用时把 JSON 参数还原成这个类型。
//!
//!   const ReadArgs = struct {
//!       files: []const File,
//!       max_lines: ?u32 = null,
//!       pub const docs = .{ .files = "Files to read", .max_lines = "Max lines per file" };
//!       pub const aliases = .{.{ "paths", "files" }};      // 旧名字：不算不认识的参数
//!   };
//!   pub const tool = agent.tool.define(.{ .name = "read_many", .title = "批量读", .description = "...", .read_only = true }, ReadArgs, read);
//!   fn read(ctx: *agent.tool.Ctx, args: ReadArgs) ![]const u8 { ... return ctx.print("...", .{}); }
//!
//! 和 Rust 版 mat（my-agent-tools 的 main.rs）一样的容错：客户端没拿到 Schema 时会把数组、对象、布尔、数字写成字符串
//!（`"edits": "[{…}]"`、`"true"`、`"180000"`），按字段类型还原；不认识的参数在结果末尾提一句并列出认识的。
//! 工具报错用 `ctx.fail(…)`（给人看的一句话），其它错误变成“出错了：错误名”。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Workspace = @import("workspace.zig").Workspace;

/// 一次调用的环境
pub const Ctx = struct {
    /// 线程安全的长期分配器（服务里存的东西用它）
    gpa: Allocator,
    /// 这次调用的 arena：参数、结果文字都在里面，调用结束整个扔掉
    arena: Allocator,
    io: std.Io,
    ws: Workspace,
    services: *Services,
    tool: []const u8 = "",
    /// fail 给的说明
    message: []const u8 = "",
    /// 这次调用主要看、改的地方（读文件、改文件的工具填）：IDE 开着时报给它的 Agent 窗口，跟随时跳过去
    location: ?Location = null,

    pub const Location = struct { path: []const u8, line: u32 = 0 };

    /// 给人看的错误：`return ctx.fail("找不到 {s}", .{path});`
    pub fn fail(c: *Ctx, comptime fmt: []const u8, args: anytype) error{ToolFailed} {
        c.message = c.arena.print(fmt, args) catch "内存不够";
        return error.ToolFailed;
    }

    /// 在 arena 里格式化（结果文字用）
    pub fn print(c: *Ctx, comptime fmt: []const u8, args: anytype) Allocator.Error![]u8 {
        return c.arena.print(fmt, args);
    }

    /// 这个进程里共用的服务（文件缓存、PowerShell 会话……），第一次用到时建
    pub fn service(c: *Ctx, comptime T: type) *T {
        return c.services.get(T);
    }
};

/// 按类型放的共享服务：第一次 `get(T)` 时建（T 有 `init(gpa, io) T` 就用它，否则是默认值），进程结束时按相反顺序 deinit。
/// 服务自己负责线程安全（工具调用各在各的线程里跑）
pub const Services = struct {
    gpa: Allocator,
    io: std.Io,
    lock: std.Io.Mutex = .init,
    entries: std.ArrayList(Entry) = .empty,

    const Entry = struct { name: []const u8, ptr: *anyopaque, deinit: *const fn (Allocator, *anyopaque) void };

    pub fn init(gpa: Allocator, io: std.Io) Services {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(s: *Services) void {
        while (s.entries.pop()) |e| e.deinit(s.gpa, e.ptr);
        s.entries.deinit(s.gpa);
    }

    pub fn get(s: *Services, comptime T: type) *T {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        for (s.entries.items) |e| if (std.mem.eql(u8, e.name, @typeName(T))) return @ptrCast(@alignCast(e.ptr));
        const p = s.gpa.create(T) catch @panic("OOM");
        p.* = if (@hasDecl(T, "init")) T.init(s.gpa, s.io) else .{};
        s.entries.append(s.gpa, .{ .name = @typeName(T), .ptr = p, .deinit = struct {
            fn f(gpa: Allocator, ptr: *anyopaque) void {
                const t: *T = @ptrCast(@alignCast(ptr));
                if (@hasDecl(T, "deinit")) t.deinit();
                gpa.destroy(t);
            }
        }.f }) catch @panic("OOM");
        return p;
    }

    /// 已经建了的（mat_info 报状态用；没建的不建）
    pub fn peek(s: *Services, comptime T: type) ?*T {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        for (s.entries.items) |e| if (std.mem.eql(u8, e.name, @typeName(T))) return @ptrCast(@alignCast(e.ptr));
        return null;
    }
};

/// 测试用：临时目录当工作区，配好服务和调用环境（文件类工具的测试共用）。`var f: tool.Fixture = undefined; try f.init(); defer f.deinit();`
pub const Fixture = struct {
    tmp: std.testing.TmpDir,
    arena: std.heap.ArenaAllocator,
    services: Services,
    ctx: Ctx,

    pub fn init(f: *Fixture) !void {
        const t = std.testing;
        f.tmp = t.tmpDir(.{});
        f.arena = .init(t.allocator);
        f.services = .{ .gpa = t.allocator, .io = t.io };
        const root = try f.tmp.dir.realPathFileAlloc(t.io, ".", f.arena.allocator());
        f.ctx = .{ .gpa = t.allocator, .arena = f.arena.allocator(), .io = t.io, .ws = .{ .root = root }, .services = &f.services };
    }

    pub fn deinit(f: *Fixture) void {
        f.services.deinit();
        f.arena.deinit();
        f.tmp.cleanup();
    }

    /// 写一个文件（上级目录没有就建）
    pub fn write(f: *Fixture, path: []const u8, data: []const u8) !void {
        if (std.Io.Dir.path.dirname(path)) |d| try f.tmp.dir.createDirPath(std.testing.io, d);
        try f.tmp.dir.writeFile(std.testing.io, .{ .sub_path = path, .data = data });
    }

    pub fn read(f: *Fixture, path: []const u8) ![]const u8 {
        return f.tmp.dir.readFileAlloc(std.testing.io, path, f.arena.allocator(), .limited(1 << 20));
    }
};

/// 一次调用的结果（文字在调用的 arena 里）
pub const Result = struct { text: []const u8, is_error: bool = false };

pub const Spec = struct {
    name: []const u8,
    /// 界面上显示的中文名
    title: []const u8,
    description: []const u8,
    read_only: bool = false,
    destructive: bool = false,
};

pub const Tool = struct {
    spec: Spec,
    /// 参数的 JSON Schema（写进 Stringify）
    schema: *const fn (*std.json.Stringify) std.json.Stringify.Error!void,
    call: *const fn (*Ctx, Value) Result,
    /// 这次调用能不能转后台：能就给一个给人看的名字（只读的慢调用；写文件的转后台会和前台的修改撞上）
    background: ?*const fn (Allocator, Value) ?[]const u8 = null,

    /// 写这个工具在 tools/list 里的一项
    pub fn describe(t: Tool, w: *std.json.Stringify) std.json.Stringify.Error!void {
        try w.beginObject();
        try w.objectField("name");
        try w.write(t.spec.name);
        try w.objectField("title");
        try w.write(t.spec.title);
        try w.objectField("description");
        try w.write(t.spec.description);
        try w.objectField("inputSchema");
        try t.schema(w);
        try w.objectField("annotations");
        try w.write(.{ .title = t.spec.title, .readOnlyHint = t.spec.read_only, .destructiveHint = t.spec.destructive, .openWorldHint = false });
        try w.endObject();
    }
};

/// 登记一个工具：参数类型 Args 给出 Schema 和解析，f 是执行函数
pub fn define(comptime spec: Spec, comptime Args: type, comptime f: fn (*Ctx, Args) anyerror![]const u8) Tool {
    return .{
        .spec = spec,
        .schema = struct {
            fn w(s: *std.json.Stringify) std.json.Stringify.Error!void {
                try writeSchema(Args, s, null);
            }
        }.w,
        .call = struct {
            fn call(ctx: *Ctx, raw: Value) Result {
                ctx.tool = spec.name;
                var value = raw;
                const note = prepare(Args, ctx.arena, spec.name, &value) catch |e| return .{ .text = if (e == error.BadJson) ctx.arena.print("{s} 的参数不是合法的 JSON：{s}", .{ spec.name, bad_json }) catch "参数不是合法的 JSON" else "内存不够", .is_error = true };
                const args = std.json.parseFromValueLeaky(Args, ctx.arena, value, .{ .ignore_unknown_fields = true }) catch |e|
                    return .{ .text = ctx.arena.print("参数不对（{t}）；{s} 的参数是 {s}", .{ e, spec.name, fieldList(Args) }) catch "参数不对", .is_error = true };
                const text = f(ctx, args) catch |e| return .{
                    .text = if (e == error.ToolFailed) ctx.message else ctx.arena.print("出错了：{t}", .{e}) catch "出错了",
                    .is_error = true,
                };
                if (note) |n| return .{ .text = ctx.arena.print("{s}\n\n{s}", .{ text, n }) catch text };
                return .{ .text = text };
            }
        }.call,
    };
}

/// 参数的名字，用顿号连起来（编译期）
fn fieldList(comptime Args: type) []const u8 {
    return comptime blk: {
        var out: []const u8 = "";
        for (@typeInfo(Args).@"struct".field_names, 0..) |name, i| out = out ++ (if (i > 0) "、" else "") ++ name;
        break :blk out;
    };
}

fn isAlias(comptime Args: type, key: []const u8) bool {
    if (!@hasDecl(Args, "aliases")) return false;
    inline for (Args.aliases) |pair| if (std.mem.eql(u8, key, pair[0])) return true;
    return false;
}

/// prepare 报 BadJson 时的说明（哪个参数、第几行第几列、附近的原文）；工具调用一次只有一个线程在用
threadlocal var bad_json: []const u8 = "";

/// 调用前整理参数：别名换成正名、字符串化的数组 / 对象 / 布尔 / 数字还原；返回不认识的参数的提示。
/// 数组 / 对象参数给了像 JSON 又解析不了的字符串（漏了转义）：报 BadJson，说明在 bad_json
fn prepare(comptime Args: type, a: Allocator, name: []const u8, value: *Value) !?[]const u8 {
    if (value.* == .null) value.* = .{ .object = .empty };
    if (value.* != .object) return null;
    const obj = &value.object;
    if (@hasDecl(Args, "aliases")) inline for (Args.aliases) |pair| {
        if (!obj.contains(pair[1])) if (obj.fetchOrderedRemove(pair[0])) |kv| try obj.put(a, pair[1], kv.value);
    };
    const info = @typeInfo(Args).@"struct";
    inline for (info.field_names, info.field_types) |fname, FT| {
        if (obj.getPtr(fname)) |v| if (v.* == .string) {
            const trimmed = std.mem.trim(u8, v.string, " \t\r\n");
            if (restore(FT, a, v.string)) |r| {
                v.* = r;
            } else if ((kindOf(FT) == .array or kindOf(FT) == .object) and trimmed.len > 0 and (trimmed[0] == '[' or trimmed[0] == '{')) {
                bad_json = try a.print("{s}：{s}", .{ fname, try jsonProblem(a, trimmed) });
                return error.BadJson;
            } else if (kindOf(FT) == .array) {
                // 数组参数给了一个普通字符串（不是字符串化的 JSON）：当成只有它一项（read_many 的 files 只写一个路径）
                var one: std.json.Array = .init(a);
                try one.append(v.*);
                v.* = .{ .array = one };
            }
        };
    }
    var unknown: std.ArrayList(u8) = .empty;
    for (obj.keys()) |key| {
        const known = inline for (info.field_names) |fname| {
            if (std.mem.eql(u8, key, fname)) break true;
        } else isAlias(Args, key);
        if (known) continue;
        if (unknown.items.len > 0) try unknown.appendSlice(a, "、");
        try unknown.appendSlice(a, key);
    }
    if (unknown.items.len == 0) return null;
    return try a.print("（不认识的参数，已忽略：{s}；{s} 的参数是 {s}）", .{ unknown.items, name, fieldList(Args) });
}

/// JSON 文字哪里错了：第几行第几列、什么错、前后的原文（一长串里漏了一个转义时一眼看到）
fn jsonProblem(a: Allocator, text: []const u8) ![]const u8 {
    var scanner = std.json.Scanner.initCompleteInput(a, text);
    var diag: std.json.Diagnostics = .{};
    scanner.enableDiagnostics(&diag);
    _ = std.json.parseFromTokenSourceLeaky(Value, a, &scanner, .{}) catch |e| {
        const at: usize = @intCast(@min(diag.getByteOffset(), text.len));
        const from = at -| 60;
        const to = @min(text.len, at + 30);
        return a.print("第 {d} 行第 {d} 列（第 {d} 字节）{t}，附近是 …{s}❘{s}…（❘ 是出错的位置；常见原因：字符串里的 \\ \" 换行没转义、数组里的字符串没加引号。只改一处、新建文件时用顶层的参数写原文，不用转义）", .{ diag.getLine(), diag.getColumn(), at, e, text[from..at], text[at..to] });
    };
    return "类型对不上";
}

const Kind = enum { string, boolean, integer, number, array, object, any };

fn kindOf(comptime T: type) Kind {
    return switch (@typeInfo(T)) {
        .bool => .boolean,
        .int, .comptime_int => .integer,
        .float, .comptime_float => .number,
        .optional => |o| kindOf(o.child),
        .@"enum" => .string,
        .pointer => |p| if (p.size == .slice and p.child == u8) .string else .array,
        .array => .array,
        .@"struct" => if (T == Value) .any else .object,
        .@"union" => if (T == Value) .any else .object,
        else => .any,
    };
}

/// 字段不是字符串而客户端给了字符串：按 JSON 解析（套了两层引号的再剥一层），类型对得上才换
fn restore(comptime FT: type, a: Allocator, text: []const u8) ?Value {
    const kind = kindOf(FT);
    if (kind == .string or kind == .any) return null;
    var parsed = std.json.parseFromSliceLeaky(Value, a, std.mem.trim(u8, text, " \t\r\n"), .{}) catch return null;
    if (parsed == .string) parsed = std.json.parseFromSliceLeaky(Value, a, std.mem.trim(u8, parsed.string, " \t\r\n"), .{}) catch return null;
    const fits = switch (parsed) {
        .array => kind == .array,
        .object => kind == .object,
        .bool => kind == .boolean,
        .integer => kind == .integer or kind == .number,
        .float => kind == .number,
        else => false,
    };
    return if (fits) parsed else null;
}

/// 类型 T 的 JSON Schema（同 schemars 的写法：可空的简单类型写成 `"type": ["string", "null"]`；没有默认值的字段进 required）
pub fn writeSchema(comptime T: type, w: *std.json.Stringify, description: ?[]const u8) std.json.Stringify.Error!void {
    try w.beginObject();
    if (description) |d| {
        try w.objectField("description");
        try w.write(d);
    }
    try writeType(T, w, false);
    try w.endObject();
}

fn typeName(k: Kind) []const u8 {
    return switch (k) {
        .string => "string",
        .boolean => "boolean",
        .integer => "integer",
        .number => "number",
        .array => "array",
        .object => "object",
        .any => unreachable,
    };
}

/// 写类型的那几个键（在已经开着的对象里）
fn writeType(comptime T: type, w: *std.json.Stringify, nullable: bool) std.json.Stringify.Error!void {
    switch (@typeInfo(T)) {
        .optional => |o| return writeType(o.child, w, true),
        else => {},
    }
    const kind = comptime kindOf(T);
    if (kind == .any) return;
    try w.objectField("type");
    // 数组也认字符串：客户端按 "array" 会把参数当 JSON 解析，写了裸字符串（"include": *.zig）或漏了转义的长 JSON
    // 在客户端就被拒（只说 could not be parsed）。认字符串后到这边：裸字符串当一项，坏 JSON 报第几行第几列（prepare）
    if (nullable or kind == .array) {
        try w.beginArray();
        try w.write(typeName(kind));
        if (kind == .array) try w.write("string");
        if (nullable) try w.write("null");
        try w.endArray();
    } else try w.write(typeName(kind));
    switch (@typeInfo(T)) {
        .int => |i| if (i.signedness == .unsigned) {
            try w.objectField("minimum");
            try w.write(0);
        },
        .@"enum" => |e| {
            try w.objectField("enum");
            try w.beginArray();
            inline for (e.field_names) |n| try w.write(n);
            if (nullable) try w.write(null);
            try w.endArray();
        },
        .pointer => |p| if (kind == .array) {
            try w.objectField("items");
            try writeSchema(p.child, w, null);
        },
        .array => |arr| {
            try w.objectField("items");
            try writeSchema(arr.child, w, null);
        },
        .@"struct" => |s| if (comptime isStringMap(T)) {
            // std.json.ArrayHashMap(V)：任意键的对象
            try w.objectField("additionalProperties");
            try writeSchema(@FieldType(@FieldType(T, "map").KV, "value"), w, null);
        } else {
            try w.objectField("properties");
            try w.beginObject();
            inline for (s.field_names, s.field_types) |n, FT| {
                try w.objectField(n);
                const doc: ?[]const u8 = if (@hasDecl(T, "docs") and @hasField(@TypeOf(T.docs), n)) @field(T.docs, n) else null;
                try writeSchema(FT, w, doc);
            }
            try w.endObject();
            try w.objectField("required");
            try w.beginArray();
            inline for (s.field_names, s.field_types, s.field_attrs) |n, FT, attrs| if (attrs.defaultValue(FT) == null) try w.write(n);
            try w.endArray();
        },
        else => {},
    }
}

/// std.json.ArrayHashMap(V) 这样的“任意键”对象（有 map 字段、自己解析 JSON）
fn isStringMap(comptime T: type) bool {
    return @hasField(T, "map") and @hasDecl(T, "jsonParse") and @hasDecl(@FieldType(T, "map"), "KV");
}

/// 给测试和 tools 子命令用：工具的 Schema 文字
pub fn schemaText(a: Allocator, t: Tool) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(a);
    var s: std.json.Stringify = .{ .writer = &aw.writer };
    try t.schema(&s);
    return aw.toOwnedSlice();
}

// ───────────── 测试 ─────────────

const testing = std.testing;

const TestArgs = struct {
    files: []const struct { path: []const u8, start: ?u32 = null },
    dry_run: bool = false,
    limit: ?u32 = null,
    mode: enum { fast, slow } = .fast,
    command: ?[]const u8 = null,
    pub const docs = .{ .files = "Files to read", .dry_run = "Only report" };
    pub const aliases = .{.{ "paths", "files" }};
};

fn testCall(ctx: *Ctx, args: TestArgs) ![]const u8 {
    if (args.files.len == 0) return ctx.fail("没有文件", .{});
    return ctx.print("{d} {s} {} {?d} {t} {?s}", .{ args.files.len, args.files[0].path, args.dry_run, args.limit, args.mode, args.command });
}

test "工具：参数 Schema 从类型来（说明、可空、枚举、嵌套、required）" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const t = define(.{ .name = "t", .title = "测试", .description = "d" }, TestArgs, testCall);
    const text = try schemaText(arena.allocator(), t);
    try testing.expectEqualStrings(
        \\{"type":"object","properties":{"files":{"description":"Files to read","type":["array","string"],"items":{"type":"object","properties":{"path":{"type":"string"},"start":{"type":["integer","null"],"minimum":0}},"required":["path"]}},"dry_run":{"description":"Only report","type":"boolean"},"limit":{"type":["integer","null"],"minimum":0},"mode":{"type":"string","enum":["fast","slow"]},"command":{"type":["string","null"]}},"required":["files"]}
    , text);
}

test "工具：字符串化的参数按类型还原、别名、不认识的参数提一句、fail 的说明" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var services: Services = .init(testing.allocator, testing.io);
    defer services.deinit();
    var ctx: Ctx = .{ .gpa = testing.allocator, .arena = a, .io = testing.io, .ws = .{ .root = "." }, .services = &services };
    const t = define(.{ .name = "t", .title = "测试", .description = "d" }, TestArgs, testCall);
    const v = try std.json.parseFromSliceLeaky(Value, a,
        \\{"paths": "[{\"path\": \"a.zig\"}]", "dry_run": "true", "limit": "\"40\"", "command": "[1]", "mode": "slow", "ports": 1}
    , .{});
    const r = t.call(&ctx, v);
    try testing.expect(!r.is_error);
    try testing.expectEqualStrings("1 a.zig true 40 slow [1]\n\n（不认识的参数，已忽略：ports；t 的参数是 files、dry_run、limit、mode、command）", r.text);
    const bad = t.call(&ctx, try std.json.parseFromSliceLeaky(Value, a, "{\"files\": []}", .{}));
    try testing.expect(bad.is_error);
    try testing.expectEqualStrings("没有文件", bad.text);
    const missing = t.call(&ctx, .null);
    try testing.expect(missing.is_error);
    try testing.expect(std.mem.startsWith(u8, missing.text, "参数不对"));
}

test "服务：按类型第一次用到时建、同一个实例、结束时 deinit" {
    const Counter = struct {
        n: u32 = 0,
        list: std.ArrayList(u8) = .empty,
        gpa: Allocator,
        pub fn init(gpa: Allocator, _: std.Io) @This() {
            return .{ .gpa = gpa };
        }
        pub fn deinit(c: *@This()) void {
            c.list.deinit(c.gpa);
        }
    };
    var services: Services = .init(testing.allocator, testing.io);
    defer services.deinit();
    try testing.expect(services.peek(Counter) == null);
    services.get(Counter).n += 1;
    try services.get(Counter).list.append(testing.allocator, 'x');
    try testing.expectEqual(@as(u32, 1), services.peek(Counter).?.n);
}
