// 发布流水线：竖排、小一号；运行测试那一步出错，发布要审批、不能点
const kit = @import("kit");
pub const source = @embedFile("deploy.zig");

const State = struct { step: usize = 2 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    _ = g.steps("发布流水线", &s.step, &.{
        .{ .title = "拉取代码", .description = "main@3f9c2e1 · 12 秒" },
        .{ .title = "安装依赖", .description = "pnpm install · 41 秒" },
        .{ .title = "运行测试", .description = "978 个通过，2 个失败", .status = .@"error" },
        .{ .title = "构建", .description = "等待测试通过" },
        .{ .title = "发布到生产环境", .description = "需要审批", .disabled = true },
    }, .{ .orientation = .vertical, .size = .sm });
}
