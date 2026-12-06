// 供应商档案：同一份详情（columns = 0，按宽度定栏数）放在窄的卡片与宽的区域里，各自按宽度排成一栏、两栏或三栏；
// 拖动右边的手柄看栏数随宽度变化。信用代码、银行账号、地址可以一键复制（copyable），地址复制的是完整写法（copy_text）
const kit = @import("kit");
pub const source = @embedFile("supplier.zig");

const State = struct { width: ?f32 = 40 * 16 };

fn fill(g: *kit.Gui, d: *kit.descriptions.Descriptions) void {
    d.text("供应商", "华辰精密机械有限公司", .{});
    d.text("信用代码", "91310115MA1K4QXX2R", .{ .copyable = true });
    {
        const v = d.item("等级", .{});
        defer v.end();
        _ = g.badge("A 级", .{ .tone = .success });
    }
    d.text("联系人", "林小满 · 138 0013 8000", .{});
    d.text("开户行", "招商银行上海张江支行", .{});
    d.text("银行账号", "6214 8301 2345 6789", .{ .copyable = true, .copy_text = "6214830123456789" });
    d.text("地址", "上海浦东张江高科园区 88 号", .{ .copyable = true, .copy_text = "上海市浦东新区张江高科技园区碧波路 88 号 3 号楼", .span = 3 });
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const row = g.flex(.{ .layout = .{ .gap = .lg, .wrap = .on, .align_items = .start } });
    defer row.end();
    {
        var card = g.card(.{ .layout = .{ .shrink = .off }, .raw = .{ .width_px = 20 * 16 } });
        defer card.end();
        var d = g.descriptions(.{ .title = "抽屉里（窄）", .columns = 0, .min_item_width = 220 });
        defer d.end();
        fill(g, &d);
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs, .grow = .on, .min_width = .none } });
    defer col.end();
    {
        // 可以拖宽的区域：右边一条宽度调整手柄
        const area = g.flex(.{
            .layout = .{ .direction = .column, .padding = .{ .all = .lg }, .overflow = .clip },
            .look = .{ .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .md } },
            .raw = .{ .width_px = s.width orelse (40 * 16) },
        });
        defer area.end();
        {
            var d = g.descriptions(.{ .title = "详情页（拖动右边调宽）", .columns = 0, .min_item_width = 220 });
            defer d.end();
            fill(g, &d);
        }
        _ = g.resizeHandle("调整详情页宽度", &s.width, .{ .min = 16 * 16, .default_width = 40 * 16 });
    }
    _ = g.small("每栏不窄于 220px，最多 4 栏；地址跨 3 栏，栏数少时按栏数封顶", .{ .tone = .muted });
}
