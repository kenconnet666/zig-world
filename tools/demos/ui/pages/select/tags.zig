// 多选的标签：抄送人多时按宽度收起（拖窄窗口看“+N”变化）；车型只显示前两个
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("tags.zig");

fn options(comptime names: []const []const u8) [names.len]kit.ListOption([]const u8) {
    var out: [names.len]kit.ListOption([]const u8) = undefined;
    for (names, &out) |n, *o| o.* = .{ .value = n, .label = n };
    return out;
}
const people = options(&.{ "周一航", "许悠", "林小满", "赵浩然", "陈默", "韩笑", "宋知遥", "顾北辰", "沈清禾" });
const models = options(&.{ "X3 标准版", "X3 长续航", "X5 四驱", "X5 越野", "M7 商务", "M7 豪华" });

const State = struct {
    cc: std.ArrayList([]const u8) = .empty,
    fits: std.ArrayList([]const u8) = .empty,
    ready: bool = false,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.cc.deinit(gpa);
        s.fits.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (!s.ready) {
        s.cc.appendSlice(g.gpa(), &.{ "许悠", "林小满", "赵浩然", "陈默", "韩笑", "宋知遥", "顾北辰", "沈清禾" }) catch {};
        s.fits.appendSlice(g.gpa(), &.{ "X3 标准版", "X3 长续航", "X5 四驱" }) catch {};
        s.ready = true;
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const f = g.field("抄送", .{ .description = "一行放不下的收进“+N”" });
        defer f.end();
        _ = g.multiSelect("抄送", &s.cc, &people, .{ .responsive_tags = true, .searchable = true, .clearable = true });
    }
    {
        const f = g.field("适用车型", .{ .description = "只显示前两个" });
        defer f.end();
        _ = g.multiSelect("适用车型", &s.fits, &models, .{ .max_tag_count = 2 });
    }
    _ = g.small(g.fmt("抄送 {d} 人 · 车型 {d} 个", .{ s.cc.items.len, s.fits.items.len }), .{ .tone = .muted });
}
