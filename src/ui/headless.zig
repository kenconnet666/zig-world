//! 无头测试工具：不开窗口、不用显卡，按帧跑“交互 → 构建 → 排版”，模拟指针和键盘，按组件 / 部件 / 文字 / 角色查节点。
//! 组件和应用的测试用它点按钮、打字、按 Tab，然后断言节点的属性、状态和位置。
//!
//! ```zig
//! var h = ui.Harness(kit.Gui, *App).init(&u, &app, build, .{});
//! try h.frame();
//! try h.click(.{ .component = "button", .text = "保存" });
//! try std.testing.expectEqual(1, app.saved);
//! ```
//! 文字用 `FixedText` 量（定宽，不加载字体），所以位置和尺寸是确定的。
const std = @import("std");
const node_tree = @import("node_tree.zig");
const arrange_mod = @import("frame/arrange.zig");
const interact = @import("frame/interact.zig");
const paint_mod = @import("frame/paint.zig");
const values = @import("style/values.zig");
const t = @import("style/tokens.zig");
const lt = @import("layout/root.zig").types;
const gfx2d = @import("gfx2d/root.zig");

const Core = node_tree.Core;
const Node = node_tree.Node;
const Box = arrange_mod.Box;
const Interaction = interact.Interaction;

/// 这个后端量宽是不是逐码点累加（只有定宽的假文字是）：是就逐字素加，否则（整形，有字距和连字）量完整的前缀
pub fn hasIndependentAdvances(backend: arrange_mod.TextBackend) bool {
    return backend.width_fn == FixedText.width;
}

/// 定宽的假文字：ASCII 0.5em 宽、其他码点（中日韩等）1em 宽，行高按样式（没写是 1.25）；按宽度贪心折行（逐码点断）。
/// 测试和基准用：不加载字体，排版结果确定
pub const FixedText = struct {
    fn advanceEm(cp: u21) f32 {
        return if (cp < 0x80) 0.5 else 1;
    }

    pub fn measure(_: *anyopaque, s: []const u8, style: arrange_mod.TextStyle, max_width: ?f32) lt.Size(f32) {
        const font_px = style.size;
        var lines: f32 = 1;
        var line_w: f32 = 0;
        var widest: f32 = 0;
        var it = std.unicode.Utf8Iterator{ .bytes = s, .i = 0 };
        while (it.nextCodepoint()) |cp| {
            if (cp == '\n') {
                widest = @max(widest, line_w);
                line_w = 0;
                lines += 1;
                continue;
            }
            const adv = (advanceEm(cp) + style.letter_spacing) * font_px;
            if (max_width) |mw| if (line_w > 0 and line_w + adv > mw) {
                widest = @max(widest, line_w);
                line_w = 0;
                lines += 1;
            };
            line_w += adv;
        }
        widest = @max(widest, line_w);
        if (style.max_lines > 0) lines = @min(lines, @as(f32, @floatFromInt(style.max_lines)));
        return .{ .width = widest, .height = lines * font_px * style.line_height };
    }

    pub fn width(_: *anyopaque, s: []const u8, style: arrange_mod.TextStyle) f32 {
        var w: f32 = 0;
        var it = std.unicode.Utf8Iterator{ .bytes = s, .i = 0 };
        while (it.nextCodepoint()) |cp| w += (advanceEm(cp) + style.letter_spacing) * style.size;
        return w;
    }

    /// 上伸 0.8em、下伸 0.2em（同 Ahem）
    pub fn metrics(_: *anyopaque, style: arrange_mod.TextStyle) arrange_mod.LineMetrics {
        return .{ .ascent = 0.8 * style.size, .descent = 0.2 * style.size };
    }

    pub fn draw(_: *anyopaque, _: *gfx2d.Canvas, _: []const u8, _: Box, _: arrange_mod.TextStyle, _: gfx2d.Color) void {}

    pub var dummy: u8 = 0;
    pub const backend: arrange_mod.TextBackend = .{ .ctx = &dummy, .measure_fn = measure, .width_fn = width, .metrics_fn = metrics, .draw_fn = draw };
};

