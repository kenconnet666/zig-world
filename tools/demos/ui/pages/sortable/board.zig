// 任务看板：组件只借用各列的数据。放下时校验移动请求，完成两边写回后才改变顺序。
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("board.zig");

const Stage = enum { todo, doing, done };
const names = [_][]const u8{ "待处理", "进行中", "已完成" };
const Task = struct { id: []const u8, title: []const u8 };
const Access = struct {
    pub fn key(t: *const Task) []const u8 {
        return t.id;
    }
    pub fn label(t: *const Task) []const u8 {
        return t.title;
    }
};

const State = struct {
    columns: [3]std.ArrayList(Task) = @splat(.empty),
    ready: bool = false,
    allow_transfer: bool = true,
    status: []const u8 = "尚未移动",

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        for (&s.columns) |*col| col.deinit(gpa);
    }

    fn apply(s: *State, move: kit.SortableMove, gpa: std.mem.Allocator) void {
        const from = std.meta.stringToEnum(Stage, move.from_group) orelse return;
        const to = std.meta.stringToEnum(Stage, move.to_group) orelse return;
        const src = &s.columns[@backingInt(from)];
        const dest = &s.columns[@backingInt(to)];
        if (move.from_index >= src.items.len or !std.mem.eql(u8, src.items[move.from_index].id, move.key)) return;
        if (move.to_index > dest.items.len - @intFromBool(from == to)) return;
        if (from != to and !s.allow_transfer) {
            s.status = "已拒绝跨列请求，任务仍在原列";
            return;
        }
        // 先保证目标有容量，再移除源项。分配失败时仍保留原数据。
        if (from != to) dest.ensureUnusedCapacity(gpa, 1) catch {
            s.status = "空间不足，任务仍在原列";
            return;
        };
        const task = src.orderedRemove(move.from_index);
        dest.insertAssumeCapacity(move.to_index, task);
        s.status = "已写回任务顺序";
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (!s.ready) {
        s.columns[0].appendSlice(g.gpa(), &.{ .{ .id = "spec", .title = "梳理需求" }, .{ .id = "review", .title = "评审稿件" } }) catch @panic("OOM");
        s.columns[1].append(g.gpa(), .{ .id = "build", .title = "实现接口" }) catch @panic("OOM");
        s.ready = true;
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    _ = g.switch_("允许跨列移动", &s.allow_transfer, .{});
    var board = g.sortableGroup("任务看板");
    {
        const grid = g.grid(.{ .layout = .{ .columns = .of(3), .gap = .md, .align_items = .start } });
        defer grid.end();
        for (std.enums.values(Stage), names) |stage, name| {
            const items = s.columns[@backingInt(stage)].items;
            const c = g.key(@backingInt(stage)).card(.{ .padding = .sm });
            defer c.end();
            _ = g.strong(g.fmt("{s}（{d}）", .{ name, items.len }), .{});
            var list = board.list(Task, Access, @tagName(stage), name, items, .{ .raw = .{ .min_height_px = 80 } });
            list.end();
        }
    }
    if (board.end()) |move| s.apply(move, g.gpa());
    _ = g.small(s.status, .{ .tone = .muted });
}
