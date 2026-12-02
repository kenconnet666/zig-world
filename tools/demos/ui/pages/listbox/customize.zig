// 一块区域里的选项列表统一换样子：provider 里改 listbox 的部件（选项、勾、分组标题）
const kit = @import("kit");
pub const source = @embedFile("customize.zig");

const plans = [_]kit.ListOption([]const u8){
    .{ .value = "free", .label = "免费版", .group = "个人" },
    .{ .value = "pro", .label = "专业版", .group = "个人" },
    .{ .value = "team", .label = "团队版", .group = "企业" },
    .{ .value = "custom", .label = "私有部署", .group = "企业" },
};

/// 胶囊形的选项、已选的浅底、成功色的勾、强调色的分组标题（叠在各部件自己的样式之后）
const rounded: kit.Patch = .{ .listbox = .{ .parts = &.{
    .option = .{ .look = .{ .radius = .{ .all = .full } }, .layout = .{ .padding = .{ .x = .md } }, .states = .{ .selected = .{ .background = .accent_soft } } },
    .check = .{ .look = .{ .foreground = .success } },
    .group_label = .{ .look = .{ .foreground = .accent_text } },
} } };

const State = struct { a: ?[]const u8 = "pro", b: ?[]const u8 = "pro" };

fn sample(g: *kit.Gui, value: *?[]const u8) void {
    var lb = g.listbox("套餐", value, &plans, .{});
    _ = lb.end();
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const grid = g.grid(.{ .layout = .{ .gap = .md }, .raw = .{ .min_item_em = 14 * 16.0 / 15.0 } });
    defer grid.end();
    {
        var c = g.card(.{ .padding = .sm });
        defer c.end();
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer col.end();
        _ = g.small("默认", .{ .tone = .muted });
        sample(g, &s.a);
    }
    const p = g.provider(rounded);
    defer p.end();
    var c = g.card(.{ .padding = .sm });
    defer c.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    _ = g.small("provider 里统一定制", .{ .tone = .muted });
    sample(g, &s.b);
}
