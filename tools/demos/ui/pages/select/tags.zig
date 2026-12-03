// 多选的标签：抄送人多时按宽度收起（拖窄窗口看“+N”变化）；车型只显示前两个；工单标签可以现场新建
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
    /// 工单标签的选项（新建的加在后面）和已选的
    labels: std.ArrayList(kit.ListOption([]const u8)) = .empty,
    picked: std.ArrayList([]const u8) = .empty,
    /// 新建的文字（复制了一份，状态释放时释放）
    owned: std.ArrayList([]u8) = .empty,
    ready: bool = false,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.cc.deinit(gpa);
        s.fits.deinit(gpa);
        s.labels.deinit(gpa);
        s.picked.deinit(gpa);
        for (s.owned.items) |t| gpa.free(t);
        s.owned.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const gpa = g.gpa();
    if (!s.ready) {
        s.cc.appendSlice(gpa, &.{ "许悠", "林小满", "赵浩然", "陈默", "韩笑", "宋知遥", "顾北辰", "沈清禾" }) catch {};
        s.fits.appendSlice(gpa, &.{ "X3 标准版", "X3 长续航", "X5 四驱" }) catch {};
        s.labels.appendSlice(gpa, &options(&.{ "紧急", "前端", "后端", "设计", "性能" })) catch {};
        s.picked.append(gpa, "紧急") catch {};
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
    {
        const f = g.field("工单标签", .{ .description = "输入没有的标签，选“新建”加进选项" });
        defer f.end();
        const r = g.multiSelect("工单标签", &s.picked, s.labels.items, .{ .creatable = true, .placeholder = "选择或新建标签" });
        // 新建的文字由 Select 保管到它的状态释放：加进选项时复制一份，已选的值也换成这一份
        if (r.created) |text| if (gpa.dupe(u8, text)) |copy| {
            s.owned.append(gpa, copy) catch {};
            s.labels.append(gpa, .{ .value = copy, .label = copy }) catch {};
            s.picked.items[s.picked.items.len - 1] = copy;
        } else |_| {};
    }
    var w: std.Io.Writer.Allocating = .init(g.core.arena());
    for (s.picked.items, 0..) |p, k| w.writer.print("{s}{s}", .{ if (k > 0) "、" else "", p }) catch {};
    _ = g.small(g.fmt("抄送 {d} 人 · 车型 {d} 个 · 标签：{s}", .{ s.cc.items.len, s.fits.items.len, if (s.picked.items.len > 0) w.written() else "无" }), .{ .tone = .muted });
}
