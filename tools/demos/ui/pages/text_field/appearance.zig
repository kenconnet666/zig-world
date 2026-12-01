// 样式（surface / soft）× 尺寸、胶囊形；不可用、只读、校验未通过由 Field 统一给
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("appearance.zig");

const sizes = [_]kit.text_field.Size{ .sm, .md, .lg };

const State = struct {
    blank: [2][4]std.ArrayList(u8) = @splat(@splat(.empty)),
    disabled: std.ArrayList(u8) = .empty,
    readonly: std.ArrayList(u8) = .empty,
    invalid: std.ArrayList(u8) = .empty,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        for (&s.blank) |*row| for (row) |*b| b.deinit(gpa);
        s.disabled.deinit(gpa);
        s.readonly.deinit(gpa);
        s.invalid.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const gpa = g.core.gpa;
    if (s.disabled.items.len == 0) {
        s.disabled.appendSlice(gpa, "不能改") catch {};
        s.readonly.appendSlice(gpa, "可以选中复制") catch {};
        s.invalid.appendSlice(gpa, "admin") catch {};
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const grid = g.grid(.{ .layout = .{ .columns = .of(2), .gap = .md } });
        defer grid.end();
        inline for (.{ kit.text_field.Variant.surface, kit.text_field.Variant.soft }, 0..) |variant, vi| {
            const c = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
            defer c.end();
            _ = g.text("variant=\"" ++ @tagName(variant) ++ "\"", .{ .size = .sm, .tone = .muted });
            inline for (sizes, 0..) |size, si| {
                _ = g.textField(@tagName(variant) ++ " " ++ @tagName(size), &s.blank[vi][si], .{ .variant = variant, .size = size, .icon = &kit.lucide.search, .placeholder = "size=\"" ++ @tagName(size) ++ "\"" });
            }
            _ = g.textField(@tagName(variant) ++ " 圆角", &s.blank[vi][3], .{ .variant = variant, .radius = .full, .icon = &kit.lucide.search, .placeholder = "radius=\"full\"" });
        }
    }
    const grid = g.grid(.{ .layout = .{ .min_item = .item_sm, .gap = .md } });
    defer grid.end();
    {
        const f = g.field("不可用", .{ .disabled = true });
        defer f.end();
        _ = g.textField("不可用", &s.disabled, .{});
    }
    {
        const f = g.field("只读", .{ .readonly = true });
        defer f.end();
        _ = g.textField("只读", &s.readonly, .{});
    }
    {
        const f = g.field("校验未通过", .{ .err = "这个用户名已经被占用了" });
        defer f.end();
        _ = g.textField("校验未通过", &s.invalid, .{});
    }
}
