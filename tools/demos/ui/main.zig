//! 桌面文档站：组件库（kit）按输入和定时任务构建界面并排版，绘制动画复用排版，静止页面复用已画好的内容。
//! 鼠标悬停、按下、点击、滚轮经 `ui.Interaction` 用上一帧的排版做命中测试。
//! `zig build run-ui-demo -- [--capture x.bmp] [--seconds N] [--theme tools/demos/ui/theme.jsonc] [--page icons] [--dark | --light]`。Esc 退出。
//! 不写 `--dark` / `--light` 时主题跟随系统（默认应用模式），顶栏的主题切换可以改。
//! `--theme`：从 jsonc 读主题，文件保存后重新读、下一帧生效（热改）；写错了打印行列号，继续用原来的主题。
//! `-Dhot=true`：界面代码（panel.zig）编成 DLL，后台 `zig build hot-ui-demo --watch -fincremental`，改了源码自动换库、状态保留；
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
const build_options = @import("build_options");
const panel = @import("panel");

pub const std_options: std.Options = .{ .log_level = .info };

/// 热重载的横幅（编译失败、要重启、第一次在编）：画在最上层、视口中间，宿主自己画（不在插件里）
const Banner = struct {
    pub const Part = enum {
        root,
        pub const component = "demo_banner";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{ .root = .{
        .layout = .{ .layer = .top, .placement = .center, .padding = .{ .x = .lg, .y = .md }, .max_width = .xl },
        .look = .{ .background = .danger_soft, .foreground = .danger_text, .border = .{ .width = .xxs, .color = .danger_border }, .radius = .{ .all = .md }, .shadow = .lg },
        .text = .{ .size = .sm },
    } } };

    fn show(u: *kit.Gui, s: []const u8) void {
        const p: Props = .{};
        u.open(@This(), s, &p, u.recipeParts(@TypeOf(recipe), &recipe, .{})).close();
    }
};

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

/// 快捷键的键：字母、数字换成大写 ASCII（按物理位置，和键盘布局无关），空格是 ' '（Ctrl+空格：代码编辑器的补全）
fn hotkeyChar(k: platform.Key) ?u8 {
    if (k == .space) return ' ';
    const i = @backingInt(k);
    if (i >= @backingInt(platform.Key.a) and i <= @backingInt(platform.Key.z)) return 'A' + @as(u8, i - @backingInt(platform.Key.a));
    if (i >= @backingInt(platform.Key.digit0) and i <= @backingInt(platform.Key.digit9)) return '0' + @as(u8, i - @backingInt(platform.Key.digit0));
    return null;
}

/// 不带修饰也算快捷键的键：F1～F24、Delete、Insert（编辑器命令的 F5、删除）
fn namedHotkey(k: platform.Key) ?u8 {
    const i = @backingInt(k);
    if (i >= @backingInt(platform.Key.f1) and i <= @backingInt(platform.Key.f24)) return 0x80 + @as(u8, i - @backingInt(platform.Key.f1));
    return switch (k) {
        .delete => ui.Hotkey.delete,
        .insert => ui.Hotkey.insert,
        else => null,
    };
}

fn cursorOf(c: ui.Cursor) platform.Cursor {
    return switch (c) {
        .pointer => .pointer,
        .text => .text,
        .not_allowed => .not_allowed,
        .grab => .grab,
        .grabbing => .grabbing,
        .resize_x => .resize_horizontal,
        .resize_y => .resize_vertical,
        .resize_nwse => .resize_nwse,
        .resize_nesw => .resize_nesw,
        .copy => .copy,
        .busy => .progress,
        .crosshair => .crosshair,
        .help => .help,
        .move => .move,
        .unset, .default => .arrow,
    };
}

