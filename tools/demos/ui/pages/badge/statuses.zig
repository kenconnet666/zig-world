// 状态映射：任务的八个阶段与三个异常状态写在一处，枚举顺序就是阶段顺序；
// statusBadge 按它显示名字与色调，筛选的下拉选项也从它来
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("statuses.zig");

const L = kit.lucide;
const Task = enum { pending, designing, verifying, awaiting, accepted, settling, settled, closed };
const tasks: kit.badge.StatusMap(Task) = .init(.{
    .pending = .{ .label = "待启动", .tone = .neutral },
    .designing = .{ .label = "设计中", .tone = .info },
    .verifying = .{ .label = "测试中", .tone = .info },
    .awaiting = .{ .label = "待验收", .tone = .warning, .description = "等需求方出具验收报告" },
    .accepted = .{ .label = "已验收", .tone = .accent },
    .settling = .{ .label = "结算中", .tone = .warning, .description = "财务对账，30 天内回填结算金额" },
    .settled = .{ .label = "已结算", .tone = .success },
    .closed = .{ .label = "关闭", .tone = .success },
});
const Exception = enum { paused, terminated, queued };
const exceptions: kit.badge.StatusMap(Exception) = .init(.{
    .paused = .{ .label = "暂停", .tone = .warning, .icon = &L.circle_pause },
    .terminated = .{ .label = "终止", .tone = .danger, .icon = &L.circle_slash },
    .queued = .{ .label = "待排期", .tone = .neutral, .icon = &L.hourglass },
});

const State = struct {
    filter: std.ArrayList(Task) = .empty,
    ready: bool = false,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.filter.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (!s.ready) {
        s.filter.appendSlice(g.core.gpa, &.{ .verifying, .awaiting }) catch {};
        s.ready = true;
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xs, .wrap = .on } });
        defer row.end();
        inline for (@typeInfo(Task).@"enum".field_names, 0..) |name, i| {
            const it = g.flex(.{ .layout = .{ .align_items = .center, .gap = .xs } });
            defer it.end();
            if (i > 0) g.icon(&L.chevron_right, .{ .tone = .muted });
            _ = g.statusBadge(tasks, @field(Task, name), .{ .radius = .full });
        }
    }
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm, .wrap = .on } });
        defer row.end();
        _ = g.small("异常状态", .{ .tone = .muted });
        inline for (@typeInfo(Exception).@"enum".field_names) |name| _ = g.statusBadge(exceptions, @field(Exception, name), .{ .variant = .outline });
    }
    {
        const f = g.field("按状态筛选", .{ .description = "选项来自同一份状态映射，带说明" });
        defer f.end();
        const opts = tasks.options();
        _ = g.multiSelect("按状态筛选", &s.filter, &opts, .{ .clearable = true });
    }
    _ = g.text(g.core.fmt("“测试中”排在第 {d} 个阶段", .{tasks.order(.verifying) + 1}), .{ .size = .sm, .tone = .muted });
}
