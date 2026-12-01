// 拖动中值一直在变，committed 只在松手（或键盘改完）时为真，适合保存；Field 的 disabled 交给里面的滑块
const kit = @import("kit");
pub const source = @embedFile("form.zig");

const State = struct { volume: f32 = 60, committed: f32 = 60, system: f32 = 40 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const f = g.field("提醒音量", .{ .description = g.core.fmt("拖动中 {d}，松手后才保存：{d}", .{ s.volume, s.committed }) });
        defer f.end();
        if (g.slider("提醒音量", &s.volume, .{}).committed) s.committed = s.volume;
    }
    const f = g.field("系统音量", .{ .disabled = true, .description = "由系统设置控制" });
    defer f.end();
    _ = g.slider("系统音量", &s.system, .{});
}
