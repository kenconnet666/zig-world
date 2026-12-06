//! IDE 的界面应用（给 src/host 跑，约定见 host 的文件头）：编译期插件表里的插件按 kernel 的生命周期启动，外壳是 ide.shell。
//! 插件和外壳都不碰文件系统：资源管理器要打开的文件、保存命令要写的文档由这里读写。
const std = @import("std");
const kit = @import("kit");
const core = @import("core");
const ide = @import("ide");

const lsp = @import("lsp");
const dap = @import("dap");
const zig_plugin = @import("zig_plugin");
const locate = @import("devtools").toolchain.locate;
const git_plugin = @import("git_plugin");
const mech = @import("mech");
const render = @import("render");
const platform = @import("platform");

/// 编译期插件表：登记表、内置插件（资源管理器、通用编辑器、agent 的配合），和用户 2026-12-04 定的 LSP / DAP 协议插件 + Zig 插件、
/// 要求的 Git 插件（图形编辑这些和用户讨论了再加）
const Kernel = core.kernel.App(&.{ ide.RegistryPlugin, @import("explorer.zig"), @import("code.zig"), agent, lsp.Plugin, dap.Plugin, zig_plugin, git_plugin, mech });
const agent = @import("agent.zig");

/// 控制端口里 IDE 自己的工具（agent 和 IDE 的配合，见 agent.zig）
pub const control_tools = agent.control_tools;

/// 宿主转过来的控制端口调用（界面线程）；不认的返回 null，交给宿主
pub fn controlCall(app: *App, _: *Ctx, a: std.mem.Allocator, tool: []const u8, args: []const u8) ?agent.Result {
    const k = app.kernel orelse return null;
    const shell = app.shell orelse return null;
    const log = k.kernel.service(agent.Log) orelse return null;
    return agent.controlCall(log, shell, a, tool, args);
}

/// 宿主每帧传进来的上下文（窗口的字段同文档站，宿主按名字填）
pub const Ctx = struct {
    ui: *kit.Gui,
    borderless: bool = false,
    maximized: bool = false,
    resizable: bool = true,
    chrome_root: ?u32 = null,
    window_action: ?kit.title_bar.Action = null,
    window_fullscreen: ?bool = null,
    fullscreen_request: ?bool = null,
    theme: ?*kit.ThemeChoice = null,
    /// 进程的环境变量（宿主给）：找 ZLS 用
    environ: ?*const std.process.Environ.Map = null,
    /// `--open <文件>`：启动时打开的文件（截图、从命令行打开）
    open: ?[]const u8 = null,
    /// 界面主题（外壳选的 JetBrains 主题）：宿主按它画，null 是默认主题
    loaded_theme: ?*kit.LoadedTheme = null,
    /// 叫醒界面的函数（宿主给自己的 platform.wake）：热重载时这里的代码在 DLL 里、有自己一份 platform，
    /// 直接调它的 wake 叫不醒宿主
    wake: ?*const fn () void = null,
    /// 宿主的三维渲染服务（每帧填；显卡对象归还时是 null）：交给 mech 插件
    render: ?render.Service = null,

    pub fn pluginUnloading(c: *Ctx) void {
        c.ui.core.forgetPluginData();
    }
};

/// IDE 自己的命令行参数（宿主逐个问）：`--open <文件>`
pub fn parseArg(ctx: *Ctx, args: anytype, i: usize) !bool {
    if (std.mem.eql(u8, args[i], "--open") and i + 1 < args.len) {
        ctx.open = args[i + 1];
        return true;
    }
    return false;
}

