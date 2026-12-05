// 十万行：只建看得见的行；从第一行开始看
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("large.zig");

const State = struct {
    view: kit.log_view.State = .{},
    lines: std.ArrayList(kit.log_view.Line) = .empty,
    arena: ?std.heap.ArenaAllocator = null,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.view.deinit(gpa);
        s.lines.deinit(gpa);
        if (s.arena) |*a| a.deinit();
    }
};

fn fill(s: *State, gpa: std.mem.Allocator) void {
    s.arena = .init(gpa);
    const a = if (s.arena) |*arena| arena.allocator() else unreachable;
    s.lines.ensureTotalCapacity(gpa, 100_000) catch return;
    for (0..100_000) |i| {
        const level: kit.log_view.Level = switch (i % 50) {
            0 => .@"error",
            1, 2, 3 => .warn,
            4...14 => .debug,
            else => .info,
        };
        const text = switch (level) {
            .@"error" => a.print("frame {d}: swapchain out of date, recreating", .{i}),
            .warn => a.print("frame {d}: GPU time {d}.{d} ms over budget", .{ i, 8 + i % 5, i % 10 }),
            .debug => a.print("frame {d}: {d} draw calls, {d} KiB uploaded", .{ i, 120 + i % 64, i % 900 }),
            else => a.print("frame {d} presented", .{i}),
        } catch return;
        s.lines.appendAssumeCapacity(.{ .level = level, .source = "render", .text = text });
    }
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.arena == null) fill(s, g.core.gpa);
    _ = g.logView("渲染日志", &s.view, s.lines.items, .{ .height_px = 320, .follow = false });
}
