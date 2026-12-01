// 单选：说明写在 description，价格放在结束边（end）
const kit = @import("kit");
pub const source = @embedFile("shipping.zig");

const Shipping = enum { standard, express, pickup };
const Invoice = enum { unset, none, personal, company };

const options = [_]struct { Shipping, []const u8, []const u8, []const u8 }{
    .{ .standard, "标准快递", "3–5 天送达", "免运费" },
    .{ .express, "顺丰次日达", "明天 18:00 前", "¥12" },
    .{ .pickup, "门店自提", "今天 15:00 后可取", "免运费" },
};

const State = struct { shipping: Shipping = .express, invoice: Invoice = .unset };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const f = g.field("配送方式", .{});
        defer f.end();
        var grp = g.radioGroup(Shipping, "配送方式", &s.shipping, .{});
        defer grp.end();
        // 价格小一号（对面包在 Small 里）
        for (options) |o| _ = grp.radio(o[1], o[0], .{ .description = o[2], .end = o[3], .parts = &.{ .end = .{ .text = .{ .size = .sm } } } });
    }
    {
        const f = g.field("发票", .{ .required = true, .err = if (s.invoice == .unset) "请选择发票类型" else null });
        defer f.end();
        var grp = g.radioGroup(Invoice, "发票", &s.invoice, .{ .orientation = .horizontal });
        defer grp.end();
        _ = grp.radio("不开发票", .none, .{});
        _ = grp.radio("个人", .personal, .{});
        _ = grp.radio("企业", .company, .{});
    }
}
