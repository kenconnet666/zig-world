// 输入时自动分组：手机号、身份证号、银行卡号；值是去掉空格的原文，校验自己写（改过之后才显示错误）
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("formats.zig");
const tf = kit.text_field;

const State = struct {
    phone: std.ArrayList(u8) = .empty,
    id_card: std.ArrayList(u8) = .empty,
    bank_card: std.ArrayList(u8) = .empty,
    /// 改过了（改过的才显示错误，同对面 validateOn: change）
    touched: [3]bool = @splat(false),
    filled: bool = false,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.phone.deinit(gpa);
        s.id_card.deinit(gpa);
        s.bank_card.deinit(gpa);
    }
};

/// 身份证号的最后一位校验码（GB 11643：前 17 位加权求和模 11）；出生日期只看月、日的范围
fn idCardValid(s: []const u8) bool {
    if (s.len != 18) return false;
    const weights = [_]u32{ 7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2 };
    var sum: u32 = 0;
    for (s[0..17], weights) |c, w| {
        if (!std.ascii.isDigit(c)) return false;
        sum += (c - '0') * w;
    }
    const check = "10X98765432"[sum % 11];
    const month = std.fmt.parseInt(u8, s[10..12], 10) catch return false;
    const day = std.fmt.parseInt(u8, s[12..14], 10) catch return false;
    return s[17] == check and month >= 1 and month <= 12 and day >= 1 and day <= 31;
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const gpa = g.gpa();
    if (!s.filled) {
        s.filled = true;
        s.phone.appendSlice(gpa, "138000011") catch {};
        s.id_card.appendSlice(gpa, "11010519491231002X") catch {};
    }
    const grid = g.grid(.{ .raw = .{ .min_item_em = 15 }, .layout = .{ .gap = .lg } });
    defer grid.end();
    {
        const phone_ok = s.phone.items.len == 11 and s.phone.items[0] == '1';
        const f = g.field("手机号", .{ .description = g.fmt("值：{s}", .{if (s.phone.items.len > 0) s.phone.items else "（空）"}), .err = if (s.touched[0] and !phone_ok) "请填写 11 位手机号" else null });
        defer f.end();
        if (g.textField("手机号", &s.phone, .{ .format = tf.phone_format, .icon = &kit.lucide.smartphone }).changed) s.touched[0] = true;
    }
    {
        const f = g.field("身份证号", .{ .description = "18 位，最后一位可以是 X（自动转大写）", .err = if (s.touched[1] and !idCardValid(s.id_card.items)) "身份证号不对（出生日期或最后一位校验码）" else null });
        defer f.end();
        if (g.textField("身份证号", &s.id_card, .{ .format = tf.id_card_format, .icon = &kit.lucide.id_card }).changed) s.touched[1] = true;
    }
    {
        const f = g.field("银行卡号", .{ .description = "每 4 位一组，最长 19 位", .err = if (s.touched[2] and s.bank_card.items.len < 16) "银行卡号至少 16 位" else null });
        defer f.end();
        if (g.textField("银行卡号", &s.bank_card, .{ .format = tf.bank_card_format, .icon = &kit.lucide.credit_card, .clearable = true }).changed) s.touched[2] = true;
    }
}
