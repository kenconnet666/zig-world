//! 拓扑的存储：点、边、面各一个句柄池（`core.TaggedPool`，句柄和几何类型无关），代替 truck 的 `Arc<Mutex<几何>>`。
//!
//! - 点存坐标；边存两端点（绝对方向）和曲线；面存边界环（绝对方向）和曲面。
//! - **有向边 / 有向面是值**：`Edge = { id, reversed }`、`Face = { id, reversed }`。`inverse()` 只翻朝向、id 不变
//!   （truck 的 `Edge` 克隆后共享同一个 Arc，语义一样）。环（`Wire`）、壳（`Shell`）是普通的列表。
//! - 面的边界在存储里共享：同一个面的所有副本看到同一份边界（truck 里面的克隆各有一份边界、
//!   `add_boundary` 会换新 id；这里不换，自己定的：面就是 id，更简单一致）。
//! - 回收：一次建模用一个 Store，中间产物留在里面，最后 `retain` 标记从根可达的、删掉其余的（代替引用计数）。
//! - Store 持有分配器：结果里的 Wire / Shell 都用 `store.gpa` 分配，调用方用它释放。
//! - 面带一个来源标签（拓扑命名，用户 2026-12-05 定的做法）：驻留在存储里的名字的编号（0 是没有）。劈开、粘合、
//!   布尔、倒圆角、拷贝出的面继承来源面的标签，文档按名字引用棱（两侧面的名字），前面的尺寸变了也对得上。
//!
//! 移植自 truck 94a2088 truck-topology/src/{lib,vertex,edge,face,errors}.rs（Apache-2.0）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("core");
const wire_ops = @import("wire.zig");

const VertexTag = struct {};
const EdgeTag = struct {};
const FaceTag = struct {};
pub const VertexId = core.Handle(VertexTag);
pub const EdgeId = core.Handle(EdgeTag);
pub const FaceId = core.Handle(FaceTag);

/// 句柄当哈希表的键
pub fn key(id: anytype) u64 {
    return @bitCast(id);
}

/// 有向边
pub const Edge = struct {
    id: EdgeId,
    reversed: bool = false,

    pub fn inverse(e: Edge) Edge {
        return .{ .id = e.id, .reversed = !e.reversed };
    }
    /// 同一条边（不管朝向）
    pub fn sameAs(a: Edge, b: Edge) bool {
        return a.id.eql(b.id);
    }
    pub fn eql(a: Edge, b: Edge) bool {
        return a.id.eql(b.id) and a.reversed == b.reversed;
    }
};

/// 有向面
pub const Face = struct {
    id: FaceId,
    reversed: bool = false,

    pub fn inverse(f: Face) Face {
        return .{ .id = f.id, .reversed = !f.reversed };
    }
    pub fn sameAs(a: Face, b: Face) bool {
        return a.id.eql(b.id);
    }
    pub fn eql(a: Face, b: Face) bool {
        return a.id.eql(b.id) and a.reversed == b.reversed;
    }
};

/// 环：首尾相接的有向边
pub const Wire = std.ArrayList(Edge);
/// 壳：有向面的集合
pub const Shell = std.ArrayList(Face);

/// 实体：若干个封闭、连通、流形的壳。法向朝外的是外壳、朝里的是空腔；可以有好几块（好几个外壳：并了不相交的体、
/// 拉伸几个分开的轮廓，同 truck）。布尔运算按测出来的朝向分块，不靠壳的顺序
pub const Solid = struct {
    shells: std.ArrayList(Shell) = .empty,

    pub fn deinit(s: *Solid, gpa: Allocator) void {
        for (s.shells.items) |*sh| sh.deinit(gpa);
        s.shells.deinit(gpa);
        s.* = undefined;
    }
};

/// 拓扑构造的错误（truck-topology 的 `Error` 和边拼接的错误）
pub const Error = error{
    /// 边的两端是同一个点
    SameVertex,
    /// 空环
    EmptyWire,
    /// 环不封闭
    NotClosedWire,
    /// 环不简单（有点被两条以上的边共用）
    NotSimpleWire,
    /// 面的几个边界环有公共点
    NotDisjointWires,
    /// 空壳
    EmptyShell,
    /// 壳不连通
    NotConnected,
    /// 壳不封闭
    NotClosedShell,
    /// 壳不是流形（有奇异点）
    NotManifold,
    /// 拼接的两条边不相接
    DisconnectedVertex,
} || Allocator.Error;

/// 面的一个边界环（按面的朝向）：反向的面把绝对边界倒过来、每条边反向，不分配
pub const BoundaryView = struct {
    edges: []const Edge,
    reversed: bool,

    pub fn len(b: BoundaryView) usize {
        return b.edges.len;
    }
    pub fn at(b: BoundaryView, k: usize) Edge {
        return if (b.reversed) b.edges[b.edges.len - 1 - k].inverse() else b.edges[k];
    }
    /// 拷成一个独立的环
    pub fn toWire(b: BoundaryView, gpa: Allocator) Allocator.Error!Wire {
        var w: Wire = .empty;
        try w.ensureTotalCapacity(gpa, b.edges.len);
        for (0..b.edges.len) |k| w.appendAssumeCapacity(b.at(k));
        return w;
    }
};

