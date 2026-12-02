// 邮箱：输入 @ 之前的部分，建议接上常用后缀；不选也行，输入什么就是什么
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("email.zig");

const domains = [_][]const u8{ "qq.com", "163.com", "foxmail.com", "gmail.com", "outlook.com", "company.cn" };

/// 按已输入的 @ 后面部分筛后缀：lin@q → lin@qq.com
fn suggest(g: *kit.Gui, text: []const u8) []const []const u8 {
    if (text.len == 0) return &.{};
    const at = std.mem.findScalar(u8, text, '@');
    const name = text[0 .. at orelse text.len];
    const typed = if (at) |k| text[k + 1 ..] else "";
    var out: std.ArrayList([]const u8) = .empty;
    for (domains) |d| if (std.mem.startsWith(u8, d, typed)) out.append(g.core.arena(), g.core.fmt("{s}@{s}", .{ name, d })) catch {};
    return out.items;
}

const State = struct {
    email: std.ArrayList(u8) = .empty,
    cc: std.ArrayList(u8) = .empty,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.email.deinit(gpa);
        s.cc.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.cc.items.len == 0 and s.cc.capacity == 0) s.cc.appendSlice(g.gpa(), "finance@company.cn") catch {};
    const grid = g.grid(.{ .layout = .{ .gap = .lg }, .raw = .{ .min_item_em = 15.0 * 16.0 / 15.0 } });
    defer grid.end();
    {
        const f = g.field("联系邮箱", .{ .description = g.core.fmt("值就是文字：{s}", .{if (s.email.items.len > 0) s.email.items else "（空）"}) });
        defer f.end();
        // 建议已经按输入算好，不再本地过滤
        _ = g.autocomplete("联系邮箱", &s.email, suggest(g, s.email.items), .{ .filter = false, .icon = &kit.lucide.mail, .clearable = true, .placeholder = "输入邮箱" });
    }
    const f = g.field("抄送", .{ .description = "已有值时照常显示；建议只在输入时出现" });
    defer f.end();
    _ = g.autocomplete("抄送", &s.cc, suggest(g, s.cc.items), .{ .filter = false, .icon = &kit.lucide.mail });
}
