// 已选的筛选条件：每个标签可以移除，“恢复”放回全部
const kit = @import("kit");
pub const source = @embedFile("tag_removable.zig");

const initial = [_]struct { []const u8, kit.tag.Tone }{
    .{ "价格：100–500 元", .accent },
    .{ "品牌：小米", .neutral },
    .{ "品牌：华为", .neutral },
    .{ "有货", .success },
    .{ "包邮", .info },
    .{ "评分 4.5 以上", .warning },
};
const State = struct { kept: [initial.len]bool = @splat(true) };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    var n: usize = 0;
    for (s.kept) |k| n += @intFromBool(k);
    var card = g.card(.{});
    defer card.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between, .gap = .sm } });
        defer row.end();
        _ = g.strong(g.core.fmt("已选筛选条件（{d}）", .{n}), .{});
        if (g.button("恢复", .{ .size = .sm, .variant = .ghost, .icon = &kit.lucide.rotate_ccw, .disabled = n == initial.len }).clicked) s.kept = @splat(true);
    }
    const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on } });
    defer row.end();
    for (initial, 0..) |f, i| if (s.kept[i]) {
        _ = g.core.key(@as(u64, i));
        if (g.tag(f[0], .{ .tone = f[1], .radius = .full, .removable = true }).removed) s.kept[i] = false;
    };
    if (n == 0) _ = g.text("没有筛选条件，显示全部商品", .{ .size = .sm, .tone = .muted });
}
