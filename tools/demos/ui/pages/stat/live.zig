// 实时指标：每 2 秒推一个新值，数值滚动到新值，变化量与上一次比较；下面是最近 12 次的柱，最新的一根实色
const std = @import("std");
const kit = @import("kit");
const ui = @import("ui");
pub const source = @embedFile("live.zig");

const L = kit.lucide;
const Metric = struct { label: []const u8, icon: *const ui.Vector, unit: []const u8, spread: f64, history: [12]f64 };

fn seed(base: f64, spread: f64) [12]f64 {
    var h: [12]f64 = undefined;
    for (&h, 0..) |*v, i| v.* = @round(base + @sin(@as(f64, @floatFromInt(i))) * spread);
    return h;
}

const State = struct {
    running: bool = true,
    next: f64 = 2,
    rng: std.Random.DefaultPrng = .init(7),
    metrics: [4]Metric = .{
        .{ .label = "在线人数", .icon = &L.users, .unit = "人", .spread = 180, .history = seed(3260, 180) },
        .{ .label = "每分钟订单", .icon = &L.shopping_cart, .unit = "单", .spread = 12, .history = seed(86, 12) },
        .{ .label = "接口 QPS", .icon = &L.activity, .unit = "次/秒", .spread = 90, .history = seed(1420, 90) },
        .{ .label = "平均延迟", .icon = &L.gauge, .unit = "ms", .spread = 14, .history = seed(118, 14) },
    },
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const now = g.input().time;
    if (s.running) {
        if (now >= s.next) {
            s.next = now + 2;
            for (&s.metrics) |*m| {
                const last = m.history[11];
                std.mem.copyForwards(f64, m.history[0..11], m.history[1..12]);
                m.history[11] = @max(0, @round(last + (s.rng.random().float(f64) - 0.5) * m.spread));
            }
        }
        g.core.wakeAt(s.next);
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .md, .align_items = .center, .wrap = .on } });
        defer row.end();
        if (g.switch_("每 2 秒刷新", &s.running, .{}).clicked) s.next = now + 2;
        _ = g.small("数值滚动到新值，变化量与上一次比较", .{ .tone = .muted });
    }
    const grid = g.grid(.{ .layout = .{ .gap = .md, .balanced = .on }, .raw = .{ .min_item_em = 15 } });
    defer grid.end();
    for (&s.metrics, 0..) |*m, i| {
        _ = g.core.key(@as(u64, i));
        const value = m.history[11];
        const previous = m.history[10];
        var card = g.card(.{});
        defer card.end();
        var st = g.stat(m.label, .{ .value = value, .unit = m.unit, .icon = m.icon, .change = if (previous != 0) (value - previous) / previous else 0, .change_label = "较上次", .invert_change = std.mem.eql(u8, m.label, "平均延迟") });
        defer st.end();
        st.body();
        bars(g, &m.history);
    }
}

/// 最近 12 次的柱：从略低于最小值的地方起（值都在几千上下时起伏才看得出），最新的一根实色；装饰性
fn bars(g: *kit.Gui, h: *const [12]f64) void {
    var lo = h[0];
    var hi = h[0];
    for (h) |v| {
        lo = @min(lo, v);
        hi = @max(hi, v);
    }
    const base = lo - (hi - lo) / 3;
    const row = g.flex(.{ .layout = .{ .align_items = .end, .gap = .xxs, .width = .fill }, .raw = .{ .height_px = 32 }, .a11y = .{ .hidden = .on } });
    defer row.end();
    for (h, 0..) |v, i| {
        const k: f32 = @floatCast(if (hi > base) (v - base) / (hi - base) else 1);
        g.flex(.{ .layout = .{ .grow = .on }, .look = .{ .background = if (i == 11) .accent else .accent_soft, .radius = .{ .all = .xs } }, .raw = .{ .height_px = @max(2, 32 * k) } }).end();
    }
}
