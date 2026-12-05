//! 构建图：项目的顶层步骤，和每个步骤（连同它依赖的步骤）编译的单元（exe / 库 / 测试）的根源文件。
//! 经 Zig 0.17 的构建系统协议拿（`zig build --listen=-`：服务端先发握手，再发配置文件的路径；做法同 ZLS 的 src/bsp.zig），
//! 配置文件用 std.Build.Configuration 读。比解析 build.zig 可靠：是构建脚本跑出来的真实的图。
//!
//! Zig 插件用它给行号栏的运行标记找步骤：`test` 找编译这个文件的测试步骤，`pub fn main` 找跑这个程序的步骤
//!（ZigBrains 直接 `zig test <文件>`，文件用到 build.zig 里定义的模块时编不过）。
//! 只看根包里的步骤和源文件；生成的根源文件（别的步骤的产物）不算。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Configuration = std.Build.Configuration;
const Client = std.zig.Client;

pub const Kind = enum { exe, lib, obj, @"test" };

/// 一个编译单元：root 是根模块的源文件（绝对路径）
pub const Unit = struct { kind: Kind, root: []const u8 };

pub const Step = struct {
    name: []const u8,
    description: []const u8,
    units: []const Unit,
};

pub const Graph = struct {
    arena: std.heap.ArenaAllocator,
    steps: []const Step = &.{},
    /// 项目声明了 `-Dtest-filter`（测试只跑名字对得上的；同 zig build test 的常见写法）
    test_filter: bool = false,

    pub fn deinit(g: *Graph) void {
        g.arena.deinit();
    }

    /// 测试 file 的步骤：names 里的步骤中，有个测试单元的根源文件所在目录包含 file、目录最深的那个
    ///（文件属于最近的模块）；一样深时取单元少的（聚合所有测试的 `test` 步骤排在单个模块的后面）
    pub fn testStepFor(g: *const Graph, file: []const u8, names: []const []const u8) ?[]const u8 {
        return g.best(file, names, .@"test");
    }

    /// 跑 file 的步骤：names 里的步骤中，有个 exe 单元的根源文件就是 file 的（一样时取单元少的）
    pub fn runStepFor(g: *const Graph, file: []const u8, names: []const []const u8) ?[]const u8 {
        return g.best(file, names, .exe);
    }

    fn best(g: *const Graph, file: []const u8, names: []const []const u8, kind: Kind) ?[]const u8 {
        var found: ?*const Step = null;
        var score: usize = 0;
        for (g.steps) |*st| {
            if (!contains(names, st.name)) continue;
            for (st.units) |u| {
                if (u.kind != kind) continue;
                const s: usize = switch (kind) {
                    .exe => if (samePath(u.root, file)) u.root.len else continue,
                    else => blk: {
                        const dir = std.Io.Dir.path.dirname(u.root) orelse continue;
                        break :blk if (under(dir, file)) dir.len else continue;
                    },
                };
                if (found == null or s > score or (s == score and st.units.len < found.?.units.len)) {
                    found = st;
                    score = s;
                }
            }
        }
        return if (found) |st| st.name else null;
    }
};

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

fn sameChar(x: u8, y: u8) bool {
    const nx = if (x == '/') '\\' else std.ascii.toLower(x);
    const ny = if (y == '/') '\\' else std.ascii.toLower(y);
    return nx == ny;
}

fn samePath(x: []const u8, y: []const u8) bool {
    if (x.len != y.len) return false;
    for (x, y) |cx, cy| if (!sameChar(cx, cy)) return false;
    return true;
}

/// file 在目录 dir 里（Windows 的路径不分大小写、/ 和 \ 一样）
fn under(dir: []const u8, file: []const u8) bool {
    const d = std.mem.trimEnd(u8, dir, "\\/");
    if (file.len <= d.len or !samePath(d, file[0..d.len])) return false;
    return file[d.len] == '\\' or file[d.len] == '/';
}

pub const LoadError = error{ ConfigureFailed, ProtocolFailed } || Allocator.Error || std.process.SpawnError || std.Io.File.OpenError || Configuration.LoadFileError;