pub const App = struct {
    /// 插件的状态在里面（init 拿到的是最终地址，所以放在堆上、不搬动）；第一帧启动
    kernel: ?*Kernel = null,
    /// 外壳（也在堆上：热重载换库时状态只带可空的指针和路径字串过去，换库前它们已经是 null）
    shell: ?*ide.Shell = null,
    /// 找到的工具路径：zls、zig、codelldb（Zig 插件的配置借着它们）
    tools: [3]?[]u8 = @splat(null),
    /// 设置文件：%LOCALAPPDATA%\zig-world\ide\settings.json（没有 LOCALAPPDATA 时不记）
    settings_path: ?[]u8 = null,
    /// 这个项目的会话文件（session.zig）：退出和热重载换库前存、运行中每 5 秒看一次变了就存，启动时读回
    session_path: ?[]u8 = null,
    /// 上次写的会话的散列、下次看的时刻（界面时钟，秒）
    session_hash: u64 = 0,
    session_check_at: f64 = 0,
};

const session = @import("session.zig");

test {
    _ = agent;
    _ = session;
}

/// 记下来的设置（自己定的：先只有主题；别的设置做设置对话框时加）
const Settings = struct { theme: []const u8 = "" };

fn loadSettings(app: *App, shell: *ide.Shell) void {
    const path = app.settings_path orelse return;
    const gpa = shell.gpa;
    const text = std.Io.Dir.cwd().readFileAlloc(io(), path, gpa, .limited(1 << 20)) catch return;
    defer gpa.free(text);
    const s = std.json.parseFromSlice(Settings, gpa, text, .{ .ignore_unknown_fields = true }) catch return;
    defer s.deinit();
    shell.setTheme(s.value.theme) catch |err| std.log.warn("theme {s}: {t}", .{ s.value.theme, err });
}

fn saveSettings(app: *App, shell: *ide.Shell) void {
    const path = app.settings_path orelse return;
    const gpa = shell.gpa;
    const text = std.json.Stringify.valueAlloc(gpa, Settings{ .theme = shell.theme_name }, .{ .whitespace = .indent_2 }) catch return;
    defer gpa.free(text);
    if (std.Io.Dir.path.dirname(path)) |dir| std.Io.Dir.cwd().createDirPath(io(), dir) catch {};
    std.Io.Dir.cwd().writeFile(io(), .{ .sub_path = path, .data = text }) catch |err| std.log.warn("settings {s}: {t}", .{ path, err });
}

/// %LOCALAPPDATA% 下的一个程序；不在就是 null
fn findTool(gpa: std.mem.Allocator, local: []const u8, parts: []const []const u8) ?[]u8 {
    var all: [8][]const u8 = undefined;
    all[0] = local;
    @memcpy(all[1..][0..parts.len], parts);
    const p = std.Io.Dir.path.join(gpa, all[0 .. parts.len + 1]) catch return null;
    std.Io.Dir.cwd().access(io(), p, .{}) catch {
        gpa.free(p);
        return null;
    };
    return p;
}

fn io() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

