// 任意数据做建议：选一项填进来的是它的文字，说明照常显示在下面一行；外观与状态同其他输入框
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("options.zig");

const addresses = [_]kit.ListOption([]const u8){
    .{ .value = "hz", .label = "杭州市余杭区文一西路 969 号", .description = "总部 · 工作日 9:00–18:00 收货" },
    .{ .value = "nb", .label = "宁波市北仑区明州西路 88 号", .description = "一号仓 · 全天收货" },
    .{ .value = "sz", .label = "苏州市工业园区星湖街 328 号", .description = "研发中心 · 前台代收" },
};
const cities = [_][]const u8{ "杭州", "宁波", "苏州", "无锡", "成都" };

const State = struct {
    address: std.ArrayList(u8) = .empty,
    city: std.ArrayList(u8) = .empty,
    fixed: std.ArrayList(u8) = .empty,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.address.deinit(gpa);
        s.city.deinit(gpa);
        s.fixed.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.fixed.capacity == 0) s.fixed.appendSlice(g.gpa(), "杭州") catch {};
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const f = g.field("收货地址", .{ .description = "常用地址作建议：输入“杭州”“路”试试，也可以自己写一个新的" });
        defer f.end();
        _ = g.autocomplete("收货地址", &s.address, &addresses, .{ .icon = &kit.lucide.map_pin, .clearable = true, .placeholder = "省市区、街道、门牌号" });
    }
    const grid = g.grid(.{ .layout = .{ .gap = .md }, .raw = .{ .min_item_em = 11.0 * 16.0 / 15.0 } });
    defer grid.end();
    {
        const f = g.field("variant = .soft  radius = .full", .{});
        defer f.end();
        _ = g.autocomplete("城市（soft）", &s.city, &cities, .{ .variant = .soft, .radius = .full, .placeholder = "城市" });
    }
    {
        const f = g.field("size = .sm", .{});
        defer f.end();
        _ = g.autocomplete("城市（小）", &s.city, &cities, .{ .size = .sm, .placeholder = "城市" });
    }
    {
        const f = g.field("必填", .{ .required = true, .err = if (s.city.items.len == 0) "请填写城市" else null });
        defer f.end();
        _ = g.autocomplete("城市（必填）", &s.city, &cities, .{ .placeholder = "城市" });
    }
    {
        const f = g.field("只读", .{});
        defer f.end();
        _ = g.autocomplete("城市（只读）", &s.fixed, &cities, .{ .readonly = true });
    }
    const f = g.field("不可用", .{});
    defer f.end();
    _ = g.autocomplete("城市（不可用）", &s.fixed, &cities, .{ .disabled = true });
}
