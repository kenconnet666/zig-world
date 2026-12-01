// 悬停或聚焦链接时弹出资料卡：卡片里能放按钮（键盘 Tab 进入）
const kit = @import("kit");
pub const source = @embedFile("profile.zig");

const Person = struct { name: []const u8, handle: []const u8, bio: []const u8, city: []const u8, joined: []const u8, followers: []const u8 };
const yihang: Person = .{ .name = "周一航", .handle = "@yihang", .bio = "交互设计师，做了八年工具类产品。喜欢把复杂的事讲简单。", .city = "上海", .joined = "2019 年加入", .followers = "1,284" };
const xiaoman: Person = .{ .name = "林小满", .handle = "@xiaoman", .bio = "前端工程师，zig-world 组件库的维护者之一。", .city = "杭州", .joined = "2021 年加入", .followers = "3,096" };

fn mention(g: *kit.Gui, p: Person) void {
    const L = kit.lucide;
    const r = g.link(p.handle, .{});
    const c = g.hoverCard(r, .{}) orelse return;
    defer c.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        const top = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between, .gap = .md } });
        defer top.end();
        _ = g.avatar(p.name, .{});
        _ = g.button("关注", .{ .size = .sm, .variant = .soft });
    }
    {
        const who = g.flex(.{ .layout = .{ .direction = .column } });
        defer who.end();
        _ = g.strong(p.name, .{});
        _ = g.text(p.handle, .{ .size = .sm, .tone = .muted });
    }
    g.prose(p.bio, .{ .size = .sm });
    const meta = g.flex(.{ .layout = .{ .gap = .md, .wrap = .on }, .text = .{ .size = .sm } });
    defer meta.end();
    inline for (.{ .{ &L.map_pin, p.city }, .{ &L.calendar_days, p.joined } }) |it| {
        const m = g.flex(.{ .layout = .{ .gap = .xs, .align_items = .center } });
        defer m.end();
        _ = g.icon(it[0], .{ .tone = .muted });
        _ = g.text(it[1], .{ .tone = .muted });
    }
    _ = g.text(g.core.fmt("{s} 关注者", .{p.followers}), .{ .tone = .muted });
}

pub fn demo(g: *kit.Gui) void {
    // 段落里的文字和链接（链接还不能跟着段落折行，先用一行横排）
    const row = g.flex(.{ .layout = .{ .align_items = .center, .wrap = .on } });
    defer row.end();
    _ = g.text("这一版的设计由 ", .{});
    mention(g, yihang);
    _ = g.text(" 负责，组件实现与文档是 ", .{});
    mention(g, xiaoman);
    _ = g.text(" 做的。把指针停在名字上，或用 Tab 聚焦它，就能看到资料卡。", .{});
}
