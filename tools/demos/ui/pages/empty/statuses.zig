// 常见的出错页：status 给出图标、色调、状态码与默认文案，显式写的优先
const kit = @import("kit");
pub const source = @embedFile("statuses.zig");

const Status = kit.result.Status;
const State = struct { status: Status = .not_found };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        var grp = g.toggleGroup("状态", .{ .required = true, .size = .sm });
        defer grp.end();
        _ = grp.option("403 没有权限", &s.status, .forbidden, .{});
        _ = grp.option("404 找不到", &s.status, .not_found, .{});
        _ = grp.option("500 服务出错", &s.status, .server_error, .{});
    }
    var c = g.card(.{});
    defer c.end();
    var r = g.result(.{
        .status = s.status,
        // 403 补一句具体缺的权限：显式写的说明优先于语言包的默认说明
        .description = if (s.status == .forbidden) "查看项目台账需要“财务查看”权限，可以联系你的部门管理员开通。" else null,
    });
    defer r.end();
    r.action();
    _ = g.button(if (s.status == .server_error) "重试" else "回到首页", .{ .size = .sm });
    _ = g.button(if (s.status == .forbidden) "申请权限" else "联系管理员", .{ .size = .sm, .variant = .ghost });
}
