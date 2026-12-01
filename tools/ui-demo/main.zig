//! Z6 的手动验收：组件库（kit）的界面每帧重建 → 排版（ui.arrange）→ 画到画布（ui.paint）→ Vulkan 画出来；
//! 鼠标悬停、按下、点击、滚轮经 `ui.Interaction` 用上一帧的排版做命中测试。
//! `zig build run-ui-demo -- [--capture x.bmp] [--seconds N] [--theme tools/ui-demo/theme.jsonc]`。Esc 退出。
//! `--theme`：从 jsonc 读主题，文件保存后重新读、下一帧生效（热改）；写错了打印行列号，继续用原来的主题。
const std = @import("std");
const platform = @import("platform");
const gpu = @import("gpu").vulkan;
const text = @import("text");
const gfx2d = @import("gfx2d");
const ui = @import("ui");
const kit = @import("kit");

pub const std_options: std.Options = .{ .log_level = .info };

const Blend = enum { opaque_, masked, translucent };
const Material = struct {
    name: std.ArrayList(u8) = .empty,
    roughness: f32 = 0.5,
    metallic: bool = false,
    blend: Blend = .opaque_,
    pub const labels = .{ .name = "名称", .roughness = "粗糙度", .metallic = "金属", .blend = "混合" };
};
const Kind = enum { mesh, light, camera };
const Entity = struct { id: u32, name: []const u8, kind: Kind };

const App = struct {
    material: Material = .{},
    entities: []const Entity,
    sort: kit.data_table.Sort(Entity) = .{},
    saved: u32 = 0,
};

/// 演示浮层用的最小提示组件（正式的 Tooltip 在组件库里按 vue-tsx-pro 做）
const Tip = struct {
    pub const Part = enum {
        root,
        pub const component = "demo_tip";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{ .root = .{
        .layout = .{ .layer = .overlay, .placement = .bottom_start, .padding = .{ .x = .sm, .y = .xs } },
        .look = .{ .background = .inverse_surface, .foreground = .inverse_text, .radius = .{ .all = .sm }, .shadow = .md },
        .text = .{ .size = .sm },
        .motion = .{ .enter = .scale, .duration = .fast },
    } } };

    fn show(u: *kit.Ui, s: []const u8) void {
        const p: Props = .{};
        u.open(@This(), s, &p, u.recipeParts(@TypeOf(recipe), &recipe, .{})).close();
    }
};

