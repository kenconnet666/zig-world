//! 画布的连线路由、端口和自动排版（纯函数，不碰界面）。对照 vue-tsx-pro diagram/route.ts、ports.ts、layout.ts。
//!
//! - 正交路由（`routeOrthogonal`、一组一起的 `routeEdges`）：连线只走横竖，绕开节点，拐弯尽量少；同一个节点同一条边上的
//!   几条线按对端的位置均匀排开（圆、菱形都接在边的中点）。做法同 Wybrow 等人的正交连接线路由（开源实现见
//!   orthogonal-connector，MIT）：节点外扩 margin 作障碍，两端从所在边伸出一小段；障碍的边线、两端、两端之间的中线画成
//!   横竖“标尺”，标尺交点（不在障碍里的）是格点；在格点上跑 A*，代价是长度加拐弯惩罚，状态带方向，同样长时选拐弯少的。
//!   找不到路时退回成 Z 形的三段（不避障）。只取两端附近的障碍，几百个节点的画布上单条线的格点也在几千以内。
//! - 有名字的端口（节点图）：`portSide`、`portPoint` 给出端口在哪条边、沿边的哪个位置。
//! - 贝塞尔曲线（`bezierRoute`）：控制点沿两端的边朝外伸出两端距离的一半（至少 40），输出在右、输入在左时是 S 形。
//! - 分层排版（`layoutLayers`）：从根沿连线走，按最长步数从左往右分列，同一列从上往下排，每列在最高的那列里垂直居中；
//!   绕回去的线（环）不算步数，不该影响排版的线（流程图的退回）由调用方先去掉；已有位置的节点用自己的。
const std = @import("std");
const diagram = @import("diagram.zig");
const Point = diagram.Point;
const Side = diagram.Side;
const Node = diagram.Node;
const Edge = diagram.Edge;
const Port = diagram.Port;

/// 矩形：x、y、宽、高（画布坐标）
pub const Rect = [4]f32;

pub fn rectOf(n: Node) Rect {
    return .{ n.x, n.y, n.width, n.height };
}

fn center(r: Rect) Point {
    return .{ r[0] + r[2] / 2, r[1] + r[3] / 2 };
}

/// 上下两条边（沿 x 排开）
fn horizontal(side: Side) bool {
    return side == .top or side == .bottom;
}

/// 边的中点
pub fn sidePoint(r: Rect, side: Side) Point {
    return switch (side) {
        .top => .{ r[0] + r[2] / 2, r[1] },
        .right => .{ r[0] + r[2], r[1] + r[3] / 2 },
        .bottom => .{ r[0] + r[2] / 2, r[1] + r[3] },
        .left => .{ r[0], r[1] + r[3] / 2 },
    };
}

/// 离点最近的边（连线拖到节点上时从这条边进去）
pub fn nearestSide(r: Rect, p: Point) Side {
    const d = [4]f32{ @abs(p[1] - r[1]), @abs(p[0] - (r[0] + r[2])), @abs(p[1] - (r[1] + r[3])), @abs(p[0] - r[0]) };
    var best: usize = 0;
    for (d, 0..) |v, k| if (v < d[best]) {
        best = k;
    };
    return @enumFromInt(best);
}

/// 边朝外的方向
fn normal(side: Side) Point {
    return switch (side) {
        .top => .{ 0, -1 },
        .right => .{ 1, 0 },
        .bottom => .{ 0, 1 },
        .left => .{ -1, 0 },
    };
}

/// 两个节点之间按相对位置选出、进的边：横向隔得开就左右连，否则上下连；目标在右边时从右边出、从左边进，在下面时从下边出、
/// 从上边进，反过来亦然
pub fn chooseSides(from: Rect, to: Rect) [2]Side {
    const a = center(from);
    const b = center(to);
    const gap_x = @max(to[0] - (from[0] + from[2]), from[0] - (to[0] + to[2]));
    const gap_y = @max(to[1] - (from[1] + from[3]), from[1] - (to[1] + to[3]));
    if (gap_x >= gap_y) return if (b[0] >= a[0]) .{ .right, .left } else .{ .left, .right };
    return if (b[1] >= a[1]) .{ .bottom, .top } else .{ .top, .bottom };
}

fn inflate(r: Rect, by: f32) Rect {
    return .{ r[0] - by, r[1] - by, r[2] + by * 2, r[3] + by * 2 };
}

