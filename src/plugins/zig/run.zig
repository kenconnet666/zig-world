//! Zig 插件的运行配置和运行（同 IntelliJ IDEA 新界面，用户 2026-12-04 定界面按 IDEA 的习惯）：
//! - 运行配置：启动时后台跑 `zig build -l`，每个只编译的 `build-<名字>` 步骤对应一个配置（调试编它），
//!   运行的步骤是 `run-<名字>`（有的话）或 `<名字>`（test-kit、zw……）。程序参数在“编辑配置”里改。
//! - 标题栏的运行小部件：配置下拉、运行（Shift+F10）、调试（Shift+F9）、停止（Ctrl+F2）。
//! - 运行：`zig build <运行步骤> [-- 参数]`，输出在底部“运行”工具窗口（Alt+4）。
//! - 行号栏的运行标记（同 IDEA 和 ZigBrains）：顶层的 `test` 和 `pub fn main` 旁边一个 ▶，选运行 / 调试。
//!   步骤按构建图找（zig_toolchain.build_graph，启动时后台读）：测试是编译这个文件的测试步骤，项目有 `-Dtest-filter`
//!   时只跑这一个；main 是跑这个程序的步骤。找到就把选中的配置换成它（同 IDEA 从标记建临时配置），重新运行、调试都跟着它。
//!   找不到时同 ZigBrains 直接 `zig test <文件>` / `zig run <文件>`（文件用到 build.zig 的模块时编不过，这是没办法的办法）。
const std = @import("std");
const kit = @import("kit");
const toolchain = @import("devtools").toolchain;
const build_task = toolchain.build_task;
const build_graph = toolchain.build_graph;
const State = @import("root.zig").State;

/// 文件里能运行的地方
pub const Target = struct {
    /// 从 0 起
    line: u32,
    kind: Kind,
    /// 测试的名字（`test "名字"` 的字符串、`test 声明名` 的名字；`test {}` 是 null）
    name: ?[]const u8 = null,
    pub const Kind = enum { @"test", main };
};

/// 顶层（行首、不缩进）的 test 声明和 `pub fn main(`（同 ZigBrains 只认顶层的；zig fmt 保证顶层声明不缩进）
pub fn targets(a: std.mem.Allocator, text: []const u8) []const Target {
    var out: std.ArrayList(Target) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    var line: u32 = 0;
    while (it.next()) |raw| : (line += 1) {
        const l = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.startsWith(u8, l, "pub fn main(")) {
            out.append(a, .{ .line = line, .kind = .main }) catch break;
            continue;
        }
        if (!std.mem.startsWith(u8, l, "test") or l.len < 5 or (l[4] != ' ' and l[4] != '{' and l[4] != '"')) continue;
        const rest = std.mem.trimStart(u8, l[4..], " ");
        var name: ?[]const u8 = null;
        if (rest.len > 0 and rest[0] == '"') {
            const end = std.mem.findScalarPos(u8, rest, 1, '"') orelse continue;
            name = rest[1..end];
        } else if (rest.len > 0 and rest[0] != '{') {
            var e: usize = 0;
            while (e < rest.len and (std.ascii.isAlphanumeric(rest[e]) or rest[e] == '_')) e += 1;
            if (e == 0) continue;
            name = rest[0..e];
        }
        out.append(a, .{ .line = line, .kind = .@"test", .name = name }) catch break;
    }
    return out.items;
}

pub const Config = struct {
    /// 显示的名字，也是运行的步骤（test-rpc、run-ide）
    name: []const u8,
    /// 调试时编译的步骤（build-test-rpc、build-ide）
    build: []const u8,
};

