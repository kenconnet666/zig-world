// 工作区的页签（同后台系统的多页签）：打开的单据各占一个标签，可以关闭、新建；首页固定，不能关
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("workspace.zig");

const initial = [_][]const u8{ "工作台", "采购单 PO-2401", "采购单 PO-2402", "供应商：远山精密", "第三季度销售报表", "来料检验 IQC-88", "合同审批 CT-5" };

const State = struct {
    /// 打开的页面（按顺序）：小于 initial.len 的是初始的单据，之后的是新建的草稿
    pages: [24]u32 = undefined,
    len: usize = initial.len,
    current: u32 = 1,
    created: u32 = 0,

    fn init() State {
        var s: State = .{};
        for (0..initial.len) |i| s.pages[i] = @intCast(i);
        return s;
    }
};

fn title(g: *kit.Gui, id: u32) []const u8 {
    return if (id < initial.len) initial[id] else g.fmt("新建草稿 {d}", .{id - initial.len + 1});
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), State.init());
    var card = g.card(.{ .padding = .sm });
    defer card.end();
    var t = g.tabs(u32, &s.current, .{ .label = "打开的页面" });
    for (s.pages[0..s.len]) |id| _ = t.tab(title(g, id), id, .{ .closable = id != 0 });
    t.allMenu();
    if (t.add() and s.len < s.pages.len) {
        s.created += 1;
        const id: u32 = @intCast(initial.len + s.created - 1);
        s.pages[s.len] = id;
        s.len += 1;
        s.current = id;
    }
    for (s.pages[0..s.len]) |id| if (t.panel(id)) |p| {
        defer p.end();
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs, .padding = .{ .y = .lg } } });
        defer col.end();
        _ = g.text(title(g, id), .{ .weight = .semibold });
        _ = g.small(g.fmt("Delete 关闭聚焦的标签，关掉当前的会选后面的一个；共 {d} 个页签", .{s.len}), .{ .tone = .muted });
    };
    t.end();
    // 关掉的标签由调用方移除
    if (t.closed) |c| {
        const i = std.mem.findScalar(u32, s.pages[0..s.len], c) orelse return;
        @memmove(s.pages[i .. s.len - 1], s.pages[i + 1 .. s.len]);
        s.len -= 1;
    }
}
