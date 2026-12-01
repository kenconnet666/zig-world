// 编辑表单：confirm 给出“取消 / 保存”；姓名没填时不关、显示错误（保存成功才关）
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("profile.zig");

const State = struct {
    open: bool = false,
    name: std.ArrayList(u8) = .empty,
    department: std.ArrayList(u8) = .empty,
    bio: std.ArrayList(u8) = .empty,
    draft_name: std.ArrayList(u8) = .empty,
    draft_department: std.ArrayList(u8) = .empty,
    draft_bio: std.ArrayList(u8) = .empty,
    name_error: bool = false,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        inline for (.{ "name", "department", "bio", "draft_name", "draft_department", "draft_bio" }) |f| @field(s, f).deinit(gpa);
    }
};

fn copy(gpa: std.mem.Allocator, to: *std.ArrayList(u8), from: []const u8) void {
    to.clearRetainingCapacity();
    to.appendSlice(gpa, from) catch {};
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const gpa = g.core.gpa;
    if (s.name.items.len == 0 and s.bio.items.len == 0) {
        copy(gpa, &s.name, "周一航");
        copy(gpa, &s.department, "设计中心");
        copy(gpa, &s.bio, "做了八年交互设计，喜欢把复杂的事讲简单。");
    }
    var card = g.card(.{});
    defer card.end();
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .md } });
        defer row.end();
        _ = g.avatar(s.name.items, .{});
        {
            const c = g.flex(.{ .grow = true, .layout = .{ .direction = .column, .gap = .xs } });
            defer c.end();
            _ = g.strong(s.name.items, .{});
            _ = g.text(g.core.fmt("{s} · {s}", .{ s.department.items, s.bio.items }), .{ .size = .sm, .tone = .muted });
        }
        if (g.button("编辑", .{ .variant = .soft, .icon = &kit.lucide.pencil }).clicked) {
            copy(gpa, &s.draft_name, s.name.items);
            copy(gpa, &s.draft_department, s.department.items);
            copy(gpa, &s.draft_bio, s.bio.items);
            s.name_error = false;
            s.open = true;
        }
    }
    const d = g.dialog("编辑资料", &s.open, .{ .description = "修改后立即对团队成员可见。", .confirm = true, .confirm_text = "保存" }) orelse return;
    defer d.end();
    if (d.confirmed) {
        const name = std.mem.trim(u8, s.draft_name.items, " ");
        s.name_error = name.len == 0;
        // 姓名没填：留着对话框、显示错误
        if (s.name_error) s.open = true else {
            copy(gpa, &s.name, name);
            copy(gpa, &s.department, s.draft_department.items);
            copy(gpa, &s.bio, s.draft_bio.items);
        }
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    {
        const f = g.field("姓名", .{ .required = true, .err = if (s.name_error) "请填写姓名" else null });
        defer f.end();
        _ = g.textField("姓名", &s.draft_name, .{});
    }
    {
        const f = g.field("部门", .{});
        defer f.end();
        _ = g.textField("部门", &s.draft_department, .{});
    }
    {
        const f = g.field("简介", .{ .description = "显示在个人主页，最多 80 字。" });
        defer f.end();
        _ = g.textField("简介", &s.draft_bio, .{});
    }
}
