//! 找 zig 和 zls、找 Zig 项目的根目录（同 Rust 版 mat 的 zig.rs）：agent 的 check / lint / 调试、IDE 共用。
//!
//! zig 的顺序：环境变量 `MAT_ZIG` → 项目 build.zig.zon 的 `minimum_zig_version` 对应的 `%LOCALAPPDATA%\zig\<版本>\zig.exe`
//!（zig 的安装习惯）→ PATH 里的 zig → `%LOCALAPPDATA%\zig` 下最新的一个。
//! zls 同理：`MAT_ZLS` → `%LOCALAPPDATA%\zls\<版本>\zls.exe` 里和 zig 主次版本一致的 → PATH → 最新的（不配套时给一句提醒）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const environ = @import("../rpc.zig").inherited_environ;

fn env(a: Allocator, key: []const u8) ?[]const u8 {
    const v = environ.getAlloc(a, key) catch return null;
    return if (v.len == 0) null else v;
}

fn kindOf(io: std.Io, path: []const u8) ?std.Io.File.Kind {
    const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch return null;
    return st.kind;
}

fn isFile(io: std.Io, path: []const u8) bool {
    const k = kindOf(io, path) orelse return false;
    return k != .directory;
}

/// 往上最近的有 build.zig 的目录（Zig 项目的根）；start 可以是文件
pub fn projectRoot(a: Allocator, io: std.Io, start: []const u8) ?[]const u8 {
    var d: []const u8 = if (kindOf(io, start) == .directory) start else std.Io.Dir.path.dirname(start) orelse return null;
    while (true) {
        const f = std.Io.Dir.path.join(a, &.{ d, "build.zig" }) catch return null;
        if (isFile(io, f)) return d;
        d = std.Io.Dir.path.dirname(d) orelse return null;
    }
}

/// 项目要求的 Zig 版本：build.zig.zon 里的 `.minimum_zig_version = "0.17.1"`
pub fn wantedVersion(a: Allocator, io: std.Io, root: []const u8) ?[]const u8 {
    const path = std.Io.Dir.path.join(a, &.{ root, "build.zig.zon" }) catch return null;
    const zon = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(1 << 20)) catch return null;
    const at = std.mem.find(u8, zon, ".minimum_zig_version") orelse return null;
    const rest = zon[at..];
    const start = (std.mem.findScalar(u8, rest, '"') orelse return null) + 1;
    const end = start + (std.mem.findScalar(u8, rest[start..], '"') orelse return null);
    return rest[start..end];
}

/// "0.18.0-dev.1339+1ca205940" → {0, 18, 0, 1339}；正式版的 dev 号算最大（0.17.1 > 0.17.1-dev.x）
fn versionKey(v: []const u8) [4]u32 {
    var main = v;
    var dev: u32 = std.math.maxInt(u32);
    if (std.mem.find(u8, v, "-dev.")) |i| {
        main = v[0..i];
        const rest = v[i + 5 ..];
        const plus = std.mem.findScalar(u8, rest, '+') orelse rest.len;
        dev = std.fmt.parseInt(u32, rest[0..plus], 10) catch 0;
    }
    var key: [4]u32 = .{ 0, 0, 0, dev };
    var parts = std.mem.splitScalar(u8, main, '.');
    for (key[0..3]) |*k| k.* = std.fmt.parseInt(u32, parts.next() orelse "0", 10) catch 0;
    return key;
}

fn newer(_: void, x: Installed, y: Installed) bool {
    return std.mem.order(u32, &versionKey(x.version), &versionKey(y.version)) == .gt;
}

const Installed = struct { version: []const u8, exe: []const u8 };

/// `%LOCALAPPDATA%\<tool>\<版本>\<tool>.exe` 这样装着的各个版本，新的在前
fn installed(a: Allocator, io: std.Io, tool: []const u8) []Installed {
    const lad = env(a, "LOCALAPPDATA") orelse return &.{};
    const base = std.Io.Dir.path.join(a, &.{ lad, tool }) catch return &.{};
    var dir = std.Io.Dir.cwd().openDir(io, base, .{ .iterate = true }) catch return &.{};
    defer dir.close(io);
    var out: std.ArrayList(Installed) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch null) |e| {
        if (e.kind != .directory) continue;
        const exe = a.print("{s}\\{s}\\{s}.exe", .{ base, e.name, tool }) catch break;
        if (!isFile(io, exe)) continue;
        out.append(a, .{ .version = a.dupe(u8, e.name) catch break, .exe = exe }) catch break;
    }
    std.mem.sort(Installed, out.items, {}, newer);
    return out.items;
}