/// 点严格在矩形里面（边上不算）
fn inside(r: Rect, p: Point) bool {
    return p[0] > r[0] and p[0] < r[0] + r[2] and p[1] > r[1] and p[1] < r[1] + r[3];
}

/// 横线或竖线段穿过矩形内部
fn crosses(r: Rect, a: Point, b: Point) bool {
    if (a[1] == b[1]) {
        const lo = @min(a[0], b[0]);
        const hi = @max(a[0], b[0]);
        return a[1] > r[1] and a[1] < r[1] + r[3] and hi > r[0] and lo < r[0] + r[2];
    }
    const lo = @min(a[1], b[1]);
    const hi = @max(a[1], b[1]);
    return a[0] > r[0] and a[0] < r[0] + r[2] and hi > r[1] and lo < r[1] + r[3];
}

/// 去掉重复点和共线的中间点（就地，返回留下的部分）
pub fn simplify(points: []Point) []Point {
    var n: usize = 0;
    for (points) |p| {
        if (n > 0 and points[n - 1][0] == p[0] and points[n - 1][1] == p[1]) continue;
        if (n >= 2) {
            const b = points[n - 2];
            const l = points[n - 1];
            if ((b[0] == l[0] and l[0] == p[0]) or (b[1] == l[1] and l[1] == p[1])) {
                points[n - 1] = p;
                continue;
            }
        }
        points[n] = p;
        n += 1;
    }
    return points[0..n];
}

/// 路由的一端：节点的矩形、从哪条边（不写时按两端的相对位置选）、边上的哪一点（端口分配给出；不写时取边的中点）
pub const RouteEnd = struct { rect: Rect, side: ?Side = null, point: ?Point = null };

pub const RouteOptions = struct {
    /// 绕开节点时离节点的距离，也是两端伸出的长度
    margin: f32 = 16,
    /// 拐一个弯折合多少长度：同样能到时选拐弯少的
    bend_penalty: f32 = 40,
};

