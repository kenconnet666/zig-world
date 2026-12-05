// 构建输出：长行折行；没有时间、来源
const kit = @import("kit");
pub const source = @embedFile("build.zig");

const lines = [_]kit.log_view.Line{
    .{ .text = "zig build test-kit -fincremental" },
    .{ .level = .debug, .text = "cache hit: ui, core, text, platform (4 modules)" },
    .{ .text = "compile test debug native" },
    .{ .level = .warn, .text = "src/kit/display/log_view.zig:212:13: unused local constant 'scale'; the value is computed every frame but never read, consider removing it or using it for the bottom threshold" },
    .{ .level = .@"error", .text = "src/kit/data/table.zig:88:30: error: expected type 'ui.Color', found '@EnumLiteral()'; enum 'ui.Color' has no member named 'muted' (did you mean 'text_muted'?)" },
    .{ .text = "referenced by: test.表格：列宽按内容 src/kit/data/table.zig:301:5" },
    .{ .level = .@"error", .text = "error: 1 compilation errors" },
    .{ .text = "Build Summary: 1/4 steps succeeded (1 failed)" },
};

const State = struct {
    view: kit.log_view.State = .{},
    pub fn deinit(s: *State, gpa: @import("std").mem.Allocator) void {
        s.view.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    _ = g.logView("构建输出", &s.view, &lines, .{ .height_px = 320, .wrap = true });
}
