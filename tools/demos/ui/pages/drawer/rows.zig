// 从表格的一行打开：“编辑”记下是哪一行、复制一份草稿；保存时写回表格，关掉就放弃，下面一行告诉用户刚才是哪种
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("rows.zig");

const Fields = enum { name, contact, phone };
const Supplier = struct {
    id: []const u8,
    text: [3]std.ArrayList(u8) = .{ .empty, .empty, .empty },
};
const seed = [_][4][]const u8{
    .{ "S001", "华辰精密", "林小满", "021-5566 1001" },
    .{ "S002", "启航塑胶", "周一航", "0512-6688 2002" },
    .{ "S003", "远山钣金", "陈默", "029-8811 3003" },
};
const labels = [_][]const u8{ "名称", "联系人", "电话" };

const State = struct {
    rows: [3]Supplier = undefined,
    ready: bool = false,
    editing: usize = 0,
    open: bool = false,
    was_open: bool = false,
    saved: bool = false,
    draft: [3]std.ArrayList(u8) = .{ .empty, .empty, .empty },
    status: []const u8 = "点“编辑”在抽屉里改一行",
    status_buf: [128]u8 = undefined,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        if (s.ready) for (&s.rows) |*r| for (&r.text) |*t| t.deinit(gpa);
        for (&s.draft) |*t| t.deinit(gpa);
    }
};

fn set(gpa: std.mem.Allocator, dst: *std.ArrayList(u8), src: []const u8) void {
    dst.clearRetainingCapacity();
    dst.appendSlice(gpa, src) catch {};
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const gpa = g.core.gpa;
    if (!s.ready) {
        for (&s.rows, seed) |*r, sd| {
            r.* = .{ .id = sd[0] };
            for (&r.text, sd[1..]) |*t, v| set(gpa, t, v);
        }
        s.ready = true;
    }
    // 刚关上：告诉用户是保存还是放弃
    if (s.was_open and !s.open) {
        const name = s.rows[s.editing].text[0].items;
        s.status = std.fmt.bufPrint(&s.status_buf, "{s}：{s}", .{ name, if (s.saved) "已保存" else "放弃编辑" }) catch "";
    }
    s.was_open = s.open;
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        const tb = g.table(.{ .columns = 5 });
        defer tb.end();
        for ([_][]const u8{ "编号", "名称", "联系人", "电话", "操作" }) |h| g.tableHeaderCell(h, .{});
        for (&s.rows, 0..) |*r, i| {
            _ = g.core.key(@as(u64, i));
            {
                const c = g.tableCell(.{});
                defer c.end();
                _ = g.text(r.id, .{});
            }
            for (r.text, 0..) |t, k| {
                _ = g.core.key(@as(u64, k) + 10);
                const c = g.tableCell(.{});
                defer c.end();
                _ = g.text(t.items, .{});
            }
            const c = g.tableCell(.{});
            defer c.end();
            if (g.iconButton(g.core.fmt("编辑 {s}", .{r.text[0].items}), &kit.lucide.pencil, .{ .size = .sm, .variant = .ghost }).clicked) {
                s.editing = i;
                for (&s.draft, r.text) |*dst, src| set(gpa, dst, src.items);
                s.saved = false;
                s.open = true;
            }
        }
    }
    _ = g.small(s.status, .{ .tone = .muted, .a11y = .{ .live = .polite } });
    const row = &s.rows[s.editing];
    var d = g.drawer(g.core.fmt("编辑 {s}", .{row.text[0].items}), &s.open, .{ .size = .xs, .confirm = true, .confirm_text = "保存", .description = g.core.fmt("编号 {s}", .{row.id}) }) orelse return;
    defer d.end();
    if (d.confirmed) {
        for (&row.text, s.draft) |*dst, src| set(gpa, dst, src.items);
        s.saved = true;
    }
    const form = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer form.end();
    for (&s.draft, labels, 0..) |*t, l, k| {
        _ = g.core.key(@as(u64, k) + 20);
        const f = g.field(l, .{ .required = k == 0 });
        defer f.end();
        _ = g.textField(l, t, .{});
    }
}