/// 两个节点之间的正交折线：从 from 的一条边出去，进 to 的一条边，绕开 obstacles（不含两端自己，函数会把两端也算上）。
/// 返回含两端的折线点（画布坐标、帧 arena 里），可以直接当 Edge.points
pub fn routeOrthogonal(a: std.mem.Allocator, from: RouteEnd, to: RouteEnd, obstacles: []const Rect, o: RouteOptions) []Point {
    const margin = o.margin;
    const auto = chooseSides(from.rect, to.rect);
    const from_side = from.side orelse auto[0];
    const to_side = to.side orelse auto[1];
    const start_port = from.point orelse sidePoint(from.rect, from_side);
    const end_port = to.point orelse sidePoint(to.rect, to_side);
    const start: Point = .{ start_port[0] + normal(from_side)[0] * margin, start_port[1] + normal(from_side)[1] * margin };
    const end: Point = .{ end_port[0] + normal(to_side)[0] * margin, end_port[1] + normal(to_side)[1] * margin };

    // 只取两端附近的障碍：两端的包围盒再往外一圈
    const reach = @max(@max(from.rect[2], from.rect[3]), @max(to.rect[2], to.rect[3])) * 2 + margin * 4;
    const left = @min(start[0], end[0]) - reach;
    const right = @max(start[0], end[0]) + reach;
    const top = @min(start[1], end[1]) - reach;
    const bottom = @max(start[1], end[1]) + reach;
    var blocks: std.ArrayList(Rect) = .empty;
    for ([_]Rect{ from.rect, to.rect }) |r| blocks.append(a, inflate(r, margin - 0.5)) catch @panic("OOM");
    for (obstacles) |r0| {
        const r = inflate(r0, margin - 0.5);
        if (r[0] < right and r[0] + r[2] > left and r[1] < bottom and r[1] + r[3] > top) blocks.append(a, r) catch @panic("OOM");
    }

    // 标尺：障碍的边线（再往外半个 margin，线不贴着障碍走）、两端、两端之间的中线
    var xs: std.ArrayList(f32) = .empty;
    var ys: std.ArrayList(f32) = .empty;
    xs.appendSlice(a, &.{ start[0], end[0], (start[0] + end[0]) / 2 }) catch @panic("OOM");
    ys.appendSlice(a, &.{ start[1], end[1], (start[1] + end[1]) / 2 }) catch @panic("OOM");
    for (blocks.items) |r| {
        xs.appendSlice(a, &.{ r[0] - margin / 2, r[0] + r[2] + margin / 2 }) catch @panic("OOM");
        ys.appendSlice(a, &.{ r[1] - margin / 2, r[1] + r[3] + margin / 2 }) catch @panic("OOM");
    }
    const cols = sortedUnique(xs.items);
    const rows = sortedUnique(ys.items);
    const nr = rows.len;
    const cells = cols.len * nr;
    // 每个格点在不在障碍里
    const blocked = a.alloc(bool, cells) catch @panic("OOM");
    for (cols, 0..) |x, c| for (rows, 0..) |y, r| {
        blocked[c * nr + r] = for (blocks.items) |b| {
            if (inside(b, .{ x, y })) break true;
        } else false;
    };

    // A*：状态是格点加进来的方向（0 横、1 竖）；从 start 沿出边的方向出发，到 end 时要沿进边的方向进
    const start_axis: u32 = if (horizontal(from_side)) 1 else 0;
    const end_axis: u32 = if (horizontal(to_side)) 1 else 0;
    const sc: u32 = @intCast(std.mem.findScalar(f32, cols, start[0]).?);
    const sr: u32 = @intCast(std.mem.findScalar(f32, rows, start[1]).?);
    const ec: u32 = @intCast(std.mem.findScalar(f32, cols, end[0]).?);
    const er: u32 = @intCast(std.mem.findScalar(f32, rows, end[1]).?);
    const best = a.alloc(f32, cells * 2) catch @panic("OOM");
    @memset(best, std.math.inf(f32));
    const prev = a.alloc(u32, cells * 2) catch @panic("OOM");
    @memset(prev, std.math.maxInt(u32));
    const Open = struct { state: u32, cost: f32, estimate: f32 };
    var open: std.ArrayList(Open) = .empty;
    const heuristic = struct {
        fn f(p: Point, e: Point) f32 {
            return @abs(p[0] - e[0]) + @abs(p[1] - e[1]);
        }
    }.f;
    const s0 = (sc * @as(u32, @intCast(nr)) + sr) * 2 + start_axis;
    best[s0] = 0;
    open.append(a, .{ .state = s0, .cost = 0, .estimate = heuristic(start, end) }) catch @panic("OOM");
    var found: ?u32 = null;
    while (open.items.len > 0) {
        // 格点不多，按估价线性取最小
        var k: usize = 0;
        for (open.items, 0..) |item, i| if (item.estimate < open.items[k].estimate) {
            k = i;
        };
        const cur = open.swapRemove(k);
        if (cur.cost > best[cur.state]) continue;
        const cell = cur.state / 2;
        const c = cell / @as(u32, @intCast(nr));
        const r = cell % @as(u32, @intCast(nr));
        if (c == ec and r == er) {
            found = cur.state;
            break;
        }
        const here: Point = .{ cols[c], rows[r] };
        const steps = [_][3]i64{ .{ -1, 0, 0 }, .{ 1, 0, 0 }, .{ 0, -1, 1 }, .{ 0, 1, 1 } };
        for (steps) |st| {
            const nc = @as(i64, c) + st[0];
            const nrow = @as(i64, r) + st[1];
            if (nc < 0 or nc >= cols.len or nrow < 0 or nrow >= nr) continue;
            const ncu: u32 = @intCast(nc);
            const nru: u32 = @intCast(nrow);
            const ncell = ncu * @as(u32, @intCast(nr)) + nru;
            if (blocked[ncell]) continue;
            const there: Point = .{ cols[ncu], rows[nru] };
            const cut = for (blocks.items) |b| {
                if (crosses(b, here, there)) break true;
            } else false;
            if (cut) continue;
            const axis: u32 = @intCast(st[2]);
            const turn: f32 = if (axis != cur.state % 2) o.bend_penalty else 0;
            const arrive: f32 = if (ncu == ec and nru == er and axis != end_axis) o.bend_penalty else 0;
            const cost = cur.cost + @abs(there[0] - here[0]) + @abs(there[1] - here[1]) + turn + arrive;
            const ns = ncell * 2 + axis;
            if (cost >= best[ns]) continue;
            best[ns] = cost;
            prev[ns] = cur.state;
            open.append(a, .{ .state = ns, .cost = cost, .estimate = cost + heuristic(there, end) }) catch @panic("OOM");
        }
    }
    var out: std.ArrayList(Point) = .empty;
    out.append(a, start_port) catch @panic("OOM");
    if (found) |last| {
        var path: std.ArrayList(Point) = .empty;
        var st = last;
        while (st != std.math.maxInt(u32)) : (st = prev[st]) {
            const cell = st / 2;
            path.append(a, .{ cols[cell / @as(u32, @intCast(nr))], rows[cell % @as(u32, @intCast(nr))] }) catch @panic("OOM");
        }
        std.mem.reverse(Point, path.items);
        out.appendSlice(a, path.items) catch @panic("OOM");
    } else {
        // 找不到路：伸出后走一个 Z 形（不避障）
        const mid: Point = .{ (start[0] + end[0]) / 2, (start[1] + end[1]) / 2 };
        const zig: [4]Point = if (horizontal(from_side))
            .{ start, .{ start[0], mid[1] }, .{ end[0], mid[1] }, end }
        else
            .{ start, .{ mid[0], start[1] }, .{ mid[0], end[1] }, end };
        out.appendSlice(a, &zig) catch @panic("OOM");
    }
    out.append(a, end_port) catch @panic("OOM");
    return simplify(out.items);
}