/// 后台读构建图（同 build_task.Task：自己的线程和 Io），界面每帧 take 一下
pub const Loader = struct {
    gpa: Allocator,
    threaded: std.Io.Threaded,
    thread: std.Thread = undefined,
    zig: []u8,
    root: []u8,
    notify: ?*const fn () void,
    finished: std.atomic.Value(bool) = .init(false),
    result: LoadError!Graph = error.ProtocolFailed,
    taken: bool = false,

    pub fn start(gpa: Allocator, zig: []const u8, root: []const u8, notify: ?*const fn () void) !*Loader {
        const l = try gpa.create(Loader);
        errdefer gpa.destroy(l);
        l.* = .{ .gpa = gpa, .threaded = .init(gpa, .{ .environ = @import("rpc").inherited_environ }), .zig = try gpa.dupe(u8, zig), .root = try gpa.dupe(u8, root), .notify = notify };
        errdefer l.free();
        l.thread = try std.Thread.spawn(.{}, run, .{l});
        return l;
    }

    fn run(l: *Loader) void {
        l.result = load(l.gpa, l.threaded.io(), l.zig, l.root);
        l.finished.store(true, .release);
        if (l.notify) |f| f();
    }

    /// 读完了就交出结果（只交一次，图归调用方）；还在读是 null
    pub fn take(l: *Loader) ?(LoadError!Graph) {
        if (l.taken or !l.finished.load(.acquire)) return null;
        l.thread.join();
        l.taken = true;
        return l.result;
    }

    /// 等线程结束、释放（没交出去的图一起释放）
    pub fn deinit(l: *Loader) void {
        if (!l.taken) {
            l.thread.join();
            if (l.result) |*g| g.deinit() else |_| {}
        }
        l.free();
    }

    fn free(l: *Loader) void {
        l.threaded.deinit();
        l.gpa.free(l.zig);
        l.gpa.free(l.root);
        l.gpa.destroy(l);
    }
};

/// 在项目根目录 root 里跑 `zig build --listen=-` 拿配置、整理成图（会跑一次构建脚本的配置，有缓存时很快；在后台线程调）。
/// build.zig 编不过是 ConfigureFailed
pub fn load(gpa: Allocator, io: std.Io, zig: []const u8, root: []const u8) LoadError!Graph {
    var g: Graph = .{ .arena = .init(gpa) };
    errdefer g.arena.deinit();
    const a = g.arena.allocator();
    const conf_path = try requestConfiguration(a, io, zig, root);
    const full = if (std.Io.Dir.path.isAbsolute(conf_path)) conf_path else try std.Io.Dir.path.join(a, &.{ root, conf_path });
    const file = try std.Io.Dir.cwd().openFile(io, full, .{});
    defer file.close(io);
    const c = try Configuration.loadFile(a, io, file);
    g.steps = try collect(a, &c, root);
    for (c.available_options) |o| if (std.mem.eql(u8, o.name.slice(&c), "test-filter")) {
        g.test_filter = true;
    };
    return g;
}

/// 构建系统协议：等握手和配置文件的路径（相对子进程的工作目录），发 exit 让它退出
fn requestConfiguration(a: Allocator, io: std.Io, zig: []const u8, root: []const u8) LoadError![]const u8 {
    // 标准错误不要：配置失败的原因在 bsp_configuration_failed 的消息里（管道没人读会把子进程堵住）
    var child = try std.process.spawn(io, .{ .argv = &.{ zig, "build", "--listen=-" }, .cwd = .{ .path = root }, .stdin = .pipe, .stdout = .pipe, .stderr = .ignore });
    defer child.kill(io);
    var rbuf: [16 * 1024]u8 = undefined;
    var reader = child.stdout.?.reader(io, &rbuf);
    var wbuf: [64]u8 = undefined;
    var writer = child.stdin.?.writer(io, &wbuf);
    const client: Client = .{ .in = &reader.interface, .out = &writer.interface };
    while (true) {
        const h = client.receiveMessage() catch return error.ProtocolFailed;
        switch (h.tag) {
            .bsp_configuration => {
                const path = a.dupe(u8, client.in.take(h.bytes_len) catch return error.ProtocolFailed) catch return error.OutOfMemory;
                client.serveBodylessMessage(.exit) catch {};
                _ = child.wait(io) catch {};
                return path;
            },
            .bsp_configuration_failed => return error.ConfigureFailed,
            // 握手（带基准路径）和别的消息不用
            else => client.in.discardAll(h.bytes_len) catch return error.ProtocolFailed,
        }
    }
}

/// 根包里的顶层步骤，各自顺着依赖收集编译单元
fn collect(a: Allocator, c: *const Configuration, root: []const u8) Allocator.Error![]const Step {
    var steps: std.ArrayList(Step) = .empty;
    var seen: std.array_hash_map.Auto(Configuration.Step.Index, void) = .empty;
    for (c.steps, 0..) |*st, i| {
        if (st.owner != .root) continue;
        const top = st.extended.cast(c, Configuration.Step.TopLevel) orelse continue;
        seen.clearRetainingCapacity();
        try seen.put(a, @fromBackingInt(@intCast(i)), {});
        var units: std.ArrayList(Unit) = .empty;
        var k: usize = 0;
        while (k < seen.count()) : (k += 1) {
            const s = seen.keys()[k].ptr(c);
            if (s.extended.cast(c, Configuration.Step.Compile)) |comp| if (try unitOf(a, c, comp, root)) |u| try units.append(a, u);
            for (s.deps.slice(c)) |d| try seen.put(a, d, {});
        }
        try steps.append(a, .{ .name = st.name.slice(c), .description = top.description.slice(c), .units = units.items });
    }
    return steps.items;
}

