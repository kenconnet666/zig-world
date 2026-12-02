// 头像组：超过 max 的折叠成“+N”；只拿到一部分时用 total 算；头像的大小随组的 size
const kit = @import("kit");
const photos = @import("photos.zig");
pub const source = @embedFile("group.zig");

fn members(g: *kit.Gui, grp: *kit.avatar.group.Scope, from: usize, to: usize) void {
    for (from..to) |i| if (grp.next()) {
        _ = g.core.key(@as(u64, i));
        _ = g.avatar(photos.members[i].name, .{ .image = photos.photo(i) });
    };
}

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        var c = g.card(.{});
        defer c.end();
        const row = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between, .gap = .md, .wrap = .on } });
        defer row.end();
        {
            const t = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
            defer t.end();
            _ = g.strong("官网改版", .{});
            _ = g.small("7 位协作者 · 2 小时前更新", .{ .tone = .muted });
        }
        var grp = g.avatarGroup("协作者", .{ .max = 4 });
        defer grp.end();
        members(g, &grp, 0, photos.members.len);
    }
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .lg, .wrap = .on } });
        defer row.end();
        {
            var grp = g.avatarGroup("点赞的人", .{ .size = .sm, .max = 3, .total = 128 });
            defer grp.end();
            members(g, &grp, 0, 3);
        }
        _ = g.small("只拿到了 3 位，total 是 128：显示“+125”", .{ .tone = .muted });
    }
    var grp = g.avatarGroup("评审人", .{ .size = .lg });
    defer grp.end();
    members(g, &grp, 1, 5);
}
