//! Z5 的手动验收：二维画布的各种图元（圆角矩形、边框、渐变、光带、阴影、线段、条带、扇区、圆弧、位图）
//! 和 Slug 矢量文字（字形轮廓直接进画布的路径库，不做字形图集）。
//! `zig build run-canvas-demo -- [--capture x.bmp] [--seconds N] [--bench]`：
//! `--capture` 第 30 帧截图后退出；`--bench` 量“一万行文字录制”（ReleaseFast 下看数字）。Esc 退出。
const std = @import("std");
const platform = @import("platform");
const gpu = @import("gpu").vulkan;
const text = @import("text");
const gfx2d = @import("gfx2d");
const math = @import("math");
const Vec2 = math.Vec2;
const Rect = gfx2d.Rect;
const Color = gfx2d.Color;
const Canvas = gfx2d.Canvas;

pub const std_options: std.Options = .{ .log_level = .info };

/// 一个字体的字形 → 画布路径（用到才转，转过的记下）
const FaceGlyphs = struct {
    data: []u8,
    font: text.Font,
    metrics: text.Metrics,
    hmetrics: text.HMetrics,
    cmap: text.Cmap,
    glyf: text.Glyf,

    fn load(io: std.Io, gpa: std.mem.Allocator, file: []const u8) !FaceGlyphs {
        const path = try std.fmt.allocPrint(gpa, "C:\\Windows\\Fonts\\{s}", .{file});
        defer gpa.free(path);
        const data = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 << 20));
        errdefer gpa.free(data);
        const font = try text.Font.init(data, 0);
        const m = try text.Metrics.init(&font);
        return .{ .data = data, .font = font, .metrics = m, .hmetrics = try .init(&font, m.num_glyphs), .cmap = try .init(&font), .glyf = try .init(&font, m) };
    }
};

const Glyph = struct { id: ?gfx2d.OutlineId, advance: f32, upem: f32 };

/// 极简的“排版”：逐字取字形、按前进宽度排一行（整形、换行在 Z4 做完后换掉）
const Glyphs = struct {
    gpa: std.mem.Allocator,
    faces: [3]FaceGlyphs,
    cache: std.AutoHashMapUnmanaged(u21, Glyph) = .empty,
    builder: gfx2d.path.Builder,

    fn get(g: *Glyphs, outlines: *gfx2d.OutlineStore, cp: u21) !Glyph {
        if (g.cache.get(cp)) |e| return e;
        // 先 Segoe UI，没有的用微软雅黑（汉字）、Segoe UI Symbol（符号）
        const face = for (&g.faces) |*f| {
            if (f.cmap.glyph(cp) != 0) break f;
        } else &g.faces[0];
        const id = face.cmap.glyph(cp);
        g.builder.reset();
        try face.glyf.outline(g.gpa, id, &g.builder);
        const entry: Glyph = .{ .id = try outlines.add(try g.builder.finish()), .advance = @floatFromInt(face.hmetrics.advance(id)), .upem = @floatFromInt(face.metrics.units_per_em) };
        try g.cache.put(g.gpa, cp, entry);
        return entry;
    }

    /// 从基线左端 origin 画一行，返回宽度
    fn draw(g: *Glyphs, c: *Canvas, s: []const u8, origin: Vec2, size: f32, color: Color) !f32 {
        var x = origin[0];
        var it = (try std.unicode.Utf8View.init(s)).iterator();
        while (it.nextCodepoint()) |cp| {
            const e = try g.get(&c.outlines, cp);
            const k = size / e.upem;
            if (e.id) |id| c.path(id, .{ .scale = .{ k, -k }, .translate = .{ x, origin[1] } }, color);
            x += e.advance * k;
        }
        return x - origin[0];
    }

    fn width(g: *Glyphs, outlines: *gfx2d.OutlineStore, s: []const u8, size: f32) !f32 {
        var w: f32 = 0;
        var it = (try std.unicode.Utf8View.init(s)).iterator();
        while (it.nextCodepoint()) |cp| {
            const e = try g.get(outlines, cp);
            w += e.advance * size / e.upem;
        }
        return w;
    }
};

const ink = Color.hex("#1F2937");
const muted = Color.hex("#6B7280");
const primary = Color.hex("#3B82F6");
const card_border = Color.hex("#E5E7EB");

fn card(c: *Canvas, r: Rect) void {
    c.shadow(r.translate(.{ 0, 6 }), .all(12), Color.black.withAlpha(0.12), 28, 0);
    c.rect(r, .{ .fill = .{ .solid = Color.white }, .radii = .all(12), .border = .{ .width = 1, .color = card_border } });
}