pub const Run = struct {
    arena: std.heap.ArenaAllocator,
    configs: []const Config = &.{},
    selected: usize = 0,
    /// 一开始选哪个（插件配置的 build-<名字>）
    preferred: []const u8 = "",
    /// 列步骤的 `zig build -l`
    list_task: ?*build_task.Task = null,
    list_error: bool = false,
    /// 正在跑 / 上一次的运行
    task: ?*build_task.Task = null,
    /// 运行窗口里显示的名字（自己存一份：配置重读时 arena 会清掉）
    task_name: std.ArrayList(u8) = .empty,
    /// build.zig / build.zig.zon 的修改时间（取大的）和上次看的时刻：变了就重读配置和构建图
    build_mtime: i96 = 0,
    last_check: ?std.Io.Timestamp = null,
    args: std.ArrayList(u8) = .empty,
    edit_open: bool = false,
    lines: kit.log_view.State = .{},
    /// 构建图（后台读，tick 里接过来）：运行标记按它找步骤
    graph_loader: ?*build_graph.Loader = null,
    graph: ?build_graph.Graph = null,
    /// 运行标记带来的 zig build 参数（`-Dtest-filter=名字`）：只对 extra_for 这个配置有效，换了配置就不用
    extra: std.ArrayList(u8) = .empty,
    extra_for: ?usize = null,
    /// 给人看的一句（运行标记点了但跑不了时），显示在“运行”工具窗口里
    notice: []const u8 = "",

    pub fn deinit(r: *Run, gpa: std.mem.Allocator) void {
        if (r.list_task) |t| t.deinit();
        if (r.task) |t| t.deinit();
        if (r.graph_loader) |l| l.deinit();
        if (r.graph) |*g| g.deinit();
        r.extra.deinit(gpa);
        r.task_name.deinit(gpa);
        r.args.deinit(gpa);
        r.lines.deinit(gpa);
        r.arena.deinit();
    }

    /// 后台列出构建步骤、读构建图（启动时，和 build.zig 改了以后）
    pub fn start(r: *Run, s: *State) void {
        r.build_mtime = buildMtime(s.root);
        if (r.list_task) |t| t.deinit();
        r.list_task = build_task.Task.start(s.gpa, &.{ s.zig, "build", "-l" }, s.root, s.wake) catch null;
        r.list_error = r.list_task == null;
        if (r.graph_loader) |l| l.deinit();
        r.graph_loader = build_graph.Loader.start(s.gpa, s.zig, s.root, s.wake) catch null;
    }

    /// build.zig、build.zig.zon 里较新的修改时间（都没有是 0）
    fn buildMtime(root: []const u8) i96 {
        const io = std.Io.Threaded.global_single_threaded.io();
        var newest: i96 = 0;
        for ([_][]const u8{ "build.zig", "build.zig.zon" }) |name| {
            var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
            const p = std.mem.print(&buf, "{s}{c}{s}", .{ root, std.Io.Dir.path.sep, name }) catch continue;
            const st = std.Io.Dir.cwd().statFile(io, p, .{}) catch continue;
            newest = @max(newest, st.mtime.nanoseconds);
        }
        return newest;
    }

    /// 这次 zig build 要加的参数（运行标记带来的，只对它选中的那个配置）
    pub fn buildArgs(r: *const Run, a: std.mem.Allocator) []const []const u8 {
        if (r.extra_for != r.selected or r.extra.items.len == 0) return &.{};
        const one = a.alloc([]const u8, 1) catch return &.{};
        one[0] = a.dupe(u8, r.extra.items) catch return &.{};
        return one;
    }

    /// 行号栏的运行标记选了运行 / 调试：path 是文档的路径（相对工作区）
    pub fn runTarget(r: *Run, s: *State, path: []const u8, t: Target, debug: bool) void {
        r.notice = "";
        if (r.graph_loader != null) {
            r.notice = "还在读构建图（zig build --listen=-），稍等再点";
            s.reg.revealView("zig.run");
            return;
        }
        var tmp: std.heap.ArenaAllocator = .init(s.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        const abs = std.Io.Dir.path.join(a, &.{ s.root, path }) catch return;
        for (abs) |*ch| if (ch.* == '/') {
            ch.* = '\\';
        };
        const names = a.alloc([]const u8, r.configs.len) catch return;
        for (names, r.configs) |*n, c| n.* = c.name;
        const step: ?[]const u8 = if (r.graph) |*g| switch (t.kind) {
            .@"test" => g.testStepFor(abs, names),
            .main => g.runStepFor(abs, names),
        } else null;
        r.extra.clearRetainingCapacity();
        r.extra_for = null;
        if (step) |name| {
            for (r.configs, 0..) |c, i| if (std.mem.eql(u8, c.name, name)) {
                r.selected = i;
            };
            if (t.kind == .@"test") if (t.name) |n| if (r.graph.?.test_filter) {
                r.extra.print(s.gpa, "-Dtest-filter={s}", .{n}) catch return;
                r.extra_for = r.selected;
            };
            if (debug) s.debug.start(s) else r.run(s);
            return;
        }
        if (debug) {
            r.notice = "调试要有对应的构建步骤：构建图里没有编译这个文件的 build-<名字> 配置";
            s.reg.revealView("zig.run");
            return;
        }
        // 没有对应的步骤：同 ZigBrains，直接编这个文件
        var argv: std.ArrayList([]const u8) = .empty;
        switch (t.kind) {
            .@"test" => {
                argv.appendSlice(a, &.{ s.zig, "test", abs }) catch return;
                if (t.name) |n| argv.appendSlice(a, &.{ "--test-filter", n }) catch return;
            },
            .main => argv.appendSlice(a, &.{ s.zig, "run", abs }) catch return,
        }
        r.startTask(s, std.Io.Dir.path.basename(path), argv.items);
    }

    pub fn current(r: *const Run) ?Config {
        return if (r.selected < r.configs.len) r.configs[r.selected] else null;
    }

    /// 每帧：构建图读完了就接过来；步骤列出来了就拼成配置；每 2 秒看一眼 build.zig 改没改（改了重读，不用重启 IDE）
    pub fn tick(r: *Run, s: *State) void {
        const io = std.Io.Threaded.global_single_threaded.io();
        const due = if (r.last_check) |t| t.untilNow(io, .awake).nanoseconds >= 2 * std.time.ns_per_s else true;
        if (due and r.list_task == null and r.graph_loader == null) {
            r.last_check = std.Io.Clock.awake.now(io);
            const m = buildMtime(s.root);
            if (m != r.build_mtime) r.start(s);
        }
        if (r.graph_loader) |l| if (l.take()) |res| {
            if (r.graph) |*old| old.deinit();
            r.graph = res catch |e| blk: {
                std.log.warn("zig build graph: {t}", .{e});
                break :blk null;
            };
            l.deinit();
            r.graph_loader = null;
        };
        const t = r.list_task orelse return;
        if (!t.done()) return;
        // 重读时按名字留住选中的配置（配置的字串在 arena 里，先拷出来再清）
        var keep_buf: [256]u8 = undefined;
        const keep: []const u8 = if (r.current()) |c| (if (c.build.len <= keep_buf.len) blk: {
            @memcpy(keep_buf[0..c.build.len], c.build);
            break :blk keep_buf[0..c.build.len];
        } else r.preferred) else r.preferred;
        const had_extra = r.extra_for != null;
        _ = r.arena.reset(.retain_capacity);
        const a = r.arena.allocator();
        const log = t.output(a);
        r.list_error = t.exit != 0;
        t.deinit();
        r.list_task = null;
        r.configs = configsFrom(a, log) catch &.{};
        r.selected = 0;
        for (r.configs, 0..) |c, i| if (std.mem.eql(u8, c.build, keep)) {
            r.selected = i;
        };
        if (had_extra) r.extra_for = r.selected;
    }

    pub fn running(r: *Run) bool {
        const t = r.task orelse return false;
        return !t.done();
    }

    /// Shift+F10：跑当前配置（还在跑的先停掉），把“运行”工具窗口切出来
    pub fn run(r: *Run, s: *State) void {
        const c = r.current() orelse return;
        var tmp: std.heap.ArenaAllocator = .init(s.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        var argv: std.ArrayList([]const u8) = .empty;
        argv.appendSlice(a, &.{ s.zig, "build", c.name }) catch return;
        const extra = r.buildArgs(a);
        argv.appendSlice(a, extra) catch return;
        var it = std.mem.tokenizeScalar(u8, r.args.items, ' ');
        if (it.peek() != null) argv.append(a, "--") catch return;
        while (it.next()) |arg| argv.append(a, arg) catch return;
        const name = if (extra.len > 0) a.print("{s} {s}", .{ c.name, extra[0] }) catch c.name else c.name;
        r.notice = "";
        r.startTask(s, name, argv.items);
    }

    /// 跑一个命令（还在跑的先停掉），把“运行”工具窗口切出来；name 拷一份
    fn startTask(r: *Run, s: *State, name: []const u8, argv: []const []const u8) void {
        if (r.task) |t| t.deinit();
        r.task = null;
        r.lines.reset();
        r.task_name.clearRetainingCapacity();
        r.task_name.appendSlice(s.gpa, name) catch {};
        r.task = build_task.Task.start(s.gpa, argv, s.root, s.wake) catch null;
        s.reg.revealView("zig.run");
    }

    /// Ctrl+F2 停掉运行（调试由 debug.zig 停）
    pub fn stop(r: *Run) void {
        const t = r.task orelse return;
        if (t.done()) return;
        t.deinit();
        r.task = null;
    }

    // ─── 界面 ───

    /// 标题栏的运行小部件：配置下拉、运行、调试、停止
    pub fn drawWidget(r: *Run, s: *State, g: *kit.Gui) void {
        const a = g.core.arena();
        if (r.list_task != null) g.core.wakeAt(g.input().time + 0.25);
        const opts = a.alloc(kit.ListOption(usize), r.configs.len) catch return;
        for (opts, r.configs, 0..) |*o, c, i| o.* = .{ .value = i, .label = c.name };
        _ = g.select("运行配置", &r.selected, opts, .{
            .searchable = true,
            .size = .sm,
            .variant = .soft,
            .placeholder = if (r.list_task != null) "正在读取配置……" else if (r.list_error) "读不到 zig build -l" else "没有配置",
            .disabled = r.configs.len == 0,
            .raw = .{ .width_px = 200 },
        });
        const busy = r.running() or s.debug.busy();
        const Btn = struct { label: []const u8, icon: *const @import("ui").Vector, tone: kit.button.Tone, on: bool };
        const btns = [_]Btn{
            .{ .label = "运行  Shift+F10", .icon = &kit.lucide.play, .tone = .success, .on = r.configs.len > 0 },
            .{ .label = "调试  Shift+F9", .icon = &kit.lucide.bug, .tone = .success, .on = r.configs.len > 0 and !s.debug.busy() },
            .{ .label = "停止  Ctrl+F2", .icon = &kit.lucide.square, .tone = .danger, .on = busy },
        };
        for (btns, 0..) |b, i| {
            _ = g.core.key(0x2BA0 + i);
            const res = g.iconButton(b.label, b.icon, .{ .variant = .ghost, .size = .sm, .tone = if (b.on) b.tone else .neutral, .disabled = !b.on });
            g.tooltip(res, b.label, .{});
            if (res.clicked) switch (i) {
                0 => r.run(s),
                1 => s.debug.start(s),
                else => {
                    r.stop();
                    s.debug.stop(s);
                },
            };
        }
        r.editDialog(g);
    }

    /// “编辑配置”对话框：程序参数
    fn editDialog(r: *Run, g: *kit.Gui) void {
        if (!r.edit_open) return;
        const c = r.current() orelse return;
        if (g.dialog("编辑运行配置", &r.edit_open, .{ .description = g.core.fmt("{s}：运行 zig build {s}，调试时编译 {s}", .{ c.name, c.name, c.build }), .confirm = true, .confirm_text = "确定" })) |dlg| {
            defer dlg.end();
            _ = g.textField("程序参数", &r.args, .{ .placeholder = "程序参数（空格分开）" });
        }
    }

    /// 底部“运行”工具窗口：左边竖排的重新运行 / 停止，右边是输出（跟随最新）
    pub fn drawView(r: *Run, s: *State, g: *kit.Gui) void {
        const row = g.flex(.{ .layout = .{ .direction = .row, .grow = .on, .min_height = .none } });
        defer row.end();
        {
            const bar = g.flex(.{ .layout = .{ .direction = .column, .gap = .xxs, .padding = .{ .x = .xxs } }, .a11y = .{ .role = .toolbar, .label = "运行" } });
            defer bar.end();
            const rerun = g.iconButton("重新运行", &kit.lucide.rotate_ccw, .{ .variant = .ghost, .size = .sm, .tone = .success, .disabled = r.current() == null });
            g.tooltip(rerun, "重新运行  Shift+F10", .{ .placement = .right });
            if (rerun.clicked) r.run(s);
            const stop_b = g.iconButton("停止", &kit.lucide.square, .{ .variant = .ghost, .size = .sm, .tone = if (r.running()) .danger else .neutral, .disabled = !r.running() });
            g.tooltip(stop_b, "停止  Ctrl+F2", .{ .placement = .right });
            if (stop_b.clicked) r.stop();
        }
        const col = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none, .min_height = .none, .gap = .xs, .padding = .{ .right = .sm, .bottom = .sm } } });
        defer col.end();
        if (r.notice.len > 0) _ = g.text(r.notice, .{ .tone = .warning, .size = .sm });
        const t = r.task orelse {
            _ = g.text("在标题栏选一个运行配置，按 Shift+F10 运行", .{ .tone = .muted, .size = .sm });
            return;
        };
        const finished = t.done();
        if (!finished) g.core.wakeAt(g.input().time + 0.25);
        const tn = r.task_name.items;
        const status = if (!finished) g.core.fmt("{s}：正在运行……", .{tn}) else if (t.exit == 0) g.core.fmt("{s}：已结束（退出码 0）", .{tn}) else g.core.fmt("{s}：失败（退出码 {d}）", .{ tn, t.exit orelse 255 });
        _ = g.text(status, .{ .size = .sm, .weight = .medium, .tone = if (!finished) .neutral else if (t.exit == 0) .success else .danger });
        const a = g.core.arena();
        const output = std.mem.trimEnd(u8, t.output(a), "\r\n");
        // zig build 成功时什么都不打印：不画一行空的日志
        if (output.len == 0) {
            if (finished) _ = g.text("（没有输出）", .{ .tone = .muted, .size = .sm });
            return;
        }
        var lines: std.ArrayList(kit.log_view.Line) = .empty;
        var it = std.mem.splitScalar(u8, output, '\n');
        while (it.next()) |l| {
            const text = std.mem.trimEnd(u8, l, "\r");
            const bad = std.mem.find(u8, text, ": error:") != null or std.mem.startsWith(u8, text, "error:");
            lines.append(a, .{ .text = text, .level = if (bad) .@"error" else .info }) catch break;
        }
        const body = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_height = .none } });
        defer body.end();
        // 双击带 `路径:行:列` 的行（编译错误、栈回溯、测试失败的位置）跳过去
        if (g.logView("运行输出", &r.lines, lines.items, .{ .toolbar = false, .line_numbers = false }).activated) |i| s.openLocation(lines.items[i].text);
    }
};