/// 查节点的条件：没写的不限。多个节点满足时取先序里的第 `nth` 个
pub const Query = struct {
    component: ?[]const u8 = null,
    part: ?[]const u8 = null,
    /// 节点自己的文字（组件根是打开时给的标签，文字部件是显示的文字），完全相等
    text: ?[]const u8 = null,
    role: ?t.Role = null,
    nth: usize = 0,

    pub fn matches(q: Query, n: *const Node) bool {
        if (q.component) |c| if (!std.mem.eql(u8, n.component, c)) return false;
        if (q.part) |p| if (!std.mem.eql(u8, n.part, p)) return false;
        if (q.text) |s| if (!std.mem.eql(u8, n.text, s)) return false;
        if (q.role) |r| if (n.props.a11y.role != r) return false;
        return true;
    }

    pub fn format(q: Query, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{s}.{s}「{s}」", .{ q.component orelse "*", q.part orelse "*", q.text orelse "*" });
        if (q.role) |r| try w.print(" role={t}", .{r});
        if (q.nth != 0) try w.print(" #{d}", .{q.nth});
    }
};

/// 查到的节点（这一帧有效：下一帧节点表会重建）
pub const Found = struct {
    index: u32,
    node: *const Node,
    /// 屏幕矩形（物理像素）
    box: Box,

    pub fn id(f: Found) u64 {
        return f.node.id;
    }

    pub fn center(f: Found) [2]f32 {
        return .{ f.box.x + f.box.w / 2, f.box.y + f.box.h / 2 };
    }
};

pub const Key = enum { tab, shift_tab, enter, ctrl_enter, f2, f8, space, left, right, alt_left, alt_right, alt_up, alt_down, up, down, escape, backspace, delete, home, end, select_all, copy, page_up, page_down, context_menu, insert };

pub const Options = struct {
    /// 视口（物理像素）
    width: f32 = 800,
    height: f32 = 600,
    metrics: values.Metrics = .{},
    reduced_motion: bool = false,
    text: arrange_mod.TextBackend = FixedText.backend,
    /// 每帧也画一遍：进场、颜色过渡这些动画按画到的时刻走（同真的窗口每帧都画），只在最后画一次就看不到动画走过的样子。
    /// 离屏截图（zw shot）用；一般的测试不画
    paint: ?struct { canvas: *gfx2d.Canvas, palette: *const values.Palette } = null,
};

