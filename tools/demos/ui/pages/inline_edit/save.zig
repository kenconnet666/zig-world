// 保存要请求后端：deferred 时交出草稿，等待时转圈；失败时留在编辑状态并写出原因（这里重名时不让存）
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("save.zig");

const taken = [_][]const u8{ "华东仓", "华南仓" };

const State = struct {
    name: std.ArrayList(u8) = .empty,
    /// 假的请求：0.6 秒后返回
    due: ?f64 = null,
    draft: std.ArrayList(u8) = .empty,
    err: ?[]const u8 = null,
    err_buf: [96]u8 = undefined,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.name.deinit(gpa);
        s.draft.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.name.capacity == 0) s.name.appendSlice(g.gpa(), "西南仓") catch {};
    const now = g.core.input.time;
    if (s.due) |due| if (now >= due) {
        s.due = null;
        const next = std.mem.trim(u8, s.draft.items, " ");
        s.err = if (next.len == 0) "名称不能为空" else for (taken) |t| {
            if (std.mem.eql(u8, t, next)) break std.fmt.bufPrint(&s.err_buf, "已经有叫“{s}”的仓库了", .{next}) catch null;
        } else null;
        // 成功：写回值
        if (s.err == null) {
            s.name.clearRetainingCapacity();
            s.name.appendSlice(g.gpa(), s.draft.items) catch {};
        }
    } else g.core.wakeAt(due);
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
    defer col.end();
    _ = g.text("仓库名称（试试改成“华东仓”）", .{ .size = .sm, .tone = .muted });
    const r = g.inlineEdit("仓库名称", &s.name, .{ .deferred = true, .pending = s.due != null, .err = s.err });
    if (r.submit) |draft| {
        s.draft.clearRetainingCapacity();
        s.draft.appendSlice(g.gpa(), draft) catch {};
        s.err = null;
        s.due = now + 0.6;
        g.core.wakeAt(s.due.?);
    }
}
