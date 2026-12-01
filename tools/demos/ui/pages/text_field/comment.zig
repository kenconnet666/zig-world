// 多行文本框：随内容在 rows 与 max_rows 之间增高、字数计数；fixed 固定高度、clearable 在右上角放清空按钮
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("comment.zig");

const State = struct {
    comment: std.ArrayList(u8) = .empty,
    notes: std.ArrayList(u8) = .empty,
    ready: bool = false,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.comment.deinit(gpa);
        s.notes.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (!s.ready) {
        s.notes.appendSlice(g.gpa(), "第一行\n第二行\n第三行") catch {};
        s.ready = true;
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        var card = g.card(.{});
        defer card.end();
        const row = g.flex(.{ .layout = .{ .gap = .md, .align_items = .start } });
        defer row.end();
        _ = g.avatar("林小满", .{ .size = .sm });
        const body = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm, .grow = .on, .min_width = .none } });
        defer body.end();
        {
            const f = g.field("发表评论", .{ .description = "随内容自动增高，最多 6 行后出现滚动条" });
            defer f.end();
            _ = g.textarea("发表评论", &s.comment, .{ .rows = 2, .max_rows = 6, .max_length = 200, .show_count = true, .placeholder = "说点什么…" });
        }
        const actions = g.flex(.{ .layout = .{ .justify = .end } });
        defer actions.end();
        _ = g.button("发布", .{ .size = .sm, .disabled = std.mem.trim(u8, s.comment.items, " \n").len == 0 });
    }
    const f = g.field("固定高度（fixed）", .{ .description = "不自动增高，超出时滚动；clearable 在右上角放清空按钮" });
    defer f.end();
    _ = g.textarea("固定高度", &s.notes, .{ .rows = 3, .fixed = true, .clearable = true });
}