fn deinitGeom(x: anytype, gpa: Allocator) void {
    if (@typeInfo(@TypeOf(x.*)) == .@"struct" or @typeInfo(@TypeOf(x.*)) == .@"union") {
        if (@hasDecl(@TypeOf(x.*), "deinit")) x.deinit(gpa);
    }
}

fn cloneGeom(x: anytype, gpa: Allocator) Allocator.Error!@TypeOf(x.*) {
    if (@typeInfo(@TypeOf(x.*)) == .@"struct" or @typeInfo(@TypeOf(x.*)) == .@"union") {
        if (@hasDecl(@TypeOf(x.*), "clone")) return x.clone(gpa);
    }
    return x.*;
}

/// 拓扑存储：P 是点的类型，C 是曲线，S 是曲面（测试里可以是整数之类的占位）
pub fn Store(comptime P: type, comptime C: type, comptime S: type) type {
    return struct {
        const Self = @This();
        pub const Point = P;
        pub const Curve = C;
        pub const Surface = S;

        const VertexRec = struct { point: P };
        const EdgeRec = struct { v: [2]VertexId, curve: C };
        const FaceRec = struct { boundaries: std.ArrayList(Wire), surface: S, tag: u32 = 0 };

        gpa: Allocator,
        vertices: core.TaggedPool(VertexRec, VertexTag) = .empty,
        edges: core.TaggedPool(EdgeRec, EdgeTag) = .empty,
        faces: core.TaggedPool(FaceRec, FaceTag) = .empty,
        /// 面标签的名字：标签 k 是 names[k - 1]
        names: std.ArrayList([]u8) = .empty,
        name_ids: std.StringHashMapUnmanaged(u32) = .empty,

        pub fn init(gpa: Allocator) Self {
            return .{ .gpa = gpa };
        }

        pub fn deinit(s: *Self) void {
            var ei = s.edges.iterator();
            while (ei.next()) |e| deinitGeom(&e.value.curve, s.gpa);
            var fi = s.faces.iterator();
            while (fi.next()) |f| s.freeFace(f.value);
            var vi = s.vertices.iterator();
            while (vi.next()) |v| deinitGeom(&v.value.point, s.gpa);
            s.vertices.deinit(s.gpa);
            s.edges.deinit(s.gpa);
            s.faces.deinit(s.gpa);
            for (s.names.items) |n| s.gpa.free(n);
            s.names.deinit(s.gpa);
            s.name_ids.deinit(s.gpa);
            s.* = undefined;
        }

        // ─── 面的标签 ───

        /// 名字 → 标签（≥ 1，同一个名字总是同一个）
        pub fn intern(s: *Self, name: []const u8) Allocator.Error!u32 {
            if (s.name_ids.get(name)) |id| return id;
            const copy = try s.gpa.dupe(u8, name);
            errdefer s.gpa.free(copy);
            try s.names.append(s.gpa, copy);
            errdefer _ = s.names.pop();
            const id: u32 = @intCast(s.names.items.len);
            try s.name_ids.put(s.gpa, copy, id);
            return id;
        }
        /// 标签的名字（没有标签是 ""）
        pub fn tagName(s: *const Self, tag: u32) []const u8 {
            return if (tag == 0 or tag > s.names.items.len) "" else s.names.items[tag - 1];
        }
        /// 名字已经驻留过就给它的标签（不新建）
        pub fn findTag(s: *const Self, name: []const u8) ?u32 {
            return s.name_ids.get(name);
        }
        pub fn faceTag(s: *const Self, f: Face) u32 {
            return s.faces.getConst(f.id).?.tag;
        }
        pub fn setFaceTag(s: *Self, f: Face, tag: u32) void {
            s.faces.get(f.id).?.tag = tag;
        }
        /// 新面继承来源面的标签
        pub fn inheritTag(s: *Self, f: Face, from: Face) void {
            s.setFaceTag(f, s.faceTag(from));
        }

        fn freeFace(s: *Self, f: *FaceRec) void {
            for (f.boundaries.items) |*w| w.deinit(s.gpa);
            f.boundaries.deinit(s.gpa);
            deinitGeom(&f.surface, s.gpa);
        }

        // ─── 点 ───

        pub fn addVertex(s: *Self, p: P) Allocator.Error!VertexId {
            return s.vertices.add(s.gpa, .{ .point = p });
        }

        pub fn addVertices(s: *Self, points: []const P, out: []VertexId) Allocator.Error!void {
            for (points, out) |p, *o| o.* = try s.addVertex(p);
        }

        pub fn point(s: *const Self, v: VertexId) *P {
            return @constCast(&s.vertices.getConst(v).?.point);
        }

        // ─── 边 ───

        /// 从 front 到 back 的新边（两端不能是同一个点）。接管 curve（出错时不接管）
        pub fn addEdge(s: *Self, front_v: VertexId, back_v: VertexId, curve_: C) Error!Edge {
            if (front_v.eql(back_v)) return error.SameVertex;
            return s.addEdgeUnchecked(front_v, back_v, curve_);
        }

        pub fn addEdgeUnchecked(s: *Self, front_v: VertexId, back_v: VertexId, curve_: C) Allocator.Error!Edge {
            return .{ .id = try s.edges.add(s.gpa, .{ .v = .{ front_v, back_v }, .curve = curve_ }) };
        }

        /// 新建一条几何和端点都一样、但 id 不同的边（truck 的 `absolute_clone`）
        pub fn cloneEdge(s: *Self, e: Edge) Allocator.Error!Edge {
            const r = s.edges.getConst(e.id).?;
            const c = try cloneGeom(&r.curve, s.gpa);
            const v = r.v;
            return .{ .id = try s.edges.add(s.gpa, .{ .v = v, .curve = c }), .reversed = e.reversed };
        }

        /// 两端点（按边的朝向）
        pub fn ends(s: *const Self, e: Edge) [2]VertexId {
            const v = s.edges.getConst(e.id).?.v;
            return if (e.reversed) .{ v[1], v[0] } else v;
        }
        pub fn front(s: *const Self, e: Edge) VertexId {
            return s.ends(e)[0];
        }
        pub fn back(s: *const Self, e: Edge) VertexId {
            return s.ends(e)[1];
        }

        /// 边的曲线（绝对方向）
        pub fn curve(s: *const Self, e: Edge) *C {
            return @constCast(&s.edges.getConst(e.id).?.curve);
        }

        /// 按边的朝向的曲线（拷一份，反向的边把曲线反过来）
        pub fn orientedCurve(s: *const Self, e: Edge) Allocator.Error!C {
            var c = try cloneGeom(s.curve(e), s.gpa);
            if (e.reversed) c.invert();
            return c;
        }

        /// 曲线的两端和两个点的坐标重合
        pub fn edgeIsGeometricConsistent(s: *const Self, e: Edge) bool {
            const base = @import("../geom/base.zig");
            const r = s.edges.getConst(e.id).?;
            return base.near(base.front(&r.curve), s.point(r.v[0]).*) and base.near(base.back(&r.curve), s.point(r.v[1]).*);
        }

        /// 在点 v 处把边切成两条（新边，按 e 的朝向排）。曲线上找不到 v 或 v 在端点上时 null
        pub fn cutEdge(s: *Self, e: Edge, v: VertexId) !?[2]Edge {
            const base = @import("../geom/base.zig");
            const algo = @import("../geom/algo.zig");
            const c = s.curve(e);
            const t = algo.curveSearchParameter(c, s.point(v).*, .none, 100) orelse return null;
            const r = base.range(c);
            if (t < r[0] + base.tolerance or r[1] - base.tolerance < t) return null;
            return try s.preCut(e, v, t);
        }

        /// 同上，参数已知（曲线在 t 处要和 v 重合）
        pub fn cutEdgeWithParameter(s: *Self, e: Edge, v: VertexId, t: f64) !?[2]Edge {
            const base = @import("../geom/base.zig");
            const c = s.curve(e);
            if (!base.near(c.subs(t), s.point(v).*)) return null;
            const r = base.range(c);
            if (t < r[0] + base.tolerance or r[1] - base.tolerance < t) return null;
            return try s.preCut(e, v, t);
        }

        fn preCut(s: *Self, e: Edge, v: VertexId, t: f64) ![2]Edge {
            const r = s.edges.getConst(e.id).?;
            const vv = r.v;
            var c0 = try cloneGeom(&r.curve, s.gpa);
            errdefer deinitGeom(&c0, s.gpa);
            var c1 = if (@typeInfo(@TypeOf(C.cut)).@"fn".param_types.len == 3) try c0.cut(s.gpa, t) else c0.cut(t);
            errdefer deinitGeom(&c1, s.gpa);
            const e0: Edge = .{ .id = try s.edges.add(s.gpa, .{ .v = .{ vv[0], v }, .curve = c0 }), .reversed = e.reversed };
            const e1: Edge = .{ .id = try s.edges.add(s.gpa, .{ .v = .{ v, vv[1] }, .curve = c1 }), .reversed = e.reversed };
            return if (e.reversed) .{ e1, e0 } else .{ e0, e1 };
        }

        /// 把首尾相接的两条边拼成一条新边（曲线要能拼接：后一段平移参数接在前一段后面）
        pub fn concatEdges(s: *Self, e0: Edge, e1: Edge) !Edge {
            const base = @import("../geom/base.zig");
            if (!s.back(e0).eql(s.front(e1))) return error.DisconnectedVertex;
            if (s.front(e0).eql(s.back(e1))) return error.SameVertex;
            var c0 = try s.orientedCurve(e0);
            defer deinitGeom(&c0, s.gpa);
            var c1 = try s.orientedCurve(e1);
            defer deinitGeom(&c1, s.gpa);
            c1.parameterTransform(1, base.range(&c0)[1] - base.range(&c1)[0]);
            const c = try c0.concat(s.gpa, &c1);
            return s.addEdgeUnchecked(s.front(e0), s.back(e1), c);
        }

        // ─── 面 ───

        /// 新面：每个边界环非空、封闭、简单，各环之间没有公共点。拷一份边界；接管 surface（出错时不接管）
        pub fn addFace(s: *Self, boundaries: []const []const Edge, surface_: S) Error!Face {
            for (boundaries) |w| try wire_ops.checkBoundary(s, w);
            if (!try wire_ops.disjointWires(s, boundaries)) return error.NotSimpleWire;
            return s.addFaceUnchecked(boundaries, surface_);
        }

        pub fn addFaceUnchecked(s: *Self, boundaries: []const []const Edge, surface_: S) Allocator.Error!Face {
            var list: std.ArrayList(Wire) = .empty;
            errdefer {
                for (list.items) |*w| w.deinit(s.gpa);
                list.deinit(s.gpa);
            }
            try list.ensureTotalCapacity(s.gpa, boundaries.len);
            for (boundaries) |w| {
                var copy: Wire = .empty;
                try copy.appendSlice(s.gpa, w);
                list.appendAssumeCapacity(copy);
            }
            return .{ .id = try s.faces.add(s.gpa, .{ .boundaries = list, .surface = surface_ }) };
        }

        pub fn surface(s: *const Self, f: Face) *S {
            return @constCast(&s.faces.getConst(f.id).?.surface);
        }

        /// 按面的朝向的曲面（拷一份，反向的面把曲面反过来）
        pub fn orientedSurface(s: *const Self, f: Face) !S {
            var x = try cloneGeom(s.surface(f), s.gpa);
            if (f.reversed) {
                if (@typeInfo(@TypeOf(S.invert)).@"fn".param_types.len == 2) try x.invert(s.gpa) else x.invert();
            }
            return x;
        }

        /// 绝对方向的边界（不管面的朝向）
        pub fn absoluteBoundaries(s: *const Self, f: Face) []const Wire {
            return s.faces.getConst(f.id).?.boundaries.items;
        }

        pub fn boundaryCount(s: *const Self, f: Face) usize {
            return s.absoluteBoundaries(f).len;
        }

        /// 第 i 个边界环（按面的朝向）
        pub fn boundary(s: *const Self, f: Face, i: usize) BoundaryView {
            return .{ .edges = s.absoluteBoundaries(f)[i].items, .reversed = f.reversed };
        }

        /// 面的所有有向边（按面的朝向）
        pub fn faceEdges(s: *const Self, f: Face) FaceEdgeIterator {
            return .{ .wires = s.absoluteBoundaries(f), .reversed = f.reversed };
        }

        pub const FaceEdgeIterator = struct {
            wires: []const Wire,
            reversed: bool,
            w: usize = 0,
            k: usize = 0,
            pub fn next(it: *FaceEdgeIterator) ?Edge {
                while (it.w < it.wires.len) {
                    const b: BoundaryView = .{ .edges = it.wires[it.w].items, .reversed = it.reversed };
                    if (it.k < b.len()) {
                        defer it.k += 1;
                        return b.at(it.k);
                    }
                    it.w += 1;
                    it.k = 0;
                }
                return null;
            }
        };

        /// 给面加一个边界环（按面的朝向给；反向的面存成反向的绝对边界）
        pub fn addBoundary(s: *Self, f: Face, w: []const Edge) Error!void {
            try wire_ops.checkBoundary(s, w);
            const rec = s.faces.get(f.id).?;
            var copy: Wire = .empty;
            {
                errdefer copy.deinit(s.gpa);
                try copy.appendSlice(s.gpa, w);
                if (f.reversed) wire_ops.invert(&copy);
                try rec.boundaries.append(s.gpa, copy);
            }
            // 下面失败时弹出并释放刚加的环（copy 已交给列表）
            errdefer {
                var last = rec.boundaries.pop().?;
                last.deinit(s.gpa);
            }
            const views = try s.gpa.alloc([]const Edge, rec.boundaries.items.len);
            defer s.gpa.free(views);
            for (rec.boundaries.items, views) |b, *v| v.* = b.items;
            if (!try wire_ops.disjointWires(s, views)) return error.NotDisjointWires;
        }

        /// 两个面有公共边
        pub fn borderOn(s: *const Self, f0: Face, f1: Face) Allocator.Error!bool {
            var set: std.AutoHashMapUnmanaged(u64, void) = .empty;
            defer set.deinit(s.gpa);
            var it = s.faceEdges(f0);
            while (it.next()) |e| try set.put(s.gpa, key(e.id), {});
            var it1 = s.faceEdges(f1);
            while (it1.next()) |e| if (set.contains(key(e.id))) return true;
            return false;
        }

        /// f0 的边界里和 f1 共用的部分，连着的合成一个环（按 f0 的朝向）
        pub fn borderWires(s: *const Self, f0: Face, f1: Face) Allocator.Error!std.ArrayList(Wire) {
            var set: std.AutoHashMapUnmanaged(u64, void) = .empty;
            defer set.deinit(s.gpa);
            var it = s.faceEdges(f1);
            while (it.next()) |e| try set.put(s.gpa, key(e.id), {});
            var res: std.ArrayList(Wire) = .empty;
            errdefer {
                for (res.items) |*w| w.deinit(s.gpa);
                res.deinit(s.gpa);
            }
            for (0..s.boundaryCount(f0)) |bi| {
                const b = s.boundary(f0, bi);
                const first = res.items.len;
                var conti = false;
                for (0..b.len()) |k| {
                    const e = b.at(k);
                    if (set.contains(key(e.id))) {
                        if (!conti) try res.append(s.gpa, .empty);
                        try res.items[res.items.len - 1].append(s.gpa, e);
                        conti = true;
                    } else conti = false;
                }
                // 环的首尾都在共用部分里：第一段接到最后一段后面
                if (conti and res.items.len - first > 1) {
                    const w0 = res.items[first].items;
                    const wl = res.items[res.items.len - 1].items;
                    if (s.front(w0[0]).eql(s.back(wl[wl.len - 1]))) {
                        var head = res.orderedRemove(first);
                        defer head.deinit(s.gpa);
                        try res.items[res.items.len - 1].appendSlice(s.gpa, head.items);
                    }
                }
            }
            return res;
        }

        /// 用一个连接边界上两点的环把只有一个边界的面切成两个新面（曲面各拷一份）。
        /// face0 的边界从 wire 的终点开始；环的两端不在边界上、或面有多个边界时 null
        pub fn cutFaceByWire(s: *Self, f: Face, w: []const Edge) !?[2]Face {
            if (s.boundaryCount(f) != 1 or w.len == 0) return null;
            var bnd = try s.boundary(f, 0).toWire(s.gpa);
            defer bnd.deinit(s.gpa);
            const wf = s.front(w[0]);
            const wb = s.back(w[w.len - 1]);
            var i: ?usize = null;
            var j: ?usize = null;
            for (bnd.items, 0..) |e, k| {
                if (i == null and s.front(e).eql(wb)) i = k;
                if (j == null and s.back(e).eql(wf)) j = k;
            }
            if (i == null or j == null) return null;
            std.mem.rotate(Edge, bnd.items, i.?);
            const n = bnd.items.len;
            const jj = (j.? + n - i.?) % n;
            var w0: Wire = .empty;
            defer w0.deinit(s.gpa);
            try w0.appendSlice(s.gpa, bnd.items[0 .. jj + 1]);
            try w0.appendSlice(s.gpa, w);
            var w1: Wire = .empty;
            defer w1.deinit(s.gpa);
            try w1.appendSlice(s.gpa, bnd.items[jj + 1 ..]);
            var k: usize = w.len;
            while (k > 0) {
                k -= 1;
                try w1.append(s.gpa, w[k].inverse());
            }
            // 新面按原面的朝向给出：反向的面存成反向的绝对边界
            if (f.reversed) {
                wire_ops.invert(&w0);
                wire_ops.invert(&w1);
            }
            var sf0 = try cloneGeom(s.surface(f), s.gpa);
            const face0 = s.addFaceUnchecked(&.{w0.items}, sf0) catch |e| {
                deinitGeom(&sf0, s.gpa);
                return e;
            };
            var sf1 = try cloneGeom(s.surface(f), s.gpa);
            const face1 = s.addFaceUnchecked(&.{w1.items}, sf1) catch |e| {
                deinitGeom(&sf1, s.gpa);
                return e;
            };
            s.inheritTag(face0, f);
            s.inheritTag(face1, f);
            return .{ .{ .id = face0.id, .reversed = f.reversed }, .{ .id = face1.id, .reversed = f.reversed } };
        }

        /// 把曲面相同、朝向相同、有公共边的两个面沿公共边粘成一个新面；不能粘时 null。
        /// 曲面相同由 eqlSurface 判断（S 有 eql 就用它，否则逐字节比）
        pub fn glueAtBoundaries(s: *Self, f0: Face, f1: Face) !?Face {
            if (f0.reversed != f1.reversed or !eqlSurface(s.surface(f0), s.surface(f1))) return null;
            // 绝对边界上：起点 → 边，对方的反向边和自己的边抵消
            var vemap: std.AutoArrayHashMapUnmanaged(u64, Edge) = .empty;
            defer vemap.deinit(s.gpa);
            for (s.absoluteBoundaries(f0)) |w| for (w.items) |e| try vemap.put(s.gpa, key(s.front(e)), e);
            for (s.absoluteBoundaries(f1)) |w| for (w.items) |e| {
                if (vemap.get(key(s.back(e)))) |e0| {
                    if (s.front(e).eql(s.back(e0))) {
                        if (!e.sameAs(e0)) return null;
                        _ = vemap.swapRemove(key(s.back(e)));
                        continue;
                    }
                }
                try vemap.put(s.gpa, key(s.front(e)), e);
            };
            if (vemap.count() == 0) return null;
            var wires: std.ArrayList(Wire) = .empty;
            defer {
                for (wires.items) |*w| w.deinit(s.gpa);
                wires.deinit(s.gpa);
            }
            while (vemap.count() > 0) {
                var w: Wire = .empty;
                errdefer w.deinit(s.gpa);
                var e = vemap.values()[0];
                _ = vemap.swapRemove(vemap.keys()[0]);
                try w.append(s.gpa, e);
                while (vemap.fetchSwapRemove(key(s.back(e)))) |kv| {
                    try w.append(s.gpa, kv.value);
                    e = kv.value;
                }
                try wires.append(s.gpa, w);
            }
            const views = try s.gpa.alloc([]const Edge, wires.items.len);
            defer s.gpa.free(views);
            for (wires.items, views) |w, *v| v.* = w.items;
            var sf = try cloneGeom(s.surface(f0), s.gpa);
            const f = s.addFaceUnchecked(views, sf) catch |err| {
                deinitGeom(&sf, s.gpa);
                return err;
            };
            s.inheritTag(f, f0);
            return .{ .id = f.id, .reversed = f0.reversed };
        }

        fn eqlSurface(a: *const S, b: *const S) bool {
            if ((@typeInfo(S) == .@"struct" or @typeInfo(S) == .@"union") and @hasDecl(S, "eql")) return a.eql(b.*);
            return std.mem.eql(u8, std.mem.asBytes(a), std.mem.asBytes(b));
        }

        // ─── 回收 ───

        /// 根：要留下的实体、壳、面、环、边、点
        pub const Roots = struct {
            solids: []const Solid = &.{},
            shells: []const []const Face = &.{},
            faces: []const Face = &.{},
            wires: []const []const Edge = &.{},
            edges: []const Edge = &.{},
            vertices: []const VertexId = &.{},
        };

        /// 只留下从 roots 可达的点 / 边 / 面，其余的释放（句柄失效）。返回删掉的个数
        pub fn retain(s: *Self, roots: Roots) Allocator.Error!usize {
            var vs: std.AutoHashMapUnmanaged(u64, void) = .empty;
            defer vs.deinit(s.gpa);
            var es: std.AutoHashMapUnmanaged(u64, void) = .empty;
            defer es.deinit(s.gpa);
            var fs: std.AutoHashMapUnmanaged(u64, void) = .empty;
            defer fs.deinit(s.gpa);
            const M = struct {
                fn edge(st: *Self, e: Edge, v: *std.AutoHashMapUnmanaged(u64, void), ee: *std.AutoHashMapUnmanaged(u64, void)) !void {
                    try ee.put(st.gpa, key(e.id), {});
                    const r = st.edges.getConst(e.id).?;
                    try v.put(st.gpa, key(r.v[0]), {});
                    try v.put(st.gpa, key(r.v[1]), {});
                }
                fn face(st: *Self, f: Face, v: *std.AutoHashMapUnmanaged(u64, void), ee: *std.AutoHashMapUnmanaged(u64, void), ff: *std.AutoHashMapUnmanaged(u64, void)) !void {
                    try ff.put(st.gpa, key(f.id), {});
                    for (st.absoluteBoundaries(f)) |w| for (w.items) |e| try edge(st, e, v, ee);
                }
            };
            for (roots.solids) |sol| for (sol.shells.items) |sh| for (sh.items) |f| try M.face(s, f, &vs, &es, &fs);
            for (roots.shells) |sh| for (sh) |f| try M.face(s, f, &vs, &es, &fs);
            for (roots.faces) |f| try M.face(s, f, &vs, &es, &fs);
            for (roots.wires) |w| for (w) |e| try M.edge(s, e, &vs, &es);
            for (roots.edges) |e| try M.edge(s, e, &vs, &es);
            for (roots.vertices) |v| try vs.put(s.gpa, key(v), {});
            var removed: usize = 0;
            var fi = s.faces.iterator();
            while (fi.next()) |f| if (!fs.contains(key(f.id))) {
                var rec = s.faces.remove(f.id).?;
                s.freeFace(&rec);
                removed += 1;
            };
            var ei = s.edges.iterator();
            while (ei.next()) |e| if (!es.contains(key(e.id))) {
                var rec = s.edges.remove(e.id).?;
                deinitGeom(&rec.curve, s.gpa);
                removed += 1;
            };
            var vi = s.vertices.iterator();
            while (vi.next()) |v| if (!vs.contains(key(v.id))) {
                var rec = s.vertices.remove(v.id).?;
                deinitGeom(&rec.point, s.gpa);
                removed += 1;
            };
            return removed;
        }
    };
}

