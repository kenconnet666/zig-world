// 宽度档位；页脚里起始边放勾选框、结束边放按钮
const kit = @import("kit");
pub const source = @embedFile("terms.zig");

const sections = [_][2][]const u8{
    .{ "一、服务内容", "本服务为用户提供在线组件库文档、示例与代码演练场。我们会不断改进服务，可能增加或调整部分功能。" },
    .{ "二、账号", "你需要对账号下的全部活动负责。发现账号被盗用时，请立即联系我们。" },
    .{ "三、隐私", "我们只收集提供服务所必需的信息，不会向第三方出售你的个人信息。详见隐私政策。" },
    .{ "四、内容", "你在演练场里写的代码归你所有。分享链接只把代码编码在地址里，不经过我们的服务器。" },
    .{ "五、责任限制", "示例代码按原样提供。用于生产环境前，请自行评估其适用性与安全性。" },
    .{ "六、变更", "条款更新时，我们会提前 30 天在站内公告。继续使用即视为同意更新后的条款。" },
};

const State = struct { open: bool = false, size: kit.dialog.Size = .md, agreed: bool = false };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .align_items = .start } });
    defer col.end();
    {
        // 宽度档位（对面是 ToggleGroup）
        const grp = g.buttonGroup(.{ .size = .sm, .variant = .outline, .tone = .neutral });
        defer grp.end();
        inline for (.{ .xs, .sm, .md, .lg }) |v| {
            if (g.button(@tagName(v), .{ .variant = if (s.size == v) .soft else .outline, .tone = if (s.size == v) .accent else .neutral }).clicked) s.size = v;
        }
    }
    if (g.button(g.core.fmt("阅读用户协议（size=\"{t}\"）", .{s.size}), .{ .variant = .outline }).clicked) s.open = true;
    var d = g.dialog("用户协议", &s.open, .{ .size = s.size, .description = "更新于 2026 年 10 月 1 日" }) orelse return;
    defer d.end();
    {
        const body = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
        defer body.end();
        for (sections) |sec| {
            const c = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
            defer c.end();
            _ = g.heading(3, sec[0], .{ .size = .md });
            g.prose(sec[1], .{ .size = .sm });
        }
    }
    d.footer();
    const row = g.flex(.{ .grow = true, .layout = .{ .align_items = .center, .justify = .between, .gap = .md, .wrap = .on } });
    defer row.end();
    _ = g.checkbox("我已阅读并同意", &s.agreed, .{});
    if (g.button("继续", .{ .disabled = !s.agreed }).clicked) s.open = false;
}
