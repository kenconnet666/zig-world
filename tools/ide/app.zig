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
const platform = @import("platform");

/// 编译期插件表：登记表、内置插件（资源管理器、通用编辑器、agent 的配合），和用户 2026-12-04 定的 LSP / DAP 协议插件 + Zig 插件、
/// 要求的 Git 插件（图形编辑这些和用户讨论了再加）
const Kernel = core.kernel.App(&.{ ide.RegistryPlugin, @import("explorer.zig"), @import("code.zig"), agent, lsp.Plugin, dap.Plugin, zig_plugin, git_plugin });
const agent = @import("agent.zig");

/// 控制端口里 IDE 自己的工具（agent 和 IDE 的配合，见 agent.zig）
pub const control_tools = agent.control_tools;

/// 宿主转过来的控制端口调用（界面线程）；不认的返回 null，交给宿主
pub fn controlCall(app: *App, _: *Ctx, a: std.mem.Allocator, tool: []const u8, args: []const u8) ?agent.Result {
    const k = app.kernel orelse return null;
    const shell = if (app.shell) |*s| s else return null;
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
    shell: ?ide.Shell = null,
    /// 找到的工具路径：zls、zig、codelldb（Zig 插件的配置借着它们）
    tools: [3]?[]u8 = @splat(null),
    /// 设置文件：%LOCALAPPDATA%\zig-world\ide\settings.json（没有 LOCALAPPDATA 时不记）
    settings_path: ?[]u8 = null,
};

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
        lsp.Plugin.wake = platform.wake;
        dap.Plugin.wake = platform.wake;
        git_plugin.wake = platform.wake;
        // zig 按工作目录的 build.zig.zon 要求的版本找、zls 找和它配套的（zig_toolchain.locate，和 mat 的 check 一样），
        // CodeLLDB 用 my-agent-tools 装的（scripts/adapters.ps1）
        const cfg = k.pluginConfig(zig_plugin);
        cfg.debug_step = "build-test-rpc";
        if (ctx.environ) |env| if (env.get("LOCALAPPDATA")) |local| {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            defer arena.deinit();
            const a = arena.allocator();
            const cwd = std.Io.Dir.cwd().realPathFileAlloc(io(), ".", a) catch ".";
            const zig = locate.zigExe(a, io(), cwd) catch null;
            const zls = if (zig) |z| (locate.zlsExe(a, io(), z) catch null) else null;
            app.tools = .{
                if (zls) |z| gpa.dupe(u8, z.path) catch null else null,
                if (zig) |z| gpa.dupe(u8, z) catch null else null,
                findTool(gpa, local, &.{ "my-agent-tools", "adapters", "codelldb", "extension", "adapter", "codelldb.exe" }),
            };
            cfg.zls = app.tools[0] orelse "";
            cfg.zig = app.tools[1] orelse "";
            cfg.codelldb = app.tools[2] orelse "";
            app.settings_path = std.Io.Dir.path.join(gpa, &.{ local, "zig-world", "ide", "settings.json" }) catch null;
        };
        k.start();
        app.kernel = k;
        // 一开始就显示资源管理器（同 VS Code）
        app.shell = .{ .gpa = gpa, .left = "explorer" };
        loadSettings(app, &app.shell.?);
        if (k.kernel.service(ide.Registry)) |r| if (ctx.open) |p| r.requestOpen(p);
        break :blk k;
    };
    const reg = k.kernel.service(ide.Registry) orelse return;
    const shell = &app.shell.?;
    // 资源管理器要打开的文件：读出来交给外壳（按扩展名选编辑器）
    const requests = reg.takeOpenRequests();
    defer {
        for (requests) |p| gpa.free(p.path);
        gpa.free(requests);
    }
    for (requests) |req| {
        const p = req.path;
        if (shell.focus(p, req.at)) continue;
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
    ctx.chrome_root = shell.window.chrome_root;
    ctx.window_action = shell.window.action;
    ctx.loaded_theme = shell.theme;
    if (shell.theme_changed) saveSettings(app, shell);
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

pub fn deinit(app: *App, ctx: *Ctx) void {
    const k = app.kernel orelse return;
    if (app.shell) |*s| if (k.kernel.service(ide.Registry)) |reg| s.deinit(reg);
    k.deinit();
    ctx.ui.gpa().destroy(k);
    for (app.tools) |t| if (t) |p| ctx.ui.gpa().free(p);
    if (app.settings_path) |p| ctx.ui.gpa().free(p);
    ctx.loaded_theme = null;
    app.* = .{};
}
