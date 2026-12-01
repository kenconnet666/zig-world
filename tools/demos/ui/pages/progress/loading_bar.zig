// 模拟一个后台系统换页：切标签后加载条走起来，数据回来时走满淡出；“财务报表”那页会加载失败（危险色）。
// 加载条平时放在窗口的根节点里、贴着顶边；这里放进示例卡片的顶上
const kit = @import("kit");
pub const source = @embedFile("loading_bar.zig");

const Page = enum { orders, stock, report, quick };
const Info = struct { label: []const u8, delay: f64, rows: []const []const u8, fails: bool = false };
const pages = [_]Info{
    .{ .label = "订单列表", .delay = 0.9, .rows = &.{ "SO-24101 华东仓 已发货", "SO-24102 华南仓 待出库" } },
    .{ .label = "库存台账", .delay = 1.6, .rows = &.{ "A-12 轴承 312 件", "B-07 密封圈 1 280 件" } },
    .{ .label = "财务报表", .delay = 1.2, .rows = &.{}, .fails = true },
    .{ .label = "个人设置", .delay = 0.12, .rows = &.{ "通知：仅提及我", "语言：简体中文" } },
};
const Status = enum { ready, loading, failed };
const State = struct { bar: kit.LoadingBar = .{}, current: Page = .orders, shown: Page = .orders, status: Status = .ready, due: ?f64 = null };

fn load(s: *State, now: f64) void {
    s.status = .loading;
    s.bar.start();
    s.due = now + pages[@intFromEnum(s.current)].delay;
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const now = g.input().time;
    if (s.current != s.shown) {
        s.shown = s.current;
        load(s, now);
    }
    if (s.due) |t| if (now >= t) {
        s.due = null;
        const fails = pages[@intFromEnum(s.current)].fails;
        s.status = if (fails) .failed else .ready;
        if (fails) s.bar.@"error"() else s.bar.finish();
    } else g.core.wakeAt(t);
    const page = pages[@intFromEnum(s.current)];

    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        var card = g.card(.{ .padding = .none, .layout = .{ .overflow = .clip } });
        defer card.end();
        g.loadingBar(&s.bar, .{});
        const body = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .padding = .{ .all = .lg } } });
        defer body.end();
        {
            var t = g.tabs(Page, &s.current, .{ .label = "页面" });
            defer t.end();
            inline for (@typeInfo(Page).@"enum".field_names, 0..) |name, i| _ = t.tab(pages[i].label, @field(Page, name), .{});
        }
        const content = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs }, .a11y = .{ .busy = if (s.status == .loading) .on else .unset }, .raw = .{ .min_height_em = 4.5 } });
        defer content.end();
        switch (s.status) {
            .loading => _ = g.small(g.core.fmt("正在加载{s}…", .{page.label}), .{ .tone = .muted }),
            .failed => {
                const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm } });
                defer row.end();
                _ = g.badge("加载失败", .{ .tone = .danger, .variant = .soft, .size = .xs });
                _ = g.small("服务器没有响应，请稍后重试", .{ .tone = .muted });
                if (g.button("重试", .{ .size = .xs, .variant = .ghost }).clicked) load(s, now);
            },
            .ready => for (page.rows, 0..) |r, i| {
                _ = g.core.key(@as(u64, i));
                _ = g.text(r, .{ .size = .sm });
            },
        }
    }
    const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm, .wrap = .on } });
    defer row.end();
    _ = g.small("手动控制：", .{ .tone = .muted });
    if (g.button("start()", .{ .size = .sm, .variant = .soft }).clicked) s.bar.start();
    if (g.button("finish()", .{ .size = .sm, .variant = .soft }).clicked) s.bar.finish();
    if (g.button("error()", .{ .size = .sm, .variant = .soft, .tone = .danger }).clicked) s.bar.@"error"();
    _ = g.small("“个人设置”0.12 秒就好，不显示加载条", .{ .tone = .muted });
}
