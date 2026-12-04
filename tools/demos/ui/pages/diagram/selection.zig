// 选择与框选：drag_mode = select 时拖动空白处框选（滚轮平移、Ctrl + 滚轮缩放），按住 Shift / Ctrl 点选加选；
// 选择存在 State 里（nodes、edges），侧栏列出选中的。
// 连线没给折线时画成两个节点之间的直线，label 写月供货量。节点按类型换图标与色调（DiagramNode 的 icon、tone），
// 类型只写进读屏名称（Node.label）
const kit = @import("kit");
const ui = @import("ui");
pub const source = @embedFile("selection.zig");
const D = kit.diagram;
const L = kit.lucide;

const Kind = enum { supplier, factory, warehouse };
const Site = struct { name: []const u8, kind: Kind };

const sites = [_]Site{
    .{ .name = "供应商甲", .kind = .supplier }, .{ .name = "供应商乙", .kind = .supplier }, .{ .name = "供应商丙", .kind = .supplier },
    .{ .name = "一号工厂", .kind = .factory },    .{ .name = "二号工厂", .kind = .factory },
    .{ .name = "华东仓", .kind = .warehouse },    .{ .name = "华南仓", .kind = .warehouse },
};

fn node(i: u64, x: f32, y: f32, label: []const u8) D.Node {
    return .{ .id = i, .x = x, .y = y, .width = 132, .height = 52, .label = label };
}

const nodes = [_]D.Node{
    node(1, 0, 0, "供应商甲，供应商"), node(2, 0, 120, "供应商乙，供应商"), node(3, 0, 240, "供应商丙，供应商"),
    node(4, 260, 50, "一号工厂，工厂"),       node(5, 260, 190, "二号工厂，工厂"),
    node(6, 520, 50, "华东仓，仓库"),         node(7, 520, 190, "华南仓，仓库"),
};

const volumes = [_]u32{ 1200, 800, 600, 1500, 1800, 200, 2100 };
const edges = [_]D.Edge{
    .{ .id = 14, .from = 1, .to = 4, .label = "1,200 件/月" },
    .{ .id = 24, .from = 2, .to = 4, .label = "800 件/月" },
    .{ .id = 25, .from = 2, .to = 5, .label = "600 件/月" },
    .{ .id = 35, .from = 3, .to = 5, .label = "1,500 件/月" },
    .{ .id = 46, .from = 4, .to = 6, .label = "1,800 件/月" },
    .{ .id = 47, .from = 4, .to = 7, .label = "200 件/月" },
    .{ .id = 57, .from = 5, .to = 7, .label = "2,100 件/月" },
};

fn look(k: Kind) struct { icon: *const ui.Vector, tone: kit.status_dot.Tone } {
    return switch (k) {
        .supplier => .{ .icon = &L.truck, .tone = .info },
        .factory => .{ .icon = &L.factory, .tone = .accent },
        .warehouse => .{ .icon = &L.warehouse, .tone = .success },
    };
}

fn nameOf(id: u64) []const u8 {
    return sites[id - 1].name;
}

pub fn demo(g: *kit.Gui) void {
    const view = g.state(D.State, g.core.scopeId(0), .{});
    const row = g.flex(.{ .layout = .{ .gap = .lg, .align_items = .start, .width = .fill } });
    defer row.end();
    {
        const main = g.flex(.{ .grow = true, .layout = .{ .direction = .column, .min_width = .none } });
        defer main.end();
        var d = g.diagram("供货网络", &nodes, &edges, view, .{ .fit_view = true, .selectable = true, .drag_mode = .select, .selection_mode = .partial, .height_px = 352 });
        defer d.end();
        while (d.next()) |n| {
            const lk = look(sites[n.index].kind);
            g.diagramNode(.{ .icon = lk.icon, .title = sites[n.index].name, .tone = lk.tone, .@"align" = .start });
        }
        d.controls(.{});
    }
    var c = g.card(.{ .title = "选中的", .raw = .{ .width_px = 256 } });
    defer c.end();
    if (view.nodes.items.len + view.edges.items.len == 0) {
        _ = g.text("点节点或连线；拖动空白处框选，Ctrl + A 全选，Esc 清空", .{ .tone = .muted, .size = .sm });
        return;
    }
    {
        var list = g.itemList("选中的节点与连线", .{ .density = .compact });
        defer list.end();
        for (view.nodes.items) |id| {
            _ = g.core.key(id);
            var it = list.item(nameOf(id), .{});
            _ = it.end();
        }
        for (view.edges.items) |id| for (edges, 0..) |e, i| if (e.id == id) {
            _ = g.core.key(0xE000 + id);
            var it = list.item(g.core.fmt("{s} → {s}", .{ nameOf(e.from), nameOf(e.to) }), .{ .description = g.core.fmt("{d} 件/月", .{volumes[i]}) });
            _ = it.end();
        };
    }
    if (g.button("清空", .{ .size = .sm, .variant = .soft }).clicked) view.clearSelection();
}
