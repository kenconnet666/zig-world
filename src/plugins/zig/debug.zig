//! Zig 插件的调试：F5 按“调试”视图里的构建步骤编出带调试信息的程序（debug_build.zig），用通用的 DAP 插件接 CodeLLDB 跑起来；
//! 断点来自编辑器行号栏（State.breakpoints），程序停下时打开源码、标出当前行。
//! 左侧“调试”视图：工具条（开始 / 继续、暂停、单步跳过 / 进入 / 跳出、停止）、构建步骤和程序参数、状态、调用栈、变量树；
//! 底部“调试控制台”：构建过程、程序输出、求值。快捷键同 VS Code：F5、Shift+F5、F6、F10、F11、Shift+F11。
const std = @import("std");
const kit = @import("kit");
const dap = @import("dap");
const debug_build = @import("debug_build.zig");
const text_mod = @import("text.zig");
const ui = @import("ui");
const State = @import("root.zig").State;
const Tone = kit.text.Tone;

/// LLDB 的 Zig 显示格式（切片、可空、错误联合、ArrayList）
const lldb_script = @embedFile("lldb_zig.py");

pub const Debug = struct {
    sessions: *dap.Sessions,
    /// codelldb.exe 的路径；空的就不能调试
    codelldb: []const u8 = "",
    /// 视图里可改的：构建步骤（只编译的 build-<名字>）、程序参数（空格分开）
    target: std.ArrayList(u8) = .empty,
    args: std.ArrayList(u8) = .empty,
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

    pub fn deinit(d: *Debug, gpa: std.mem.Allocator) void {
        if (d.build) |b| b.deinit();
        if (d.client) |c| d.sessions.stop(c);
        for ([_]*std.ArrayList(u8){ &d.target, &d.args, &d.log, &d.stopped_path, &d.input }) |l| l.deinit(gpa);
        d.tree.deinit(gpa);
        d.console_lines.deinit(gpa);
    }

    fn note(d: *Debug, s: *State, comptime fmt: []const u8, args: anytype) void {
        d.log.print(s.gpa, fmt ++ "\n", args) catch {};
    }

    /// F5：停着就继续；没在调试就构建并启动
    pub fn start(d: *Debug, s: *State) void {
        if (d.client) |c| switch (c.state) {
            .stopped => return c.@"continue"() catch {},
            .starting, .running => return,
            .terminated => {},
        };
        if (d.build != null) return;
        if (d.codelldb.len == 0) return d.note(s, "没有找到 CodeLLDB（%LOCALAPPDATA%\\my-agent-tools\\adapters\\codelldb），不能调试", .{});
        if (d.client) |c| d.sessions.stop(c);
        d.client = null;
        d.log.clearRetainingCapacity();
        d.console_lines.reset();
        const target = std.mem.trim(u8, d.target.items, " ");
        d.note(s, "zig build {s} --verbose，取编译命令……", .{target});
        d.build = debug_build.Build.start(s.gpa, s.zig, s.root, target, &.{}, s.wake) catch |e| blk: {
            d.note(s, "起不了 zig：{t}", .{e});
            break :blk null;
        };
        s.reg.revealView("zig.console");
    }

    /// Shift+F5：结束（连被调试的程序）；在构建就停掉构建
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

    fn pollBuild(d: *Debug, s: *State, b: *debug_build.Build) void {
        const before = b.phase;
        const phase = b.poll();
        if (phase == before) return;
        switch (phase) {
            .configure => {},
            .compile => d.note(s, "用 LLVM 后端重编（有调试信息）→ {s}……", .{b.exe}),
            .failed => {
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
        std.Io.Dir.cwd().writeFile(std.Io.Threaded.global_single_threaded.io(), .{ .sub_path = script, .data = lldb_script }) catch {};
        const import = a.print("command script import \"{s}\"", .{script}) catch return;
        for (import) |*ch| if (ch.* == '\\') {
            ch.* = '/';
        };
        var args: std.ArrayList([]const u8) = .empty;
        var it = std.mem.tokenizeScalar(u8, d.args.items, ' ');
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
        const c = d.client orelse return .{ "按 F5 开始调试", .neutral };
        return switch (c.state) {
            .starting => .{ "正在启动……", .neutral },
            .running => .{ "运行中", .success },
            .stopped => .{ g.core.fmt("已暂停（{s}）", .{reasonName(c.reason)}), .warning },
            .terminated => .{ if (c.exit_code) |code| g.core.fmt("已结束（退出码 {d}）", .{code}) else "已结束", .neutral },
        };
    }

    /// 左侧“调试”视图
    pub fn drawPanel(d: *Debug, s: *State, g: *kit.Gui) void {
        const c = d.client;
        const stopped = c != null and c.?.state == .stopped;
        const running = c != null and c.?.state == .running;
        const busy = d.build != null or (c != null and c.?.state != .terminated);
        if (busy) g.core.wakeAt(g.input().time + 0.25);
        {
            var bar = g.toolbar("调试", .{});
            defer bar.end();
            const Btn = struct { label: []const u8, icon: *const ui.Vector, on: bool };
            const btns = [_]Btn{
                .{ .label = if (stopped) "继续 (F5)" else "开始调试 (F5)", .icon = &kit.lucide.play, .on = !busy or stopped },
                .{ .label = "暂停 (F6)", .icon = &kit.lucide.pause, .on = running },
                .{ .label = "单步跳过 (F10)", .icon = &kit.lucide.redo, .on = stopped },
                .{ .label = "单步进入 (F11)", .icon = &kit.lucide.arrow_down_to_line, .on = stopped },
                .{ .label = "单步跳出 (Shift+F11)", .icon = &kit.lucide.arrow_up_from_line, .on = stopped },
                .{ .label = "停止 (Shift+F5)", .icon = &kit.lucide.square, .on = busy },
            };
            for (btns, 0..) |b, i| {
                _ = g.core.key(i);
                if (g.iconButton(b.label, b.icon, .{ .variant = .ghost, .size = .sm, .disabled = !b.on }).clicked) switch (i) {
                    0 => d.start(s),
                    1 => d.pause(),
                    2 => d.step(.next),
                    3 => d.step(.stepIn),
                    4 => d.step(.stepOut),
                    else => d.stop(s),
                };
            }
        }
        _ = g.textField("构建步骤", &d.target, .{ .prefix = "zig build", .size = .sm, .disabled = busy });
        _ = g.textField("程序参数", &d.args, .{ .placeholder = "程序参数", .size = .sm, .disabled = busy });
        const status, const tone = d.statusText(g);
        _ = g.text(status, .{ .size = .sm, .weight = .medium, .tone = tone });
        const cl = c orelse return;
        if (cl.frames.len == 0) return;
        const area = g.scrollArea(.{ .layout = .{ .grow = .on, .min_height = .none } });
        defer area.end();
        _ = g.text("调用栈", .{ .size = .xs, .tone = .muted, .weight = .medium });
        const a = g.core.arena();
        for (cl.frames, 0..) |f, i| {
            _ = g.core.key(0xF0000 + i);
            const where = if (f.path) |p| g.core.fmt("{s}:{d}", .{ std.Io.Dir.path.basename(p), f.line }) else "";
            const label = g.core.fmt("{s}  {s}", .{ shortName(f.name), where });
            const selected = i == cl.selected;
            if (g.button(label, .{ .variant = if (selected) .soft else .ghost, .size = .sm, .tone = if (f.path == null) .neutral else if (selected) .accent else .neutral, .layout = .{ .justify = .start, .width = .fill } }).clicked)
                cl.selectFrame(i) catch {};
        }
        _ = g.text("变量", .{ .size = .xs, .tone = .muted, .weight = .medium });
        // 变量树：顶层是作用域，子项按需取（展开着而还没取的补取：换了一次停下时展开状态还在）
        const roots = a.alloc(VarNode, cl.scopes.len) catch return;
        for (roots, cl.scopes) |*n, sc| n.* = .{ .key = sc.name, .name = sc.name, .value = "", .ref = sc.ref, .children = null };
        for (roots) |*n| fill(a, cl, &d.tree, n, 0);
        var t = g.tree(VarNode, VarNode.Acc, "变量", roots, &d.tree, .{});
        while (t.next()) |row| {
            defer row.end();
            const n = row.node;
            const line = g.flex(.{ .layout = .{ .direction = .row, .gap = .sm, .min_width = .none } });
            defer line.end();
            _ = g.text(n.name, .{ .size = .sm, .text = .{ .family = .mono } });
            if (n.value.len > 0) _ = g.text(n.value, .{ .size = .sm, .tone = .muted, .text = .{ .family = .mono, .truncate = .on } });
        }
        t.end();
        if (t.load) |n| cl.expand(n.ref) catch {};
    }

    /// 底部“调试控制台”：构建过程和程序输出（跟随最新）、求值输入框
    pub fn drawConsole(d: *Debug, s: *State, g: *kit.Gui) void {
        _ = s;
        const a = g.core.arena();
        var lines: std.ArrayList(kit.log_view.Line) = .empty;
        addLines(a, &lines, d.log.items, "ide");
        if (d.client) |c| addLines(a, &lines, c.console.items, "");
        const box = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_height = .none, .gap = .xs } });
        defer box.end();
        {
            const body = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_height = .none } });
            defer body.end();
            g.logView("调试输出", &d.console_lines, lines.items, .{ .toolbar = false, .line_numbers = false });
        }
        const c = d.client orelse return;
        if (c.state != .stopped) return;
        if (d.clear_input) d.input.clearRetainingCapacity();
        d.clear_input = false;
        if (g.textField("求值", &d.input, .{ .placeholder = "在当前帧里求值（Enter）", .size = .sm, .prefix = ">" }).committed and d.input.items.len > 0) {
            c.evaluate(d.input.items, .watch) catch {};
            d.clear_input = true;
            g.core.wakeAt(g.input().time);
        }
    }
};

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
