// 可选中的标签：列表上方一排筛选条件，点一下选上、再点取消；一排放在有名称的一组里
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("tag_selectable.zig");

const options = [_][]const u8{ "加急", "待我审批", "已逾期", "本周到期", "有附件" };
const State = struct { picked: [options.len]bool = .{ true, false, true, false, false } };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .xs, .wrap = .on }, .a11y = .{ .role = .group, .label = "筛选" } });
        defer row.end();
        for (options, &s.picked, 0..) |o, *p, i| {
            _ = g.core.key(@as(u64, i));
            _ = g.tagToggle(o, p, .{});
        }
    }
    var names: [options.len][]const u8 = undefined;
    var n: usize = 0;
    for (options, s.picked) |o, p| if (p) {
        names[n] = o;
        n += 1;
    };
    const joined = if (n == 0) "（无）" else std.mem.join(g.core.arena(), "、", names[0..n]) catch @panic("OOM");
    _ = g.small(g.core.fmt("已选：{s}", .{joined}), .{ .tone = .muted });
}
