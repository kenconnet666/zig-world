// allow_custom_value：可以输入选项里没有的文字（职位名称常有新的）；前置图标、外观与状态同其他输入框
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("freeform.zig");

const names = [_][]const u8{ "产品经理", "交互设计师", "视觉设计师", "前端工程师", "后端工程师", "测试工程师" };
const titles = blk: {
    var out: [names.len]kit.ListOption([]const u8) = undefined;
    for (names, &out) |n, *o| o.* = .{ .value = n, .label = n };
    break :blk out;
};

const State = struct {
    title: ?[]const u8 = null,
    typed: std.ArrayList(u8) = .empty,
    search: ?[]const u8 = null,
    readonly: ?[]const u8 = "前端工程师",
    disabled: ?[]const u8 = "测试工程师",
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.typed.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const grid = g.grid(.{ .layout = .{ .gap = .lg }, .raw = .{ .min_item_em = 15.0 * 16 / 15 } });
    defer grid.end();
    {
        const desc = if (s.title) |t| g.core.fmt("选中了 {s}", .{t}) else g.core.fmt("自由输入：{s}，值为 null", .{if (s.typed.items.len > 0) s.typed.items else "（空）"});
        const f = g.field("职位", .{ .description = desc });
        defer f.end();
        _ = g.combobox("职位", &s.title, &titles, .{ .input_text = &s.typed, .allow_custom_value = true, .icon = &kit.lucide.briefcase_business, .clearable = true, .placeholder = "选择或输入" });
    }
    {
        const f = g.field("variant = .soft  radius = .full", .{});
        defer f.end();
        _ = g.combobox("搜索职位", &s.search, &titles, .{ .icon = &kit.lucide.search, .variant = .soft, .radius = .full, .placeholder = "搜索职位" });
    }
    {
        const f = g.field("只读", .{ .readonly = true });
        defer f.end();
        _ = g.combobox("只读", &s.readonly, &titles, .{});
    }
    const f = g.field("不可用", .{ .disabled = true });
    defer f.end();
    _ = g.combobox("不可用", &s.disabled, &titles, .{});
}
