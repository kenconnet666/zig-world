// 网格：按样子挑材质。每格不窄于 min_item_em，放得下几列排几列；分组的第一项另起一行，←→ 前后一项、↑↓ 上下一行的同一列，
// 已选的描一圈品牌色。格子里自己写内容：径向渐变的色块（在 CPU 上画成位图）和名字
const std = @import("std");
const kit = @import("kit");
const ui = @import("ui");
pub const source = @embedFile("materials.zig");

const Material = struct { id: []const u8, name: []const u8, kind: []const u8, light: u32, dark: u32 };

const materials = [_]Material{
    .{ .id = "gold", .name = "金", .kind = "金属", .light = 0xffe9a3, .dark = 0x9a6b12 },
    .{ .id = "copper", .name = "铜", .kind = "金属", .light = 0xffc6a3, .dark = 0x8a4220 },
    .{ .id = "chrome", .name = "铬", .kind = "金属", .light = 0xffffff, .dark = 0x5b6470 },
    .{ .id = "steel", .name = "拉丝钢", .kind = "金属", .light = 0xdfe3e8, .dark = 0x6c737c },
    .{ .id = "paint", .name = "车漆", .kind = "涂层", .light = 0xff8a8a, .dark = 0x8c0d0d },
    .{ .id = "plastic", .name = "亮面塑料", .kind = "涂层", .light = 0x9fd8ff, .dark = 0x1867a8 },
    .{ .id = "rubber", .name = "橡胶", .kind = "涂层", .light = 0x5a5a5a, .dark = 0x111111 },
    .{ .id = "oak", .name = "橡木", .kind = "天然", .light = 0xe8b879, .dark = 0x7a4a1c },
    .{ .id = "marble", .name = "大理石", .kind = "天然", .light = 0xffffff, .dark = 0xbfc4c9 },
    .{ .id = "concrete", .name = "混凝土", .kind = "天然", .light = 0xd6d3cd, .dark = 0x8a867f },
};

const options = blk: {
    var out: [materials.len]kit.ListOption([]const u8) = undefined;
    for (materials, &out) |m, *o| o.* = .{ .value = m.id, .label = m.name, .group = m.kind };
    break :blk out;
};

/// 色块：亮处在 (35%, 30%) 的径向渐变（同对面 radial-gradient(circle at 35% 30%, light, dark)）
const side = 64;
var pixels: [materials.len][side * side * 4]u8 = undefined;
var swatches: [materials.len]?ui.Bitmap = @splat(null);

fn swatch(i: usize) *const ui.Bitmap {
    if (swatches[i] == null) {
        const m = materials[i];
        const cx: f32 = 0.35 * side;
        const cy: f32 = 0.30 * side;
        // 渐变半径到最远的角（farthest-corner）
        const r = @sqrt((side - cx) * (side - cx) + (side - cy) * (side - cy));
        for (0..side) |y| for (0..side) |x| {
            const dx = @as(f32, @floatFromInt(x)) + 0.5 - cx;
            const dy = @as(f32, @floatFromInt(y)) + 0.5 - cy;
            const t = @min(1, @sqrt(dx * dx + dy * dy) / r);
            const px = pixels[i][(y * side + x) * 4 ..][0..4];
            for (0..3) |k| {
                const a: f32 = @floatFromInt((m.light >> @intCast(16 - 8 * k)) & 0xff);
                const b: f32 = @floatFromInt((m.dark >> @intCast(16 - 8 * k)) & 0xff);
                px[k] = @intFromFloat(@round(a + (b - a) * t));
            }
            px[3] = 255;
        };
        swatches[i] = .{ .key = 0x5A7C_0000 + @as(u64, m.light) * 31 + m.dark, .width = side, .height = side, .pixels = &pixels[i] };
    }
    return &swatches[i].?;
}

const State = struct { material: ?[]const u8 = "oak" };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        var lb = g.listbox("材质", &s.material, &options, .{ .grid = true, .min_item_em = 5.5, .layout = .{ .width = .fill }, .raw = .{ .max_width_em = 28.0 * 16 / 14, .max_height_px = 18 * 16 } });
        while (lb.next()) |row| {
            defer row.end();
            const i = for (materials, 0..) |m, k| {
                if (std.mem.eql(u8, m.id, row.item.value)) break k;
            } else 0;
            _ = g.avatar("", .{ .image = swatch(i), .decorative = true, .raw = .{ .width_em = 3, .height_em = 3 } });
            _ = g.small(row.item.label, .{});
        }
        _ = lb.end();
    }
    const chosen = for (materials) |m| {
        if (s.material != null and std.mem.eql(u8, m.id, s.material.?)) break m.name;
    } else "无";
    _ = g.small(g.core.fmt("已选：{s}", .{chosen}), .{ .tone = .muted });
}
