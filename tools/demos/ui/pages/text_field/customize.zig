// 一块区域里的输入框统一换外观：文本框、数字框、下拉共用输入框的外壳，一起跟着变；框上显式写的仍然优先
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("customize.zig");

const City = enum { beijing, shanghai, guangzhou };
const cities = [_]kit.ListOption(City){ .{ .value = .beijing, .label = "北京" }, .{ .value = .shanghai, .label = "上海" }, .{ .value = .guangzhou, .label = "广州" } };

const Sample = struct {
    keyword: std.ArrayList(u8) = .empty,
    explicit: std.ArrayList(u8) = .empty,
    count: ?f64 = 3,
    city: City = .shanghai,

    fn deinit(s: *Sample, gpa: std.mem.Allocator) void {
        s.keyword.deinit(gpa);
        s.explicit.deinit(gpa);
    }
};

fn sample(g: *kit.Gui, s: *Sample) void {
    if (s.explicit.items.len == 0) s.explicit.appendSlice(g.gpa(), "radius=md") catch {};
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    _ = g.textField("搜索", &s.keyword, .{ .icon = &kit.lucide.search, .placeholder = "搜索" });
    {
        const grid = g.grid(.{ .raw = .{ .grid_columns = 2 }, .layout = .{ .gap = .sm } });
        defer grid.end();
        _ = g.numberField("数量", &s.count, .{ .min = 1 });
        _ = g.select("城市", &s.city, &cities, .{});
    }
    const f = g.field("显式写的优先", .{});
    defer f.end();
    _ = g.textField("显式写的优先", &s.explicit, .{ .radius = .md });
}

const State = struct {
    plain: Sample = .{},
    rounded: Sample = .{},
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.plain.deinit(gpa);
        s.rounded.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const grid = g.grid(.{ .raw = .{ .min_item_em = 16 }, .layout = .{ .gap = .md } });
    defer grid.end();
    {
        var card = g.card(.{ .padding = .sm });
        defer card.end();
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer col.end();
        _ = g.small("默认", .{ .tone = .muted });
        sample(g, &s.plain);
    }
    {
        // 文本框的外壳：浅底、胶囊圆角，前置图标用强调色；数字框、下拉用同一个外壳配方，各自的参数一起写
        const p = g.provider(.{
            .text_field = .{ .variant = .soft, .radius = .full, .parts = &.{ .icon = .{ .look = .{ .foreground = .accent_text } } } },
            .number_field = .{ .variant = .soft, .radius = .full },
            .select = .{ .variant = .soft, .radius = .full },
        });
        defer p.end();
        var card = g.card(.{ .padding = .sm });
        defer card.end();
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer col.end();
        _ = g.small("provider 里统一的输入框外观", .{ .tone = .muted });
        sample(g, &s.rounded);
    }
}
