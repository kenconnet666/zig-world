// 常见问题：一次只展开一项，再点可以收起；最后一项不可用
const kit = @import("kit");
pub const source = @embedFile("faq.zig");

const Faq = enum { ship, refund, invoice, member };
const State = struct { open: ?Faq = .ship };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    var card = g.card(.{ .padding = .none });
    defer card.end();
    var acc = g.accordion("常见问题", .{});
    defer acc.end();
    if (acc.item("付款后多久发货？", &s.open, Faq.ship, .{})) |c| {
        defer c.end();
        g.prose("工作日 16:00 前付款当天发货，之后的次日发货；节假日顺延。", .{});
    }
    if (acc.item("怎么申请退款？", &s.open, Faq.refund, .{})) |c| {
        defer c.end();
        g.prose("在订单详情里点“申请售后”，选择退款原因。审核通过后 1–3 个工作日原路退回，进度在我的售后里查看。", .{});
    }
    if (acc.item("可以开发票吗？", &s.open, Faq.invoice, .{})) |c| {
        defer c.end();
        g.prose("可以。下单时填写抬头与税号，电子发票会在发货后发到邮箱。", .{});
    }
    if (acc.item("会员有什么权益？", &s.open, Faq.member, .{ .disabled = true })) |c| {
        defer c.end();
        g.prose("会员计划正在调整，敬请期待。", .{});
    }
}
