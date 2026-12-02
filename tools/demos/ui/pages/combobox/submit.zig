// 表单里的输入选择：值是编号（不是显示的名称）；编号放在说明里，按编号或名称都能搜；
// show_toggle = false 去掉展开按钮（选项少、主要靠输入时）；必填没选时把错误交给 Field
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("submit.zig");

const materials = [_]kit.ListOption([]const u8){
    .{ .value = "B-6204", .label = "深沟球轴承 20 × 47 × 14", .description = "B-6204" },
    .{ .value = "B-6205", .label = "深沟球轴承 25 × 52 × 15", .description = "B-6205" },
    .{ .value = "F-M8-30", .label = "六角螺栓 M8 × 30，8.8 级", .description = "F-M8-30" },
    .{ .value = "S-OR-25", .label = "O 形密封圈 内径 25，线径 2.65", .description = "S-OR-25" },
    .{ .value = "H-V-10", .label = "液压阀组 10 通径，24 V", .description = "H-V-10" },
};
const units = [_]kit.ListOption([]const u8){ .{ .value = "件", .label = "件" }, .{ .value = "套", .label = "套" }, .{ .value = "箱", .label = "箱" }, .{ .value = "千克", .label = "千克" } };

const State = struct {
    material: ?[]const u8 = null,
    unit: ?[]const u8 = "件",
    tried: bool = false,
    submitted: [96]u8 = undefined,
    submitted_len: usize = 0,
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const f = g.field("物料", .{ .required = true, .description = "按编号或名称搜：输入 6204、螺栓 都行", .err = if (s.tried and s.material == null) "请选择物料" else null });
        defer f.end();
        _ = g.combobox("物料", &s.material, &materials, .{ .clearable = true, .placeholder = "编号或名称" });
    }
    {
        const f = g.field("单位", .{});
        defer f.end();
        _ = g.combobox("单位", &s.unit, &units, .{ .show_toggle = false });
    }
    const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm, .wrap = .on } });
    defer row.end();
    if (g.button("提交", .{ .size = .sm }).clicked) {
        s.tried = true;
        if (s.material) |mat| {
            const out = std.fmt.bufPrint(&s.submitted, "{{\"material\":\"{s}\",\"unit\":\"{s}\"}}", .{ mat, s.unit orelse "" }) catch "";
            s.submitted_len = out.len;
        }
    }
    if (s.submitted_len > 0) {
        const p = g.paragraph(.{ .size = .sm, .tone = .muted });
        defer p.end();
        _ = g.text("提交的是值：", .{});
        g.code(s.submitted[0..s.submitted_len], .{});
    } else _ = g.small("还没提交", .{ .tone = .muted });
}
