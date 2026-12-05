//! Zig 插件的调试：按当前运行配置（run.zig）的 build-<名字> 编出带调试信息的程序（debug_build.zig），
//! 用通用的 DAP 插件接 CodeLLDB 跑起来；断点来自编辑器行号栏（State.breakpoints），程序停下时打开源码、标出当前行。
//! 底部“调试”工具窗口同 IntelliJ IDEA（用户 2026-12-04 定界面按 IDEA 的习惯）：左边竖排的重新运行 / 继续 / 暂停 / 停止，
//! 上面一排是“调试器 / 控制台”两页和单步按钮；调试器页左边是帧、右边是变量（顶上可以求值），控制台页是构建过程和程序输出。
//! 快捷键同 IDEA：调试 Shift+F9、继续 F9、停止 Ctrl+F2、重新运行 Ctrl+F5、单步跳过 F8、单步进入 F7、单步跳出 Shift+F8。
const std = @import("std");
const kit = @import("kit");
const dap = @import("dap");
const toolchain = @import("devtools").toolchain;
const debug_build = toolchain.debug_build;
const text_mod = @import("text.zig");
const ui = @import("ui");
const State = @import("root.zig").State;
const Tone = kit.text.Tone;


pub const Debug = struct {
    sessions: *dap.Sessions,
    /// codelldb.exe 的路径；空的就不能调试
    codelldb: []const u8 = "",
    build: ?*debug_build.Build = null,
    client: ?*dap.Client = null,
    /// IDE 这边的消息（构建到哪了、失败的输出），控制台里放在程序输出前面
    log: std.ArrayList(u8) = .empty,
    /// 上次打开源码的那次停下（client.generation）：每次停下只跳一次
    revealed: u64 = 0,
    /// 停在的位置（相对路径，State.stopped_at 借用它）
    stopped_path: std.ArrayList(u8) = .empty,
    tree: kit.TreeState = .{},
    console_lines: kit.log_view.State = .{},
    input: std.ArrayList(u8) = .empty,
    /// 求值发出去了，下一帧画文本框前清空输入（这一帧的节点借用着它的字节，当帧清空会读到垃圾）
    clear_input: bool = false,
    /// 调试工具窗口当前的页
    tab: Tab = .debugger,

    pub const Tab = enum { debugger, console };

    pub fn deinit(d: *Debug, gpa: std.mem.Allocator) void {
        if (d.build) |b| b.deinit();
        if (d.client) |c| d.sessions.stop(c);
        for ([_]*std.ArrayList(u8){ &d.log, &d.stopped_path, &d.input }) |l| l.deinit(gpa);
        d.tree.deinit(gpa);
        d.console_lines.deinit(gpa);
    }

    fn note(d: *Debug, s: *State, comptime fmt: []const u8, args: anytype) void {
        d.log.print(s.gpa, fmt ++ "\n", args) catch {};
    }

    /// 在构建或者有没结束的会话
    pub fn busy(d: *const Debug) bool {
        return d.build != null or (d.client != null and d.client.?.state != .terminated);
    }

    /// Shift+F9：按当前运行配置构建并启动调试（已经在调试就不动）
    pub fn start(d: *Debug, s: *State) void {
        if (d.busy()) return;
        s.reg.revealView("zig.debug");
        if (d.codelldb.len == 0) return d.note(s, "没有找到 CodeLLDB（%LOCALAPPDATA%\\my-agent-tools\\adapters\\codelldb），不能调试", .{});
        const config = s.run.current() orelse return d.note(s, "没有运行配置（zig build -l 里没有 build-<名字> 步骤）", .{});
        if (d.client) |c| d.sessions.stop(c);
        d.client = null;
        d.log.clearRetainingCapacity();
        d.console_lines.reset();
        d.tab = .console;
        var tmp: std.heap.ArenaAllocator = .init(s.gpa);
        defer tmp.deinit();
        // 运行标记带来的参数（-Dtest-filter=…）：编出来的测试程序只跑那一个
        const extra = s.run.buildArgs(tmp.allocator());
        d.note(s, "zig build {s}{s}{s} --verbose，取编译命令……", .{ config.build, if (extra.len > 0) " " else "", if (extra.len > 0) extra[0] else "" });
        d.build = debug_build.Build.start(s.gpa, s.zig, s.root, config.build, extra, s.wake) catch |e| blk: {
            d.note(s, "起不了 zig：{t}", .{e});
            break :blk null;
        };
    }

    /// Ctrl+F5：停掉重来
    pub fn rerun(d: *Debug, s: *State) void {
        if (d.build) |b| b.deinit();
        d.build = null;
        if (d.client) |c| d.sessions.stop(c);
        d.client = null;
        d.start(s);
    }

    /// F9：停着就继续
    pub fn @"resume"(d: *Debug) void {
        if (d.client) |c| c.@"continue"() catch {};
    }

    /// Ctrl+F2：结束（连被调试的程序）；在构建就停掉构建
    pub fn stop(d: *Debug, s: *State) void {
        if (d.build) |b| {
            b.deinit();
            d.build = null;
            d.note(s, "构建停掉了", .{});
        }
        if (d.client) |c| c.disconnect() catch {};
    }

    pub fn step(d: *Debug, kind: dap.Step) void {
        if (d.client) |c| c.step(kind) catch {};
    }

    pub fn pause(d: *Debug) void {
        if (d.client) |c| c.pause() catch {};
    }

    /// 一个文件的断点变了：在调试就告诉调试器
    pub fn syncBreakpoints(d: *Debug, s: *State, path: []const u8) void {
        const c = d.client orelse return;
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        sendBreakpoints(arena.allocator(), s, c, path) catch {};
    }

    fn sendBreakpoints(a: std.mem.Allocator, s: *State, c: *dap.Client, path: []const u8) !void {
        var lines: std.ArrayList(u32) = .empty;
        for (s.breakpoints.items) |b| if (std.mem.eql(u8, b.path, path)) try lines.append(a, b.line + 1);
        try c.setBreakpoints(try absolute(a, s.root, path), lines.items);
    }

    /// 每帧：构建到哪了（好了就启动调试）、程序停下时打开源码
    pub fn tick(d: *Debug, s: *State) void {
        if (d.build) |b| d.pollBuild(s, b);
        const c = d.client orelse return;
        d.followBreakpoints(s, c);
        if (c.state != .stopped) {
            s.stopped_at = null;
            return;
        }
        // 停下且调用栈到了：选中的帧有源码就打开、标出当前行
        if (c.frames.len == 0 or c.selected >= c.frames.len) return;
        const f = c.frames[c.selected];
        const path = f.path orelse return;
        if (f.line == 0) return;
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const rel = text_mod.relativize(arena.allocator(), s.root, path) catch return;
        d.stopped_path.clearRetainingCapacity();
        d.stopped_path.appendSlice(s.gpa, rel) catch return;
        s.stopped_at = .{ .path = d.stopped_path.items, .line = f.line - 1 };
        const key = c.generation * 1024 + c.selected;
        if (d.revealed != key) {
            d.revealed = key;
            s.reg.requestOpenAt(d.stopped_path.items, .{ f.line, @max(f.column, 1) });
        }
    }

    /// 适配器把断点挪到了别的行（设在空行、注释上）：编辑器里的标记跟着挪（同 IDEA）
    fn followBreakpoints(d: *Debug, s: *State, c: *dap.Client) void {
        _ = d;
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        for (c.breakpoints.keys(), c.breakpoints.values()) |abs, list| for (list) |*b| {
            const actual = b.actual orelse continue;
            if (actual == b.line) continue;
            const rel = text_mod.relativize(arena.allocator(), s.root, abs) catch continue;
            for (s.breakpoints.items) |*mine| if (mine.line + 1 == b.line and std.mem.eql(u8, mine.path, rel)) {
                mine.line = actual - 1;
                break;
            };
            b.line = actual;
        };
    }

    fn pollBuild(d: *Debug, s: *State, b: *debug_build.Build) void {
        const before = b.phase;
        const phase = b.poll();
        if (phase == before) return;
        switch (phase) {
            .configure => {},
            .compile => d.note(s, "用 LLVM 后端重编（有调试信息）→ {s}……", .{b.exe}),
            .failed => {
                d.tab = .console;
                d.note(s, "构建失败：\n{s}", .{std.mem.trim(u8, b.log, "\r\n")});
                b.deinit();
                d.build = null;
            },
            .ready => {
                d.note(s, "构建好了，{d:.1} 秒（修补了 PDB 里 {d} 个函数类型）{s}", .{ b.seconds, b.patched, b.log });
                d.launch(s, b.exe);
                b.deinit();
                d.build = null;
            },
        }
    }

    fn launch(d: *Debug, s: *State, exe: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        // 显示格式脚本写到产物旁边，launch 时导进 LLDB
        const script = std.Io.Dir.path.join(a, &.{ std.Io.Dir.path.dirname(exe) orelse s.root, "lldb_zig.py" }) catch return;
        std.Io.Dir.cwd().writeFile(std.Io.Threaded.global_single_threaded.io(), .{ .sub_path = script, .data = toolchain.lldb_script }) catch {};
        const import = a.print("command script import \"{s}\"", .{script}) catch return;
        for (import) |*ch| if (ch.* == '\\') {
            ch.* = '/';
        };
        var args: std.ArrayList([]const u8) = .empty;
        var it = std.mem.tokenizeScalar(u8, s.run.args.items, ' ');
        while (it.next()) |arg| args.append(a, arg) catch return;
        d.note(s, "启动 {s}", .{exe});
        const c = d.sessions.start(&.{d.codelldb}, "--port", .{
            .type = "lldb",
            .request = "launch",
            .program = exe,
            .args = args.items,
            .cwd = s.root,
            .terminal = "console",
            .stopOnEntry = false,
            .sourceLanguages = [_][]const u8{},
            .preRunCommands = [_][]const u8{import},
        }) catch |e| return d.note(s, "起不了 CodeLLDB：{t}", .{e});
        d.client = c;
        d.revealed = 0;
        d.tab = .debugger;
        // 断点：按文件分组先记在客户端，收到 initialized 时一起发
        for (s.breakpoints.items, 0..) |b, i| {
            const first = for (s.breakpoints.items[0..i]) |x| {
                if (std.mem.eql(u8, x.path, b.path)) break false;
            } else true;
            if (first) sendBreakpoints(a, s, c, b.path) catch {};
        }
    }

    // ─── 视图 ───

    fn statusText(d: *Debug, g: *kit.Gui) struct { []const u8, Tone } {
        if (d.build) |b| return .{ if (b.phase == .configure) "正在取编译命令……" else "正在用 LLVM 编译……", .neutral };
        const c = d.client orelse return .{ "按 Shift+F9 调试当前运行配置", .muted };
        return switch (c.state) {
            .starting => .{ "正在启动……", .neutral },
            .running => .{ "运行中", .success },
            .stopped => .{ g.core.fmt("已暂停（{s}）", .{reasonName(c.reason)}), .warning },
            .terminated => .{ if (c.exit_code) |code| g.core.fmt("已结束（退出码 {d}）", .{code}) else "已结束", .neutral },
        };
    }

    /// 底部“调试”工具窗口（同 IDEA）
    pub fn drawWindow(d: *Debug, s: *State, g: *kit.Gui) void {
        const c = d.client;
        const stopped = c != null and c.?.state == .stopped;
        const running = c != null and c.?.state == .running;
        if (d.busy()) g.core.wakeAt(g.input().time + 0.25);
        const row = g.flex(.{ .layout = .{ .direction = .row, .grow = .on, .min_height = .none } });
        defer row.end();
        // 左边竖排：重新运行、继续、暂停、停止
        {
            const bar = g.flex(.{ .layout = .{ .direction = .column, .gap = .xxs, .padding = .{ .x = .xxs } }, .a11y = .{ .role = .toolbar, .label = "调试会话" } });
            defer bar.end();
            const Btn = struct { label: []const u8, icon: *const ui.Vector, tone: kit.button.Tone, on: bool };
            const btns = [_]Btn{
                .{ .label = "重新运行  Ctrl+F5", .icon = &kit.lucide.rotate_ccw, .tone = .success, .on = s.run.current() != null },
                .{ .label = "继续程序  F9", .icon = &kit.lucide.play, .tone = .success, .on = stopped },
                .{ .label = "暂停程序", .icon = &kit.lucide.pause, .tone = .neutral, .on = running },
                .{ .label = "停止  Ctrl+F2", .icon = &kit.lucide.square, .tone = .danger, .on = d.busy() },
            };
            for (btns, 0..) |b, i| {
                _ = g.core.key(0xDB00 + i);
                const r = g.iconButton(b.label, b.icon, .{ .variant = .ghost, .size = .sm, .tone = if (b.on) b.tone else .neutral, .disabled = !b.on });
                g.tooltip(r, b.label, .{ .placement = .right });
                if (r.clicked) switch (i) {
                    0 => d.rerun(s),
                    1 => d.@"resume"(),
                    2 => d.pause(),
                    else => d.stop(s),
                };
            }
        }
        const col = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none, .min_height = .none }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .left } } });
        defer col.end();
        // 上面一排：两页、单步按钮、状态
        {
            const head = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .padding = .{ .x = .xs, .y = .xxs }, .shrink = .off }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .bottom } } });
            defer head.end();
            for ([_]Tab{ .debugger, .console }, [_][]const u8{ "调试器", "控制台" }) |t, label| {
                _ = g.core.key(@intFromEnum(t));
                if (g.button(label, .{ .variant = if (d.tab == t) .soft else .ghost, .tone = if (d.tab == t) .accent else .neutral, .size = .sm }).clicked) d.tab = t;
            }
            g.flex(.{ .raw = .{ .width_px = 1, .height_px = 16 }, .look = .{ .background = .border }, .layout = .{ .margin = .{ .x = .xs } } }).end();
            const Step = struct { label: []const u8, icon: *const ui.Vector, kind: dap.Step };
            for ([_]Step{
                .{ .label = "单步跳过  F8", .icon = &kit.lucide.redo, .kind = .next },
                .{ .label = "单步进入  F7", .icon = &kit.lucide.arrow_down_to_line, .kind = .stepIn },
                .{ .label = "单步跳出  Shift+F8", .icon = &kit.lucide.arrow_up_from_line, .kind = .stepOut },
            }, 0..) |b, i| {
                _ = g.core.key(0xD5E0 + i);
                const r = g.iconButton(b.label, b.icon, .{ .variant = .ghost, .size = .sm, .tone = if (stopped) .accent else .neutral, .disabled = !stopped });
                g.tooltip(r, b.label, .{});
                if (r.clicked) d.step(b.kind);
            }
            g.flex(.{ .layout = .{ .grow = .on } }).end();
            const status, const tone = d.statusText(g);
            _ = g.text(status, .{ .size = .sm, .tone = tone });
        }
        switch (d.tab) {
            .debugger => d.drawDebugger(g),
            .console => d.drawConsole(s, g),
        }
    }

    /// 调试器页：左边帧、右边变量（顶上求值）
    fn drawDebugger(d: *Debug, g: *kit.Gui) void {
        const cl = d.client orelse {
            const box = g.flex(.{ .layout = .{ .padding = .{ .all = .md } } });
            defer box.end();
            _ = g.text(if (d.build != null) "正在构建，过程在“控制台”页" else "在行号栏点一下设断点（Ctrl+F8），按 Shift+F9 调试", .{ .tone = .muted, .size = .sm });
            return;
        };
        const a = g.core.arena();
        const row = g.flex(.{ .layout = .{ .direction = .row, .grow = .on, .min_height = .none, .align_items = .stretch } });
        defer row.end();
        // 帧
        {
            const frames = g.flex(.{ .layout = .{ .direction = .column, .min_width = .none, .min_height = .none }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .right } }, .raw = .{ .width_px = 340 } });
            defer frames.end();
            paneTitle(g, "帧");
            const area = g.scrollArea(.{ .layout = .{ .grow = .on, .min_height = .none } });
            defer area.end();
            if (cl.frames.len == 0) _ = g.text(if (cl.state == .running) "程序在运行" else "没有帧", .{ .tone = .muted, .size = .sm, .layout = .{ .padding = .{ .x = .sm } } });
            for (cl.frames, 0..) |f, i| {
                _ = g.core.key(0xF0000 + i);
                // 同 IDEA：“函数:行, 文件”；没有源码的（系统库）变淡
                const label = if (f.path) |p| g.core.fmt("{s}:{d}, {s}", .{ shortName(f.name), f.line, std.Io.Dir.path.basename(p) }) else shortName(f.name);
                const selected = i == cl.selected;
                if (g.button(label, .{ .variant = if (selected) .soft else .ghost, .size = .sm, .tone = if (selected) .accent else .neutral, .icon = if (selected) &kit.lucide.chevron_right else null, .layout = .{ .justify = .start, .width = .fill }, .look = if (f.path == null) .{ .foreground = .text_muted } else .{} }).clicked)
                    cl.selectFrame(i) catch {};
            }
        }
        // 变量
        const vars = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none, .min_height = .none } });
        defer vars.end();
        paneTitle(g, "变量");
        {
            const eval_row = g.flex(.{ .layout = .{ .direction = .column, .gap = .xxs, .padding = .{ .x = .sm, .bottom = .xs }, .shrink = .off } });
            defer eval_row.end();
            if (d.clear_input) d.input.clearRetainingCapacity();
            d.clear_input = false;
            if (g.textField("求值", &d.input, .{ .placeholder = "计算表达式（Enter）", .size = .sm, .icon = &kit.lucide.calculator, .disabled = cl.state != .stopped }).committed and d.input.items.len > 0) {
                cl.evaluate(d.input.items, .watch) catch {};
                d.clear_input = true;
                g.core.wakeAt(g.input().time);
            }
            if (cl.eval_expr.items.len > 0) _ = g.text(g.core.fmt("{s} = {s}", .{ cl.eval_expr.items, if (cl.eval_result.items.len > 0) cl.eval_result.items else "……" }), .{ .size = .sm, .tone = if (cl.eval_failed) .danger else .neutral, .text = .{ .family = .mono, .truncate = .on } });
        }
        // 变量树：顶层是作用域，子项按需取（展开着而还没取的补取：换了一次停下时展开状态还在）
        const area = g.scrollArea(.{ .layout = .{ .grow = .on, .min_height = .none } });
        defer area.end();
        // 同 IDEA：第一个作用域（局部变量）的变量直接列在顶层，其余作用域（静态、全局、寄存器）折起来放在后面
        const scopes = a.alloc(VarNode, cl.scopes.len) catch return;
        for (scopes, cl.scopes) |*n, sc| n.* = .{ .key = sc.name, .name = sc.name, .value = "", .ref = sc.ref, .children = null };
        for (scopes, 0..) |*n, i| fill(a, cl, &d.tree, n, if (i == 0) 0 else 1);
        var roots: std.ArrayList(VarNode) = .empty;
        if (scopes.len > 0) roots.appendSlice(a, scopes[0].children orelse &.{}) catch return;
        if (scopes.len > 1) roots.appendSlice(a, scopes[1..]) catch return;
        var t = g.tree(VarNode, VarNode.Acc, "变量", roots.items, &d.tree, .{});
        while (t.next()) |r| {
            defer r.end();
            const n = r.node;
            const line = g.flex(.{ .layout = .{ .direction = .row, .gap = .xs, .min_width = .none } });
            defer line.end();
            // 同 IDEA：“名字 = 值”，名字品牌色
            _ = g.text(n.name, .{ .size = .sm, .tone = if (n.value.len > 0) .accent else .neutral, .text = .{ .family = .mono } });
            if (n.value.len > 0) {
                _ = g.text("=", .{ .size = .sm, .tone = .muted, .text = .{ .family = .mono } });
                _ = g.text(n.value, .{ .size = .sm, .text = .{ .family = .mono, .truncate = .on } });
            }
        }
        t.end();
        if (t.load) |n| cl.expand(n.ref) catch {};
    }

    /// 控制台页：构建过程和程序输出（跟随最新）
    fn drawConsole(d: *Debug, s: *State, g: *kit.Gui) void {
        const a = g.core.arena();
        var lines: std.ArrayList(kit.log_view.Line) = .empty;
        addLines(a, &lines, d.log.items, "ide");
        if (d.client) |c| addLines(a, &lines, c.console.items, "");
        const box = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_height = .none, .gap = .xs } });
        defer box.end();
        {
            const body = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_height = .none } });
            defer body.end();
            if (g.logView("调试输出", &d.console_lines, lines.items, .{ .toolbar = false, .line_numbers = false }).activated) |i| s.openLocation(lines.items[i].text);
        }
    }
};