/// `U` 是 `Core`，或者有 `core: Core` 字段和 beginFrame / endFrame 的界面类型（如 `kit.Gui`）；
/// `build` 每帧调一次，在里面写界面（不用自己 beginFrame / endFrame）
pub fn Harness(comptime U: type, comptime Ctx: type) type {
    return struct {
        u: *U,
        ctx: Ctx,
        build: *const fn (*U, Ctx) void,
        options: Options,
        interaction: Interaction = .{},
        pointer: Interaction.Pointer = .{ .x = -1, .y = -1, .down = false, .was_down = false },
        /// 上一帧的排版（命中测试用）；帧 arena 里，下一帧开始前有效
        arranged: ?arrange_mod.Arranged = null,
        /// 跑过的帧数
        frames: u64 = 0,
        /// 最近一帧的输入（看这一帧有没有点击、谁有焦点）
        input: node_tree.Input = .{},
        /// 模拟的时钟（秒）：不自己走，`advance` 拨动；每帧作为 `Input.time` 交给界面
        time: f64 = 0,
        /// 模拟的窗口是不是活动窗口（切到后台时设 false）：每帧作为 `Input.window_active` 交给界面
        window_active: bool = true,
        /// 模拟的本地日期（1970-01-01 起的天数）：每帧作为 `Input.today` 交给界面；不写是 null（组件要调用方给日期）
        today: ?i32 = null,

        const Self = @This();

        pub fn init(u: *U, ctx: Ctx, build: *const fn (*U, Ctx) void, options: Options) Self {
            return .{ .u = u, .ctx = ctx, .build = build, .options = options };
        }

        pub fn core(h: *Self) *Core {
            return if (U == Core) h.u else &h.u.core;
        }

        /// 跑一帧（键盘输入只在这一帧有效）
        pub fn frameWith(h: *Self, keys_in: Interaction.Keys) !void {
            var keys = keys_in;
            keys.window_active = h.window_active;
            keys.today = h.today;
            h.input = h.interaction.next(h.core(), h.arranged, h.pointer, keys, h.time);
            h.pointer.was_down = h.pointer.down;
            h.pointer.scroll = 0;
            h.pointer.context = false;
            h.pointer.middle = false;
            h.pointer.scroll_x = 0;
            h.pointer.pinch = null;
            h.core().reduced_motion = h.options.reduced_motion;
            h.u.beginFrame(h.input);
            h.build(h.u, h.ctx);
            h.u.endFrame();
            h.arranged = try arrange_mod.arrange(h.core(), .{ .width = h.options.width, .height = h.options.height }, &h.options.metrics, h.options.text);
            if (h.options.paint) |p| {
                p.canvas.begin(@intFromFloat(h.options.width), @intFromFloat(h.options.height));
                try paint_mod.paint(h.core(), h.arranged.?, p.canvas, .{ .palette = p.palette, .metrics = &h.options.metrics, .text = h.options.text, .now = h.time, .reduced_motion = h.options.reduced_motion });
            }
            h.frames += 1;
        }

        pub fn frame(h: *Self) !void {
            return h.frameWith(.{});
        }

        /// 时钟拨过 seconds 秒，跑一帧（测延迟显示、计时）
        pub fn advance(h: *Self, seconds: f64) !void {
            h.time += seconds;
            try h.frame();
        }

        /// 像真的窗口一样按 60 帧每秒跑满 seconds 秒（延迟显示之后的进场动画也走完）
        pub fn run(h: *Self, seconds: f64) !void {
            const dt = 1.0 / 60.0;
            var left = seconds;
            while (left > 1e-9) : (left -= dt) try h.advance(@min(dt, left));
        }

        /// 指针移到节点中心并按住，跑一帧（看按下的样子、光标；接着 `release` 松开）
        pub fn pressAt(h: *Self, q: Query) !void {
            const f = try h.get(q);
            h.pointer.x, h.pointer.y = f.center();
            h.pointer.down = true;
            try h.frame();
        }

        pub fn release(h: *Self) !void {
            h.pointer.down = false;
            try h.frame();
        }

        /// 查节点；没有返回 null（还没跑过帧也是 null）
        pub fn find(h: *Self, q: Query) ?Found {
            const a = h.arranged orelse return null;
            var k: usize = 0;
            for (h.core().nodes.items, 0..) |*n, i| if (q.matches(n)) {
                if (k == q.nth) return .{ .index = @intCast(i), .node = n, .box = a.boxes[i] };
                k += 1;
            };
            return null;
        }

        /// 查节点；没有就报错（测试里直接 try）并打印条件
        pub fn get(h: *Self, q: Query) error{NodeNotFound}!Found {
            return h.find(q) orelse {
                std.log.err("没找到节点 {f}", .{q});
                return error.NodeNotFound;
            };
        }

        /// 全部符合条件的节点（先序，不看 nth）；在帧 arena 里，下一帧开始前有效
        pub fn all(h: *Self, q: Query) ![]Found {
            const a = h.arranged orelse return &.{};
            var out: std.ArrayList(Found) = .empty;
            for (h.core().nodes.items, 0..) |*n, i| if (q.matches(n)) {
                try out.append(h.core().arena(), .{ .index = @intCast(i), .node = n, .box = a.boxes[i] });
            };
            return out.items;
        }

        pub fn count(h: *Self, q: Query) usize {
            var k: usize = 0;
            for (h.core().nodes.items) |*n| if (q.matches(n)) {
                k += 1;
            };
            return k;
        }

        /// 现在有焦点的节点
        pub fn focused(h: *Self) ?Found {
            const id = h.interaction.focused;
            if (id == 0) return null;
            const a = h.arranged orelse return null;
            for (h.core().nodes.items, 0..) |*n, i| if (n.id == id) return .{ .index = @intCast(i), .node = n, .box = a.boxes[i] };
            return null;
        }

        /// 指针移到节点中心，跑一帧（悬停）
        pub fn hover(h: *Self, q: Query) !void {
            const f = try h.get(q);
            h.pointer.x, h.pointer.y = f.center();
            try h.frame();
        }

        /// 在节点中心按下、松开：两帧，松开那一帧的构建里 `clicked` 为真
        pub fn click(h: *Self, q: Query) !void {
            const f = try h.get(q);
            h.pointer.x, h.pointer.y = f.center();
            h.pointer.down = true;
            try h.frame();
            h.pointer.down = false;
            try h.frame();
        }

        /// 在同一位置连续按下、松开两次；第一击改变排版时，第二击仍落在原坐标。
        pub fn doubleClick(h: *Self, q: Query) !void {
            try h.click(q);
            h.pointer.down = true;
            try h.frame();
            try h.release();
        }

        /// 在节点中心点右键（松开时弹右键菜单）：一帧
        pub fn rightClick(h: *Self, q: Query) !void {
            const f = try h.get(q);
            h.pointer.x, h.pointer.y = f.center();
            h.pointer.context = true;
            try h.frame();
        }

        /// 在节点上点中键（松开时触发，同浏览器的 auxclick）
        pub fn middleClick(h: *Self, q: Query) !void {
            const f = try h.get(q);
            h.pointer.x, h.pointer.y = f.center();
            h.pointer.middle = true;
            try h.frame();
        }

        /// 在节点上滚动滚轮（正数往下，单位是格）
        pub fn scroll(h: *Self, q: Query, notches: f32) !void {
            const f = try h.get(q);
            h.pointer.x, h.pointer.y = f.center();
            h.pointer.scroll = notches;
            try h.frame();
        }

        /// 打字：文字一帧送给焦点节点
        pub fn typeText(h: *Self, s: []const u8) !void {
            try h.frameWith(.{ .typed = s });
        }

        /// 粘贴（同 Ctrl+V）：一帧
        pub fn paste(h: *Self, s: []const u8) !void {
            return h.frameWith(.{ .edits = &.{.{ .key = .paste }}, .paste = s });
        }

        /// 按一下键：一帧；空格是按下、松开两帧（松开那一帧触发，同原生按钮）
        pub fn press(h: *Self, key: Key) !void {
            if (key == .space) {
                try h.frameWith(.{ .space_down = true });
                return h.frameWith(.{ .space_up = true });
            }
            try h.frameWith(switch (key) {
                .tab => .{ .tab = 1 },
                .shift_tab => .{ .tab = -1 },
                .enter => .{ .enter = true },
                .ctrl_enter => .{ .enter = true, .ctrl = true },
                .f2 => .{ .rename = true, .function_key = 2 },
                .f8 => .{ .function_key = 8 },
                .space => unreachable,
                // ←→ 同时是焦点导航和编辑键（同宿主）
                .left => .{ .arrow = .{ -1, 0 }, .edits = &.{.{ .key = .left }} },
                .right => .{ .arrow = .{ 1, 0 }, .edits = &.{.{ .key = .right }} },
                .alt_left => .{ .arrow = .{ -1, 0 }, .alt = true },
                .alt_right => .{ .arrow = .{ 1, 0 }, .alt = true },
                .alt_up => .{ .arrow = .{ 0, -1 }, .alt = true },
                .alt_down => .{ .arrow = .{ 0, 1 }, .alt = true },
                .backspace => .{ .edits = &.{.{ .key = .backspace }} },
                .copy => .{ .edits = &.{.{ .key = .copy }} },
                .delete => .{ .edits = &.{.{ .key = .delete }} },
                .insert => .{ .edits = &.{.{ .key = .insert }} },
                .home => .{ .edits = &.{.{ .key = .home }} },
                .end => .{ .edits = &.{.{ .key = .end }} },
                .select_all => .{ .edits = &.{.{ .key = .select_all }} },
                .page_up => .{ .page = -1 },
                .page_down => .{ .page = 1 },
                // ↑↓ 同时是焦点导航和多行文本框的编辑键（同宿主）
                .up => .{ .arrow = .{ 0, -1 }, .edits = &.{.{ .key = .up }} },
                .down => .{ .arrow = .{ 0, 1 }, .edits = &.{.{ .key = .down }} },
                .escape => .{ .escape = true },
                .context_menu => .{ .context = true },
            });
        }
    };
}

test "定宽文字：ASCII 半个字号、中文一个字号，按宽度折行" {
    const m = FixedText.backend.measure_fn;
    const s = m(&FixedText.dummy, "ab中", .{ .size = 10 }, null);
    try std.testing.expectEqual(lt.Size(f32){ .width = 20, .height = 12.5 }, s);
    const wrapped = m(&FixedText.dummy, "abcdef", .{ .size = 10 }, 12);
    try std.testing.expectEqual(lt.Size(f32){ .width = 10, .height = 37.5 }, wrapped);
    // 行高按样式
    try std.testing.expectEqual(@as(f32, 15), m(&FixedText.dummy, "a", .{ .size = 10, .line_height = 1.5 }, null).height);
}
