// 长行换行（wrap）而不是横向滚动；copyable 关掉复制按钮
const kit = @import("kit");
pub const source = @embedFile("options.zig");

const command =
    \\curl -X POST https://api.example.com/v1/projects/42/deployments -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" -d '{"ref":"main","environment":"production","notify":true}'
;

const State = struct { wrap: bool = true, copyable: bool = true };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .lg, .wrap = .on } });
        defer row.end();
        _ = g.switch_("自动换行", &s.wrap, .{});
        _ = g.switch_("复制按钮", &s.copyable, .{});
    }
    g.codeBlock(command, .{ .wrap = s.wrap, .copyable = s.copyable });
}
