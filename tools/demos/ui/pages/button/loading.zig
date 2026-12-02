// 点击后模拟一次请求，到点结束；很快完成的不换成加载指示，按钮不会闪一下
const kit = @import("kit");
pub const source = @embedFile("loading.zig");

/// 模拟的一次请求：记着结束的时刻（秒），没到就在加载
const Request = struct {
    g: *kit.Gui,
    until: *f64,

    fn of(g: *kit.Gui, salt: u64) Request {
        const r: Request = .{ .g = g, .until = g.state(f64, g.core.scopeId(salt), 0) };
        if (r.loading()) g.core.wakeAt(r.until.*); // 到点再跑一帧，按钮恢复
        return r;
    }
    fn loading(r: Request) bool {
        return r.g.input().time < r.until.*;
    }
    /// 点了就开始一次 seconds 秒的请求
    fn run(r: Request, clicked: bool, seconds: f64) void {
        if (!clicked) return;
        r.until.* = r.g.input().time + seconds;
        r.g.core.wakeAt(r.until.*);
    }
};

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on, .align_items = .center } });
        defer row.end();
        const save = Request.of(g, 1);
        save.run(g.button("保存", .{ .loading = save.loading() }).clicked, 1.5);
        const submit = Request.of(g, 2);
        submit.run(g.button("提交审核", .{ .variant = .outline, .icon = &L.send, .loading = submit.loading() }).clicked, 2);
        const del = Request.of(g, 3);
        del.run(g.button("删除", .{ .variant = .soft, .tone = .danger, .icon = &L.trash_2, .loading = del.loading() }).clicked, 1.2);
        const refresh = Request.of(g, 4);
        refresh.run(g.iconButton("刷新", &L.refresh_cw, .{ .variant = .surface, .tone = .neutral, .loading = refresh.loading() }).clicked, 1);
    }
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on, .align_items = .center } });
        defer row.end();
        const quick = Request.of(g, 5);
        quick.run(g.button("很快完成（0.1 秒）", .{ .variant = .surface, .tone = .neutral, .loading = quick.loading() }).clicked, 0.1);
        _ = g.small("不到 0.2 秒的操作不换成加载指示，按钮不会闪一下", .{ .tone = .muted });
    }
}