fn onPath(a: Allocator, io: std.Io, exe: []const u8) ?[]const u8 {
    const path = env(a, "PATH") orelse return null;
    var it = std.mem.tokenizeScalar(u8, path, ';');
    while (it.next()) |d| {
        const p = std.Io.Dir.path.join(a, &.{ d, exe }) catch return null;
        if (isFile(io, p)) return p;
    }
    return null;
}

/// 给 dir 所在项目用的 zig
pub fn zigExe(a: Allocator, io: std.Io, dir: []const u8) error{ ZigNotFound, OutOfMemory }![]const u8 {
    if (env(a, "MAT_ZIG")) |p| if (isFile(io, p)) return p;
    const all = installed(a, io, "zig");
    if (projectRoot(a, io, dir)) |root| if (wantedVersion(a, io, root)) |v| {
        for (all) |i| if (std.mem.eql(u8, i.version, v)) return i.exe;
    };
    if (onPath(a, io, "zig.exe")) |p| return p;
    if (all.len > 0) return all[0].exe;
    return error.ZigNotFound;
}

/// 一个 zig 可执行文件的版本（取自所在目录名；不是那样装的就跑 `zig version`）
pub fn zigVersion(a: Allocator, io: std.Io, exe: []const u8) []const u8 {
    if (std.Io.Dir.path.dirname(exe)) |d| {
        const name = std.Io.Dir.path.basename(d);
        if (name.len > 0 and std.ascii.isDigit(name[0])) return name;
    }
    const r = std.process.run(a, io, .{ .argv = &.{ exe, "version" } }) catch return "";
    return std.mem.trim(u8, r.stdout, " \r\n");
}

pub const Zls = struct {
    path: []const u8,
    /// 和 zig 不配套时的提醒
    note: ?[]const u8 = null,
};

/// 给这个 zig 配的 zls：主次版本一致的优先（zls 和 zig 要配套）
pub fn zlsExe(a: Allocator, io: std.Io, zig: []const u8) error{ ZlsNotFound, OutOfMemory }!Zls {
    if (env(a, "MAT_ZLS")) |p| if (isFile(io, p)) return .{ .path = p };
    const zig_version = zigVersion(a, io, zig);
    const want = versionKey(zig_version);
    const all = installed(a, io, "zls");
    for (all) |i| {
        const k = versionKey(i.version);
        if (k[0] == want[0] and k[1] == want[1]) return .{ .path = i.exe };
    }
    if (onPath(a, io, "zls.exe")) |p| return .{ .path = p };
    if (all.len == 0) return error.ZlsNotFound;
    return .{ .path = all[0].exe, .note = try a.print("zls {s} 和 zig {s} 不配套，标准库、build.zig 里的模块可能分析不全（装配套的 zls，或用 MAT_ZLS 指定）", .{ all[0].version, zig_version }) };
}

/// build.zig 里有没有字面地声明某个步骤（`b.step("test", ...)`；用辅助函数拼出名字的看不出来）
pub fn hasStep(a: Allocator, io: std.Io, root: []const u8, name: []const u8) bool {
    const path = std.Io.Dir.path.join(a, &.{ root, "build.zig" }) catch return false;
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(4 << 20)) catch return false;
    const needle = a.print("step(\"{s}\"", .{name}) catch return false;
    return std.mem.find(u8, text, needle) != null;
}

/// 项目树里的一个外部库：名字和目录（绝对路径）
pub const Library = struct { name: []const u8, path: []const u8 };

/// 外部库（同 IDEA 的 External Libraries）：zig.exe 旁边的 `lib/std`（zig 发行包的样子），
/// 和 build.zig.zon 里的依赖——取全局缓存（`ZIG_GLOBAL_CACHE_DIR`，默认 `%LOCALAPPDATA%\zig`）里 `p/<hash>` 已经取到的；
/// 用 `.path` 指向本地目录的依赖在项目里，不算外部库
pub fn libraries(a: Allocator, io: std.Io, zig: []const u8, root: []const u8) []const Library {
    var out: std.ArrayList(Library) = .empty;
    if (std.Io.Dir.path.isAbsolute(zig)) if (std.Io.Dir.path.dirname(zig)) |dir| {
        const std_dir = std.Io.Dir.path.join(a, &.{ dir, "lib", "std" }) catch return out.items;
        if (kindOf(io, std_dir) == .directory) out.append(a, .{ .name = "Zig 标准库", .path = std_dir }) catch {};
    };
    const zon_path = std.Io.Dir.path.join(a, &.{ root, "build.zig.zon" }) catch return out.items;
    const zon = std.Io.Dir.cwd().readFileAlloc(io, zon_path, a, .limited(1 << 20)) catch return out.items;
    const cache = env(a, "ZIG_GLOBAL_CACHE_DIR") orelse blk: {
        const lad = env(a, "LOCALAPPDATA") orelse return out.items;
        break :blk std.Io.Dir.path.join(a, &.{ lad, "zig" }) catch return out.items;
    };
    for (zonDependencies(a, zon)) |dep| {
        const p = std.Io.Dir.path.join(a, &.{ cache, "p", dep.hash }) catch continue;
        if (kindOf(io, p) == .directory) out.append(a, .{ .name = dep.name, .path = p }) catch {};
    }
    return out.items;
}