fn unitOf(a: Allocator, c: *const Configuration, comp: Configuration.Step.Compile, root: []const u8) Allocator.Error!?Unit {
    const module = comp.root_module.get(c);
    const lazy = (module.root_source_file.unwrap() orelse return null).get(c);
    const sub = switch (lazy) {
        // 只要根包的源文件（依赖包的不在项目里）
        .source_path => |sp| if (sp.owner == .root) sp.sub_path.slice(c) else return null,
        .relative => |r| if (r.flags.base == .build_root or r.flags.base == .cwd) r.sub_path.slice(c) else return null,
        .generated => return null,
    };
    const path = try std.Io.Dir.path.join(a, &.{ root, sub });
    for (path) |*ch| if (ch.* == '/') {
        ch.* = '\\';
    };
    const kind: Kind = switch (comp.flags3.kind) {
        .exe => .exe,
        .lib => .lib,
        .obj => .obj,
        .@"test", .test_obj => .@"test",
    };
    return .{ .kind = kind, .root = path };
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "构建图：文件归到目录最深的测试模块、一样深时取单元少的步骤；main 按根源文件找 exe" {
    var g: Graph = .{ .arena = .init(testing.allocator) };
    defer g.deinit();
    g.steps = &.{
        .{ .name = "test", .description = "", .units = &.{ .{ .kind = .@"test", .root = "C:\\w\\src\\kit\\root.zig" }, .{ .kind = .@"test", .root = "C:\\w\\src\\plugins\\zig\\root.zig" } } },
        .{ .name = "test-kit", .description = "", .units = &.{.{ .kind = .@"test", .root = "C:\\w\\src\\kit\\root.zig" }} },
        .{ .name = "test-zig-plugin", .description = "", .units = &.{.{ .kind = .@"test", .root = "C:\\w\\src\\plugins\\zig\\root.zig" }} },
        .{ .name = "test-zig-toolchain", .description = "", .units = &.{.{ .kind = .@"test", .root = "C:\\w\\src\\plugins\\zig\\toolchain\\root.zig" }} },
        .{ .name = "run-ide", .description = "", .units = &.{.{ .kind = .exe, .root = "C:\\w\\tools\\ide\\main.zig" }} },
    };
    const names: []const []const u8 = &.{ "test", "test-kit", "test-zig-plugin", "test-zig-toolchain", "run-ide" };
    try testing.expectEqualStrings("test-kit", g.testStepFor("c:/w/src/kit/input/code_editor.zig", names).?);
    try testing.expectEqualStrings("test-zig-toolchain", g.testStepFor("C:\\w\\src\\plugins\\zig\\toolchain\\pdb.zig", names).?);
    try testing.expectEqualStrings("test-zig-plugin", g.testStepFor("C:\\w\\src\\plugins\\zig\\editor.zig", names).?);
    try testing.expect(g.testStepFor("C:\\w\\tools\\x.zig", names) == null);
    // 不在 names 里的步骤不算
    try testing.expectEqualStrings("test", g.testStepFor("C:\\w\\src\\kit\\a.zig", &.{"test"}).?);
    try testing.expectEqualStrings("run-ide", g.runStepFor("c:\\w\\tools\\ide\\main.zig", names).?);
    try testing.expect(g.runStepFor("C:\\w\\tools\\ide\\app.zig", names) == null);
}

test "构建图：经构建系统协议读本仓库的图（没有 zig 时跳过）" {
    const locate = @import("locate.zig");
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = std.Io.Dir.cwd().realPathFileAlloc(testing.io, ".", a) catch return error.SkipZigTest;
    const zig = locate.zigExe(a, testing.io, root) catch return error.SkipZigTest;
    var g = load(testing.allocator, testing.io, zig, root) catch |e| {
        std.log.warn("读不到构建图：{t}", .{e});
        return error.SkipZigTest;
    };
    defer g.deinit();
    try testing.expect(g.test_filter);
    const file = try std.Io.Dir.path.join(a, &.{ root, "src", "plugins", "zig", "toolchain", "build_graph.zig" });
    try testing.expectEqualStrings("test-zig-toolchain", g.testStepFor(file, &.{ "test-zig-toolchain", "test-zig-plugin", "test" }).?);
}
