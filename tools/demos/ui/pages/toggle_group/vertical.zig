// 竖排、放进 Field（以标签为名称、沿用不可用）；单项可以单独不可用
const kit = @import("kit");
pub const source = @embedFile("vertical.zig");

const L = kit.lucide;
const Appearance = enum { light, dark, system };
const Density = enum { compact, comfortable, spacious };
const State = struct { appearance: Appearance = .system, density: Density = .comfortable };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const grid = g.grid(.{ .layout = .{ .gap = .lg }, .raw = .{ .min_item_em = 12.0 * 16.0 / 14.0 } });
    defer grid.end();
    {
        const f = g.field("外观", .{});
        defer f.end();
        var grp = g.toggleGroup("外观", .{ .orientation = .vertical, .required = true });
        defer grp.end();
        _ = grp.option("亮色", &s.appearance, Appearance.light, .{ .icon = &L.sun });
        _ = grp.option("暗色", &s.appearance, Appearance.dark, .{ .icon = &L.moon });
        _ = grp.option("跟随系统", &s.appearance, Appearance.system, .{ .icon = &L.monitor });
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const f = g.field("整组不可用", .{});
        defer f.end();
        var grp = g.toggleGroup("整组不可用", .{ .required = true, .disabled = true });
        defer grp.end();
        _ = grp.option("紧凑", &s.density, Density.compact, .{});
        _ = grp.option("适中", &s.density, Density.comfortable, .{});
    }
    const f = g.field("单项不可用", .{});
    defer f.end();
    var grp = g.toggleGroup("单项不可用", .{ .required = true, .size = .lg });
    defer grp.end();
    _ = grp.option("紧凑", &s.density, Density.compact, .{});
    _ = grp.option("适中", &s.density, Density.comfortable, .{});
    _ = grp.option("宽松", &s.density, Density.spacious, .{ .disabled = true });
}