const Dependency = struct { name: []const u8, hash: []const u8 };

/// build.zig.zon 的 `.dependencies` 里带 `.hash` 的依赖：名字是 `.hash` 前面最近的 `.名字 = .{`（可以是 `.@"名字"`）
fn zonDependencies(a: Allocator, zon: []const u8) []const Dependency {
    var out: std.ArrayList(Dependency) = .empty;
    const deps_at = std.mem.find(u8, zon, ".dependencies") orelse return &.{};
    var i = deps_at;
    while (std.mem.findPos(u8, zon, i, ".hash")) |h| : (i = h + 5) {
        const q1 = std.mem.findScalarPos(u8, zon, h, '"') orelse break;
        const q2 = std.mem.findScalarPos(u8, zon, q1 + 1, '"') orelse break;
        const open = std.mem.findLast(u8, zon[deps_at..h], "= .{") orelse continue;
        // “= .{”前面的名字：跳过空白，往前取到点
        var end = deps_at + open;
        while (end > 0 and zon[end - 1] == ' ') end -= 1;
        var start = end;
        while (start > 0 and zon[start - 1] != '.') start -= 1;
        const name = std.mem.trim(u8, zon[start..end], "@\"");
        if (name.len == 0 or std.mem.eql(u8, name, "dependencies")) continue;
        out.append(a, .{ .name = name, .hash = zon[q1 + 1 .. q2] }) catch break;
    }
    return out.items;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "外部库：build.zig.zon 里带 hash 的依赖（名字可以带引号），本地路径的不算" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const zon =
        \\.{
        \\    .name = .app,
        \\    .dependencies = .{
        \\        .zigimg = .{
        \\            .url = "https://x/zigimg.tar.gz",
        \\            .hash = "zigimg-0.1.0-abc",
        \\        },
        \\        .local = .{ .path = "third_party/local" },
        \\        .@"z-math" = .{ .url = "u", .hash = "zmath-1-def" },
        \\    },
        \\}
    ;
    const deps = zonDependencies(arena.allocator(), zon);
    try testing.expectEqual(@as(usize, 2), deps.len);
    try testing.expectEqualStrings("zigimg", deps[0].name);
    try testing.expectEqualStrings("zigimg-0.1.0-abc", deps[0].hash);
    try testing.expectEqualStrings("z-math", deps[1].name);
    try testing.expectEqualStrings("zmath-1-def", deps[1].hash);
}

test "版本号：正式版排在同号的开发版后面" {
    const gt = struct {
        fn f(x: []const u8, y: []const u8) bool {
            return std.mem.order(u32, &versionKey(x), &versionKey(y)) == .gt;
        }
    }.f;
    try testing.expect(gt("0.17.1", "0.17.1-dev.5+abc"));
    try testing.expect(gt("0.18.0-dev.1339+1ca205940", "0.18.0-dev.1311+3a0e028c5"));
    try testing.expect(gt("0.18.0-dev.1", "0.17.1"));
}

test "项目根目录和要求的 zig 版本" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "build.zig", .data = "b.step(\"check\", \"\")" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "build.zig.zon", .data = ".{\n    .name = .x,\n    .minimum_zig_version = \"0.17.1\",\n}\n" });
    try tmp.dir.createDirPath(testing.io, "src/a");
    const base = try tmp.dir.realPathFileAlloc(testing.io, ".", a);
    const root = projectRoot(a, testing.io, try std.Io.Dir.path.join(a, &.{ base, "src", "a" })).?;
    try testing.expectEqualStrings(base, root);
    try testing.expectEqualStrings("0.17.1", wantedVersion(a, testing.io, root).?);
    try testing.expect(hasStep(a, testing.io, root, "check"));
    try testing.expect(!hasStep(a, testing.io, root, "test"));
}