pub fn update(app: *App, ctx: *Ctx) void {
    const g = ctx.ui;
    const gpa = g.gpa();
    const k = app.kernel orelse blk: {
        const k = gpa.create(Kernel) catch return;
        k.* = .init(gpa);
        // 语言服务器、调试适配器的消息到了叫醒睡着的界面
        const wake = ctx.wake orelse platform.wake;
        lsp.Plugin.wake = wake;
        dap.Plugin.wake = wake;
        git_plugin.wake = wake;
        // zig 按工作目录的 build.zig.zon 要求的版本找、zls 找和它配套的（zig_toolchain.locate，和 mat 的 check 一样），
        // CodeLLDB 用 my-agent-tools 装的（scripts/adapters.ps1）
        const cfg = k.pluginConfig(zig_plugin);
        cfg.debug_step = "build-test-devtools";
        if (ctx.environ) |env| if (env.get("LOCALAPPDATA")) |local| {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const a = arena.allocator();
            const cwd = std.Io.Dir.cwd().realPathFileAlloc(io(), ".", a) catch ".";
            const zig = locate.zigExe(a, io(), cwd) catch null;
            const zls = if (zig) |z| (locate.zlsExe(a, io(), z) catch null) else null;
            // 热重载换库后会再走一遍：上一版找到的先放掉
            freePaths(app, gpa);
            app.tools = .{
                if (zls) |z| gpa.dupe(u8, z.path) catch null else null,
                if (zig) |z| gpa.dupe(u8, z) catch null else null,
                findTool(gpa, local, &.{ "my-agent-tools", "adapters", "codelldb", "extension", "adapter", "codelldb.exe" }),
            };
            cfg.zls = app.tools[0] orelse "";
            cfg.zig = app.tools[1] orelse "";
            cfg.codelldb = app.tools[2] orelse "";
            app.settings_path = std.Io.Dir.path.join(gpa, &.{ local, "zig-world", "ide", "settings.json" }) catch null;
            app.session_path = session.pathFor(gpa, local, cwd) catch null;
        };
        k.start();
        app.kernel = k;
        // 一开始就显示资源管理器（同 VS Code）
        const sh = gpa.create(ide.Shell) catch return;
        sh.* = .{ .gpa = gpa, .left = "explorer" };
        app.shell = sh;
        loadSettings(app, sh);
        // 上次的会话（重开 IDE、热重载换库后）：打开的文档、光标、工具窗口
        if (app.session_path) |sp| if (k.kernel.service(ide.Registry)) |r| {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            if (session.load(arena.allocator(), io(), sp)) |s| session.restore(gpa, io(), s, sh, r);
        };
        if (k.kernel.service(ide.Registry)) |r| if (ctx.open) |p| r.requestOpen(p);
        break :blk k;
    };
    const reg = k.kernel.service(ide.Registry) orelse return;
    const shell = app.shell.?;
    if (k.state(mech)) |m| {
        m.render = ctx.render;
        m.wake = ctx.wake orelse platform.wake;
    }
    // 资源管理器要打开的文件：读出来交给外壳（按扩展名选编辑器）
    const requests = reg.takeOpenRequests();
    defer {
        for (requests) |p| {
            gpa.free(p.path);
            if (p.create) |c| gpa.free(c);
        }
        gpa.free(requests);
    }
    var created: ?[]u8 = null;
    defer if (created) |c| gpa.free(c);
    var real_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    for (requests) |req| {
        var p: []const u8 = req.path;
        // 导出：按路径写、不打开
        if (req.export_only) {
            if (req.create) |content| std.Io.Dir.cwd().writeFile(io(), .{ .sub_path = p, .data = content }) catch |err| {
                std.log.warn("export {s}: {t}", .{ p, err });
                continue;
            };
            std.log.info("exported {s}", .{p});
            continue;
        }
        // 新建：找一个还没有的文件名（重名加 -2、-3……）写进去，再照常打开
        if (req.create) |content| {
            p = uniquePath(gpa, req.path) catch continue;
            if (created) |c| gpa.free(c);
            created = @constCast(p);
            std.Io.Dir.cwd().writeFile(io(), .{ .sub_path = p, .data = content }) catch |err| {
                std.log.warn("create {s}: {t}", .{ p, err });
                continue;
            };
        } else {
            // 绝对路径里的 8.3 短名展开：同一个文件按短名、长名各打开一次会开出两个标签（实际碰到）
            if (std.Io.Dir.path.isAbsolute(p)) if (platform.longPath(&real_buf, p)) |long| {
                p = long;
            };
            if (shell.focus(p, req.at)) continue;
        }
        const bytes = std.Io.Dir.cwd().readFileAlloc(io(), p, gpa, .limited(16 << 20)) catch |err| {
            std.log.warn("open {s}: {t}", .{ p, err });
            continue;
        };
        defer gpa.free(bytes);
        shell.open(reg, p, bytes) catch |err| {
            std.log.warn("open {s}: {t}", .{ p, err });
            continue;
        };
        shell.docs.items[shell.active].goto = req.at;
    }
    if (shell.takeSave()) |doc| save(reg, doc, gpa);
    // 标题栏自绘：宿主给窗口状态，外壳画好后把标题栏的节点和窗口操作交回去
    shell.window.title = "zig-world ide";
    shell.window.draw = ctx.borderless;
    shell.window.maximized = ctx.maximized;
    shell.window.resizable = ctx.resizable;
    ide.shell(g, reg, shell);
    // 定期存会话（每 5 秒看一次，变了才写）：原来只在正常退出时存，IDE 被结束或崩溃后恢复的是更早的快照，
    // 旧的没保存的内容又回来了，再一存就盖掉磁盘上新的（实际碰到）
    if (app.session_path) |sp| if (g.input().time >= app.session_check_at) {
        app.session_check_at = g.input().time + 5;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        if (session.capture(arena.allocator(), shell, reg)) |snap| session.saveIfChanged(gpa, io(), sp, snap, &app.session_hash) else |_| {}
    };
    ctx.chrome_root = shell.window.chrome_root;
    ctx.window_action = shell.window.action;
    ctx.loaded_theme = shell.theme;
    if (shell.theme_changed) saveSettings(app, shell);
}