/// 排好序、去掉重复的值（就地）
fn sortedUnique(v: []f32) []f32 {
    std.mem.sort(f32, v, {}, std.sort.asc(f32));
    var n: usize = 0;
    for (v) |x| {
        if (n > 0 and v[n - 1] == x) continue;
        v[n] = x;
        n += 1;
    }
    return v[0..n];
}

/// 形状只有一个“顶点”接线：圆、菱形每条边上的几条线都接在边的中点，不沿边排开
fn pointed(n: Node) bool {
    return n.shape == .circle or n.shape == .diamond;
}

fn byId(nodes: []const Node, id: u64) ?Node {
    for (nodes) |n| if (n.id == id) return n;
    return null;
}

/// 一组连线一起正交路由（同对面 routeEdges）：先定每条线的出、进边（Edge.from_side / to_side，不写时自动选），同一个节点
/// 同一条边上的几条线按对端中心沿这条边的坐标排序、均匀分布在边上（圆、菱形接在边的中点），再逐条绕开别的节点。
/// 返回和 edges 一一对应的折线（帧 arena 里）；给了 points、接在有名字的端口上、两端节点缺了或是同一个的连线是 null
pub fn routeEdges(a: std.mem.Allocator, nodes: []const Node, edges: []const Edge, o: RouteOptions) []const ?[]const Point {
    const out = a.alloc(?[]const Point, edges.len) catch @panic("OOM");
    @memset(out, null);
    const Plan = struct { edge: usize, ends: [2]Node, sides: [2]Side, points: [2]Point = undefined };
    var plans: std.ArrayList(Plan) = .empty;
    for (edges, 0..) |e, i| {
        if (e.points.len >= 2 or e.from_port != null or e.to_port != null) continue;
        const f = byId(nodes, e.from) orelse continue;
        const t = byId(nodes, e.to) orelse continue;
        if (f.id == t.id) continue;
        const auto = chooseSides(rectOf(f), rectOf(t));
        plans.append(a, .{ .edge = i, .ends = .{ f, t }, .sides = .{ e.from_side orelse auto[0], e.to_side orelse auto[1] } }) catch @panic("OOM");
    }
    // 端口分配：同一节点同一条边上的线按对端中心沿这条边的坐标排序（稳定排序，一样时按连线的先后）
    const Slot = struct { node: u64, side: Side, other: f32, plan: usize, end: u1 };
    var slots: std.ArrayList(Slot) = .empty;
    for (plans.items, 0..) |p, k| for (0..2) |end| {
        const side = p.sides[end];
        const opposite = center(rectOf(p.ends[1 - end]));
        slots.append(a, .{ .node = p.ends[end].id, .side = side, .other = if (horizontal(side)) opposite[0] else opposite[1], .plan = k, .end = @intCast(end) }) catch @panic("OOM");
    };
    std.mem.sort(Slot, slots.items, {}, struct {
        fn lt(_: void, x: Slot, y: Slot) bool {
            if (x.node != y.node) return x.node < y.node;
            if (x.side != y.side) return @intFromEnum(x.side) < @intFromEnum(y.side);
            return x.other < y.other;
        }
    }.lt);
    var i: usize = 0;
    while (i < slots.items.len) {
        var j = i + 1;
        while (j < slots.items.len and slots.items[j].node == slots.items[i].node and slots.items[j].side == slots.items[i].side) j += 1;
        const count: f32 = @floatFromInt(j - i);
        for (slots.items[i..j], 0..) |sl, k| {
            const p = &plans.items[sl.plan];
            const n = p.ends[sl.end];
            const base = sidePoint(rectOf(n), sl.side);
            const span = if (horizontal(sl.side)) n.width else n.height;
            const offset: f32 = if (pointed(n)) 0 else ((@as(f32, @floatFromInt(k)) + 1) / (count + 1) - 0.5) * span;
            p.points[sl.end] = if (horizontal(sl.side)) .{ base[0] + offset, base[1] } else .{ base[0], base[1] + offset };
        }
        i = j;
    }
    var others: std.ArrayList(Rect) = .empty;
    for (plans.items) |p| {
        others.clearRetainingCapacity();
        for (nodes) |n| if (n.id != p.ends[0].id and n.id != p.ends[1].id) others.append(a, rectOf(n)) catch @panic("OOM");
        out[p.edge] = routeOrthogonal(a, .{ .rect = rectOf(p.ends[0]), .side = p.sides[0], .point = p.points[0] }, .{ .rect = rectOf(p.ends[1]), .side = p.sides[1], .point = p.points[1] }, others.items, o);
    }
    return out;
}

