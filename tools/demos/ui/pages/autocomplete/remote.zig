// 远程建议：输入停下 0.3 秒后按输入取供应商名称，只采用最后一次；也可以填一个还不在系统里的新供应商
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("remote.zig");

const suppliers = [_][]const u8{
    "杭州远山精密机械有限公司",
    "杭州青禾研发中心有限公司",
    "宁波海川液压件有限公司",
    "苏州明德电子科技有限公司",
    "无锡恒通密封件有限公司",
    "上海星澜涂装工程有限公司",
    "成都锐川钣金制造有限公司",
};

const State = struct {
    supplier: std.ArrayList(u8) = .empty,
    /// 假的接口：输入停下 0.3 秒后返回包含输入的供应商（没输入时不给建议）；新的输入把还没返回的那次顶掉
    due: ?f64 = null,
    results: [suppliers.len][]const u8 = undefined,
    count: usize = 0,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.supplier.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const now = g.core.input.time;
    if (s.due) |due| {
        if (now >= due) {
            s.due = null;
            s.count = 0;
            if (s.supplier.items.len > 0) for (suppliers) |name| if (std.mem.find(u8, name, s.supplier.items) != null) {
                s.results[s.count] = name;
                s.count += 1;
            };
        } else g.core.wakeAt(due);
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
    defer col.end();
    {
        const f = g.field("供应商", .{ .description = "输入“杭州”“液压”试试；选不到时直接写全称，提交后会新建" });
        defer f.end();
        const r = g.autocomplete("供应商", &s.supplier, s.results[0..s.count], .{ .filter = false, .loading = s.due != null, .icon = &kit.lucide.building_2, .clearable = true, .placeholder = "供应商全称" });
        if (r.text_changed) s.due = now + 0.3;
    }
    _ = g.small(if (s.supplier.items.len > 0) g.core.fmt("将提交：{s}", .{s.supplier.items}) else "还没有填", .{ .tone = .muted, .a11y = .{ .live = .polite } });
}