/// path 不存在就是它，存在就在扩展名前加 -2、-3……直到不存在（gpa 分配）
fn uniquePath(gpa: std.mem.Allocator, path: []const u8) ![]u8 {
    const ext = std.Io.Dir.path.extension(path);
    const stem = path[0 .. path.len - ext.len];
    var n: usize = 1;
    while (n < 1000) : (n += 1) {
        const p = if (n == 1) try gpa.dupe(u8, path) else try gpa.print("{s}-{d}{s}", .{ stem, n, ext });
        std.Io.Dir.cwd().access(io(), p, .{}) catch return p;
        gpa.free(p);
    }
    return error.NoFreeName;
}

/// 把文档用它的编辑器给的内容写回磁盘，成功后清 dirty
fn save(reg: *ide.Registry, doc: *ide.Document, gpa: std.mem.Allocator) void {
    const e = reg.editor(doc.editor) orelse return;
    const contents = e.contents orelse return;
    const text = contents(e.ctx, doc.state);
    const data = doc.toDisk(gpa, text) catch return;
    defer if (data.ptr != text.ptr) gpa.free(data);
    std.Io.Dir.cwd().writeFile(io(), .{ .sub_path = doc.path, .data = data }) catch |err| {
        std.log.warn("save {s}: {t}", .{ doc.path, err });
        return;
    };
    doc.dirty = false;
}

/// 存会话，停掉外壳和插件内核（插件在 deinit 里停后台线程、关子进程、撤登记）；之后的第一帧会重新启动、读回会话
fn stop(app: *App, ctx: *Ctx) void {
    const gpa = ctx.ui.gpa();
    const k = app.kernel orelse return;
    const reg = k.kernel.service(ide.Registry);
    // 关文档时插件要释放显卡网格：用宿主现在给的渲染服务（退出时宿主已经关了显卡、给的是 null），不用上一帧抄下的
    if (k.state(mech)) |m| m.render = ctx.render;
    if (app.shell) |s| {
        if (app.session_path) |sp| if (reg) |r| {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            if (session.capture(arena.allocator(), s, r)) |snap| session.save(gpa, io(), sp, snap) else |_| {}
        };
        if (reg) |r| s.deinit(r);
        gpa.destroy(s);
    }
    app.shell = null;
    k.deinit();
    gpa.destroy(k);
    app.kernel = null;
    // 主题归外壳，已经释放了：宿主不能再按它画
    ctx.loaded_theme = null;
}

fn freePaths(app: *App, gpa: std.mem.Allocator) void {
    for (&app.tools) |*t| if (t.*) |p| {
        gpa.free(p);
        t.* = null;
    };
    if (app.settings_path) |p| gpa.free(p);
    if (app.session_path) |p| gpa.free(p);
    app.settings_path = null;
    app.session_path = null;
}

/// 热重载换库之前（旧库还在）：存会话、停掉跑着这份代码的一切，状态里只剩堆上的路径字串（搬给新库）
pub fn unloading(app: *App, ctx: *Ctx) void {
    stop(app, ctx);
}

pub fn deinit(app: *App, ctx: *Ctx) void {
    stop(app, ctx);
    freePaths(app, ctx.ui.gpa());
    app.* = .{};
}