// ─── 测试（truck 的 face.rs / edge.rs 文档示例） ───

const testing = std.testing;
const St = Store(u32, u32, u32);

fn verts(s: *St, comptime n: usize) ![n]VertexId {
    var v: [n]VertexId = undefined;
    for (&v, 0..) |*x, i| x.* = try s.addVertex(@intCast(i));
    return v;
}

fn chain(s: *St, v: []const VertexId, idx: []const usize, out: []Edge) !void {
    for (out, 0..) |*o, i| o.* = try s.addEdge(v[idx[i]], v[idx[(i + 1) % idx.len]], 0);
}

test "拓扑存储：边的朝向、反向不改 id、绝对克隆换 id" {
    var s = St.init(testing.allocator);
    defer s.deinit();
    const v = try verts(&s, 2);
    const e = try s.addEdge(v[0], v[1], 7);
    const r = e.inverse();
    try testing.expect(r.sameAs(e) and !r.eql(e));
    try testing.expect(s.front(r).eql(s.back(e)) and s.back(r).eql(s.front(e)));
    const c = try s.cloneEdge(e);
    try testing.expect(!c.sameAs(e));
    try testing.expectEqual(7, s.curve(c).*);
}

test "拓扑存储：面的构造检查、反向的边界、加边界" {
    var s = St.init(testing.allocator);
    defer s.deinit();
    const v = try verts(&s, 6);
    var a: [3]Edge = undefined;
    try chain(&s, &v, &.{ 0, 1, 2 }, &a);
    var b: [3]Edge = undefined;
    try chain(&s, &v, &.{ 3, 4, 5 }, &b);
    try testing.expectError(error.EmptyWire, s.addFace(&.{&.{}}, 0));
    try testing.expectError(error.NotClosedWire, s.addFace(&.{a[0..2]}, 0));
    try testing.expectError(error.NotSimpleWire, s.addFace(&.{ &a, &a }, 0));

    var f = try s.addFace(&.{&a}, 0);
    var vs = try @import("wire.zig").vertices(&s, testing.allocator, s.absoluteBoundaries(f)[0].items);
    defer vs.deinit(testing.allocator);
    for (vs.items, 0..) |x, i| try testing.expect(x.eql(v[i]));
    // 反向的面：边界倒过来
    f = f.inverse();
    const bv = s.boundary(f, 0);
    try testing.expect(bv.at(0).eql(a[2].inverse()));
    try testing.expect(bv.at(2).eql(a[0].inverse()));
    // 反向的面上加边界：按面的朝向加，绝对边界是反的
    try s.addBoundary(f, &b);
    try testing.expectEqual(2, s.boundaryCount(f));
    const added = s.boundary(f, 1);
    for (0..3) |k| try testing.expect(added.at(k).eql(b[k]));
    const abs = s.absoluteBoundaries(f)[1].items;
    try testing.expect(abs[0].eql(b[2].inverse()));
    // 和已有边界有公共点的环加不进去
    try testing.expectError(error.NotDisjointWires, s.addBoundary(f, &a));
    try testing.expectEqual(2, s.boundaryCount(f));
}

