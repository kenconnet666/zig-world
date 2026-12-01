// 点击打开的弹出框：分享（带箭头）、筛选（里面的“应用”从里面关掉）
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("share.zig");

const statuses = [_][]const u8{ "待付款", "备货中", "已发货", "已完成", "已退款" };

const State = struct {
    sharing: bool = false,
    filtering: bool = false,
    comments: bool = true,
    picked: [statuses.len]bool = .{ true, true, false, false, false },
    applied: [statuses.len]bool = .{ true, true, false, false, false },
    link: std.ArrayList(u8) = .empty,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.link.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.link.items.len == 0) s.link.appendSlice(g.core.gpa, "https://example.com/s/q3-report") catch {};
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on } });
        defer row.end();
        const share = g.button("分享", .{ .icon = &L.share_2 });
        if (g.popover(share, &s.sharing, .{ .arrow = true })) |p| {
            defer p.end();
            const c = g.flex(.{ .layout = .{ .direction = .column, .gap = .md }, .raw = .{ .width_px = 20 * 16 } });
            defer c.end();
            _ = g.strong("分享“第三季度报告”", .{});
            {
                const r = g.flex(.{ .layout = .{ .gap = .xs } });
                defer r.end();
                _ = g.textField("分享链接", &s.link, .{});
                _ = g.copyButton(s.link.items, .{});
            }
            _ = g.switch_("允许查看者评论", &s.comments, .{});
        }
        var n: usize = 0;
        for (s.applied) |v| n += @intFromBool(v);
        const label = if (n > 0) g.core.fmt("订单状态（{d}）", .{n}) else "订单状态";
        const filter = g.button(label, .{ .variant = .outline, .tone = .neutral, .icon = &L.funnel });
        if (g.popover(filter, &s.filtering, .{})) |p| {
            defer p.end();
            const c = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
            defer c.end();
            {
                const grp = g.checkboxGroup("订单状态", .{});
                defer grp.end();
                for (statuses, &s.picked) |name, *v| _ = g.checkbox(name, v, .{});
            }
            const r = g.flex(.{ .layout = .{ .gap = .sm, .justify = .end } });
            defer r.end();
            if (g.button("清空", .{ .size = .sm, .variant = .ghost, .tone = .neutral }).clicked) s.picked = @splat(false);
            if (g.button("应用", .{ .size = .sm }).clicked) {
                s.applied = s.picked;
                p.close();
            }
        }
    }
    var buf: [128]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    var any = false;
    for (statuses, s.applied) |name, v| if (v) {
        if (any) w.writeAll("、") catch {};
        w.writeAll(name) catch {};
        any = true;
    };
    _ = g.text(g.core.fmt("筛选：{s}", .{if (any) w.buffered() else "全部状态"}), .{ .size = .sm, .tone = .muted });
}