fn scene(c: *Canvas, g: *Glyphs, img: gfx2d.Texture, spinner: gfx2d.OutlineId, t: f32) !void {
    _ = try g.draw(c, "Zig World 二维画布（Z5）", .{ 40, 64 }, 30, ink);
    _ = try g.draw(c, "圆角矩形、边框、渐变、阴影、线段、条带、扇区、圆弧、位图，文字全是 Slug 矢量路径。", .{ 40, 96 }, 15, muted);

    // 按钮和输入框
    const r1 = Rect.xywh(40, 130, 380, 220);
    card(c, r1);
    _ = try g.draw(c, "按钮", .{ 64, 168 }, 18, ink);
    c.rect(.xywh(64, 188, 112, 40), .{ .fill = .{ .solid = primary }, .radii = .all(6) });
    const ok_w = try g.width(&c.outlines, "确定", 15);
    _ = try g.draw(c, "确定", .{ 120 - ok_w / 2, 213 }, 15, Color.white);
    c.rect(.xywh(192, 188, 112, 40), .{ .fill = .{ .solid = Color.white }, .radii = .all(6), .border = .{ .width = 1, .color = Color.hex("#D1D5DB") } });
    const cancel_w = try g.width(&c.outlines, "取消", 15);
    _ = try g.draw(c, "取消", .{ 248 - cancel_w / 2, 213 }, 15, ink);
    c.ripple(.xywh(192, 188, 112, 40), .all(6), .{ 30, 20 }, 40, primary.withAlpha(0.15));
    c.rect(.xywh(64, 248, 332, 40), .{ .fill = .{ .linear = .{ .from = Color.hex("#6366F1"), .to = Color.hex("#EC4899"), .angle = 0 } }, .radii = .all(20) });
    _ = try g.draw(c, "Gradient 渐变 ✓", .{ 84, 274 }, 15, Color.white);
    // 骨架屏光带
    const band_center = @mod(t * 0.5, 1.6) - 0.3;
    c.rect(.xywh(64, 304, 332, 14), .{ .fill = .{ .highlight_band = .{ .base = Color.hex("#E5E7EB"), .highlight = Color.hex("#F9FAFB"), .center = band_center } }, .radii = .all(7) });
    c.rect(.xywh(64, 326, 220, 14), .{ .fill = .{ .highlight_band = .{ .base = Color.hex("#E5E7EB"), .highlight = Color.hex("#F9FAFB"), .center = band_center } }, .radii = .all(7) });

    // 折线图：面积条带 + 线段
    const r2 = Rect.xywh(440, 130, 420, 220);
    card(c, r2);
    _ = try g.draw(c, "折线图", .{ 464, 168 }, 18, ink);
    const values = [_]f32{ 0.3, 0.55, 0.42, 0.7, 0.62, 0.85, 0.5, 0.66, 0.9 };
    const base_y: f32 = 330;
    const chart_h: f32 = 130;
    var prev: ?Vec2 = null;
    for (values, 0..) |v, i| {
        const p: Vec2 = .{ 470 + @as(f32, @floatFromInt(i)) * 46, base_y - v * chart_h };
        if (prev) |q| {
            c.band(q, p, base_y, base_y, primary.withAlpha(0.15));
            c.line(q, p, 2.5, primary);
        }
        prev = p;
    }
    for (0..5) |k| c.line(.{ 470, base_y - @as(f32, @floatFromInt(k)) * 32 }, .{ 838, base_y - @as(f32, @floatFromInt(k)) * 32 }, 1, Color.hex("#E5E7EB").withAlpha(0.6));

    // 饼图、进度环、旋转图标
    const r3 = Rect.xywh(880, 130, 360, 220);
    card(c, r3);
    _ = try g.draw(c, "扇区和圆弧", .{ 904, 168 }, 18, ink);
    const slices = [_]struct { f32, Color }{ .{ 0.35, primary }, .{ 0.25, Color.hex("#10B981") }, .{ 0.2, Color.hex("#F59E0B") }, .{ 0.2, Color.hex("#EF4444") } };
    var a: f32 = -std.math.pi / 2.0;
    for (slices) |s| {
        const sweep = s[0] * std.math.tau;
        c.sector(.{ 980, 262 }, .{ .inner = 30, .outer = 66, .start = a, .sweep = sweep - 0.04, .corner = 4 }, s[1], null);
        a += sweep;
    }
    c.arc(.{ 1130, 262 }, 48, 10, 0, std.math.tau, Color.hex("#E5E7EB"));
    c.arc(.{ 1130, 262 }, 48, 10, -std.math.pi / 2.0, std.math.tau * 0.68, primary);
    const pct_w = try g.width(&c.outlines, "68%", 20);
    _ = try g.draw(c, "68%", .{ 1130 - pct_w / 2, 269 }, 20, ink);
    c.rotatedPath(spinner, .{ .scale = .{ 1, 1 }, .translate = .{ 1200, 180 } }, primary, .{ 1212, 192 }, t * 4);

    // 位图（圆角、cover、带透明）和裁剪
    const r4 = Rect.xywh(40, 370, 380, 300);
    card(c, r4);
    _ = try g.draw(c, "位图", .{ 64, 408 }, 18, ink);
    c.image(.xywh(64, 424, 150, 150), img, .{}, 1, .all(16), 1);
    c.image(.xywh(230, 424, 166, 100), img, .{ .fit = .contain, .quarter_turns = 1 }, 1, .{}, 0.6);
    c.image(.xywh(230, 534, 166, 40), img, .{ .fit = .cover, .zoom = 2 }, 1, .all(20), 1);

    const r5 = Rect.xywh(440, 370, 800, 300);
    card(c, r5);
    _ = try g.draw(c, "文字", .{ 464, 408 }, 18, ink);
    _ = try g.draw(c, "龍", .{ 470, 600 }, 170, ink);
    const sizes = [_]f32{ 11, 12, 14, 16, 20, 28 };
    var y: f32 = 440;
    for (sizes) |s| {
        var buf: [96]u8 = undefined;
        const line_text = try std.fmt.bufPrint(&buf, "{d}px The quick brown fox 敏捷的狐狸 0123", .{s});
        _ = try g.draw(c, line_text, .{ 660, y }, s, ink);
        y += s * 1.5 + 4;
    }
    // 裁剪：超出右边的文字被裁掉
    c.pushClip(.xywh(660, 610, 300, 40));
    c.fillRect(.xywh(660, 610, 300, 40), Color.hex("#EFF6FF"), 0);
    _ = try g.draw(c, "裁剪区：这行字很长很长，超出蓝色框的部分不显示 clipped clipped", .{ 668, 636 }, 16, primary);
    c.popClip();
}

