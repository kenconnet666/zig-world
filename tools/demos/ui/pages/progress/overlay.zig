// 加载遮罩：保存时盖住表单，内容留在下面；要禁止编辑就把里面的控件设成不可用；blur 模糊下面的内容
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("overlay.zig");

const State = struct {
    /// 保存完成的时刻（没在保存时是 null）
    done_at: ?f64 = null,
    blur: bool = true,
    name: std.ArrayList(u8) = .empty,
    owner: std.ArrayList(u8) = .empty,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.name.deinit(gpa);
        s.owner.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.name.items.len == 0 and s.owner.items.len == 0) {
        s.name.appendSlice(g.core.gpa, "zig-world") catch {};
        s.owner.appendSlice(g.core.gpa, "林小满") catch {};
    }
    const now = g.input().time;
    if (s.done_at) |t| if (now >= t) {
        s.done_at = null;
    } else g.core.wakeAt(t);
    const saving = s.done_at != null;
    const outer = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer outer.end();
    _ = g.switch_("模糊下面的内容", &s.blur, .{});
    const ov = g.loadingOverlay(saving, .{ .label = "正在保存", .blur = s.blur });
    defer ov.end();
    var card = g.card(.{});
    defer card.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const grid = g.grid(.{ .layout = .{ .gap = .md, .balanced = .on }, .raw = .{ .min_item_em = 12 } });
        defer grid.end();
        {
            const f = g.field("项目名称", .{});
            defer f.end();
            _ = g.textField("项目名称", &s.name, .{ .disabled = saving });
        }
        const f = g.field("负责人", .{});
        defer f.end();
        _ = g.textField("负责人", &s.owner, .{ .disabled = saving });
    }
    const row = g.flex(.{ .layout = .{ .justify = .end } });
    defer row.end();
    if (g.button("保存", .{ .loading = saving }).clicked) s.done_at = now + 1.6;
}
