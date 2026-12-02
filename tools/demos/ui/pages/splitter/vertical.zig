// 上下排列：上面编辑、下面预览；上栏可以收起，比例范围 30%–70%
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("vertical.zig");

const State = struct {
    text: std.ArrayList(u8) = .empty,
    size: f32 = 50,
    hidden: bool = false,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.text.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.text.capacity == 0) s.text.appendSlice(g.gpa(), "改进方案：\n1. 卡箍改用铝合金\n2. 合并两件支架，减少紧固件\n3. 线束改走机柜背面") catch {};
    var card = g.card(.{ .variant = .outline, .padding = .none, .radius = .md });
    defer card.end();
    var sp = g.splitter(&s.size, .{ .orientation = .vertical, .min_size = 30, .max_size = 70, .collapsible = .start, .collapsed = &s.hidden, .raw = .{ .height_px = 288 } });
    defer sp.end();
    if (sp.pane(.start)) {
        const pad = g.flex(.{ .layout = .{ .direction = .column, .padding = .{ .all = .sm }, .height = .fill } });
        defer pad.end();
        _ = g.textarea("方案", &s.text, .{ .fixed = true, .layout = .{ .grow = .on } });
    }
    if (sp.pane(.end)) {
        const pad = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs, .padding = .{ .all = .sm } } });
        defer pad.end();
        _ = g.small(g.core.fmt("预览（上栏 {d}%）", .{s.size}), .{ .tone = .muted });
        // 文字按行显示：带编号的行是列表项，其余每行一段
        var it = std.mem.splitScalar(u8, s.text.items, '\n');
        var k: u64 = 0;
        while (it.next()) |line| : (k += 1) {
            if (std.mem.trim(u8, line, " ").len == 0) continue;
            _ = g.core.key(k);
            g.prose(line, .{});
        }
    }
}