/// 一万行文字放在滚动区里（大部分在屏外）：按行剔除（界面节点的做法）和逐字形剔除各量一次
fn bench(gpa: std.mem.Allocator, io: std.Io, g: *Glyphs) !void {
    var c: Canvas = .init(gpa);
    defer c.deinit();
    const lines = 10_000;
    const line_h: f32 = 20;
    const s = "第 1234 行：The quick brown fox jumps over the lazy dog";
    // 先把字形都转好（路径库常驻，不算录制成本）
    _ = try g.width(&c.outlines, s, 14);
    _ = try g.width(&c.outlines, "0123456789", 14);
    var samples: [2][101]u64 = undefined;
    for (0..2) |mode| {
        for (&samples[mode]) |*sample| {
            const start = std.Io.Clock.awake.now(io);
            c.begin(2560, 1440);
            c.pushClip(.xywh(0, 0, 2560, 1440));
            c.pushOffset(.{ 0, -line_h * 5000 }); // 滚到中间
            for (0..lines) |i| {
                const y = @as(f32, @floatFromInt(i)) * line_h;
                if (mode == 0 and !c.visible(.xywh(0, y, 2560, line_h))) continue;
                _ = try g.draw(&c, s, .{ 8, y + 15 }, 14, ink);
            }
            c.popTransform();
            c.popClip();
            sample.* = @intCast(start.durationTo(std.Io.Clock.awake.now(io)).nanoseconds);
        }
        std.mem.sort(u64, &samples[mode], {}, std.sort.asc(u64));
        std.debug.print("bench {s}: {d} lines, {d} prims recorded, median {d:.3} ms, min {d:.3} ms\n", .{
            if (mode == 0) "per-line cull " else "per-glyph cull",
            lines,
            c.prims.items.len,
            @as(f64, @floatFromInt(samples[mode][50])) / 1e6,
            @as(f64, @floatFromInt(samples[mode][0])) / 1e6,
        });
    }
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    var seconds: ?f64 = null;
    var capture_path: ?[]const u8 = null;
    var run_bench = false;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args, 0..) |arg, i| {
        if (std.mem.eql(u8, arg, "--capture") and i + 1 < args.len) capture_path = args[i + 1];
        if (std.mem.eql(u8, arg, "--seconds") and i + 1 < args.len) seconds = try std.fmt.parseFloat(f64, args[i + 1]);
        if (std.mem.eql(u8, arg, "--bench")) run_bench = true;
    }

    var glyphs: Glyphs = .{ .gpa = gpa, .faces = .{ try .load(io, gpa, "segoeui.ttf"), try .load(io, gpa, "msyh.ttc"), try .load(io, gpa, "seguisym.ttf") }, .builder = .init(gpa, 0.5) };
    defer {
        for (glyphs.faces) |f| gpa.free(f.data);
        glyphs.cache.deinit(gpa);
        glyphs.builder.deinit();
    }
    if (run_bench) return bench(gpa, io, &glyphs);

    const w = try platform.Window.create(gpa, .{ .title = "zig-world canvas", .logical_width = 1280, .logical_height = 700, .background = .{ 243, 244, 246 } });
    defer w.destroy();
    var dev: gpu.Device = undefined;
    try dev.init(gpa, io, .{ .app_name = "canvas-demo" });
    defer dev.deinit();
    var sc = try gpu.Swapchain.init(&dev, w.raw(), w.size(), .vsync);
    defer sc.deinit(&dev);
    var frames = try gpu.FrameLoop.init(&dev);
    defer frames.deinit(&dev);
    var renderer = try gfx2d.Renderer.init(&dev, .{ .color_format = sc.format });

    // 位图：棋盘格 + 半透明的圆（预乘后上传）
    const n = 128;
    var image = try gpu.Image.init(&dev, .{ .width = n, .height = n, .name = "demo image" });
    {
        var px: [n * n * 4]u8 = undefined;
        for (0..n) |y| for (0..n) |x| {
            const o = (y * n + x) * 4;
            const dx = @as(f32, @floatFromInt(x)) - 64;
            const dy = @as(f32, @floatFromInt(y)) - 64;
            const inside = dx * dx + dy * dy < 56 * 56;
            const on = ((x / 16) + (y / 16)) % 2 == 0;
            px[o..][0..4].* = if (inside) .{ 250, 120, 40, 200 } else if (on) .{ 30, 64, 175, 255 } else .{ 147, 197, 253, 255 };
        };
        gfx2d.premultiplySrgb(&px);
        try image.upload(&dev, &px);
    }
    const tex: gfx2d.Texture = .{ .index = try dev.bindless.addSampledImage(image.view), .width = n, .height = n };
    defer {
        dev.waitIdle();
        renderer.deinit(&dev);
        image.deinit(&dev);
    }

    var c: Canvas = .init(gpa);
    defer c.deinit();
    // 旋转图标：两个矩形叠成的加号（路径坐标 24 格，y 向下；重叠处按非零规则仍是实心）
    const spinner = blk: {
        var b: gfx2d.path.Builder = .init(gpa, 0.01);
        defer b.deinit();
        b.rect(.xywh(9, 0, 6, 24));
        b.rect(.xywh(0, 9, 24, 6));
        break :blk (try c.outlines.add(try b.finish())).?;
    };

    const start = std.Io.Clock.awake.now(io);
    var frame_count: u64 = 0;
    var running = true;
    while (running) {
        for (w.poll()) |e| switch (e) {
            .close_requested => running = false,
            .key => |k| if (k.pressed and k.key == .escape) {
                running = false;
            },
            else => {},
        };
        const now = std.Io.Clock.awake.now(io);
        const t: f32 = @floatCast(@as(f64, @floatFromInt(start.durationTo(now).nanoseconds)) / 1e9);
        if (seconds) |s| if (t >= s) {
            running = false;
        };
        const size = w.size();
        c.begin(size.width, size.height);
        c.pushScaleAbout(.{ 0, 0 }, w.scaleFactor());
        const rec_start = std.Io.Clock.awake.now(io);
        try scene(&c, &glyphs, tex, spinner, t);
        const rec_us = @as(f64, @floatFromInt(rec_start.durationTo(std.Io.Clock.awake.now(io)).nanoseconds)) / 1e3;
        c.popTransform();
        if (try frames.begin(&dev, &sc, size)) |begun| {
            var f = begun;
            f.beginRendering(Color.hex("#F3F4F6").premultiplied());
            try renderer.drawCanvas(&dev, &frames, &f, &c);
            if (capture_path != null and frame_count == 30) frames.requestCapture();
            try frames.end(&dev, &sc, &f);
            if (frames.takeCapture()) |shot| {
                var cap = shot;
                defer cap.deinit(gpa);
                try cap.writeBmp(io, gpa, capture_path.?);
                std.debug.print("captured {d}x{d} to {s}: {d} prims, {d} curves, record {d:.1} us, gpu {d:.3} ms, validation errors {d}\n", .{ cap.width, cap.height, capture_path.?, c.prims.items.len, c.outlines.curves.items.len / 6, rec_us, frames.stats.gpu_ms, dev.validationErrors() });
                running = false;
            }
            frame_count += 1;
        } else platform.waitEvents(16 * std.time.ns_per_ms);
    }
    std.debug.print("frames {d}, validation errors {d}\n", .{ frame_count, dev.validationErrors() });
}