// ───────────── 有名字的端口、贝塞尔曲线 ─────────────

/// 端口在哪条边：写了 side 用它，默认输入在左、输出在右
pub fn portSide(p: Port) Side {
    return p.side orelse if (p.direction == .in) .left else .right;
}

/// 节点上叫 name 的端口（下标）
pub fn findPort(n: Node, name: []const u8) ?usize {
    for (n.ports, 0..) |p, k| if (std.mem.eql(u8, p.name, name)) return k;
    return null;
}

/// 端口沿它那条边的位置（0 到 1，从上往下、从左往右）：给了 at 用它，没给时同一条边上没给 at 的端口均匀排开
pub fn portFraction(n: Node, k: usize) f32 {
    const port = n.ports[k];
    if (port.at) |at| return at;
    const side = portSide(port);
    var index: usize = 0;
    var count: usize = 0;
    for (n.ports, 0..) |p, i| if (p.at == null and portSide(p) == side) {
        if (i == k) index = count;
        count += 1;
    };
    return @as(f32, @floatFromInt(index + 1)) / @as(f32, @floatFromInt(count + 1));
}

/// 端口的位置（画布坐标）
pub fn portPoint(n: Node, k: usize) Point {
    const f = portFraction(n, k);
    return switch (portSide(n.ports[k])) {
        .left => .{ n.x, n.y + n.height * f },
        .right => .{ n.x + n.width, n.y + n.height * f },
        .top => .{ n.x + n.width * f, n.y },
        .bottom => .{ n.x + n.width * f, n.y + n.height },
    };
}

/// 两点之间的三次贝塞尔曲线：起点、控制点 1、控制点 2、终点。控制点沿各自的边朝外伸出两端距离的一半（至少 40）：
/// 输出在右、输入在左时是常见的 S 形；终点在起点左边时绕出去的弯也是圆的
pub fn bezierRoute(from: Point, from_side: Side, to: Point, to_side: Side) [4]Point {
    const reach = @max(40, std.math.hypot(to[0] - from[0], to[1] - from[1]) / 2);
    const na = normal(from_side);
    const nb = normal(to_side);
    return .{ from, .{ from[0] + na[0] * reach, from[1] + na[1] * reach }, .{ to[0] + nb[0] * reach, to[1] + nb[1] * reach }, to };
}

/// 贝塞尔曲线上参数 t 处的点（t = 0.5 是连线文字的位置）
pub fn bezierAt(p: []const Point, t: f32) Point {
    const u = 1 - t;
    const w = [4]f32{ u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t };
    return .{ w[0] * p[0][0] + w[1] * p[1][0] + w[2] * p[2][0] + w[3] * p[3][0], w[0] * p[0][1] + w[1] * p[1][1] + w[2] * p[2][1] + w[3] * p[3][1] };
}

