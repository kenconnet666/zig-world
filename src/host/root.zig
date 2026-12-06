//! 桌面宿主：一个窗口里跑一个用组件库（kit）写的界面应用——按输入和定时任务构建界面并排版，绘制动画复用排版，
//! 静止页面复用已画好的内容；鼠标、键盘、输入法经 `ui.Interaction` 用上一帧的排版做命中测试。文档站和 IDE 共用（docs/design/ide.md）。
//!
//!   pub fn main(init: std.process.Init) !void { try host.run(app, init, .{ .title = "zig-world ide" }); }
//!
//! 应用模块 Ui 的约定：`Ui.App`（状态，字段都有默认值）、`Ui.Ctx`（宿主每帧传进去的上下文，要有 ui、borderless、maximized、
//! resizable、chrome_root、window_action、window_fullscreen、fullscreen_request、theme 这些字段，和 `pluginUnloading`）、
//! `Ui.update(app, ctx)`、`Ui.deinit(app, ctx)`；可选 `Ui.parseArg(ctx, args, i) !bool`（应用自己的命令行参数），
//! 可选 `Ui.control_tools`（控制端口里应用自己的工具，逗号分开的 JSON）和
//! `Ui.controlCall(app, ctx, arena, tool, args_json) ?struct { text, is_error }`（界面线程里做，不认的返回 null），
//! Ctx 有 `environ` 字段时宿主把进程的环境变量表给它；有 `loaded_theme: ?*kit.LoadedTheme` 时按应用给的主题画（应用管它的生命期，
//! 换下来的至少留一帧）。
//! 宿主认的参数：`--capture x.bmp`（第 20 帧截图并退出）、`--seconds N`、`--theme x.jsonc`（热改：文件保存后下一帧生效，
//! 写错了打印行列号、继续用原来的）、`--dark` / `--light`（不写时跟随系统）、`--fixed-size`、`--hold x,y`。
//! 窗口边框一律自绘（用户 2026-12-04 定，将来别的平台也一样）：窗口不要系统标题栏，应用在界面里画标题栏（kit.titleBar），
//! 把它的节点放进 ctx.chrome_root；宿主按它的排版把拖动区和最大化按钮交给平台（Window.setChrome），照 ctx.window_action 最小化 /
//! 最大化 / 关闭。全屏时 ctx.borderless 是 false（不画标题栏）。
//! 热重载（Options.hot）：界面代码编成 DLL，后台 `zig build <hot_step> --watch -fincremental`，改了源码自动换库、状态保留；
//! 编译失败时界面上出横幅、继续用上一版。
const std = @import("std");
const platform = @import("platform");
const gpu = @import("gpu").vulkan;
const text = @import("text");
const gfx2d = @import("ui").gfx2d;
const ui = @import("ui");
const kit = @import("kit");
const hot = @import("core").hot;
const png = @import("core").png;
const input_mod = @import("input.zig");
const Graphics = @import("graphics.zig").Graphics;
const ImeInput = input_mod.ImeInput;
const hotkeyChar = input_mod.hotkeyChar;
const namedHotkey = input_mod.namedHotkey;
const cursorOf = input_mod.cursorOf;
const takeInputBatch = input_mod.takeInputBatch;
const control_mod = @import("control.zig");

/// 归还显卡对象（最小化、退出），同时把交给应用的三维渲染服务置空：之后应用释放网格（退出时关文档、热重载停插件）
/// 拿到的是 null、不再调进已经销毁的服务。原来退出时先关显卡、后跑应用的 deinit，mech 关文档释放网格段错误（实际碰到）
fn closeGraphics(graphics: *Graphics, ctx: anytype) void {
    if (@hasField(@TypeOf(ctx.*), "render")) ctx.render = null;
    graphics.close();
}

pub const Options = struct {
    /// 窗口标题、一开始的逻辑尺寸、Vulkan 的应用名
    title: []const u8 = "zig-world",
    size: [2]u32 = .{ 900, 720 },
    app_name: [:0]const u8 = "zig-world",
    /// 热重载：后台跑 `zig build <hot_step> --watch -fincremental` 编界面 DLL
    hot: bool = false,
    hot_step: []const u8 = "",
    /// 后台构建的额外参数（构建脚本给：平时 -fincremental，-Dllvm 时是 -Dllvm）
    hot_args: []const []const u8 = &.{"-fincremental"},
    zig_exe: []const u8 = "zig",
    /// 开本机控制端口（control.zig：agent 看读屏树、截图、点击、输入）；环境变量 ZW_CONTROL 也能开
    control: bool = false,
    /// 没有组件要的 Esc 退出程序（演示程序用）。默认不退：IDE 里按 Esc 关一个提示，没有浮层时整个 IDE 就退了（实际碰到）
    escape_quits: bool = false,
};

