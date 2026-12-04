// 组织架构：只看不改。节点是名片式的 DiagramNode（起始边放头像，标题是姓名、说明是岗位，总经理用强调色），
// 连线是排好的折线；fit_view 第一次就把整张图放进视口，左下角是缩放按钮（d.controls）。
// 拖动空白处平移，滚轮缩放
const kit = @import("kit");
pub const source = @embedFile("org.zig");
const D = kit.diagram;

const Person = struct { name: []const u8, title: []const u8, manager: ?usize = null };

const people = [_]Person{
    .{ .name = "周明远", .title = "总经理" },
    .{ .name = "林晓", .title = "采购部 · 经理", .manager = 0 },
    .{ .name = "陈思雨", .title = "质量部 · 经理", .manager = 0 },
    .{ .name = "王建国", .title = "财务部 · 经理", .manager = 0 },
    .{ .name = "赵一凡", .title = "采购专员", .manager = 1 },
    .{ .name = "孙悦", .title = "采购专员", .manager = 1 },
    .{ .name = "李想", .title = "质量工程师", .manager = 2 },
    .{ .name = "吴佳", .title = "会计", .manager = 3 },
    .{ .name = "郑一鸣", .title = "出纳", .manager = 3 },
};

const width = 176;
const height = 60;
const gap_x = 24;
const gap_y = 64;

const Layout = struct { nodes: [people.len]D.Node, edges: [people.len - 1]D.Edge };

/// 从上往下的树：叶子按顺序排开，上级居中在下属上方；连线从上级的底边中点往下一半、横到下属上方、再到下属的顶边中点
const org: Layout = blk: {
    var out: Layout = undefined;
    var next: f32 = 0;
    const Place = struct {
        fn place(o: *Layout, nx: *f32, i: usize, depth: f32) f32 {
            var first: ?f32 = null;
            var last: f32 = 0;
            for (people, 0..) |p, k| if (p.manager == i) {
                const c = place(o, nx, k, depth + 1);
                if (first == null) first = c;
                last = c;
            };
            const center = if (first) |f| (f + last) / 2 else c: {
                const c = nx.* * (width + gap_x) + width / 2;
                nx.* += 1;
                break :c c;
            };
            o.nodes[i] = .{ .id = i + 1, .x = center - width / 2, .y = depth * (height + gap_y), .width = width, .height = height, .label = people[i].name ++ "，" ++ people[i].title };
            return center;
        }
    };
    _ = Place.place(&out, &next, 0, 0);
    var e: usize = 0;
    for (people, 0..) |p, i| if (p.manager) |m| {
        const a = out.nodes[m];
        const b = out.nodes[i];
        const mid_y = a.y + height + gap_y / 2;
        const pts = [_]D.Point{ .{ a.x + width / 2, a.y + height }, .{ a.x + width / 2, mid_y }, .{ b.x + width / 2, mid_y }, .{ b.x + width / 2, b.y } };
        out.edges[e] = .{ .id = 100 + i, .from = m + 1, .to = i + 1, .points = &pts };
        e += 1;
    };
    break :blk out;
};

pub fn demo(g: *kit.Gui) void {
    const view = g.state(D.State, g.core.scopeId(0), .{});
    var d = g.diagram("组织架构", &org.nodes, &org.edges, view, .{ .fit_view = true, .height_px = 352 });
    defer d.end();
    while (d.next()) |n| {
        const p = people[n.index];
        g.diagramNode(.{ .avatar = p.name, .title = p.name, .description = p.title, .tone = if (p.manager == null) .accent else .neutral, .@"align" = .start });
    }
    d.controls(.{});
}
