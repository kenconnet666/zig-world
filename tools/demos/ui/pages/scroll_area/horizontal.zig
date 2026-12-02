// 六张图纸展示两轮，缩略图只解码一次。缩略图来自网页示例 drawings.ts 的同一组 SVG。
const std = @import("std");
const kit = @import("kit");
const image = @import("../image/root.zig");
pub const source = @embedFile("horizontal.zig");

const drawing = [_]struct { title: []const u8, code: []const u8, bytes: []const u8 }{
    .{ .title = "显示器支架", .code = "DWG-1021", .bytes = image.bracket },
    .{ .title = "检修口盖板", .code = "DWG-1034", .bytes = image.plate },
    .{ .title = "机柜导轨", .code = "DWG-1047", .bytes = @embedFile("../image/hinge-thumb.png") },
    .{ .title = "线束卡箍", .code = "DWG-1052", .bytes = @embedFile("../image/clamp-thumb.png") },
    .{ .title = "加强筋", .code = "DWG-1066", .bytes = @embedFile("../image/rib-thumb.png") },
    .{ .title = "端盖", .code = "DWG-1078", .bytes = @embedFile("../image/cover-thumb.png") },
};

const State = struct {
    pictures: [drawing.len]image.Drawing = @splat(.{}),
    pub fn deinit(s: *@This(), gpa: std.mem.Allocator) void {
        for (&s.pictures) |*pic| pic.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const area = g.scrollArea(.{ .axis = .x, .type = .always, .a11y = .{ .role = .region, .label = "最近打开的图纸" } });
    defer area.end();
    const row = g.flex(.{ .layout = .{ .gap = .md, .padding = .{ .bottom = .md } }, .a11y = .{ .role = .list } });
    defer row.end();
    for (0..12) |i| {
        const index = i % drawing.len;
        const d = drawing[index];
        const pic = &s.pictures[index];
        if (pic.source() == .loading) pic.load(g.gpa(), d.bytes);
        var card = g.key(i).card(.{ .padding = .sm, .layout = .{ .shrink = .off }, .raw = .{ .width_px = 160 }, .a11y = .{ .role = .listitem } });
        defer card.end();
        const col = g.flex(.{ .layout = .{ .direction = .column } });
        defer col.end();
        _ = g.image(pic.source(), "", .{ .fit = .contain, .layout = .{ .margin = .{ .bottom = .sm } }, .raw = .{ .aspect_ratio = 1.5 } });
        _ = g.strong(d.title, .{});
        const opened = if (i < 6) g.fmt("{d} 小时前", .{i + 1}) else g.fmt("{d} 天前", .{i - 4});
        _ = g.small(g.fmt("{s} · {s}", .{ d.code, opened }), .{ .tone = .muted });
    }
}