/// 输入法确定的文字与普通键入共用编辑通道；选词期间的按键留给输入法。正在组的字记着，每帧交给 Keys.preedit（焦点所在的文字画在光标处）。
const ImeInput = struct {
    active: bool = false,
    preedit: std.ArrayList(u8) = .empty,

    fn deinit(s: *ImeInput, gpa: std.mem.Allocator) void {
        s.preedit.deinit(gpa);
    }

    fn consume(s: *ImeInput, e: platform.Event, typed_bytes: *std.ArrayList(u8), gpa: std.mem.Allocator) !bool {
        switch (e) {
            .ime => |ime| {
                switch (ime) {
                    .start => s.active = true,
                    .preedit => |p| {
                        s.active = true;
                        s.preedit.clearRetainingCapacity();
                        try s.preedit.appendSlice(gpa, p.text);
                    },
                    .commit => |committed| {
                        s.preedit.clearRetainingCapacity();
                        try typed_bytes.appendSlice(gpa, committed);
                    },
                    .end => {
                        s.active = false;
                        s.preedit.clearRetainingCapacity();
                    },
                }
                return true;
            },
            .key => |k| return !k.key.isModifier() and (s.active or k.vk == 0xE5), // VK_PROCESSKEY
            .focused => |focused| if (!focused) {
                s.active = false;
                s.preedit.clearRetainingCapacity();
            },
            else => {},
        }
        return false;
    }
};

test "文档宿主：组字的回车不提交控件，确定文字只交一次，取消和失焦清掉组字状态" {
    const gpa = std.testing.allocator;
    var typed_bytes: std.ArrayList(u8) = .empty;
    defer typed_bytes.deinit(gpa);
    var ime: ImeInput = .{};
    defer ime.deinit(gpa);
    const enter: platform.Event = .{ .key = .{ .key = .enter, .pressed = true, .repeat = false, .modifiers = .{} } };
    _ = try ime.consume(.{ .ime = .start }, &typed_bytes, gpa);
    _ = try ime.consume(.{ .ime = .{ .preedit = .{ .text = "zhong", .cursor = 5 } } }, &typed_bytes, gpa);
    try std.testing.expectEqualStrings("zhong", ime.preedit.items);
    try std.testing.expect(try ime.consume(enter, &typed_bytes, gpa));
    try std.testing.expectEqual(0, typed_bytes.items.len);
    _ = try ime.consume(.{ .ime = .{ .commit = "中" } }, &typed_bytes, gpa);
    try std.testing.expectEqual(0, ime.preedit.items.len);
    _ = try ime.consume(.{ .ime = .end }, &typed_bytes, gpa);
    try std.testing.expect(!(try ime.consume(enter, &typed_bytes, gpa)));
    _ = try ime.consume(.{ .ime = .start }, &typed_bytes, gpa);
    _ = try ime.consume(.{ .ime = .end }, &typed_bytes, gpa);
    try std.testing.expectEqualStrings("中", typed_bytes.items);
    _ = try ime.consume(.{ .ime = .start }, &typed_bytes, gpa);
    _ = try ime.consume(.{ .focused = false }, &typed_bytes, gpa);
    try std.testing.expect(!ime.active);
}

/// 普通连续输入一起交付；光标操作必须在前面的文字之后处理。改变焦点、使用上一帧几何或单独使用剪贴板的操作各占一批。
fn takeInputBatch(remaining: *[]const platform.Event) []const platform.Event {
    const all = remaining.*;
    var text_seen = false;
    var edit_seen = false;
    for (all, 0..) |event, i| {
        const Order = enum { other, text, edit, separate };
        const order: Order = switch (event) {
            .text => .text,
            .ime => |ime| if (ime == .commit) .text else .other,
            .pointer_button => |b| if (b.button == .left) .separate else .other,
            .accessibility_action => .separate,
            .key => |k| if (!k.pressed) .other else switch (k.key) {
                .tab, .enter, .escape, .f2, .home, .end, .arrow_up, .arrow_down => .separate,
                .v, .z, .y => if (k.modifiers.ctrl) .separate else .other,
                .a, .c, .x => if (k.modifiers.ctrl) .edit else .other,
                .arrow_left, .arrow_right, .delete, .backspace => .edit,
                else => .other,
            },
            else => .other,
        };
        if ((order == .separate and edit_seen) or ((order == .separate or order == .edit) and text_seen)) {
            remaining.* = all[i..];
            return all[0..i];
        }
        if (order == .separate) {
            remaining.* = all[i + 1 ..];
            return all[0 .. i + 1];
        }
        edit_seen = edit_seen or order == .edit;
        text_seen = text_seen or order == .text;
    }
    remaining.* = &.{};
    return all;
}