/// 贝塞尔曲线取样成折线（点连线、框选、范围用）
pub fn bezierSample(a: std.mem.Allocator, p: []const Point, segments: usize) []Point {
    const out = a.alloc(Point, segments + 1) catch @panic("OOM");
    for (out, 0..) |*q, k| q.* = bezierAt(p, @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(segments)));
    return out;
}

// ───────────── 分层排版 ─────────────

/// 要排的一个节点：大小、已有的位置（左上角；没有时排出来，只给了一个时另一个照排）
pub const LayerNode = struct { id: u64, width: f32, height: f32, x: ?f32 = null, y: ?f32 = null };
/// 一条参与排版的连线
pub const LayerEdge = struct { from: u64, to: u64 };
pub const LayerOptions = struct {
    /// 从这些节点开始走（流程的开始节点）；没走到的节点之后各自起头
    roots: []const u64 = &.{},
    /// 列距（相邻两列左边的距离）
    column_gap: f32 = 190,
    /// 行距（相邻两行上边的距离）
    row_gap: f32 = 96,
    /// 画布边距
    margin: f32 = 32,
};

/// 排好每个节点的位置（左上角，画布坐标），按传入的先后返回。每个格子按最大的节点算，节点在格子里居中
pub fn layoutLayers(a: std.mem.Allocator, nodes: []const LayerNode, edges: []const LayerEdge, o: LayerOptions) []Point {
    const n = nodes.len;
    const indexOf = struct {
        fn f(list: []const LayerNode, id: u64) ?usize {
            for (list, 0..) |item, k| if (item.id == id) return k;
            return null;
        }
    }.f;
    // 每个节点出去的连线（下标对），两端都在的才算
    const Arc = struct { from: usize, to: usize, back: bool = false };
    var arcs: std.ArrayList(Arc) = .empty;
    for (edges) |e| {
        const f = indexOf(nodes, e.from) orelse continue;
        const t = indexOf(nodes, e.to) orelse continue;
        arcs.append(a, .{ .from = f, .to = t }) catch @panic("OOM");
    }
    // 深度优先找出绕回去的线（指向还在路上的节点），去掉它们之后无环；order 是逆后序（拓扑序）
    const Walk = struct {
        arcs: []Arc,
        mark: []u8,
        order: std.ArrayList(usize) = .empty,
        a: std.mem.Allocator,
        fn visit(w: *@This(), v: usize) void {
            w.mark[v] = 1;
            for (w.arcs) |*arc| if (arc.from == v) {
                if (w.mark[arc.to] == 1) arc.back = true else if (w.mark[arc.to] == 0) w.visit(arc.to);
            };
            w.mark[v] = 2;
            w.order.append(w.a, v) catch @panic("OOM");
        }
    };
    var walk: Walk = .{ .arcs = arcs.items, .mark = a.alloc(u8, n) catch @panic("OOM"), .a = a };
    @memset(walk.mark, 0);
    for (o.roots) |id| if (indexOf(nodes, id)) |v| if (walk.mark[v] == 0) walk.visit(v);
    for (0..n) |v| if (walk.mark[v] == 0) walk.visit(v);
    std.mem.reverse(usize, walk.order.items);
    const order = walk.order.items;

    // 按拓扑序算最长步数：列号
    const column = a.alloc(usize, n) catch @panic("OOM");
    @memset(column, 0);
    for (order) |v| for (arcs.items) |arc| if (arc.from == v and !arc.back) {
        column[arc.to] = @max(column[arc.to], column[v] + 1);
    };
    var cell_w: f32 = 0;
    var cell_h: f32 = 0;
    var columns: usize = 0;
    for (nodes, column) |node, c| {
        cell_w = @max(cell_w, node.width);
        cell_h = @max(cell_h, node.height);
        columns = @max(columns, c + 1);
    }
    // 每列有几个、每个节点是这一列的第几个（按拓扑序）
    const members = a.alloc(usize, columns) catch @panic("OOM");
    @memset(members, 0);
    const row = a.alloc(usize, n) catch @panic("OOM");
    for (order) |v| {
        row[v] = members[column[v]];
        members[column[v]] += 1;
    }
    var tallest: usize = 1;
    for (members) |m| tallest = @max(tallest, m);
    const out = a.alloc(Point, n) catch @panic("OOM");
    for (nodes, out, 0..) |node, *p, v| {
        const c: f32 = @floatFromInt(column[v]);
        const shift = (@as(f32, @floatFromInt(tallest)) - @as(f32, @floatFromInt(members[column[v]]))) / 2;
        p.* = .{
            node.x orelse (o.margin + c * o.column_gap + (cell_w - node.width) / 2),
            node.y orelse (o.margin + (@as(f32, @floatFromInt(row[v])) + shift) * o.row_gap + (cell_h - node.height) / 2),
        };
    }
    return out;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

fn box(x: f32, y: f32) Rect {
    return .{ x, y, 100, 40 };
}

/// 每一段都是横线或竖线
fn isOrthogonal(points: []const Point) bool {
    for (points[1..], 0..) |p, i| if (p[0] != points[i][0] and p[1] != points[i][1]) return false;
    return true;
}

/// 折线有没有穿过矩形内部
fn hits(points: []const Point, r: Rect) bool {
    for (points[1..], 0..) |p, i| if (crosses(r, points[i], p)) return true;
    return false;
}

test "连线路由：chooseSides 横向隔得开左右连，否则上下连；同一行是一条直线" {
    try testing.expectEqual([2]Side{ .right, .left }, chooseSides(box(0, 0), box(300, 20)));
    try testing.expectEqual([2]Side{ .left, .right }, chooseSides(box(300, 0), box(0, 0)));
    try testing.expectEqual([2]Side{ .bottom, .top }, chooseSides(box(0, 0), box(20, 200)));
    try testing.expectEqual([2]Side{ .top, .bottom }, chooseSides(box(0, 200), box(20, 0)));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualSlices(Point, &.{ .{ 100, 20 }, .{ 300, 20 } }, routeOrthogonal(a, .{ .rect = box(0, 0) }, .{ .rect = box(300, 0) }, &.{}, .{}));
}

test "连线路由：错开的节点横竖不超过三段；绕开挡在中间的节点；指定从上边出、进上边时往回的线绕到上方" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const zig = routeOrthogonal(a, .{ .rect = box(0, 0) }, .{ .rect = box(300, 160) }, &.{}, .{});
    try testing.expect(isOrthogonal(zig));
    try testing.expectEqual(Point{ 100, 20 }, zig[0]);
    try testing.expectEqual(Point{ 300, 180 }, zig[zig.len - 1]);
    try testing.expect(zig.len <= 4);
    const blocker: Rect = .{ 150, -20, 100, 80 };
    const around = routeOrthogonal(a, .{ .rect = box(0, 0) }, .{ .rect = box(400, 0) }, &.{blocker}, .{});
    try testing.expect(isOrthogonal(around));
    try testing.expect(!hits(around, blocker));
    try testing.expectEqual(Point{ 100, 20 }, around[0]);
    try testing.expectEqual(Point{ 400, 20 }, around[around.len - 1]);
    const back = routeOrthogonal(a, .{ .rect = box(300, 0), .side = .top }, .{ .rect = box(0, 0), .side = .top }, &.{}, .{});
    try testing.expect(isOrthogonal(back));
    try testing.expectEqual(Point{ 350, 0 }, back[0]);
    try testing.expectEqual(Point{ 50, 0 }, back[back.len - 1]);
    var min_y: f32 = 0;
    for (back) |p| min_y = @min(min_y, p[1]);
    try testing.expect(min_y < 0);
    var pts = [_]Point{ .{ 0, 0 }, .{ 5, 0 }, .{ 5, 0 }, .{ 10, 0 }, .{ 10, 10 } };
    try testing.expectEqualSlices(Point, &.{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 } }, simplify(&pts));
}

