// 这个示例自己的控制器与显示区域：位置、条数、叠放、剩余时间条这些设置不影响页面上别的示例
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("layout.zig");

const Placement = kit.toast.Placement;
const placements = [_]kit.ListOption(Placement){
    .{ .value = .top_start, .label = "左上" },
    .{ .value = .top, .label = "顶部居中" },
    .{ .value = .top_end, .label = "右上" },
    .{ .value = .bottom_start, .label = "左下" },
    .{ .value = .bottom, .label = "底部居中" },
    .{ .value = .bottom_end, .label = "右下" },
};
const limits = [_]kit.ListOption(u32){ .{ .value = 1, .label = "1" }, .{ .value = 2, .label = "2" }, .{ .value = 3, .label = "3" }, .{ .value = 4, .label = "4" }, .{ .value = 5, .label = "5" }, .{ .value = 6, .label = "6" } };
const samples = [_]struct { kit.toast.Tone, []const u8 }{
    .{ .success, "报表已导出" },
    .{ .info, "林小满评论了你的文档" },
    .{ .warning, "登录状态将在 5 分钟后过期" },
    .{ .neutral, "已复制到剪贴板" },
};

const State = struct {
    toaster: kit.Toaster,
    placement: Placement = .top_end,
    stack: bool = true,
    progress: bool = true,
    max: u32 = 3,
    count: u32 = 0,
    pub fn deinit(s: *State, _: std.mem.Allocator) void {
        s.toaster.deinit();
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{ .toaster = .init(g.gpa(), .{ .duration = 6 }) });
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const grid = g.grid(.{ .layout = .{ .min_item = .item_sm, .gap = .md } });
        defer grid.end();
        {
            const f = g.field("位置", .{});
            defer f.end();
            _ = g.select("位置", &s.placement, &placements, .{});
        }
        const f = g.field("最多同时显示", .{});
        defer f.end();
        _ = g.select("最多同时显示", &s.max, &limits, .{});
    }
    {
        const row = g.flex(.{ .layout = .{ .gap = .lg, .wrap = .on } });
        defer row.end();
        _ = g.switch_("叠成一摞", &s.stack, .{});
        _ = g.switch_("剩余时间条", &s.progress, .{});
    }
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on } });
        defer row.end();
        if (g.button("发一条通知", .{ .icon = &kit.lucide.bell_ring }).clicked) {
            const sample = samples[s.count % samples.len];
            s.count += 1;
            _ = s.toaster.show(.{ .tone = sample[0], .title = sample[1], .description = g.fmt("第 {d} 条通知", .{s.count}) });
        }
        if (g.button("全部关闭", .{ .variant = .soft, .tone = .neutral }).clicked) s.toaster.dismiss(null);
    }
    _ = g.toaster(&s.toaster, .{ .placement = s.placement, .stack = s.stack, .progress = s.progress, .max = s.max });
}