test "拓扑存储：相邻的面、公共边界" {
    var s = St.init(testing.allocator);
    defer s.deinit();
    const v = try verts(&s, 5);
    const sh = [_]Edge{ try s.addEdge(v[0], v[1], 0), try s.addEdge(v[2], v[3], 0), try s.addEdge(v[3], v[4], 0) };
    const f0 = try s.addFace(&.{&.{ sh[0], try s.addEdge(v[1], v[2], 0), sh[1], sh[2], try s.addEdge(v[4], v[0], 0) }}, 0);
    const f1 = try s.addFace(&.{&.{ sh[1].inverse(), try s.addEdge(v[2], v[1], 0), sh[0].inverse(), try s.addEdge(v[0], v[4], 0), sh[2].inverse() }}, 0);
    try testing.expect(try s.borderOn(f0, f1));
    var b0 = try s.borderWires(f0, f1);
    defer {
        for (b0.items) |*w| w.deinit(testing.allocator);
        b0.deinit(testing.allocator);
    }
    try testing.expectEqual(2, b0.items.len);
    try testing.expectEqual(1, b0.items[0].items.len);
    try testing.expect(b0.items[0].items[0].eql(sh[0]));
    try testing.expect(b0.items[1].items[0].eql(sh[1]) and b0.items[1].items[1].eql(sh[2]));
    var b1 = try s.borderWires(f1, f0);
    defer {
        for (b1.items) |*w| w.deinit(testing.allocator);
        b1.deinit(testing.allocator);
    }
    try testing.expectEqual(2, b1.items.len);
    try testing.expect(b1.items[0].items[0].eql(sh[0].inverse()));
    try testing.expect(b1.items[1].items[0].eql(sh[2].inverse()) and b1.items[1].items[1].eql(sh[1].inverse()));
}