test "连线路由：同一条边上的几条线按对端的位置均匀排开；圆、菱形都接在边的中点；缺了节点的不路由" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const nodes = [_]Node{
        .{ .id = 1, .x = 0, .y = 100, .width = 100, .height = 90 },
        .{ .id = 2, .x = 300, .y = 0, .width = 100, .height = 40 },
        .{ .id = 3, .x = 300, .y = 125, .width = 100, .height = 40 },
        .{ .id = 4, .x = 300, .y = 250, .width = 100, .height = 40 },
    };
    const edges = [_]Edge{ .{ .id = 14, .from = 1, .to = 4 }, .{ .id = 12, .from = 1, .to = 2 }, .{ .id = 13, .from = 1, .to = 3 }, .{ .id = 19, .from = 1, .to = 9 } };
    const routes = routeEdges(a, &nodes, &edges, .{});
    // 都从右边出去，按 2、3、4 的上下顺序在 90 高的边上排开：四等分点
    try testing.expectEqual(Point{ 100, 122.5 }, routes[1].?[0]);
    try testing.expectEqual(Point{ 100, 145 }, routes[2].?[0]);
    try testing.expectEqual(Point{ 100, 167.5 }, routes[0].?[0]);
    for (routes[0..3]) |r| try testing.expect(isOrthogonal(r.?));
    try testing.expect(routes[3] == null);
    const gate = [_]Node{
        .{ .id = 1, .x = 0, .y = 100, .width = 60, .height = 60, .shape = .diamond },
        .{ .id = 2, .x = 300, .y = 0, .width = 100, .height = 40 },
        .{ .id = 3, .x = 300, .y = 250, .width = 100, .height = 40 },
    };
    const two = routeEdges(a, &gate, &.{ .{ .id = 12, .from = 1, .to = 2 }, .{ .id = 13, .from = 1, .to = 3 } }, .{});
    try testing.expectEqual(Point{ 60, 130 }, two[0].?[0]);
    try testing.expectEqual(Point{ 60, 130 }, two[1].?[0]);
}

