//! 整形基准：和 harfrust 的 benches/shaping.rs 同样的字体和文本（third_party/harfrust-bench），每行一个缓冲区整形（猜脚本和方向、
//! 按脚本 + 方向缓存计划，同它的 ShapePlanCache），量整篇文本整形一遍的时间（取多次里最快的一次）。
//! 用法：`zig build bench-shape -Doptimize=ReleaseFast`（`-- <名字里的一段>` 只跑字体 / 文本名包含它的，剖析时用）。
const std = @import("std");
const text = @import("text");
const shape = text.shape;

const benches = [_][2][]const u8{
    .{ "Roboto-Regular.ttf", "en-thelittleprince.txt" },
    .{ "Roboto-Regular.ttf", "en-words.txt" },
    .{ "NotoNastaliqUrdu-Regular.ttf", "fa-thelittleprince.txt" },
    .{ "NotoNastaliqUrdu-Regular.ttf", "fa-words.txt" },
    .{ "NotoSansDevanagari-Regular.ttf", "hi-words.txt" },
    .{ "Amiri-Regular.ttf", "fa-thelittleprince.txt" },
    .{ "SourceSerifVariable-Roman.ttf", "react-dom.txt" },
};

const root = "third_party/harfrust-bench/";

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    var args = try init.minimal.args.iterateAllocator(gpa);
    defer args.deinit();
    _ = args.skip();
    const filter = args.next();
    std.debug.print("{s:<55} {s:>10} {s:>9}\n", .{ "字体 / 文本", "一遍（ms）", "行数" });
    for (benches) |bench| {
        if (filter) |f| if (std.mem.indexOf(u8, bench[0], f) == null and std.mem.indexOf(u8, bench[1], f) == null) continue;
        const font_path = try std.fmt.allocPrint(gpa, root ++ "fonts/{s}", .{bench[0]});
        defer gpa.free(font_path);
        const font_data = try std.Io.Dir.cwd().readFileAlloc(io, font_path, gpa, .limited(16 << 20));
        defer gpa.free(font_data);
        const path = try std.fmt.allocPrint(gpa, root ++ "texts/{s}", .{bench[1]});
        defer gpa.free(path);
        const content = try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(16 << 20));
        defer gpa.free(content);
        // 预先解码每行的码点（harfrust 的 push_str 也在计时内，这里把解码也放在计时内）
        var lines: std.ArrayList([]const u8) = .empty;
        defer lines.deinit(gpa);
        var it = std.mem.tokenizeAny(u8, std.mem.trim(u8, content, " \r\n"), "\r\n");
        while (it.next()) |line| try lines.append(gpa, line);

        var font = try shape.Font.init(font_data, 0);
        defer font.deinit(gpa);
        var buf = shape.Buffer.init(gpa);
        defer buf.deinit();
        const Key = struct { script: ?u32, direction: shape.Direction };
        var plans: std.ArrayList(struct { key: Key, plan: shape.Plan }) = .empty;
        defer {
            for (plans.items) |*p| p.plan.deinit();
            plans.deinit(gpa);
        }
        var best: u64 = std.math.maxInt(u64);
        var glyphs: usize = 0;
        for (0..20) |_| {
            const t0 = std.Io.Clock.awake.now(io);
            glyphs = 0;
            for (lines.items) |line| {
                buf.clear();
                var u: std.unicode.Utf8Iterator = .{ .bytes = line, .i = 0 };
                while (true) {
                    const at = u.i;
                    const cp = u.nextCodepoint() orelse break;
                    try buf.addWithCluster(cp, @intCast(at));
                }
                buf.guessSegmentProperties();
                const key: Key = .{ .script = buf.script, .direction = buf.direction };
                const plan = for (plans.items) |*p| {
                    if (std.meta.eql(p.key, key)) break &p.plan;
                } else blk: {
                    try plans.append(gpa, .{ .key = key, .plan = try shape.Plan.init(gpa, &font, .{ .direction = buf.direction, .script = buf.script }, &[_]shape.Feature{}) });
                    break :blk &plans.items[plans.items.len - 1].plan;
                };
                try shape.shapeWithPlan(plan, &font, &buf, &.{});
                glyphs += buf.len;
            }
            const dt: u64 = @intCast(t0.durationTo(std.Io.Clock.awake.now(io)).nanoseconds);
            best = @min(best, dt);
        }
        const name = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ bench[0], bench[1] });
        defer gpa.free(name);
        std.debug.print("{s:<55} {d:>10.3} {d:>9}  ({d} 字形)\n", .{ name, @as(f64, @floatFromInt(best)) / 1e6, lines.items.len, glyphs });
    }
}