/// 帧 / 变量窗格顶上的小标题
fn paneTitle(g: *kit.Gui, title: []const u8) void {
    _ = g.text(title, .{ .size = .xs, .tone = .muted, .weight = .medium, .layout = .{ .padding = .{ .x = .sm, .y = .xs } } });
}

/// 变量树的一个节点（每帧从客户端取到的变量建，在帧 arena 里）
const VarNode = struct {
    /// 从作用域一路下来的名字（展开状态按它存，换了一次停下还在）
    key: []const u8,
    name: []const u8,
    value: []const u8,
    ref: i64,
    children: ?[]const VarNode,

    const Acc = struct {
        pub fn key(n: *const VarNode) []const u8 {
            return n.key;
        }
        pub fn label(n: *const VarNode) []const u8 {
            return n.name;
        }
        pub fn children(n: *const VarNode) ?[]const VarNode {
            return n.children;
        }
        pub fn hasChildren(n: *const VarNode) bool {
            return n.ref != 0;
        }
    };
};

/// 取到了的子项建成节点；展开着而没取的去取（最多 12 层，防自引用）
fn fill(a: std.mem.Allocator, c: *dap.Client, tree: *kit.TreeState, n: *VarNode, depth: u32) void {
    if (n.ref == 0 or depth > 12) return;
    const vars = c.variables(n.ref) orelse {
        if (tree.expanded.has(n.key) or depth == 0) c.expand(n.ref) catch {};
        return;
    };
    const kids = a.alloc(VarNode, vars.len) catch return;
    for (kids, vars) |*k, v| {
        k.* = .{ .key = a.print("{s}/{s}", .{ n.key, v.name }) catch v.name, .name = v.name, .value = v.value, .ref = v.ref, .children = null };
        if (tree.expanded.has(k.key)) fill(a, c, tree, k, depth + 1);
    }
    n.children = kids;
}

