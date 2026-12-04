// 两千个资源：文件夹是图标，贴图的缩略图陆续加载；按名字筛选、调方格大小、切换网格 / 列表。
// 空白处拖动框选；把选中的拖到下面的“场景”里松开就放进去；F2 改名（名字存在自己的表里）
const std = @import("std");
const kit = @import("kit");
const pictures = @import("../image/root.zig");
pub const source = @embedFile("browser.zig");

const kinds = [_][]const u8{ "钢板", "支架", "法兰", "螺栓", "轴套" };

const State = struct {
    grid: kit.asset_grid.State = .{},
    query: std.ArrayList(u8) = .empty,
    tile: f32 = 96,
    /// 筛选后留下的键（键就是资源编号）
    keys: std.ArrayList(u64) = .empty,
    filter: ?u64 = null,
    opened: ?u64 = null,
    start: ?f64 = null,
    list: bool = false,
    /// 拖进场景的个数、场景区的 id（松开时指针下是它就算放进去）
    placed: usize = 0,
    scene: u64 = 0,
    /// 改过的名字：键 → 新名字
    names: std.AutoHashMapUnmanaged(u64, []u8) = .empty,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.grid.deinit(gpa);
        s.query.deinit(gpa);
        s.keys.deinit(gpa);
        var it = s.names.valueIterator();
        while (it.next()) |v| gpa.free(v.*);
        s.names.deinit(gpa);
    }
};

fn nameOf(g: *kit.Gui, key: u64) []const u8 {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.names.get(key)) |n| return n;
    if (key % 9 == 0) return g.fmt("文件夹 {d}", .{key / 9 + 1});
    return g.fmt("{s}_{d:0>4}.png", .{ kinds[key % kinds.len], key });
}

pub fn demo(g: *kit.Gui) void {
    const gpa = g.gpa();
    const s = g.state(State, g.core.scopeId(0), .{});
    const bracket = g.state(pictures.Drawing, g.core.scopeId(1), .{});
    if (bracket.source() == .loading) bracket.load(gpa, pictures.bracket);
    const plate = g.state(pictures.Drawing, g.core.scopeId(2), .{});
    if (plate.source() == .loading) plate.load(gpa, pictures.plate);
    const now = g.input().time;
    const start = s.start orelse blk: {
        s.start = now;
        break :blk now;
    };
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        const bar = g.flex(.{ .layout = .{ .align_items = .center, .gap = .md, .wrap = .on } });
        defer bar.end();
        _ = g.searchField(&s.query, .{ .size = .sm, .placeholder = "按名字筛选", .raw = .{ .width_em = 16 } });
        _ = g.slider("方格大小", &s.tile, .{ .min = 64, .max = 160, .step = 8, .raw = .{ .width_em = 12 } });
        var grp = g.toggleGroup("视图", .{ .size = .sm });
        defer grp.end();
        _ = grp.option("网格", &s.list, false, .{ .icon = &kit.lucide.layout_grid });
        _ = grp.option("列表", &s.list, true, .{ .icon = &kit.lucide.list });
    }
    // 筛选词变了才重算留下的键
    const h = std.hash.Wyhash.hash(0, s.query.items);
    if (s.filter != h) {
        s.filter = h;
        s.keys.clearRetainingCapacity();
        for (0..2000) |k| {
            if (s.query.items.len == 0 or std.mem.find(u8, nameOf(g, k), s.query.items) != null) s.keys.append(gpa, k) catch return;
        }
    }
    {
        var grid = g.assetGrid("资源", &s.grid, s.keys.items, .{ .tile_px = s.tile, .height_px = 400, .view = if (s.list) .list else .grid });
        defer grid.end();
        while (grid.next()) |cell| {
            var c = cell;
            defer c.end();
            if (c.key % 9 == 0) {
                c.icon(&kit.lucide.folder);
            } else if (now - start < 0.4 + @as(f64, @floatFromInt(c.key % 7)) * 0.25) {
                // 模拟异步加载：缩略图陆续到达，到之前是扫光占位
                c.image(.loading);
                g.core.wakeAt(start + 2.2);
            } else c.image(if (c.key % 2 == 0) bracket.source() else plate.source());
            c.label(nameOf(g, c.key));
            c.detail(if (c.key % 9 == 0) "文件夹" else g.fmt("{d} KB", .{12 + c.key % 300}));
        }
        if (grid.opened) |i| s.opened = s.keys.items[i];
        if (grid.dropped) |dr| if (dr.target == s.scene and s.scene != 0) {
            s.placed += dr.keys.len;
        };
        if (grid.renamed) |r| {
            const old = s.names.fetchRemove(r.key);
            if (old) |kv| gpa.free(kv.value);
            s.names.put(gpa, r.key, gpa.dupe(u8, r.name) catch return) catch return;
            s.filter = null;
        }
    }
    // 放资源的场景：可交互的一块（松开时指针下是它）
    {
        const scene = g.flex(.{ .layout = .{ .align_items = .center, .justify = .center, .padding = .{ .all = .md } }, .look = .{ .background = .surface_alt, .border = .{ .width = .xxs, .color = .border, .dashed = .on }, .radius = .{ .all = .md } }, .input = .{ .cursor = .default } });
        defer scene.end();
        s.scene = scene.el.id();
        _ = g.text(if (s.placed == 0) "把资源拖到这里（场景）" else g.fmt("场景里有 {d} 个资源", .{s.placed}), .{ .tone = .muted, .size = .sm });
    }
    const opened = if (s.opened) |k| nameOf(g, k) else "—";
    _ = g.small(g.fmt("共 {d} 项，已选 {d} 项；最后打开：{s}", .{ s.keys.items.len, s.grid.selected.count(), opened }), .{ .tone = .muted });
}
