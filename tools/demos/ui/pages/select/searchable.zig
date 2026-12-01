// 选项多时：searchable 在弹出层顶部放搜索框，输入就过滤；已选的项被过滤掉了，触发框里照样显示
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("searchable.zig");

// 六十家虚构的供应商，按地区分组
const regions = [_][]const u8{ "华东", "华北", "华南", "西南", "东北", "海外" };
const kinds = [_][]const u8{ "塑胶", "五金", "钣金", "标准件", "密封件", "线束", "液压", "涂装", "铸锻", "电子" };
const stems = [_][]const u8{ "甲", "乙", "丙", "丁", "戊", "己", "庚", "辛", "壬", "癸" };

const suppliers = blk: {
    @setEvalBranchQuota(100_000);
    var out: [regions.len * kinds.len]kit.ListOption([]const u8) = undefined;
    for (regions, 0..) |region, r| for (kinds, 0..) |kind, k| {
        out[r * kinds.len + k] = .{
            .value = std.fmt.comptimePrint("S{d}{d}", .{ r, k }),
            .label = region ++ kind ++ "供应商" ++ stems[k],
            .description = std.fmt.comptimePrint("供应商代码 S-{d}", .{202600 + r * 10 + k}),
            .group = region,
        };
    };
    break :blk out;
};

const State = struct {
    supplier: []const u8 = "S00",
    partners: std.ArrayList([]const u8) = .empty,
    ready: bool = false,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.partners.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (!s.ready) {
        s.partners.appendSlice(g.gpa(), &.{ "S13", "S51" }) catch {};
        s.ready = true;
    }
    const grid = g.grid(.{ .layout = .{ .min_item = .item_lg, .gap = .md } });
    defer grid.end();
    {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
        defer col.end();
        {
            const f = g.field("涉及供应商", .{ .description = "六十个选项：打开后直接输入“密封”试试" });
            defer f.end();
            _ = g.select("涉及供应商", &s.supplier, &suppliers, .{ .searchable = true });
        }
        _ = g.small(g.fmt("值：{s}", .{s.supplier}), .{ .tone = .muted });
    }
    const f = g.field("第二供应商（多选）", .{});
    defer f.end();
    _ = g.multiSelect("第二供应商", &s.partners, &suppliers, .{ .searchable = true, .clearable = true });
}
