// 在抽屉里编辑、列表留在原处：靠正文的一边可以拖宽、拖到几乎关上（宽度组件自己记住）；
// 有没保存的改动时，取消、关闭按钮、Esc、点遮罩都先确认（ask_before_close）；保存时按钮加载中、关不掉，没改过时保存不可用
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("edit.zig");

const initial_name = "显示器支架合并";
const initial_note = "两件合并为一件，减少紧固件";

const State = struct {
    open: bool = false,
    /// “放弃未保存的改动？”开着
    asking: bool = false,
    /// 保存完成的时刻（正在保存时）
    saving_until: ?f64 = null,
    name: std.ArrayList(u8) = .empty,
    note: std.ArrayList(u8) = .empty,
    draft_name: std.ArrayList(u8) = .empty,
    draft_note: std.ArrayList(u8) = .empty,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        inline for (.{ &s.name, &s.note, &s.draft_name, &s.draft_note }) |l| l.deinit(gpa);
    }
};

fn copy(gpa: std.mem.Allocator, dst: *std.ArrayList(u8), src: []const u8) void {
    dst.clearRetainingCapacity();
    dst.appendSlice(gpa, src) catch {};
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const gpa = g.core.gpa;
    if (s.name.items.len == 0) {
        copy(gpa, &s.name, initial_name);
        copy(gpa, &s.note, initial_note);
    }
    const now = g.input().time;
    if (s.saving_until) |t| if (now >= t) {
        s.saving_until = null;
        copy(gpa, &s.name, s.draft_name.items);
        copy(gpa, &s.note, s.draft_note.items);
        s.open = false;
    } else g.core.wakeAt(t);
    var card = g.card(.{});
    defer card.end();
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between, .gap = .md } });
        defer row.end();
        {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
            defer col.end();
            _ = g.text(s.name.items, .{});
            _ = g.small(s.note.items, .{ .tone = .muted });
        }
        if (g.button("编辑", .{ .variant = .soft, .icon = &kit.lucide.pencil }).clicked) {
            copy(gpa, &s.draft_name, s.name.items);
            copy(gpa, &s.draft_note, s.note.items);
            s.open = true;
        }
    }
    const dirty = !std.mem.eql(u8, s.draft_name.items, s.name.items) or !std.mem.eql(u8, s.draft_note.items, s.note.items);
    const saving = s.saving_until != null;
    // 保存自己放在页脚（要等 0.6 秒、成功后再关），确认按钮不用
    var d = g.drawer("编辑项目", &s.open, .{ .width = 560, .pending = saving, .ask_before_close = true, .description = "改了没保存时关闭会先确认；左边的竖线可以拖动调宽，往右拖到底只剩一窄条" }) orelse return;
    defer d.end();
    // 要关：没改过直接关，改过先问要不要放弃
    if (d.close_requested != null) {
        if (dirty) s.asking = true else d.close();
    }
    if (g.alertDialog("放弃未保存的改动？", &s.asking, .{ .tone = .danger, .confirm_text = "放弃" })) |a| {
        defer a.end();
        if (a.confirmed) d.close();
    }
    {
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
        defer col.end();
        {
            const f = g.field("项目名称", .{ .required = true });
            defer f.end();
            _ = g.textField("项目名称", &s.draft_name, .{ .disabled = saving });
        }
        const f = g.field("简要描述", .{});
        defer f.end();
        _ = g.textarea("简要描述", &s.draft_note, .{ .rows = 4, .disabled = saving });
    }
    d.footer();
    if (g.button("取消", .{ .variant = .soft, .tone = .neutral, .disabled = saving }).clicked) {
        if (dirty) s.asking = true else d.close();
    }
    if (g.button("保存", .{ .disabled = !dirty, .loading = saving }).clicked) s.saving_until = now + 0.6;
}
