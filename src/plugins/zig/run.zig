//! Zig 插件的运行配置和运行（同 IntelliJ IDEA 新界面，用户 2026-12-04 定界面按 IDEA 的习惯）：
//! - 运行配置：启动时后台跑 `zig build -l`，每个只编译的 `build-<名字>` 步骤对应一个配置（调试编它），
//!   运行的步骤是 `run-<名字>`（有的话）或 `<名字>`（test-kit、zw……）。程序参数在“编辑配置”里改。
//! - 标题栏的运行小部件：配置下拉、运行（Shift+F10）、调试（Shift+F9）、停止（Ctrl+F2）。
//! - 运行：`zig build <运行步骤> [-- 参数]`，输出在底部“运行”工具窗口（Alt+4）。
const std = @import("std");
const kit = @import("kit");
const build_task = @import("zig_toolchain").build_task;
const State = @import("root.zig").State;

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
    task_name: []const u8 = "",
    args: std.ArrayList(u8) = .empty,
    edit_open: bool = false,
    lines: kit.log_view.State = .{},

    pub fn deinit(r: *Run, gpa: std.mem.Allocator) void {
        if (r.list_task) |t| t.deinit();
        if (r.task) |t| t.deinit();
        r.args.deinit(gpa);
        r.lines.deinit(gpa);
        r.arena.deinit();
    }

    /// 后台列出构建步骤
    pub fn start(r: *Run, s: *State) void {
        r.list_task = build_task.Task.start(s.gpa, &.{ s.zig, "build", "-l" }, s.root, s.wake) catch null;
        r.list_error = r.list_task == null;
    }

    pub fn current(r: *const Run) ?Config {
        return if (r.selected < r.configs.len) r.configs[r.selected] else null;
    }

    /// 每帧：步骤列出来了就拼成配置
    pub fn tick(r: *Run) void {
        const t = r.list_task orelse return;
        if (!t.done()) return;
        const a = r.arena.allocator();
        const log = t.output(a);
        r.list_error = t.exit != 0;
        t.deinit();
        r.list_task = null;
        r.configs = configsFrom(a, log) catch &.{};
        for (r.configs, 0..) |c, i| if (std.mem.eql(u8, c.build, r.preferred)) {
            r.selected = i;
        };
    }

    pub fn running(r: *Run) bool {
        const t = r.task orelse return false;
        return !t.done();
    }

    /// Shift+F10：跑当前配置（还在跑的先停掉），把“运行”工具窗口切出来
    pub fn run(r: *Run, s: *State) void {
        const c = r.current() orelse return;
        if (r.task) |t| t.deinit();
        r.task = null;
        r.lines.reset();
        var argv: std.ArrayList([]const u8) = .empty;
        const a = r.arena.allocator();
        argv.appendSlice(a, &.{ s.zig, "build", c.name }) catch return;
        var it = std.mem.tokenizeScalar(u8, r.args.items, ' ');
        if (it.peek() != null) argv.append(a, "--") catch return;
        while (it.next()) |arg| argv.append(a, a.dupe(u8, arg) catch return) catch return;
        r.task_name = c.name;
        r.task = build_task.Task.start(s.gpa, argv.items, s.root, s.wake) catch null;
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
        const t = r.task orelse {
            _ = g.text("在标题栏选一个运行配置，按 Shift+F10 运行", .{ .tone = .muted, .size = .sm });
            return;
        };
        const finished = t.done();
        if (!finished) g.core.wakeAt(g.input().time + 0.25);
        const status = if (!finished) g.core.fmt("{s}：正在运行……", .{r.task_name}) else if (t.exit == 0) g.core.fmt("{s}：已结束（退出码 0）", .{r.task_name}) else g.core.fmt("{s}：失败（退出码 {d}）", .{ r.task_name, t.exit orelse 255 });
        _ = g.text(status, .{ .size = .sm, .weight = .medium, .tone = if (!finished) .neutral else if (t.exit == 0) .success else .danger });
        const a = g.core.arena();
        var lines: std.ArrayList(kit.log_view.Line) = .empty;
        var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, t.output(a), "\n"), '\n');
        while (it.next()) |l| {
            const text = std.mem.trimEnd(u8, l, "\r");
            const bad = std.mem.find(u8, text, ": error:") != null or std.mem.startsWith(u8, text, "error:");
            lines.append(a, .{ .text = text, .level = if (bad) .@"error" else .info }) catch break;
        }
        const body = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_height = .none } });
        defer body.end();
        g.logView("运行输出", &r.lines, lines.items, .{ .toolbar = false, .line_numbers = false });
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