test "拓扑存储：用边 / 环切面、沿公共边粘面" {
    var s = St.init(testing.allocator);
    defer s.deinit();
    const wire = @import("wire.zig");
    {
        const v = try verts(&s, 4);
        var e: [4]Edge = undefined;
        try chain(&s, &v, &.{ 0, 1, 2, 3 }, &e);
        const f = try s.addFace(&.{&e}, 0);
        const parts = (try s.cutFaceByWire(f, &.{try s.addEdge(v[1], v[3], 0)})).?;
        var v0 = try wire.vertices(&s, testing.allocator, s.boundary(parts[0], 0).edges);
        defer v0.deinit(testing.allocator);
        try testing.expectEqual(3, v0.items.len);
        try testing.expect(v0.items[0].eql(v[3]) and v0.items[1].eql(v[0]) and v0.items[2].eql(v[1]));
        var v1 = try wire.vertices(&s, testing.allocator, s.boundary(parts[1], 0).edges);
        defer v1.deinit(testing.allocator);
        try testing.expect(v1.items[0].eql(v[1]) and v1.items[1].eql(v[2]) and v1.items[2].eql(v[3]));
        // 环的端点不在边界上
        const v4 = try s.addVertex(9);
        try testing.expectEqual(null, try s.cutFaceByWire(f, &.{try s.addEdge(v[1], v4, 0)}));
    }
    {
        const v = try verts(&s, 5);
        var e: [4]Edge = undefined;
        try chain(&s, &v, &.{ 0, 1, 2, 3 }, &e);
        const f = try s.addFace(&.{&e}, 0);
        const parts = (try s.cutFaceByWire(f, &.{ try s.addEdge(v[1], v[4], 0), try s.addEdge(v[4], v[3], 0) })).?;
        var v0 = try wire.vertices(&s, testing.allocator, s.boundary(parts[0], 0).edges);
        defer v0.deinit(testing.allocator);
        const want0 = [_]VertexId{ v[3], v[0], v[1], v[4] };
        for (want0, v0.items) |a, b| try testing.expect(a.eql(b));
        var v1 = try wire.vertices(&s, testing.allocator, s.boundary(parts[1], 0).edges);
        defer v1.deinit(testing.allocator);
        const want1 = [_]VertexId{ v[1], v[2], v[3], v[4] };
        for (want1, v1.items) |a, b| try testing.expect(a.eql(b));
    }
    {
        const v = try verts(&s, 8);
        const e = [_]Edge{
            try s.addEdge(v[0], v[1], 0), try s.addEdge(v[1], v[2], 0), try s.addEdge(v[2], v[0], 0),
            try s.addEdge(v[3], v[4], 0), try s.addEdge(v[4], v[5], 0), try s.addEdge(v[5], v[3], 0),
            try s.addEdge(v[6], v[2], 0), try s.addEdge(v[1], v[6], 0), try s.addEdge(v[7], v[5], 0),
            try s.addEdge(v[4], v[7], 0),
        };
        const f0 = try s.addFace(&.{ &.{ e[0], e[1], e[2] }, &.{ e[3], e[4], e[5] } }, 0);
        const f1 = try s.addFace(&.{ &.{ e[6], e[1].inverse(), e[7] }, &.{ e[8], e[4].inverse(), e[9] } }, 0);
        const g = (try s.glueAtBoundaries(f0, f1)).?;
        try testing.expectEqual(2, s.boundaryCount(g));
        try testing.expectEqual(4, s.boundary(g, 0).len());
        try testing.expectEqual(4, s.boundary(g, 1).len());
    }
}

test "拓扑存储：回收只留下从根可达的" {
    var s = St.init(testing.allocator);
    defer s.deinit();
    const v = try verts(&s, 6);
    var a: [3]Edge = undefined;
    try chain(&s, &v, &.{ 0, 1, 2 }, &a);
    var b: [3]Edge = undefined;
    try chain(&s, &v, &.{ 3, 4, 5 }, &b);
    const f0 = try s.addFace(&.{&a}, 0);
    const f1 = try s.addFace(&.{&b}, 0);
    _ = try s.addVertex(42);
    try testing.expectEqual(1 + 3 + 3 + 1, try s.retain(.{ .faces = &.{f0} }));
    try testing.expectEqual(3, s.vertices.count());
    try testing.expectEqual(3, s.edges.count());
    try testing.expectEqual(1, s.faces.count());
    try testing.expect(s.faces.getConst(f1.id) == null);
}
