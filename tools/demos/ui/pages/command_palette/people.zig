// 任意数据：后端数据换成选项（姓名是文字、邮箱放在说明里一起能搜、团队是分组）；自己的触发按钮，不注册快捷键
const kit = @import("kit");
pub const source = @embedFile("people.zig");

const Person = struct { id: []const u8, name: []const u8, email: []const u8, team: []const u8 };
const people = [_]Person{
    .{ .id = "zyh", .name = "周一航", .email = "yihang@example.com", .team = "设计中心" },
    .{ .id = "lxm", .name = "林小满", .email = "xiaoman@example.com", .team = "前端" },
    .{ .id = "cm", .name = "陈默", .email = "chenmo@example.com", .team = "后端" },
    .{ .id = "xy", .name = "许悠", .email = "xuyou@example.com", .team = "产品" },
    .{ .id = "wq", .name = "王晴", .email = "wangqing@example.com", .team = "市场" },
    .{ .id = "zhr", .name = "赵浩然", .email = "haoran@example.com", .team = "前端" },
};
const items = blk: {
    var out: [people.len]kit.ListOption(usize) = undefined;
    for (people, &out, 0..) |p, *o, i| o.* = .{ .value = i, .label = p.name, .description = p.email, .group = p.team };
    break :blk out;
};

const State = struct { open: bool = false, mentioned: ?usize = null };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
    defer col.end();
    if (kit.button.button(g, "提及成员", .{ .variant = .soft, .icon = &kit.lucide.at_sign }).clicked) s.open = true;
    if (g.commandPalette(&s.open, &items, .{ .hotkey = .{}, .trigger = false, .label = "提及成员", .placeholder = "输入姓名或邮箱" }).picked) |i| s.mentioned = i;
    if (s.mentioned) |i| {
        _ = g.small(g.core.fmt("已提及 @{s}（{s}）", .{ people[i].name, people[i].team }), .{ .tone = .muted });
    } else _ = g.small("还没有提及谁", .{ .tone = .muted });
}
