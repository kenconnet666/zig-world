// 外观与状态：与其他输入框同一套；Field 的 required、err、readonly、disabled 交给里面的 ColorField
const kit = @import("kit");
pub const source = @embedFile("states.zig");

const State = struct { accent: u32 = 0x3E63DDFF, background: ?u32 = null, readonly: u32 = 0x30A46CFF, disabled: u32 = 0xE5484DFF };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const grid = g.grid(.{ .layout = .{ .gap = .lg }, .raw = .{ .min_item_em = 14.0 * 16.0 / 15.0 } });
    defer grid.end();
    {
        const f = g.field("variant = .soft  radius = .full", .{});
        defer f.end();
        _ = g.colorField("强调色", &s.accent, .{ .variant = .soft, .radius = .full });
    }
    {
        const f = g.field("size = .sm", .{});
        defer f.end();
        _ = g.colorField("强调色（小）", &s.accent, .{ .size = .sm });
    }
    {
        const f = g.field("背景色", .{ .required = true, .err = if (s.background == null) "请填写背景色" else null });
        defer f.end();
        _ = g.colorField("背景色", &s.background, .{});
    }
    {
        const f = g.field("只读", .{ .readonly = true });
        defer f.end();
        _ = g.colorField("只读", &s.readonly, .{});
    }
    const f = g.field("不可用", .{ .disabled = true });
    defer f.end();
    _ = g.colorField("不可用", &s.disabled, .{});
}