test "一次轮询里的快速按下、松开与后续移动分别在原坐标交付" {
    var pending: []const platform.Event = &.{
        .{ .pointer_moved = .{ 2, 4 } },
        .{ .pointer_button = .{ .button = .left, .pressed = true, .x = 2, .y = 4 } },
        .{ .pointer_button = .{ .button = .left, .pressed = false, .x = 3, .y = 5 } },
        .{ .pointer_moved = .{ 7, 8 } },
    };
    const down = takeInputBatch(&pending);
    try std.testing.expectEqual(2, down.len);
    try std.testing.expect(down[1].pointer_button.pressed);
    const up = takeInputBatch(&pending);
    try std.testing.expectEqual(1, up.len);
    try std.testing.expect(!up[0].pointer_button.pressed);
    try std.testing.expectEqual(3, up[0].pointer_button.x);
    try std.testing.expectEqual(7, takeInputBatch(&pending)[0].pointer_moved[0]);
    try std.testing.expectEqual(0, pending.len);
}

test "同批文字、删除、撤销与再次输入按原顺序送到编辑器" {
    var pending: []const platform.Event = &.{
        .{ .text = "A" },
        .{ .text = "中" },
        .{ .key = .{ .key = .backspace, .pressed = true, .repeat = false, .modifiers = .{} } },
        .{ .key = .{ .key = .z, .pressed = true, .repeat = false, .modifiers = .{ .ctrl = true } } },
        .{ .text = "B" },
    };
    try std.testing.expectEqual(2, takeInputBatch(&pending).len);
    try std.testing.expectEqual(platform.Key.backspace, takeInputBatch(&pending)[0].key.key);
    try std.testing.expectEqual(platform.Key.z, takeInputBatch(&pending)[0].key.key);
    try std.testing.expectEqualStrings("B", takeInputBatch(&pending)[0].text);
}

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

