// 一块区域里的选择控件统一换风格：勾选、开关、滑块、分段控件各自的参数一起写进 provider；控件上显式写的仍然优先
const kit = @import("kit");
pub const source = @embedFile("customize.zig");

const View = enum { day, week, month };
const Sample = struct { agreed: bool = true, notify: bool = true, volume: f32 = 60, view: View = .week };

fn sample(g: *kit.Gui, s: *Sample) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .lg, .align_items = .center, .wrap = .on } });
        defer row.end();
        _ = g.checkbox("记住选择", &s.agreed, .{});
        _ = g.switch_("通知", &s.notify, .{});
    }
    _ = g.slider("音量", &s.volume, .{});
    var grp = g.toggleGroup("时间范围", .{ .required = true, .size = .sm });
    defer grp.end();
    _ = grp.option("日", &s.view, View.day, .{});
    _ = grp.option("周", &s.view, View.week, .{});
    _ = grp.option("月", &s.view, View.month, .{});
}

const State = struct { plain: Sample = .{}, brand: Sample = .{} };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const grid = g.grid(.{ .raw = .{ .min_item_em = 16 }, .layout = .{ .gap = .md } });
    defer grid.end();
    {
        var card = g.card(.{ .padding = .sm });
        defer card.end();
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer col.end();
        _ = g.small("默认", .{ .tone = .muted });
        _ = g.key("plain");
        sample(g, &s.plain);
    }
    {
        // Checkbox、Radio、Switch 共用 choice：圆角只对复选框看得出来（单选和开关本来就是圆的）
        const p = g.provider(.{
            .choice = .{ .tone = .success, .parts = &.{ .input = .{ .look = .{ .radius = .{ .all = .full } } } } },
            .slider = .{ .tone = .success, .parts = &.{ .thumb = .{ .look = .{ .radius = .{ .all = .sm } } } } },
            .toggle_group = .{ .look = .{ .radius = .{ .all = .full } }, .parts = &.{ .indicator = .{ .look = .{ .radius = .{ .all = .full } } } } },
        });
        defer p.end();
        var card = g.card(.{ .padding = .sm });
        defer card.end();
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer col.end();
        _ = g.small("provider 里统一定制", .{ .tone = .muted });
        _ = g.key("brand");
        sample(g, &s.brand);
    }
}