test "端口：默认输入在左、输出在右，同一条边上的均匀排开，给了 at 用它；贝塞尔控制点沿边朝外伸出" {
    const ports = [_]Port{ .{ .name = "a", .direction = .in }, .{ .name = "b", .direction = .in }, .{ .name = "out", .direction = .out, .at = 0.25 } };
    const n: Node = .{ .id = 1, .x = 10, .y = 0, .width = 100, .height = 90, .ports = &ports };
    try testing.expectEqual(Point{ 10, 30 }, portPoint(n, 0));
    try testing.expectEqual(Point{ 10, 60 }, portPoint(n, 1));
    try testing.expectEqual(Point{ 110, 22.5 }, portPoint(n, 2));
    try testing.expectEqual(@as(?usize, 2), findPort(n, "out"));
    const c = bezierRoute(.{ 0, 0 }, .right, .{ 200, 0 }, .left);
    try testing.expectEqual([4]Point{ .{ 0, 0 }, .{ 100, 0 }, .{ 100, 0 }, .{ 200, 0 } }, c);
    try testing.expectEqual(Point{ 100, 0 }, bezierAt(&c, 0.5));
    // 离得近时至少伸出 40
    try testing.expectEqual(Point{ 40, 0 }, bezierRoute(.{ 0, 0 }, .right, .{ 20, 0 }, .left)[1]);
}

test "分层排版：按步数从左往右分列，环不算步数；同一列上下排开、在最高的列里居中；已有位置的不动；小的节点在格子里居中" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const chain = layoutLayers(a, &.{ .{ .id = 1, .width = 140, .height = 52 }, .{ .id = 2, .width = 140, .height = 52 }, .{ .id = 3, .width = 140, .height = 52 }, .{ .id = 4, .width = 140, .height = 52 } }, &.{ .{ .from = 1, .to = 2 }, .{ .from = 2, .to = 3 }, .{ .from = 3, .to = 2 }, .{ .from = 3, .to = 4 } }, .{ .roots = &.{1} });
    for (chain[1..], 0..) |p, i| try testing.expect(p[0] > chain[i][0]);
    const placed = layoutLayers(a, &.{
        .{ .id = 1, .width = 140, .height = 52 },
        .{ .id = 2, .width = 140, .height = 52 },
        .{ .id = 3, .width = 140, .height = 52 },
        .{ .id = 4, .width = 140, .height = 52, .x = 500, .y = 20 },
        .{ .id = 5, .width = 100, .height = 40 },
    }, &.{ .{ .from = 1, .to = 2 }, .{ .from = 1, .to = 3 }, .{ .from = 2, .to = 4 }, .{ .from = 4, .to = 5 } }, .{ .roots = &.{1} });
    try testing.expectEqual(placed[1][0], placed[2][0]);
    try testing.expect(placed[1][1] != placed[2][1]);
    try testing.expectEqual((placed[1][1] + placed[2][1]) / 2, placed[0][1]);
    try testing.expectEqual(Point{ 500, 20 }, placed[3]);
    try testing.expectEqual(@as(f32, 32 + 3 * 190 + 20), placed[4][0]);
}