/// 文档窗口独占的 GPU 对象。最小化后可整体归还，并用保留的组件状态和画布路径重建。
const DesktopGraphics = struct {
    dev: gpu.Device = undefined,
    sc: gpu.Swapchain = undefined,
    frames: gpu.FrameLoop = undefined,
    renderer: gfx2d.Renderer = undefined,
    bitmaps: gfx2d.BitmapCache = undefined,
    active: bool = false,
    repeat_present: bool = false,
    previous_errors: u32 = 0,

    fn open(self: *DesktopGraphics, gpa: std.mem.Allocator, io: std.Io, w: *platform.Window) !void {
        try self.dev.init(gpa, io, .{ .app_name = "ui-demo" });
        errdefer self.dev.deinit();
        self.sc = try gpu.Swapchain.init(&self.dev, w.raw(), w.size(), .vsync);
        errdefer self.sc.deinit(&self.dev);
        self.frames = try gpu.FrameLoop.init(&self.dev);
        errdefer self.frames.deinit(&self.dev);
        self.renderer = try gfx2d.Renderer.init(&self.dev, .{ .color_format = self.sc.format });
        self.bitmaps = .init(gpa, &self.dev);
        // 静止页复用画布，切页后的过期贴图在下一次绘制按 GPU 时间线回收。
        self.bitmaps.idle_frames = 1;
        self.repeat_present = std.mem.eql(u8, self.dev.caps.deviceName(), "AMD Radeon RX 9070 GRE") and std.mem.eql(u8, self.dev.caps.driverInfo(), "26.11.2 (LLPC)");
        self.active = true;
    }

    fn close(self: *DesktopGraphics) void {
        if (!self.active) return;
        self.dev.waitIdle();
        self.bitmaps.deinit();
        self.renderer.deinit(&self.dev);
        self.frames.deinit(&self.dev);
        self.sc.deinit(&self.dev);
        self.dev.deinit();
        self.previous_errors += self.dev.validationErrors();
        self.active = false;
    }
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    var seconds: ?f64 = null;
    var capture_path: ?[]const u8 = null;
    var theme_path: ?[]const u8 = null;
    var force_tip = false;
    var borderless = false;
    var resizable = true;
    var page: panel.Page = .material;
    // 主题：默认跟随系统（Windows 的默认应用模式），`--dark` / `--light` 固定；顶栏的主题切换会改它。给了主题文件时按文件
    var theme_choice: kit.ThemeChoice = .system;
    // `--hold x,y`：第 5 帧起在这个位置（逻辑像素）按住主按钮（截图看按下的样子、波纹）
    var hold: ?[2]f32 = null;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args, 0..) |arg, i| {
        if (std.mem.eql(u8, arg, "--theme") and i + 1 < args.len) theme_path = args[i + 1];
        if (std.mem.eql(u8, arg, "--capture") and i + 1 < args.len) capture_path = args[i + 1];
        if (std.mem.eql(u8, arg, "--borderless")) borderless = true;
        if (std.mem.eql(u8, arg, "--fixed-size")) resizable = false;
        if (std.mem.eql(u8, arg, "--tip")) force_tip = true;
        if (std.mem.eql(u8, arg, "--dark")) theme_choice = .dark;
        if (std.mem.eql(u8, arg, "--light")) theme_choice = .light;
        if (std.mem.eql(u8, arg, "--hold") and i + 1 < args.len) {
            var it = std.mem.splitScalar(u8, args[i + 1], ',');
            hold = .{ try std.fmt.parseFloat(f32, it.next() orelse return error.BadHold), try std.fmt.parseFloat(f32, it.next() orelse return error.BadHold) };
        }
        if (std.mem.eql(u8, arg, "--page") and i + 1 < args.len) page = std.meta.stringToEnum(panel.Page, args[i + 1]) orelse return error.UnknownPage;
        if (std.mem.eql(u8, arg, "--seconds") and i + 1 < args.len) seconds = try std.fmt.parseFloat(f64, args[i + 1]);
    }

    var prefers_dark = platform.systemSettings().prefers_dark;
    var scheme = theme_choice.scheme(prefers_dark);
    var scheme_palette = scheme.palette();
    const bg0 = scheme_palette.get(.background);
    const w = try platform.Window.create(gpa, .{ .title = "zig-world ui", .decorations = !borderless, .resizable = resizable, .logical_width = 900, .logical_height = 720, .background = .{ @intCast(bg0 >> 24), @intCast((bg0 >> 16) & 0xFF), @intCast((bg0 >> 8) & 0xFF) } });
    defer w.destroy();
    var graphics: DesktopGraphics = .{};
    try graphics.open(gpa, io, w);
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

    var ctx: panel.Ctx = .{ .ui = &u, .force_tip = force_tip, .page = page, .resizable = resizable, .theme = &theme_choice };
    var max_button: ?platform.PhysicalRect = null;
    var native_max_press = false;
    // 不开热重载：界面代码编在程序里，状态在这里；开了：状态归热重载会话（换库时按字段名搬）
    var app: panel.App = .{};
    defer if (!build_options.hot) panel.deinit(&app, &ctx);
    var reloader: ?hot.Reloader(panel.Ctx) = if (build_options.hot) try .start(gpa, io, &.{ build_options.zig_exe, "build", "hot-ui-demo", "--watch", "-fincremental", "--color", "off" }, ".zig-cache/hot") else null;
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
        if (pending_events.len == 0) pending_events = w.poll();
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
                    // 有打开的浮层时关浮层，没有时退出演示
                    .escape => if (u.core.escapeWanted()) {
                        keys.escape = true;
                    } else {
                        running = false;
                    },
                    .enter => {
                        keys.enter = true;
                        keys.ctrl = k.modifiers.ctrl;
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
                    // 撤销 Ctrl+Z，重做 Ctrl+Y / Ctrl+Shift+Z（同 Windows 的输入框）
                    .z => if (k.modifiers.ctrl) try edits.append(gpa, .{ .key = if (k.modifiers.shift) .redo else .undo }),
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
        const elapsed = @as(f64, @floatFromInt(start.durationTo(now).nanoseconds)) / 1e9;
        if (!running or elapsed >= (seconds orelse std.math.inf(f64))) break;
        const minimized = w.status().minimized;
        if (minimized) {
            // 短暂切换直接复用，超过一秒后释放设备和呈现线程。恢复时显存内容由当前页面重录。
            const since = minimized_since orelse elapsed;
            minimized_since = since;
            const release_at = since + 1;
            if (elapsed >= release_at) graphics.close();
            settle = 2;
            if (events.len == 0 and !file_queue.ready()) {
                platform.waitEvents(waitDuration(elapsed, if (graphics.active) release_at else null, seconds));
                continue;
            }
        } else {
            minimized_since = null;
            if (!graphics.active) {
                try graphics.open(gpa, io, w);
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
        const size = last_size;
        const loaded: ?*kit.LoadedTheme = if (theme_watch) |tw| tw.current else null;
        var metrics: ui.Metrics = if (loaded) |l| l.metrics else scheme.metrics();
        metrics.scale = w.scaleFactor();
        const palette: *const ui.Palette = if (loaded) |l| &l.palette else &scheme_palette;
        if (u.core.wake_at) |at| if (elapsed >= at) {
            settle = 2;
        };
        const rebuild = settle > 0 or u.core.focus_request != .none or reloader != null or capture_path != null;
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
            if (reloader) |*r| {
                if (r.poll(&ctx)) {
                    const ms = @as(f64, @floatFromInt(r.last_swap_ns)) / 1e6;
                    std.log.info("plugin reloaded ({d} swaps, swap {d:.1} ms, state: {d} added / {d} dropped / {d} reset) at unix ms {d}", .{ r.host.reloads, ms, r.host.report.added, r.host.report.dropped, r.host.report.reset, std.Io.Clock.real.now(io).toMilliseconds() });
                }
                r.update(&ctx);
                if (r.host.current == null and r.banner.items.len == 0) Banner.show(&u, "正在编译界面插件……");
                if (r.banner.items.len > 0) Banner.show(&u, r.banner.items);
            } else panel.update(&app, &ctx);
            u.endFrame();
            const arranged = try ui.arrange(&u.core, .{ .width = @floatFromInt(size.width), .height = @floatFromInt(size.height) }, &metrics, simple.backend());
            last = arranged;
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
                const bg = palette.get(.background);
                f.beginRendering(gfx2d.Color.srgb(@intCast(bg >> 24), @intCast((bg >> 16) & 0xFF), @intCast((bg >> 8) & 0xFF), 1).premultiplied());
                try graphics.renderer.drawCanvas(dev, frames, &f, &canvas);
                current_images[f.image_index] = true;
                draws += 1;
            }
            if (repaint) graphics.bitmaps.sweep(frames);
            if (capture_path != null and frame_count == 20) frames.requestCapture();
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
                            break :capture try png.encode(u.core.arena(), shot_size[0], shot_size[1], rgba);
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
                defer cap.deinit(gpa);
                try cap.writeBmp(io, gpa, capture_path.?);
                std.debug.print("captured {d}x{d} to {s}: {d} nodes, {d} prims, validation errors {d}\n", .{ cap.width, cap.height, capture_path.?, u.core.nodes.items.len, canvas.prims.items.len, graphics.previous_errors + dev.validationErrors() });
                running = false;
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
        if (!graphics.repeat_present and running and pending_events.len == 0 and settle == 0 and !u.core.motion.animating and u.core.focus_request == .none and capture_path == null and !(hold != null and frame_count <= 5)) {
            const after = @as(f64, @floatFromInt(start.untilNow(io, .awake).nanoseconds)) / 1e9;
            platform.waitEvents(waitDuration(after, u.core.wake_at, seconds));
            settle = 2;
        }
    }
    std.log.info("ui builds {d}, paints {d}, gpu draws {d}", .{ builds, paints, draws });
    graphics.close();
    std.debug.print("frames {d}, validation errors {d}\n", .{ frame_count, graphics.previous_errors });
}
