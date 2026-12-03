// 外面的工具栏：撤销、重做，在光标处插入一段（insert 当作用户的修改：进撤销历史）；右边是只读的编辑器（能选中、复制，不能改）
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("toolbar.zig");

const initial =
    \\export function total(items: Item[]) {
    \\  return items.reduce((sum, item) => sum + item.price * item.count, 0);
    \\}
    \\
;

const declarations =
    \\export interface Item {
    \\  price: number;
    \\  count: number;
    \\}
    \\
;

const State = struct {
    code: std.ArrayList(u8) = .empty,
    types: std.ArrayList(u8) = .empty,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.code.deinit(gpa);
        s.types.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.code.items.len == 0) s.code.appendSlice(g.gpa(), initial) catch @panic("OOM");
    if (s.types.items.len == 0) s.types.appendSlice(g.gpa(), declarations) catch @panic("OOM");
    const grid = g.grid(.{ .raw = .{ .min_item_em = 18 }, .layout = .{ .gap = .md } });
    defer grid.end();
    {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm, .min_width = .none } });
        defer col.end();
        // 按钮在编辑器之前建：句柄从上一帧的状态里取（点了的操作下一帧生效）
        var undo = false;
        var redo = false;
        var insert = false;
        {
            const row = g.flex(.{ .layout = .{ .gap = .xs, .wrap = .on } });
            defer row.end();
            const L = kit.lucide;
            undo = g.button("撤销", .{ .size = .sm, .variant = .outline, .tone = .neutral, .icon = &L.undo_2 }).clicked;
            redo = g.button("重做", .{ .size = .sm, .variant = .outline, .tone = .neutral, .icon = &L.redo_2 }).clicked;
            insert = g.button("插入注释", .{ .size = .sm, .variant = .outline, .tone = .neutral, .icon = &L.message_square_plus }).clicked;
        }
        const editor = g.codeEditor("计算总价", &s.code, .{ .height_px = 192 });
        if (undo) editor.undo();
        if (redo) editor.redo();
        if (insert) editor.insert("// TODO: 会员折扣\n");
        const trimmed = std.mem.trimEnd(u8, s.code.items, "\n");
        _ = g.text(g.fmt("{d} 行", .{std.mem.countScalar(u8, trimmed, '\n') + 1}), .{ .size = .sm, .tone = .muted });
    }
    {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm, .min_width = .none } });
        defer col.end();
        _ = g.text("只读：生成的类型声明", .{ .size = .sm, .tone = .muted });
        _ = g.codeEditor("类型声明（只读）", &s.types, .{ .readonly = true, .height_px = 192 });
    }
}
