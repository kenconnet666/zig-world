// 收件箱有独立的键盘焦点与滚动位置；选择一封信不会重置视口。
const kit = @import("kit");
pub const source = @embedFile("inbox.zig");

const senders = [_][]const u8{ "林小满", "周一航", "陈默", "许悠", "王晴", "赵浩然", "孙思远", "李雨桐" };
const subjects = [_][]const u8{ "首页改版的设计稿更新了，麻烦看一下", "下周一的评审会改到下午三点", "发票已经寄出，单号见附件", "接口文档补好了，有问题随时找我", "团建报名今天截止", "服务器续费提醒" };

pub fn demo(g: *kit.Gui) void {
    const open = g.state(usize, g.core.scopeId(0), 0);
    var card = g.card(.{ .padding = .none });
    defer card.end();
    const area = g.scrollArea(.{ .raw = .{ .height_px = 320 }, .a11y = .{ .role = .region, .label = "收件箱" } });
    defer area.end();
    var list = g.itemList("邮件", .{ .divided = true, .inset = .md });
    defer list.end();
    for (0..24) |i| {
        const sender = senders[i % senders.len];
        _ = g.key(i);
        var row = list.item(sender, .{ .description = subjects[i % subjects.len], .action = .button, .selected = i == open.* });
        if (row.start()) |start| {
            defer start.end();
            _ = g.avatar(sender, .{ .size = .sm });
        }
        if (row.trailing()) |end| {
            defer end.end();
            _ = g.small(g.fmt("{d:0>2}:{d:0>2}", .{ 18 - i / 3, (i * 17) % 60 }), .{ .tone = .muted });
        }
        if (row.end().clicked) open.* = i;
    }
}