fn addLines(a: std.mem.Allocator, out: *std.ArrayList(kit.log_view.Line), text: []const u8, source: []const u8) void {
    var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    if (text.len == 0) return;
    while (it.next()) |l| out.append(a, .{ .text = std.mem.trimEnd(u8, l, "\r"), .source = source }) catch return;
}

/// 帧名去掉模块前缀（`root.State.tick` → `State.tick`；太长的泛型名只留开头）
fn shortName(name: []const u8) []const u8 {
    const cut = if (std.mem.findScalar(u8, name, '(')) |i| name[0..i] else name;
    var dots: usize = 0;
    var i = cut.len;
    while (i > 0) : (i -= 1) if (cut[i - 1] == '.') {
        dots += 1;
        if (dots == 2) return cut[i..];
    };
    return cut;
}

fn reasonName(r: []const u8) []const u8 {
    const eql = std.mem.eql;
    if (eql(u8, r, "breakpoint")) return "断点";
    if (eql(u8, r, "step")) return "单步";
    if (eql(u8, r, "exception")) return "异常";
    if (eql(u8, r, "pause")) return "暂停";
    if (eql(u8, r, "entry")) return "入口";
    return r;
}

/// 相对工作区的路径 → 绝对路径（Windows 的反斜杠，和 PDB 里记的一致）
fn absolute(a: std.mem.Allocator, root: []const u8, path: []const u8) ![]const u8 {
    const joined = if (std.Io.Dir.path.isAbsolute(path)) try a.dupe(u8, path) else try std.Io.Dir.path.join(a, &.{ root, path });
    for (joined) |*ch| if (ch.* == '/') {
        ch.* = '\\';
    };
    return joined;
}

test "调试：帧名去掉模块前缀" {
    try std.testing.expectEqualStrings("State.tick", shortName("root.State.tick"));
    try std.testing.expectEqualStrings("main", shortName("main"));
    try std.testing.expectEqualStrings("a.b", shortName("x.a.b(u8)"));
}
