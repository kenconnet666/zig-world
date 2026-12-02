// 四种色调的结果页：换色调，图标、颜色、文案跟着换；说明下面可以再放内容，最后是操作
const kit = @import("kit");
pub const source = @embedFile("results.zig");

const Tone = kit.result.Tone;
const results = [_]struct { Tone, []const u8, []const u8, []const u8, []const u8 }{
    .{ .success, "成功", "提交成功", "审核结果会在 1 个工作日内通过邮件通知你。", "返回列表" },
    .{ .danger, "失败", "支付失败", "银行卡余额不足，订单已保留 30 分钟。", "换一张卡" },
    .{ .warning, "警告", "需要补充资料", "营业执照照片不清晰，请重新上传。", "去上传" },
    .{ .info, "信息", "正在审核", "提交后通常 2 小时内完成审核。", "查看进度" },
};
const State = struct { tone: Tone = .success };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        var grp = g.toggleGroup("结果的色调", .{ .required = true, .size = .sm });
        defer grp.end();
        for (results) |x| _ = grp.option(x[1], &s.tone, x[0], .{});
    }
    const x = results[@intFromEnum(s.tone)];
    var c = g.card(.{});
    defer c.end();
    var r = g.result(.{ .tone = x[0], .title = x[2], .description = x[3] });
    defer r.end();
    g.code(g.core.fmt("tone = .{s}", .{@tagName(x[0])}), .{});
    r.action();
    _ = g.button(x[4], .{ .size = .sm });
    _ = g.button("帮助", .{ .size = .sm, .variant = .ghost });
}
