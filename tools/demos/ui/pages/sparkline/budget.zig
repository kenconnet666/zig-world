// 以 MiB 为单位分配示例预算；业务数据始终在调用方。
const kit = @import("kit");
pub const source = @embedFile("budget.zig");

const State = struct { targets: u32 = 128, legend: bool = true };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const field = g.field("渲染目标预留量", .{});
        defer field.end();
        _ = g.numberField("渲染目标预留量", &s.targets, .{ .min = 0, .max = 384, .step = 16, .suffix = "MiB" });
    }
    _ = g.checkbox("显示图例", &s.legend, .{});
    g.proportionBar("显存预算（MiB）", &.{
        .{ .key = "textures", .label = "纹理", .value = 128, .tone = .accent },
        .{ .key = "targets", .label = "渲染目标", .value = @floatFromInt(s.targets), .tone = .info },
        .{ .key = "remaining", .label = "剩余", .value = @floatFromInt(384 - s.targets), .tone = .neutral },
    }, .{ .legend = s.legend });
}
