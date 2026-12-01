// 成员列表：移出成员前问一句；确认后等接口返回再关闭，失败时保持打开并提示（名字里带“周”的模拟失败）
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("members.zig");

const Member = struct { name: []const u8, role: []const u8, owner: bool = false, removed: bool = false, confirming: bool = false };
const State = struct {
    members: [4]Member = .{
        .{ .name = "林小满", .role = "项目负责人", .owner = true },
        .{ .name = "韩笑", .role = "设计" },
        .{ .name = "周一航", .role = "前端（移出会失败）" },
        .{ .name = "许悠", .role = "测试" },
    },
    /// 正在移出的那一个和接口返回的时刻（假的接口：0.6 秒）
    removing: ?usize = null,
    due: f64 = 0,
    trash: bool = false,
    toaster: ?kit.Toaster = null,

    pub fn deinit(s: *State, _: std.mem.Allocator) void {
        if (s.toaster) |*t| t.deinit();
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.toaster == null) s.toaster = .init(g.core.gpa, .{});
    const toaster = &s.toaster.?;
    const now = g.input().time;
    if (s.removing) |i| if (now >= s.due) {
        s.removing = null;
        const m = &s.members[i];
        if (std.mem.indexOf(u8, m.name, "周") != null) {
            _ = toaster.@"error"("移出失败", .{ .description = "没有权限" });
        } else {
            m.confirming = false;
            m.removed = true;
            _ = toaster.success(g.core.fmt("已移出 {s}", .{m.name}), .{});
        }
    } else g.core.wakeAt(s.due);

    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    for (&s.members, 0..) |*m, i| {
        if (m.removed) continue;
        _ = g.core.key(@as(u64, i));
        const row = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between, .gap = .md } });
        defer row.end();
        {
            const who = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm } });
            defer who.end();
            _ = g.avatar(m.name, .{ .size = .sm });
            {
                const t = g.flex(.{ .layout = .{ .direction = .column } });
                defer t.end();
                _ = g.text(m.name, .{ .size = .sm, .weight = .medium });
                _ = g.small(m.role, .{ .tone = .muted });
            }
            if (m.owner) _ = g.badge("负责人", .{ .size = .xs, .variant = .soft, .tone = .accent });
        }
        if (m.owner) {
            _ = g.small("不能移出", .{ .tone = .muted });
            continue;
        }
        const r = g.iconButton(g.core.fmt("移出 {s}", .{m.name}), &kit.lucide.user_minus, .{ .variant = .ghost, .tone = .neutral });
        const pending = s.removing == i;
        if (g.popconfirm(r, &m.confirming, g.core.fmt("把 {s} 移出项目？", .{m.name}), .{
            .description = "移出后不再收到项目的待办与通知，已提交的记录保留。",
            .tone = .danger,
            .confirm_text = "移出",
            .wait = true,
            .pending = pending,
        }) == .confirm) {
            s.removing = i;
            s.due = now + 0.6;
            g.core.wakeAt(s.due);
        }
    }
    {
        const row = g.flex(.{ .layout = .{ .justify = .end } });
        defer row.end();
        const r = g.button("清空回收站", .{ .size = .sm, .variant = .soft, .tone = .danger, .icon = &kit.lucide.trash_2 });
        if (g.popconfirm(r, &s.trash, "清空回收站？", .{ .description = "回收站里的 12 个文件将被永久删除。", .tone = .danger, .icon = &kit.lucide.trash_2, .confirm_text = "清空", .placement = .top_end }) == .confirm)
            _ = toaster.success("回收站已清空", .{});
    }
    _ = g.toaster(toaster, .{ .placement = .bottom_end });
}