/// 热重载的状态（宿主自己画，不在插件里；用组件库的组件）：
/// - 插件还没装上：整个窗口居中一个加载状态（转圈、标题、说明、已等的秒数），第一次编译就失败时换成错误状态和编译器输出；
/// - 插件在跑、新的编译失败 / 装不上：顶上一条危险色的提示条（不挡界面，错误用等宽字）。
/// reason 是 Reloader.banner：第一行标题、后面是详情，空的是没有问题。没装上插件时应用画不了标题栏（窗口边框一律自绘），
/// 宿主自己画一个：能拖动、最小化 / 最大化 / 关闭
fn hotStatus(u: *kit.Gui, ctx: anytype, window_title: []const u8, loaded: bool, reason: []const u8) void {
    const nl = std.mem.findScalar(u8, reason, '\n');
    const title = if (nl) |i| reason[0..i] else reason;
    const detail = std.mem.trim(u8, if (nl) |i| reason[i + 1 ..] else "", " \r\n");
    if (loaded) {
        if (reason.len == 0) return;
        // 贴着窗口顶上居中的浮层，最宽 56em
        const top = u.flex(.{ .layout = .{ .layer = .top, .placement = .screen_top, .padding = .{ .all = .md } }, .raw = .{ .max_width_em = 56 } });
        defer top.end();
        var a = u.alert(.{ .tone = .danger, .variant = .surface, .title = title, .live = .assertive });
        defer a.end();
        if (detail.len > 0) _ = u.text(detail, .{ .mono = true, .size = .sm });
        return;
    }
    const in = u.input();
    const window = u.flex(.{ .layout = .{ .direction = .column, .width = .fill, .height = .fill }, .look = .{ .background = .background } });
    defer window.end();
    if (ctx.borderless) {
        const bar = u.titleBar(window_title, .{ .maximized = ctx.maximized, .resizable = ctx.resizable });
        ctx.chrome_root = bar.root.index;
        ctx.window_action = bar.end();
    }
    const page = u.flex(.{ .layout = .{ .direction = .column, .align_items = .center, .justify = .center, .grow = .on, .gap = .md, .padding = .{ .all = .xl } } });
    defer page.end();
    if (reason.len == 0) {
        u.spinner(.{ .size = .xl, .label = "正在编译界面" });
        var e = u.empty(.{ .no_icon = true, .size = .lg, .title = "正在编译界面", .description = u.core.fmt("第一次编译约需两分钟，已等 {d} 秒", .{@as(u64, @intFromFloat(in.time))}) });
        e.end();
        _ = u.text("之后保存源码，一秒左右换上新界面，打开的文件和光标都保留", .{ .tone = .muted, .size = .sm });
        // 秒数每秒跳一下
        u.core.wakeAt(@floor(in.time) + 1);
        return;
    }
    var e = u.empty(.{ .icon = &kit.lucide.circle_x, .size = .lg, .title = title, .description = "修好源码保存后会自动重新编译。" });
    e.end();
    if (detail.len > 0) {
        const box = u.flex(.{ .layout = .{ .padding = .{ .all = .md } }, .look = .{ .background = .surface_alt, .radius = .{ .all = .md }, .border = .{ .width = .xxs, .color = .border } }, .raw = .{ .max_width_em = 72 } });
        defer box.end();
        _ = u.text(detail, .{ .mono = true, .size = .sm });
    }
}

/// 主题热改：盯住主题文件所在的目录，这个文件改了就重新读。
/// 换下来的主题晚一帧释放：上一帧的节点可能还借着它的文字（如 placeholder），交互要读上一帧的节点
const ThemeWatch = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    path: [:0]const u8,
    name: []const u8,
    watcher: *platform.FileWatcher,
    current: ?*kit.LoadedTheme = null,
    retired: ?*kit.LoadedTheme = null,

    fn init(gpa: std.mem.Allocator, io: std.Io, path: []const u8) !ThemeWatch {
        const abs = try std.Io.Dir.cwd().realPathFileAlloc(io, path, gpa);
        const watcher = try platform.FileWatcher.create(gpa);
        _ = try watcher.add(std.Io.Dir.path.dirname(abs).?, .{});
        var tw: ThemeWatch = .{ .gpa = gpa, .io = io, .path = abs, .name = std.Io.Dir.path.basename(abs), .watcher = watcher };
        _ = tw.reload();
        return tw;
    }

    fn deinit(tw: *ThemeWatch) void {
        tw.watcher.destroy();
        if (tw.current) |c| c.destroy();
        if (tw.retired) |r| r.destroy();
        tw.gpa.free(tw.path);
    }

    /// 这一帧主题文件有没有变；变了就重新读，读对了返回 true
    fn poll(tw: *ThemeWatch) bool {
        var changed = false;
        for (tw.watcher.poll()) |e| switch (e.kind) {
            .added, .modified, .renamed_to => if (std.mem.eql(u8, e.path, tw.name)) {
                changed = true;
            },
            else => {},
        };
        return changed and tw.reload();
    }

    fn reload(tw: *ThemeWatch) bool {
        const text_ = std.Io.Dir.cwd().readFileAlloc(tw.io, tw.path, tw.gpa, .limited(4 << 20)) catch |err| {
            std.log.err("theme {s}: {t}", .{ tw.path, err });
            return false;
        };
        defer tw.gpa.free(text_);
        var diag: @import("core").jsonc.Diagnostic = .{};
        const loaded = kit.LoadedTheme.parse(tw.gpa, text_, null, &diag) catch |err| {
            if (err == error.OutOfMemory) std.log.err("theme {s}: out of memory", .{tw.path}) else std.log.err("{s}:{f}", .{ tw.path, diag });
            return false;
        };
        if (tw.retired) |r| r.destroy();
        tw.retired = tw.current;
        tw.current = loaded;
        return true;
    }

    /// 一帧画完：上一帧换下来的主题没人用了
    fn endFrame(tw: *ThemeWatch) void {
        if (tw.retired) |r| r.destroy();
        tw.retired = null;
    }
};


/// 距离组件定时更新或宿主退出还有多久，单位纳秒。没有期限时由窗口、文件监视或热重载叫醒。
fn waitDuration(now: f64, wake: ?f64, stop: ?f64) ?u64 {
    const next = @min(wake orelse std.math.inf(f64), stop orelse std.math.inf(f64));
    if (!std.math.isFinite(next)) return null;
    if (next <= now) return 0;
    return @intFromFloat(@ceil(@min(next - now, 86400) * std.time.ns_per_s));
}

test "静止窗口：取组件定时和退出的较早期限，没有期限时等待事件" {
    try std.testing.expectEqual(@as(?u64, null), waitDuration(2, null, null));
    try std.testing.expectEqual(@as(?u64, 0), waitDuration(2, 1, 4));
    try std.testing.expectEqual(@as(?u64, 250_000_000), waitDuration(2, 2.25, 4));
    try std.testing.expectEqual(@as(?u64, 500_000_000), waitDuration(2, 9, 2.5));
}


test {
    _ = input_mod;
    _ = control_mod;
    _ = @import("graphics.zig");
}

