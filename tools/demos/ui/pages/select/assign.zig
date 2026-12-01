// 选项是 ListOption（值、文字、图标、说明、分组、不可用），值可以是枚举、字符串……；可空的值有占位文字、可以清空
const kit = @import("kit");
pub const source = @embedFile("assign.zig");

const L = kit.lucide;
const Kind = enum { bug, feature, chore, question };

const types = [_]kit.ListOption(Kind){
    .{ .value = .bug, .label = "缺陷", .icon = &L.bug, .description = "功能不符合预期" },
    .{ .value = .feature, .label = "需求", .icon = &L.lightbulb, .description = "新功能或改进" },
    .{ .value = .chore, .label = "杂项", .icon = &L.wrench, .description = "依赖升级、重构" },
    .{ .value = .question, .label = "咨询", .icon = &L.circle_dot, .disabled = true },
};

const members = [_]kit.ListOption([]const u8){
    .{ .value = "zyh", .label = "周一航", .group = "设计" },
    .{ .value = "xy", .label = "许悠", .group = "设计" },
    .{ .value = "lxm", .label = "林小满", .group = "前端" },
    .{ .value = "zhr", .label = "赵浩然", .group = "前端" },
    .{ .value = "cm", .label = "陈默", .group = "后端" },
};

const State = struct { kind: Kind = .bug, assignee: ?[]const u8 = "lxm" };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const grid = g.grid(.{ .layout = .{ .min_item = .item_md, .gap = .md } });
        defer grid.end();
        {
            const f = g.field("类型", .{});
            defer f.end();
            _ = g.select("类型", &s.kind, &types, .{});
        }
        const f = g.field("负责人", .{});
        defer f.end();
        _ = g.select("负责人", &s.assignee, &members, .{ .placeholder = "未分配", .clearable = true });
    }
    _ = g.small(g.fmt("{s} · {s}", .{ @tagName(s.kind), s.assignee orelse "未分配" }), .{ .tone = .muted });
}