/// `zig build -l` 的输出 → 配置：每个 build-<名字> 一个，运行步骤取 run-<名字>，没有就取 <名字>，都没有的不要
fn configsFrom(a: std.mem.Allocator, log: []const u8) ![]const Config {
    var steps: std.StringHashMapUnmanaged(void) = .empty;
    var order: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        const end = std.mem.findAny(u8, line, " \t") orelse line.len;
        const name = line[0..end];
        if (name.len == 0) continue;
        try steps.put(a, name, {});
        try order.append(a, name);
    }
    var out: std.ArrayList(Config) = .empty;
    for (order.items) |name| {
        if (!std.mem.startsWith(u8, name, "build-")) continue;
        const rest = name["build-".len..];
        const run_step = try std.mem.concat(a, u8, &.{ "run-", rest });
        const target = if (steps.contains(run_step)) run_step else if (steps.contains(rest)) rest else continue;
        try out.append(a, .{ .name = target, .build = name });
    }
    return out.items;
}

test "运行标记：顶层的 test（字符串名、声明名、匿名）和 pub fn main，缩进的不算" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const src =
        \\pub fn main() !void {}
        \\test "加法：1 + 1" {
        \\    test_helper();
        \\}
        \\test parse {}
        \\test {
        \\}
        \\const S = struct {
        \\    test "里面的" {}
        \\};
        \\const testing = @import("std").testing;
    ;
    const ts = targets(arena.allocator(), src);
    try std.testing.expectEqual(@as(usize, 4), ts.len);
    try std.testing.expectEqual(Target{ .line = 0, .kind = .main }, ts[0]);
    try std.testing.expectEqualStrings("加法：1 + 1", ts[1].name.?);
    try std.testing.expectEqual(@as(u32, 1), ts[1].line);
    try std.testing.expectEqualStrings("parse", ts[2].name.?);
    try std.testing.expect(ts[3].name == null and ts[3].line == 5);
}

test "运行配置：从 zig build -l 拼出 build-<名字> 和对应的运行步骤" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const log =
        \\  install (default)            Copy build artifacts to prefix path
        \\  test-rpc                     只跑消息传输的测试
        \\  build-test-rpc               只编译不运行
        \\  run-ide                      IDE
        \\  build-ide                    只编译不运行
        \\  zw                           调试命令行
        \\  build-zw                     只编译不运行
        \\  build-orphan                 没有对应的运行步骤
    ;
    const cs = try configsFrom(arena.allocator(), log);
    try std.testing.expectEqual(@as(usize, 3), cs.len);
    try std.testing.expectEqualStrings("test-rpc", cs[0].name);
    try std.testing.expectEqualStrings("build-test-rpc", cs[0].build);
    try std.testing.expectEqualStrings("run-ide", cs[1].name);
    try std.testing.expectEqualStrings("zw", cs[2].name);
}