/// 跑应用模块 Ui（约定见文件头），直到窗口关掉
pub fn run(comptime Ui: type, init: std.process.Init, options: Options) !void {
    const io = init.io;
    const gpa = init.gpa;
    var seconds: ?f64 = null;
    var capture_path: ?[]const u8 = null;
    var theme_path: ?[]const u8 = null;
    // 窗口边框一律自绘（见文件头）
    const borderless = true;
    var resizable = true;
    // 主题：默认跟随系统（Windows 的默认应用模式），`--dark` / `--light` 固定；顶栏的主题切换会改它。给了主题文件时按文件
    var theme_choice: kit.ThemeChoice = .system;
    // `--hold x,y`：第 5 帧起在这个位置（逻辑像素）按住主按钮（截图看按下的样子、波纹）
    var hold: ?[2]f32 = null;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args, 0..) |arg, i| {
        if (std.mem.eql(u8, arg, "--theme") and i + 1 < args.len) theme_path = args[i + 1];
        if (std.mem.eql(u8, arg, "--capture") and i + 1 < args.len) capture_path = args[i + 1];
        if (std.mem.eql(u8, arg, "--fixed-size")) resizable = false;
        if (std.mem.eql(u8, arg, "--dark")) theme_choice = .dark;
        if (std.mem.eql(u8, arg, "--light")) theme_choice = .light;
        if (std.mem.eql(u8, arg, "--hold") and i + 1 < args.len) {
            var it = std.mem.splitScalar(u8, args[i + 1], ',');
            hold = .{ try std.fmt.parseFloat(f32, it.next() orelse return error.BadHold), try std.fmt.parseFloat(f32, it.next() orelse return error.BadHold) };
        }
        if (std.mem.eql(u8, arg, "--seconds") and i + 1 < args.len) seconds = try std.fmt.parseFloat(f64, args[i + 1]);
    }

    var prefers_dark = platform.systemSettings().prefers_dark;
    var scheme = theme_choice.scheme(prefers_dark);
    var scheme_palette = scheme.palette();
    const bg0 = scheme_palette.get(.background);
    const w = try platform.Window.create(gpa, .{ .title = options.title, .decorations = !borderless, .resizable = resizable, .logical_width = options.size[0], .logical_height = options.size[1], .background = .{ @intCast(bg0 >> 24), @intCast((bg0 >> 16) & 0xFF), @intCast((bg0 >> 8) & 0xFF) } });
    defer w.destroy();
    var graphics: Graphics = .{};
    try graphics.open(gpa, io, w, options.app_name);
    defer graphics.close();
    const dev = &graphics.dev;
    const sc = &graphics.sc;
    const frames = &graphics.frames;

    // 字体：系统字体列表 → 界面回退链
    var fonts = try platform.systemFonts(gpa);
    defer fonts.deinit();
    var library: text.Library = .init(gpa, io);
    defer library.deinit();

    var canvas: gfx2d.Canvas = .init(gpa);
    defer canvas.deinit();
    var simple: ui.ShapedText = try .init(gpa, &library, &fonts, &canvas);
    defer simple.deinit();

    const default_theme: kit.Theme = .{};
    var u: kit.Gui = .init(gpa, &default_theme, &kit.zh_cn);
    defer u.deinit();
    var theme_watch: ?ThemeWatch = if (theme_path) |p| try ThemeWatch.init(gpa, io, p) else null;
    defer if (theme_watch) |*tw| tw.deinit();
    if (theme_watch) |tw| if (tw.current) |c| u.setTheme(&c.components);
    // 主题文件改了之后的第一帧：量从发现变化到画出来的时间
    var theme_changed_at: ?@TypeOf(std.Io.Clock.awake.now(io)) = null;
    var shown_app_theme: ?*kit.LoadedTheme = null;

    var ctx: Ui.Ctx = .{ .ui = &u, .resizable = resizable, .theme = &theme_choice };
    // 应用要环境变量时（IDE 找 ZLS）：Ctx 有 environ 字段就给
    if (@hasField(Ui.Ctx, "environ")) ctx.environ = init.environ_map;
    // 叫醒界面的函数：给宿主自己的 platform.wake。热重载时应用在 DLL 里有自己一份 platform（全局的唤醒事件也是另一个），
    // 直接调它的 wake 叫不醒宿主
    if (@hasField(Ui.Ctx, "wake")) ctx.wake = platform.wake;
    // 应用自己的参数（文档站的 --page、--tip）
    if (@hasDecl(Ui, "parseArg")) for (0..args.len) |i| {
        _ = try Ui.parseArg(&ctx, args, i);
    };
    var max_button: ?platform.PhysicalRect = null;
    var native_max_press = false;
    // 不开热重载：界面代码编在程序里，状态在这里；开了：状态归热重载会话（换库时按字段名搬）
    var app: Ui.App = .{};
    defer if (!options.hot) Ui.deinit(&app, &ctx);
    var hot_argv: [16][]const u8 = undefined;
    const hot_fixed = [_][]const u8{ options.zig_exe, "build", options.hot_step, "--watch", "--color", "off" };
    @memcpy(hot_argv[0..hot_fixed.len], &hot_fixed);
    @memcpy(hot_argv[hot_fixed.len..][0..options.hot_args.len], options.hot_args);
    // 每个程序一个状态目录：文档站和 IDE 的后台构建各用各的缓存，互不触发重新配置
    var hot_dir_buf: [128]u8 = undefined;
    const hot_dir = try std.mem.print(&hot_dir_buf, ".zig-cache/hot/{s}", .{options.hot_step});
    var reloader: ?hot.Reloader(Ui.Ctx) = if (options.hot) try .start(gpa, io, hot_argv[0 .. hot_fixed.len + options.hot_args.len], hot_dir) else null;
    defer if (reloader) |*r| r.stop(&ctx);

    var file_queue: platform.files.Queue = .{ .gpa = gpa, .io = io };
    defer file_queue.deinit();
    // 组件要存的文件（图表导出）：等另存为的结果；new_saves 是这次构建有新请求、画完后处理
    var saves: platform.files.Saves = .{ .gpa = gpa, .io = io };
    defer saves.deinit();
    var new_saves = false;
    var displayed_files: ?*platform.files.Job = null;
    defer if (displayed_files) |job| job.destroy();
    var file_point: ?[2]f32 = null;
    var interaction: ui.Interaction = .{};
    var pointer: ui.Interaction.Pointer = .{ .x = -1, .y = -1, .down = false, .was_down = false };
    var last: ?ui.Arranged = null;
    var typed: std.ArrayList(u8) = .empty;
    defer typed.deinit(gpa);
    // 这一帧的编辑键和粘贴的文字（给焦点所在的输入框）
    var edits: std.ArrayList(ui.text_edit.Press) = .empty;
    defer edits.deinit(gpa);
    var pasted: std.ArrayList(u8) = .empty;
    defer pasted.deinit(gpa);
    var hotkeys: std.ArrayList(ui.Hotkey) = .empty;
    defer hotkeys.deinit(gpa);
    var current_cursor: platform.Cursor = .arrow;
    // 窗口现在是否锁定了指针（组件这一帧要不要在 core.pointer_lock）
    var pointer_locked = false;
    // 系统设置里的“减少动画”：颜色过渡直接到位
    var reduced_motion = platform.systemSettings().reduce_motion;

    const start = std.Io.Clock.awake.now(io);
    var frame_count: u64 = 0;
    var builds: u64 = 0;
    var paints: u64 = 0;
    var draws: u64 = 0;
    var current_images: [sc.images.len]bool = @splat(false);
    var refresh_images_at: f64 = 0;
    // 输入后再建一帧，接住在组件返回后写回的数据，以及按上一帧视口计算的布局。
    var settle: u2 = 2;
    var minimized_since: ?f64 = null;
    var last_size = w.size();
    var running = true;
    var shift_held = false;
    // 窗口有没有键盘焦点、是不是最小化了：合起来是 Input.window_active（通知切到后台时暂停计时）
    var window_focused = true;
    var window_minimized = false;
    var ime_input: ImeInput = .{};
    defer ime_input.deinit(gpa);
    var pending_events: []const platform.Event = &.{};
    // agent 的控制端口：请求在每帧开头做，操作合成成平台事件插进事件流
    const control: ?*control_mod.Control = if (options.control or init.environ_map.get("ZW_CONTROL") != null)
        control_mod.Control.start(gpa, io, options.app_name, init.environ_map.get("LOCALAPPDATA") orelse ".", if (@hasDecl(Ui, "control_tools")) Ui.control_tools else "", platform.wake) catch |err| blk: {
            std.log.warn("control port: {t}", .{err});
            break :blk null;
        }
    else
        null;
    defer if (control) |c| c.stop();
    var remote: control_mod.Remote = .init(gpa, io);
    defer remote.deinit(control);
    const temp_dir = init.environ_map.get("TEMP") orelse ".";
    while (running) {
        pointer.was_down = pointer.down;
        pointer.scroll = 0;
        pointer.scroll_x = 0;
        pointer.pinch = null;
        pointer.context = false;
        pointer.middle = false;
        pointer.delta = .{ 0, 0 };
        typed.clearRetainingCapacity();
        edits.clearRetainingCapacity();
        pasted.clearRetainingCapacity();
        var keys: ui.Interaction.Keys = .{};
        hotkeys.clearRetainingCapacity();
        if (control) |ctl| {
            const reqs = ctl.take();
            defer gpa.free(reqs);
            for (reqs) |req| {
                // 应用自己的工具先问应用（开了热重载时状态在热重载会话里，经插件导出的 control 问）
                if (comptime @hasDecl(Ui, "controlCall")) {
                    if (reloader) |*r| {
                        if (r.host.control(&ctx, gpa, req.tool, req.args)) |res| {
                            defer gpa.free(res.text);
                            ctl.reply(req, res.text, res.is_error);
                            settle = 2;
                            continue;
                        }
                    } else {
                        var arena: std.heap.ArenaAllocator = .init(gpa);
                        defer arena.deinit();
                        if (Ui.controlCall(&app, &ctx, arena.allocator(), req.tool, req.args)) |res| {
                            ctl.reply(req, res.text, res.is_error);
                            settle = 2;
                            continue;
                        }
                    }
                }
                remote.handle(ctl, req, .{
                    .core = &u.core,
                    .arranged = if (last) |*arranged| arranged else null,
                    .size = .{ @floatFromInt(last_size.width), @floatFromInt(last_size.height) },
                    .scale = w.scaleFactor(),
                    .focused = interaction.focused,
                    .builds = builds,
                    .window = w,
                    .minimized = w.status().minimized,
                    .temp_dir = temp_dir,
                    .real_time = @as(f64, @floatFromInt(start.untilNow(io, .awake).nanoseconds)) / 1e9,
                });
            }
            if (remote.busy()) settle = 2;
        }
        if (pending_events.len == 0) pending_events = remote.takeEvents() orelse w.poll();
        const events = takeInputBatch(&pending_events);
        for (events) |e| {
            if (try ime_input.consume(e, &typed, gpa)) continue;
            // 快捷键（命令面板的 Ctrl+K、F5）：带 Ctrl / Alt 的字母、数字、空格，和功能键、Delete、Insert 另记一份，编辑键照常交给输入框
            if (e == .key and e.key.pressed) {
                const mods = e.key.modifiers;
                const c = namedHotkey(e.key.key) orelse if (mods.ctrl or mods.alt) hotkeyChar(e.key.key) else null;
                if (c) |key| try hotkeys.append(gpa, .{ .key = key, .ctrl = mods.ctrl, .shift = mods.shift, .alt = mods.alt });
            }
            // 功能键（F1～F24）：全局键用（F8 跳到通知区域）；F2、Shift+F10 下面另有处理
            if (e == .key and e.key.pressed) {
                const n = @intFromEnum(e.key.key);
                if (n >= @intFromEnum(platform.Key.f1) and n <= @intFromEnum(platform.Key.f24)) keys.function_key = @intCast(n - @intFromEnum(platform.Key.f1) + 1);
            }
            switch (e) {
                .close_requested => running = false,
                .focused => |f| window_focused = f,
                .status_changed => |st| window_minimized = st.minimized,
                .key => |k| if (k.key == .shift_left or k.key == .shift_right) {
                    // Shift 按着：Shift+点击扩展选区
                    shift_held = k.pressed;
                } else if (!k.pressed) {
                    if (k.key == .space) keys.space_up = true;
                } else switch (k.key) {
                    // 有打开的浮层时关浮层；没有时演示程序退出（escape_quits），别的照样交给界面
                    .escape => if (u.core.escapeWanted() or !options.escape_quits) {
                        keys.escape = true;
                    } else {
                        running = false;
                    },
                    .enter => {
                        keys.enter = true;
                        keys.ctrl = k.modifiers.ctrl;
                        // 代码编辑器的 Ctrl+Alt+Enter（在上面另起一行，同 IDEA）
                        keys.alt = k.modifiers.alt;
                    },
                    .f2 => keys.rename = true,
                    .space => if (!k.repeat) {
                        keys.space_down = true;
                    },
                    .tab => keys.tab = if (k.modifiers.shift) -1 else 1,
                    // ←→ 既是焦点导航（工具栏、菜单）也是输入框里的光标移动（内核按焦点在不在文字框里分开）
                    .arrow_left => {
                        keys.alt = k.modifiers.alt;
                        keys.arrow[0] = -1;
                        try edits.append(gpa, .{ .key = .left, .shift = k.modifiers.shift, .word = k.modifiers.ctrl });
                    },
                    .arrow_right => {
                        keys.alt = k.modifiers.alt;
                        keys.arrow[0] = 1;
                        try edits.append(gpa, .{ .key = .right, .shift = k.modifiers.shift, .word = k.modifiers.ctrl });
                    },
                    .arrow_up => {
                        keys.alt = k.modifiers.alt;
                        keys.arrow[1] = -1;
                        try edits.append(gpa, .{ .key = .up, .shift = k.modifiers.shift });
                    },
                    .arrow_down => {
                        keys.alt = k.modifiers.alt;
                        keys.arrow[1] = 1;
                        try edits.append(gpa, .{ .key = .down, .shift = k.modifiers.shift });
                    },
                    .page_up => keys.page = -1,
                    .page_down => keys.page = 1,
                    // 菜单键、Shift+F10：从焦点节点弹右键菜单
                    .context_menu => keys.context = true,
                    .f10 => if (k.modifiers.shift) {
                        keys.context = true;
                    },
                    .home => try edits.append(gpa, .{ .key = .home, .shift = k.modifiers.shift, .word = k.modifiers.ctrl }),
                    .end => try edits.append(gpa, .{ .key = .end, .shift = k.modifiers.shift, .word = k.modifiers.ctrl }),
                    .backspace => try edits.append(gpa, .{ .key = .backspace, .word = k.modifiers.ctrl }),
                    .delete => try edits.append(gpa, .{ .key = .delete, .word = k.modifiers.ctrl }),
                    // Ctrl+Insert 复制、Shift+Insert 粘贴（同 Windows 的输入框），单按交给组件（曲线、渐变加一个点）
                    .insert => if (k.modifiers.ctrl) {
                        try edits.append(gpa, .{ .key = .copy });
                    } else if (k.modifiers.shift) {
                        try edits.append(gpa, .{ .key = .paste });
                        if (w.clipboardGet(gpa)) |s| {
                            defer gpa.free(s);
                            try pasted.appendSlice(gpa, s);
                        } else |_| {}
                    } else try edits.append(gpa, .{ .key = .insert }),
                    .a => if (k.modifiers.ctrl) try edits.append(gpa, .{ .key = .select_all }),
                    // 撤销 Ctrl+Z，重做 Ctrl+Y / Ctrl+Shift+Z（同 Windows 的输入框）；Ctrl+Shift+Z 的重做带 shift，
                    // 代码编辑器靠它和 Ctrl+Y 分开（同 IDEA：Ctrl+Y 是删行）
                    .z => if (k.modifiers.ctrl) try edits.append(gpa, if (k.modifiers.shift) .{ .key = .redo, .shift = true } else .{ .key = .undo }),
                    .y => if (k.modifiers.ctrl) try edits.append(gpa, .{ .key = .redo }),
                    .c => if (k.modifiers.ctrl) try edits.append(gpa, .{ .key = .copy }),
                    .x => if (k.modifiers.ctrl) try edits.append(gpa, .{ .key = .cut }),
                    .v => if (k.modifiers.ctrl) {
                        try edits.append(gpa, .{ .key = .paste });
                        if (w.clipboardGet(gpa)) |s| {
                            defer gpa.free(s);
                            try pasted.appendSlice(gpa, s);
                        } else |_| {}
                    },
                    else => {},
                },
                .drag_entered => |v| file_point = if (v.kind == .files) .{ v.x, v.y } else null,
                .drag_moved => |point| if (file_point != null) {
                    file_point = point;
                },
                .drag_left => file_point = null,
                .dropped => |drop| {
                    file_point = null;
                    if (drop.data == .files) if (last) |*arranged| {
                        if (ui.fileDropTarget(&u.core, arranged, .{ drop.x, drop.y })) |zone|
                            try file_queue.submit(zone.token, drop.data.files, zone.directory);
                    };
                },
                .save_path => |picked| _ = saves.finish(picked.tag, picked.result) catch |err| std.log.warn("save file: {t}", .{err}),
                .open_paths => |picked| switch (picked.result) {
                    .chosen => |paths| if (ui.hasFileReceiver(&u.core, picked.tag)) {
                        try file_queue.submit(picked.tag, paths, picked.directory);
                    },
                    .cancelled => try file_queue.finish(picked.tag, .cancelled),
                    .failed => try file_queue.finish(picked.tag, .failed),
                },
                .text => |s| try typed.appendSlice(gpa, s),
                .settings_changed => |s| {
                    reduced_motion = s.reduce_motion;
                    prefers_dark = s.prefers_dark;
                },
                .accessibility_requested => std.log.info("accessibility client connected, publishing UI changes", .{}),
                // 读屏的操作当普通输入（设值的文字活到下一次 poll，这一帧里用完）
                .accessibility_action => |r| switch (r.action) {
                    .click => keys.activate = r.target,
                    .set_expanded => |open| keys.expansion = .{ .target = r.target, .open = open },
                    .focus => keys.focus = r.target,
                    .set_value => |v| keys.assign = .{ .target = r.target, .text = v },
                    .set_range => |v| keys.range_assign = .{ .target = r.target, .value = v },
                    .scroll_into_view => keys.reveal = r.target,
                    .scroll => |request| if (last) |*arranged| ui.a11y.applyScroll(&u.core, arranged, r.target, request),
                    .scroll_to_y => |offset| u.core.scrollTo(r.target, 1, offset),
                },
                .pointer_moved => |p| {
                    pointer.x = p[0];
                    pointer.y = p[1];
                },
                // 指针锁定中的相对移动：一帧里的累加
                .pointer_delta => |d| {
                    pointer.delta[0] += d[0];
                    pointer.delta[1] += d[1];
                },
                .pointer_lock_lost => pointer_locked = false,
                .pointer_left => {
                    pointer.x = -1;
                    pointer.y = -1;
                },
                .pointer_button => |b| switch (b.button) {
                    .left => {
                        if (b.pressed) native_max_press = if (max_button) |rect|
                            b.x >= rect.x and b.y >= rect.y and b.x < rect.x + rect.width and b.y < rect.y + rect.height
                        else
                            false;
                        pointer.down = b.pressed;
                        pointer.x = b.x;
                        pointer.y = b.y;
                    },
                    // 松开右键：弹右键菜单
                    .right => if (!b.pressed) {
                        pointer.context = true;
                        pointer.x = b.x;
                        pointer.y = b.y;
                    },
                    // 松开中键：标签页中键关闭
                    .middle => if (!b.pressed) {
                        pointer.middle = true;
                        pointer.x = b.x;
                        pointer.y = b.y;
                    },
                    else => {},
                },
                .scroll => |s| {
                    const delta: [2]f32 = switch (s) {
                        .lines => |l| l,
                        .pixels => |px| .{ px[0] / 40, px[1] / 40 },
                    };
                    pointer.scroll_x += delta[0];
                    pointer.scroll -= delta[1];
                },
                .pinch => |gesture| {
                    const previous = if (pointer.pinch) |last_gesture| last_gesture.factor else 1;
                    pointer.pinch = .{ .point = .{ gesture.x, gesture.y }, .factor = previous * gesture.factor };
                },
                else => {},
            }
        }
        keys.shift = shift_held;
        keys.window_active = window_focused and !window_minimized;
        const date = platform.localDate();
        keys.today = kit.deadline_badge.fromCivil(date.year, date.month, date.day);
        keys.hotkeys = hotkeys.items;
        if (hold) |hp| if (frame_count >= 5) {
            pointer.x = hp[0] * w.scaleFactor();
            pointer.y = hp[1] * w.scaleFactor();
            pointer.down = true;
        };
        const now = std.Io.Clock.awake.now(io);
        // 真实时间（限时、最小化计时、睡多久）和界面时间（输入、动画、绘制）：平时一样，
        // agent 用 ide_clock 暂停 / 步进界面时钟、按时刻截动画时不一样
        const real = @as(f64, @floatFromInt(start.durationTo(now).nanoseconds)) / 1e9;
        const elapsed = remote.uiTime(real);
        if (!running or real >= (seconds orelse std.math.inf(f64))) break;
        const minimized = w.status().minimized;
        if (minimized) {
            // 短暂切换直接复用，超过一秒后释放设备和呈现线程。恢复时显存内容由当前页面重录。
            const since = minimized_since orelse real;
            minimized_since = since;
            const release_at = since + 1;
            if (real >= release_at) closeGraphics(&graphics, &ctx);
            settle = 2;
            if (events.len == 0 and !file_queue.ready()) {
                platform.waitEvents(waitDuration(real, if (graphics.active) release_at else null, seconds));
                continue;
            }
        } else {
            minimized_since = null;
            if (!graphics.active) {
                try graphics.open(gpa, io, w, options.app_name);
                @memset(&current_images, false);
                settle = 2;
            }
            last_size = w.size();
        }
        if (events.len != 0 or file_queue.ready() or (hold != null and frame_count <= 5)) settle = 2;

        if (theme_watch) |*tw| {
            const t0 = std.Io.Clock.awake.now(io);
            if (tw.poll()) {
                u.setTheme(&tw.current.?.components);
                theme_changed_at = t0;
                settle = 2;
                std.log.info("theme \"{s}\" reloaded, parse {d:.2} ms", .{ tw.current.?.name, @as(f64, @floatFromInt(t0.untilNow(io, .awake).nanoseconds)) / 1e6 });
            }
        }

        // 主题选择或系统的深浅色变了：换调色板、重建重画
        const want_scheme = theme_choice.scheme(prefers_dark);
        if (want_scheme != scheme) {
            scheme = want_scheme;
            scheme_palette = scheme.palette();
            settle = 2;
        }
        // 热重载换库放在一帧最前面（下面按 ctx.loaded_theme 同步主题之前）：旧库的 unloading 会释放它给的主题（IDE 的外壳），
        // 放在重建里的话，这一帧已经按旧主题设好了组件定制和调色板，换库后接着建界面、画图就读到释放了的内存
        if (reloader) |*r| if (r.poll(&ctx)) {
            const ms = @as(f64, @floatFromInt(r.last_swap_ns)) / 1e6;
            std.log.info("plugin reloaded ({d} swaps, swap {d:.1} ms, state: {d} added / {d} dropped / {d} reset) at unix ms {d}", .{ r.host.reloads, ms, r.host.report.added, r.host.report.dropped, r.host.report.reset, std.Io.Clock.real.now(io).toMilliseconds() });
            settle = 2;
            // 换库清掉了上一帧的节点（Ctx.pluginUnloading），上一帧的排版跟着作废：这一帧的输入不按它算
            last = null;
        };
        // 应用自己给的主题（IDE 的 JetBrains 主题）：换了就换组件定制、重建重画；主题文件（--theme）优先
        const app_theme: ?*kit.LoadedTheme = if (@hasField(Ui.Ctx, "loaded_theme")) ctx.loaded_theme else null;
        if (theme_watch == null and app_theme != shown_app_theme) {
            shown_app_theme = app_theme;
            u.setTheme(if (app_theme) |t| &t.components else &kit.default_theme);
            settle = 2;
        }
        const size = last_size;
        const loaded: ?*kit.LoadedTheme = if (theme_watch) |tw| tw.current else app_theme;
        var metrics: ui.Metrics = if (loaded) |l| l.metrics else scheme.metrics();
        metrics.scale = w.scaleFactor();
        const palette: *const ui.Palette = if (loaded) |l| &l.palette else &scheme_palette;
        if (u.core.wake_at) |at| if (elapsed >= at) {
            settle = 2;
        };
        // 热重载不用每帧重建：后台构建编好或失败时会叫醒这里（platform.wake），上面 poll 到就重建
        const rebuild = settle > 0 or u.core.focus_request != .none or capture_path != null;
        if (rebuild) {
            builds += 1;
            settle -|= 1;
            // 输入按上一帧的节点和排版算（这一帧开始时节点会清空，所以先算）
            keys.typed = typed.items;
            keys.preedit = ime_input.preedit.items;
            keys.edits = edits.items;
            keys.paste = pasted.items;
            var input = interaction.next(&u.core, last, pointer, keys, elapsed);
            if (file_point) |point| if (last) |*arranged| {
                if (ui.fileDropTarget(&u.core, arranged, point)) |zone| input.file_drag = zone.token;
            };
            // 上一帧的文字可能借用文件名；做完上一帧的命中测试才释放。新批次一直活到下次构建。
            if (displayed_files) |job| job.destroy();
            displayed_files = file_queue.take();
            if (displayed_files) |job| input.file_batch = job.result;
            u.core.reduced_motion = reduced_motion;
            u.beginFrame(input);
            const status = w.status();
            ctx.borderless = borderless and !status.fullscreen;
            ctx.maximized = status.maximized;
            ctx.chrome_root = null;
            ctx.window_action = null;
            ctx.window_fullscreen = status.fullscreen;
            ctx.fullscreen_request = null;
            // 三维渲染服务：这一帧重新登记场景（显卡对象归还了就没有）
            if (@hasField(Ui.Ctx, "render")) {
                if (graphics.active) graphics.scene3d.beginFrame();
                ctx.render = if (graphics.active) graphics.scene3d.service() else null;
            }
            if (reloader) |*r| {
                r.update(&ctx);
                hotStatus(&u, &ctx, options.title, r.host.current != null, r.banner.items);
            } else Ui.update(&app, &ctx);
            u.endFrame();
            const arranged = try ui.arrange(&u.core, .{ .width = @floatFromInt(size.width), .height = @floatFromInt(size.height) }, &metrics, simple.backend());
            last = arranged;
            if (control) |ctl| remote.tick(ctl, builds);
            if (borderless) {
                const chrome: platform.Chrome = if (ctx.chrome_root) |root| try ui.windowChrome(&u.core, &arranged, root) else .{};
                w.setChrome(chrome);
                max_button = chrome.maximize_button;
                if (ctx.window_action) |action| switch (action) {
                    .minimize => w.minimize(),
                    // 系统接管非客户区按下的鼠标；键盘、读屏和普通客户区点击由按钮发起。
                    .toggle_maximize => if (input.click_count == 0 or !native_max_press) w.toggleMaximize(),
                    .close => w.requestClose(),
                };
            }
            // 外壳的全屏按钮（或 Esc 退出）：窗口跟着全屏 / 还原
            if (ctx.fullscreen_request) |on| w.setFullscreen(on);
            if (u.core.file_request) |req| w.requestOpenPaths(req.target, req.options) catch {
                try file_queue.finish(req.target, .failed);
            };
            if (file_point) |point| {
                const zone = ui.fileDropTarget(&u.core, &arranged, point);
                w.setDropEffect(if (zone != null) .copy else .none);
                if ((if (zone) |v| v.token else 0) != input.file_drag) settle = 2;
            }
            for (file_queue.pending.items) |job| if (!ui.hasFileReceiver(&u.core, job.result.target)) job.stop.store(true, .release);
            // 有读屏客户端时才发布新构建的语义树，纯绘制帧继续使用已发布的快照。
            if (w.accessibilityActive()) {
                const tree = try ui.a11y.Tree.create(gpa);
                ui.a11y.build(tree, &u.core, &arranged, .{ @floatFromInt(size.width), @floatFromInt(size.height) }, interaction.focused) catch |err| {
                    tree.release();
                    return err;
                };
                w.setAccessibilityTree(tree);
            }

            new_saves = u.core.saveRequests().len > 0;
            // 外部链接：用系统浏览器打开（系统打不开时窗口发 open_url_failed）
            if (u.core.takeOpenUrl()) |url| w.openUrl(url) catch |err| std.log.warn("open url: {t}", .{err});

            // 组件要复制的文字（复制按钮、代码块）放进剪贴板
            if (u.core.takeCopy()) |copied| {
                if (w.clipboardSet(copied)) {
                    u.core.finishCopy(null);
                } else |err| {
                    std.log.warn("clipboard: {t}", .{err});
                    u.core.finishCopy(err);
                }
            }
            // 光标跟着悬停的节点（内核按按下、不可用算好）
            const want = cursorOf(u.core.cursor());
            if (want != current_cursor) {
                w.setCursor(want);
                current_cursor = want;
            }
            // 指针锁定跟着组件这一帧的要求（视口按住拖动时要，松手就不要）
            if (u.core.pointer_lock != pointer_locked) {
                w.setPointerLock(u.core.pointer_lock);
                pointer_locked = u.core.pointer_lock;
            }
        }
        if (minimized) {
            // 保留上一可见视口处理 UIA 和输入事件，窗口隐藏期间不用上传或呈现。
            if (theme_watch) |*tw| tw.endFrame();
            continue;
        }
        const repaint = rebuild or u.core.motion.animating;
        if (repaint) {
            paints += 1;
            canvas.begin(size.width, size.height);
            try ui.paint(&u.core, last.?, &canvas, .{ .palette = palette, .metrics = &metrics, .text = simple.backend(), .now = elapsed, .reduced_motion = reduced_motion, .bitmaps = &graphics.bitmaps });
        }
        // 此驱动长时间只做布局转换会额外占用显存。定期把保留的画布画回交换链，组件与排版仍可复用。
        if (repaint or sc.stale or size.width != sc.extent.width or size.height != sc.extent.height or (graphics.repeat_present and elapsed >= refresh_images_at)) {
            @memset(&current_images, false);
            refresh_images_at = elapsed + 0.125;
        }
        if (try frames.begin(dev, sc, size)) |begun| {
            var f = begun;
            if (current_images[f.image_index]) {
                // 图像重新取得后仍保留上次的内容。只转换到 end 所需的布局，不清屏、不上传、不执行绘制。
                gpu.imageBarrier(dev, f.cmd, f.image, .present_src_khr, .color_attachment_optimal, .{ .color_attachment_output = true }, .{}, .{ .color_attachment_output = true }, .{ .color_attachment_write = true });
            } else {
                // 应用这一帧登记的三维场景先画进各自的离屏图（二维绘制里当贴图采样）
                graphics.scene3d.renderAll(&f);
                const bg = palette.get(.background);
                f.beginRendering(gfx2d.Color.srgb(@intCast(bg >> 24), @intCast((bg >> 16) & 0xFF), @intCast((bg >> 8) & 0xFF), 1).premultiplied());
                try graphics.renderer.drawCanvas(dev, frames, &f, &canvas);
                current_images[f.image_index] = true;
                draws += 1;
            }
            if (repaint) graphics.bitmaps.sweep(frames);
            if (capture_path != null and frame_count == 20) frames.requestCapture();
            if (remote.wantsCapture()) frames.requestCapture();
            try frames.end(dev, sc, &f);
            // 组件要存的文件：字节直接记下；截图在正常画完之后把那棵子树画进主画布、离屏读回、编成 PNG（用主画布：路径缓存是它的）。
            // 主画布的图元被换掉了，下一轮重建重画。然后弹另存为，结果以 save_path 事件回来
            if (new_saves) {
                new_saves = false;
                for (u.core.saveRequests()) |req| {
                    const bytes: []const u8 = switch (req.content) {
                        .bytes => |b| b,
                        .capture => |cap| capture: {
                            const opts: ui.PaintOptions = .{ .palette = palette, .metrics = &metrics, .text = simple.backend(), .now = elapsed, .reduced_motion = true, .bitmaps = &graphics.bitmaps };
                            const shot_size = (try ui.paintSubtree(&u.core, last.?, cap, &canvas, opts)) orelse continue;
                            settle = 2;
                            const surface = palette.get(.surface);
                            const rgba = try graphics.renderer.capture(gpa, dev, frames, &canvas, sc.format, gfx2d.Color.srgb(@intCast(surface >> 24), @intCast((surface >> 16) & 0xFF), @intCast((surface >> 8) & 0xFF), 1));
                            defer gpa.free(rgba);
                            break :capture try png.encode(u.core.arena(), shot_size[0], shot_size[1], rgba, .{ .compression = .small });
                        },
                    };
                    const tag = try saves.add(bytes);
                    w.requestSavePath(tag, req.stem, req.extension) catch |err| {
                        std.log.warn("save dialog: {t}", .{err});
                        _ = saves.finish(tag, .failed) catch {};
                    };
                }
            }
            if (frames.takeCapture()) |shot| {
                var cap = shot;
                if (remote.burst != null and control != null) {
                    // agent 要的截图：像素交给它（截够了后台线程编 PNG）
                    remote.addFrame(control.?, cap.width, cap.height, cap.bgra, real);
                } else if (capture_path) |p| {
                    defer cap.deinit(gpa);
                    try cap.writeBmp(io, gpa, p);
                    std.debug.print("captured {d}x{d} to {s}: {d} nodes, {d} prims, validation errors {d}\n", .{ cap.width, cap.height, p, u.core.nodes.items.len, canvas.prims.items.len, graphics.previous_errors + dev.validationErrors() });
                    running = false;
                } else cap.deinit(gpa);
            }
            frame_count += 1;
            if (theme_changed_at) |t0| {
                std.log.info("theme change visible after {d:.2} ms", .{@as(f64, @floatFromInt(t0.untilNow(io, .awake).nanoseconds)) / 1e6});
                theme_changed_at = null;
            }
        } else {
            // 交换链暂不可用时短暂退避，重试时重新取视口和比例。
            platform.waitEvents(16 * std.time.ns_per_ms);
            settle = 2;
        }
        if (theme_watch) |*tw| tw.endFrame();
        // 界面时钟停着时动画不会播完，不为它空转
        if (!graphics.repeat_present and running and pending_events.len == 0 and settle == 0 and (!u.core.motion.animating or remote.clockPaused()) and u.core.focus_request == .none and capture_path == null and !remote.busy() and !(hold != null and frame_count <= 5)) {
            const after = @as(f64, @floatFromInt(start.untilNow(io, .awake).nanoseconds)) / 1e9;
            platform.waitEvents(waitDuration(after, remote.realWake(u.core.wake_at), seconds));
            settle = 2;
        }
    }
    std.log.info("ui builds {d}, paints {d}, gpu draws {d}", .{ builds, paints, draws });
    closeGraphics(&graphics, &ctx);
    std.debug.print("frames {d}, validation errors {d}\n", .{ frame_count, graphics.previous_errors });
}