var force_tip = false;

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
        _ = try watcher.add(std.fs.path.dirname(abs).?, .{});
        var tw: ThemeWatch = .{ .gpa = gpa, .io = io, .path = abs, .name = std.fs.path.basename(abs), .watcher = watcher };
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
        const loaded = kit.LoadedTheme.parse(tw.gpa, text_, .{}, &diag) catch |err| {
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

fn build(u: *kit.Ui, app: *App) void {
    const c = u.card(.{ .title = "岩石材质", .layout = .{ .margin = .{ .all = .lg }, .padding = .{ .all = .lg }, .width = .auto }, .look = .{ .shadow = .sm } });
    defer c.end();

    _ = u.textField("名称", &app.material.name, .{ .placeholder = "输入名称", .clearable = true });

    {
        const g = u.buttonGroup(.{ .variant = .outline, .tone = .neutral, .layout = .{ .gap = .sm } });
        defer g.end();
        const save = u.button("保存", .{ .variant = .solid, .tone = .accent });
        if (save.clicked) app.saved += 1;
        _ = u.button("另存为", .{});
        _ = u.button("导出", .{ .loading = true });
        // 悬停在“保存”上时在按钮组下方弹出提示（浮层：不占文档流、画在最上面）
        if (save.hovered or force_tip) Tip.show(u, "保存到材质库（Ctrl+S）");
    }
    {
        const p = u.provider(.{ .button = .{ .variant = .soft }, .text = .{ .tone = .muted } });
        defer p.end();
        _ = u.text(u.fmt("已保存 {d} 次；下面的按钮由 provider 统一成浅底", .{app.saved}), .{});
        const row = u.buttonGroup(.{ .layout = .{ .gap = .sm } });
        defer row.end();
        _ = u.button("删除", .{ .tone = .danger });
        _ = u.button("信息", .{ .tone = .info });
        _ = u.button("成功", .{ .tone = .success });
        _ = u.button("警告", .{ .tone = .warning });
    }
    if (u.collapsible("全部参数", .{ .default_open = true })) |s| {
        defer s.end();
        _ = u.propertyGrid("参数", &app.material, .{});
    }
    _ = u.dataTable(Entity, "实体", app.entities, .{
        .columns = .{ .id = .{ .title = "编号", .sortable = true }, .name = .{ .title = "名称", .sortable = true }, .kind = .{ .title = "类型" } },
        .sort = &app.sort,
        .viewport = 3 * 28,
    });
}

fn cursorOf(c: ui.Cursor) platform.Cursor {
    return switch (c) {
        .pointer => .pointer,
        .text => .text,
        .not_allowed => .not_allowed,
        .grab => .grab,
        .grabbing => .grabbing,
        else => .arrow,
    };
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    var seconds: ?f64 = null;
    var capture_path: ?[]const u8 = null;
    var theme_path: ?[]const u8 = null;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args, 0..) |arg, i| {
        if (std.mem.eql(u8, arg, "--theme") and i + 1 < args.len) theme_path = args[i + 1];
        if (std.mem.eql(u8, arg, "--capture") and i + 1 < args.len) capture_path = args[i + 1];
        if (std.mem.eql(u8, arg, "--tip")) force_tip = true;
        if (std.mem.eql(u8, arg, "--seconds") and i + 1 < args.len) seconds = try std.fmt.parseFloat(f64, args[i + 1]);
    }

    const w = try platform.Window.create(gpa, .{ .title = "zig-world ui", .logical_width = 900, .logical_height = 720, .background = .{ 249, 249, 251 } });
    defer w.destroy();
    var dev: gpu.Device = undefined;
    try dev.init(gpa, io, .{ .app_name = "ui-demo" });
    defer dev.deinit();
    var sc = try gpu.Swapchain.init(&dev, w.raw(), w.size(), .vsync);
    defer sc.deinit(&dev);
    var frames = try gpu.FrameLoop.init(&dev);
    defer frames.deinit(&dev);
    var renderer = try gfx2d.Renderer.init(&dev, .{ .color_format = sc.format });
    defer {
        dev.waitIdle();
        renderer.deinit(&dev);
    }

    // 字体：系统字体列表 → 界面回退链
    var fonts = try platform.systemFonts(gpa);
    defer fonts.deinit();
    var library: text.Library = .init(gpa, io);
    defer library.deinit();
    var chain = try library.addChain(gpa, &text.default_ui_chain, &fonts);
    defer chain.deinit(gpa);

    var canvas: gfx2d.Canvas = .init(gpa);
    defer canvas.deinit();
    var simple: ui.SimpleText = .init(gpa, &library, chain, &canvas);
    defer simple.deinit();

    const default_theme: kit.Theme = .{};
    var u: kit.Ui = .init(gpa, &default_theme, &kit.zh_cn);
    defer u.deinit();
    var theme_watch: ?ThemeWatch = if (theme_path) |p| try ThemeWatch.init(gpa, io, p) else null;
    defer if (theme_watch) |*tw| tw.deinit();
    if (theme_watch) |tw| if (tw.current) |c| u.setTheme(&c.components);
    // 主题文件改了之后的第一帧：量从发现变化到画出来的时间
    var theme_changed_at: ?@TypeOf(std.Io.Clock.awake.now(io)) = null;

    const entities = [_]Entity{
        .{ .id = 3, .name = "地面", .kind = .mesh },
        .{ .id = 1, .name = "太阳光", .kind = .light },
        .{ .id = 2, .name = "主相机", .kind = .camera },
        .{ .id = 4, .name = "岩石 01", .kind = .mesh },
        .{ .id = 5, .name = "补光", .kind = .light },
    };
    var app: App = .{ .entities = &entities };
    defer app.material.name.deinit(gpa);

    var interaction: ui.Interaction = .{};
    var pointer: ui.Interaction.Pointer = .{ .x = -1, .y = -1, .down = false, .was_down = false };
    var last: ?ui.Arranged = null;
    var typed: std.ArrayList(u8) = .empty;
    defer typed.deinit(gpa);
    var current_cursor: platform.Cursor = .arrow;
    // 系统设置里的“减少动画”：颜色过渡直接到位
    var reduced_motion = platform.systemSettings().reduce_motion;

    const start = std.Io.Clock.awake.now(io);
    var frame_count: u64 = 0;
    var running = true;
    while (running) {
        pointer.was_down = pointer.down;
        pointer.scroll = 0;
        typed.clearRetainingCapacity();
        var keys: ui.Interaction.Keys = .{};
        for (w.poll()) |e| switch (e) {
            .close_requested => running = false,
            .key => |k| if (k.pressed) switch (k.key) {
                .escape => running = false,
                .enter => keys.enter = true,
                .space => keys.space = true,
                .tab => keys.tab = if (k.modifiers.shift) -1 else 1,
                .arrow_left => keys.arrow[0] = -1,
                .arrow_right => keys.arrow[0] = 1,
                .arrow_up => keys.arrow[1] = -1,
                .arrow_down => keys.arrow[1] = 1,
                else => {},
            },
            .text => |s| try typed.appendSlice(gpa, s),
            .settings_changed => |s| reduced_motion = s.reduce_motion,
            .accessibility_requested => std.log.info("accessibility client connected, building the a11y tree every frame", .{}),
            // 读屏的操作当普通输入（设值的文字活到下一次 poll，这一帧里用完）
            .accessibility_action => |r| switch (r.action) {
                .click, .set_expanded => keys.activate = r.target,
                .focus => keys.focus = r.target,
                .set_value => |v| keys.assign = .{ .target = r.target, .text = v },
                .scroll_into_view => {},
            },
            .pointer_moved => |p| {
                pointer.x = p[0];
                pointer.y = p[1];
            },
            .pointer_left => {
                pointer.x = -1;
                pointer.y = -1;
            },
            .pointer_button => |b| if (b.button == .left) {
                pointer.down = b.pressed;
                pointer.x = b.x;
                pointer.y = b.y;
            },
            .scroll => |s| pointer.scroll -= switch (s) {
                .lines => |l| l[1],
                .pixels => |px| px[1] / 40,
            },
            else => {},
        };
        const now = std.Io.Clock.awake.now(io);
        const elapsed = @as(f64, @floatFromInt(start.durationTo(now).nanoseconds)) / 1e9;
        if (seconds) |s| if (elapsed >= s) {
            running = false;
        };

        if (theme_watch) |*tw| {
            const t0 = std.Io.Clock.awake.now(io);
            if (tw.poll()) {
                u.setTheme(&tw.current.?.components);
                theme_changed_at = t0;
                std.log.info("theme \"{s}\" reloaded, parse {d:.2} ms", .{ tw.current.?.name, @as(f64, @floatFromInt(t0.untilNow(io, .awake).nanoseconds)) / 1e6 });
            }
        }

        // 输入按上一帧的节点和排版算（这一帧开始时节点会清空，所以先算）
        keys.typed = typed.items;
        const input = interaction.next(&u.core, last, pointer, keys);
        u.beginFrame(input);
        build(&u, &app);
        u.endFrame();

        const size = w.size();
        const loaded: ?*kit.LoadedTheme = if (theme_watch) |tw| tw.current else null;
        var metrics: ui.Metrics = if (loaded) |l| l.metrics else .{};
        metrics.scale = w.scaleFactor();
        const palette: *const ui.Palette = if (loaded) |l| &l.palette else &ui.light_palette;
        const arranged = try ui.arrange(&u.core, .{ .width = @floatFromInt(size.width), .height = @floatFromInt(size.height) }, &metrics, simple.backend());
        last = arranged;
        // 有读屏等客户端在要时每帧建无障碍树交给窗口（窗口和上一棵比较、发 UIA 事件）
        if (w.accessibilityActive()) {
            const tree = try ui.a11y.Tree.create(gpa);
            ui.a11y.build(tree, &u.core, &arranged, .{ @floatFromInt(size.width), @floatFromInt(size.height) }, interaction.focused) catch |err| {
                tree.release();
                return err;
            };
            w.setAccessibilityTree(tree);
        }

        // 光标跟着悬停的节点
        var want: platform.Cursor = .arrow;
        for (u.core.nodes.items) |n| if (n.id == input.hovered and n.id != 0) {
            want = cursorOf(n.props.input.cursor);
        };
        if (want != current_cursor) {
            w.setCursor(want);
            current_cursor = want;
        }

        canvas.begin(size.width, size.height);
        try ui.paint(&u.core, arranged, &canvas, .{ .palette = palette, .metrics = &metrics, .text = simple.backend(), .now = elapsed, .reduced_motion = reduced_motion });
        if (try frames.begin(&dev, &sc, size)) |begun| {
            var f = begun;
            f.beginRendering(gfx2d.Color.hex("#F9F9FB").premultiplied());
            try renderer.drawCanvas(&dev, &frames, &f, &canvas);
            if (capture_path != null and frame_count == 20) frames.requestCapture();
            try frames.end(&dev, &sc, &f);
            if (frames.takeCapture()) |shot| {
                var cap = shot;
                defer cap.deinit(gpa);
                try cap.writeBmp(io, gpa, capture_path.?);
                std.debug.print("captured {d}x{d} to {s}: {d} nodes, {d} prims, validation errors {d}\n", .{ cap.width, cap.height, capture_path.?, u.core.nodes.items.len, canvas.prims.items.len, dev.validationErrors() });
                running = false;
            }
            frame_count += 1;
            if (theme_changed_at) |t0| {
                std.log.info("theme change visible after {d:.2} ms", .{@as(f64, @floatFromInt(t0.untilNow(io, .awake).nanoseconds)) / 1e6});
                theme_changed_at = null;
            }
        } else platform.waitEvents(16 * std.time.ns_per_ms);
        if (theme_watch) |*tw| tw.endFrame();
    }
    std.debug.print("frames {d}, validation errors {d}\n", .{ frame_count, dev.validationErrors() });
}
