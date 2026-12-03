const kit = @import("kit");
pub const source = @embedFile("legend.zig");

const regions = [_][]const u8{ "华东", "华南", "华北", "西南" };
const y2024 = [_]?f64{ 320, 260, 210, 150 };
const y2025 = [_]?f64{ 380, 300, 240, 190 };
const y2026 = [_]?f64{ 410, 290, 280, 230 };
const labels = [_][]const u8{ "2024 年", "2025 年", "2026 年" };

pub fn demo(g: *kit.Gui) void {
    // 一开始隐藏 2024 年（第 0 位）
    const hidden = g.state(u64, g.core.scopeId(0), 1);
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    _ = g.barChart("各区域年度销售额", &regions, &.{
        .{ .label = labels[0], .values = &y2024 },
        .{ .label = labels[1], .values = &y2025 },
        .{ .label = labels[2], .values = &y2026 },
    }, .{ .unit = "万元", .hidden = hidden });
    const row = g.flex(.{ .layout = .{ .gap = .sm, .align_items = .center, .wrap = .on } });
    defer row.end();
    var names: [64]u8 = undefined;
    var len: usize = 0;
    for (labels, 0..) |l, i| if (hidden.* & (@as(u64, 1) << @intCast(i)) != 0) {
        if (len > 0) {
            @memcpy(names[len..][0.."、".len], "、");
            len += "、".len;
        }
        @memcpy(names[len..][0..l.len], l);
        len += l.len;
    };
    _ = g.text(g.fmt("已隐藏：{s}", .{if (len == 0) "无" else names[0..len]}), .{ .tone = .muted, .size = .sm });
    if (g.button("全部显示", .{ .size = .sm, .variant = .soft, .disabled = hidden.* == 0 }).clicked) hidden.* = 0;
}
