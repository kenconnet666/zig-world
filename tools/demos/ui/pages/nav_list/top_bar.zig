// 后台的顶栏导航：有子项的是下拉菜单，待办带角标；拖动滑块把顶栏变窄，放不下的项收进“更多”
const kit = @import("kit");
pub const source = @embedFile("top_bar.zig");
const L = kit.lucide;
const Item = kit.nav_bar.Item;

const Page = enum { home, po, quote, contract, suppliers, stock, logistics, monthly, quarterly, settings };
const State = struct { width: f32 = 100, page: Page = .home };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const p = s.page;
    const items = [_]Item{
        .{ .label = "工作台", .icon = &L.house, .current = p == .home },
        .{ .label = "采购", .icon = &L.shopping_cart, .children = &.{
            .{ .label = "采购单", .current = p == .po },
            .{ .label = "询价比价", .current = p == .quote },
            .{ .label = "合同", .current = p == .contract },
        } },
        .{ .label = "供应商", .icon = &L.users, .current = p == .suppliers },
        .{ .label = "库存", .icon = &L.boxes, .current = p == .stock },
        .{ .label = "物流", .icon = &L.truck, .badge = 3, .current = p == .logistics },
        .{ .label = "报表", .icon = &L.chart_column, .children = &.{
            .{ .label = "销售月报", .current = p == .monthly },
            .{ .label = "季度复盘", .current = p == .quarterly },
        } },
        .{ .label = "设置", .icon = &L.wrench, .current = p == .settings },
    };
    // 点了哪一项：按它在表里的位置换算成页（也可以比较 label）
    const pages = [_]Page{ .home, .suppliers, .stock, .logistics, .settings };
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const f = g.field(g.fmt("顶栏宽度：{d}%", .{s.width}), .{});
        defer f.end();
        _ = g.slider("顶栏宽度", &s.width, .{ .min = 30, .max = 100 });
    }
    {
        var card = g.card(.{ .padding = .xs, .raw = .{ .width_pct = s.width } });
        defer card.end();
        if (g.navBar("主导航", &items, .{})) |it| {
            const tops = [_]usize{ 0, 2, 3, 4, 6 };
            for (tops, pages) |k, pg| if (it == &items[k]) {
                s.page = pg;
            };
            const subs = [_]struct { *const Item, Page }{
                .{ &items[1].children[0], .po },     .{ &items[1].children[1], .quote },
                .{ &items[1].children[2], .contract }, .{ &items[5].children[0], .monthly },
                .{ &items[5].children[1], .quarterly },
            };
            for (subs) |e| if (it == e[0]) {
                s.page = e[1];
            };
        }
    }
    _ = g.small(g.fmt("当前页：{t}（当前页由应用写在项的 current 上）", .{s.page}), .{ .tone = .muted });
}
