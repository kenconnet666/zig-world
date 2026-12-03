//! 复合形状：若干子形状各带旋转平移，质心挪到整体的质心。静态的建 4 叉 BVH（bvh.zig），建好不能改；
//! 可变的按 4 个一组存包围盒、逐组测，可以增删改子形状。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/CompoundShape.cpp、CompoundShapeVisitors.h、
//! StaticCompoundShape.cpp、MutableCompoundShape.cpp（MIT）。
//!
//! 和上游不同（自己定的）：
//! - 设置里直接给子形状（`*Shape`，建的时候 acquire、释放时 release）；
//! - 静态复合形状的树用和网格同一套（f32 包围盒、分桶表面积启发），上游是半精度包围盒、按中点分；
//! - 静态的只有一个子形状也建复合形状（上游换成旋转平移形状或子形状本身——Shape.create 返回的种类不能变，
//!   想省就自己用 RotatedTranslated）；
//! - 两种复合形状的遍历给访问者同一套接口（visitNodes + visitShape），可变的也在每组里按距离从近到远访问。
//! 碰撞 / 扫掠在 collision/compound.zig。
const std = @import("std");
const math = @import("core").math;
const geometry = @import("../geometry/root.zig");
const MassProperties = @import("mass.zig").MassProperties;
const query = @import("query.zig");
const scale_helpers = @import("scale.zig");
const shape = @import("shape.zig");
const bvh = @import("bvh.zig");
const Box4 = geometry.Box4;
const aabox4 = geometry.aabox4;
const Allocator = std.mem.Allocator;
const Vec3 = math.Vec3;
const Mat4 = math.Mat4;
const Quat = math.Quat;
const Aabb = math.Aabb;
const Face = geometry.convex_support.Face;
const Shape = shape.Shape;
const SubShapeId = query.SubShapeId;
const SubShapeIdCreator = query.SubShapeIdCreator;

pub const stack_size = bvh.stack_size;

pub const SubShapeSettings = struct {
    shape: *Shape,
    /// 子形状（不是它的质心）在复合形状里的位置
    position: Vec3 = @splat(0),
    rotation: Quat = .identity,
    /// 应用自己用（GetCompoundUserData），和子形状本身的 user_data 无关
    user_data: u32 = 0,
};

pub const Settings = struct {
    sub_shapes: []const SubShapeSettings = &.{},
};

pub const Error = Allocator.Error || error{
    /// 静态复合形状至少要一个子形状
    NoSubShapes,
    /// 层次太深，子形状编号的 32 位放不下
    SubShapeIdOverflow,
    TooManySubShapes,
};

pub const SubShape = struct {
    shape: *Shape,
    /// 子形状的质心在复合形状质心坐标系里的位置
    position_com: Vec3,
    rotation: Quat,
    user_data: u32,
    rotation_is_identity: bool,

    fn init(s: SubShapeSettings, compound_com: Vec3) SubShape {
        var sub: SubShape = .{ .shape = s.shape.acquire(), .position_com = undefined, .rotation = undefined, .user_data = s.user_data, .rotation_is_identity = undefined };
        sub.setTransform(s.position, s.rotation, compound_com);
        return sub;
    }

    fn setTransform(sub: *SubShape, position: Vec3, rotation: Quat, compound_com: Vec3) void {
        sub.position_com = position - compound_com + rotation.rotate(sub.shape.centerOfMass());
        const neg_identity: Quat = .{ .v = .{ 0, 0, 0, -1 } };
        sub.rotation_is_identity = rotation.approxEq(.identity, 1.0e-6) or rotation.approxEq(neg_identity, 1.0e-6);
        sub.rotation = if (sub.rotation_is_identity) .identity else rotation;
    }

    /// 子形状质心坐标系 → 复合形状质心坐标系（复合形状缩放 scale 时；子形状自己的缩放见 transformScale）
    pub fn localTransformNoScale(sub: *const SubShape, scale: Vec3) Mat4 {
        return Mat4.fromTrs(scale * sub.position_com, sub.rotation, @splat(1));
    }

    /// 不等比缩放加上旋转时，能不能表示成子形状本地的对角缩放
    pub fn isValidScale(sub: *const SubShape, scale: Vec3) bool {
        if (sub.rotation_is_identity or scale_helpers.isUniform(scale)) return true;
        return scale_helpers.canBeRotated(sub.rotation, scale);
    }

    /// 缩放搬到子形状本地
    pub fn transformScale(sub: *const SubShape, scale: Vec3) Vec3 {
        if (sub.rotation_is_identity or scale_helpers.isUniform(scale)) return scale;
        return scale_helpers.rotate(sub.rotation, scale);
    }

    /// 复合形状质心坐标系里的点 → 子形状质心坐标系（不缩放）
    pub fn pointToLocal(sub: *const SubShape, p: Vec3) Vec3 {
        return sub.rotation.conjugate().rotate(p - sub.position_com);
    }

    fn rayToLocal(sub: *const SubShape, ray: query.RayCast) query.RayCast {
        const inv = sub.rotation.conjugate();
        return .{ .origin = inv.rotate(ray.origin - sub.position_com), .direction = inv.rotate(ray.direction) };
    }

    /// 不缩放时在复合形状质心坐标系里的包围盒
    fn bounds(sub: *const SubShape) Aabb {
        return sub.shape.worldBounds(sub.localTransformNoScale(@splat(1)), @splat(1));
    }
};

/// 子形状编号里这一层占几位：n 个子形状要能编 [0, n)
fn bitsFor(n: usize) u6 {
    return if (n <= 1) 0 else @intCast(std.math.log2_int_ceil(usize, n));
}

/// 两种复合形状共用的部分。Self 要有 `sub_shapes: std.ArrayList(SubShape)`、`center_of_mass`、`local_bounds`、
/// `inner_radius` 和 `walk(visitor)`。
fn Common(comptime Self: type) type {
    return struct {
        pub const has_sub_shapes = true;
        pub const is_compound = true;

        pub fn subShapes(self: *const Self) []const SubShape {
            return self.sub_shapes.items;
        }
        /// 子形状编号里这一层占几位
        pub fn ownBits(self: *const Self) u6 {
            return bitsFor(self.sub_shapes.items.len);
        }
        /// 子形状编号 → 子形状下标和剩下给子形状的编号
        pub fn subShapeIndex(self: *const Self, id: SubShapeId) struct { index: u32, rest: SubShapeId } {
            const p = id.pop(self.ownBits());
            std.debug.assert(p.value < self.sub_shapes.items.len);
            return .{ .index = p.value, .rest = p.rest };
        }

        pub fn centerOfMass(self: *const Self) Vec3 {
            return self.center_of_mass;
        }
        pub fn localBounds(self: *const Self) Aabb {
            return self.local_bounds;
        }
        pub fn innerRadius(self: *const Self) f32 {
            return self.inner_radius;
        }
        pub fn volume(self: *const Self) f32 {
            var v: f32 = 0;
            for (self.sub_shapes.items) |*sub| v += sub.shape.volume();
            return v;
        }
        pub fn massProperties(self: *const Self) MassProperties {
            var p: MassProperties = .{};
            for (self.sub_shapes.items) |*sub| {
                var child = sub.shape.massProperties();
                child.rotate(Mat4.fromQuat(sub.rotation));
                child.translate(sub.position_com);
                p.mass += child.mass;
                inline for (0..3) |c| p.inertia.cols[c] += child.inertia.cols[c];
            }
            p.inertia.cols[3] = .{ 0, 0, 0, 1 };
            return p;
        }
        pub fn worldBounds(self: *const Self, m: Mat4, scale: Vec3) Aabb {
            const subs = self.sub_shapes.items;
            // 没有子形状时给个点：宽相里不能有空盒子
            if (subs.len == 0) return .{ .min = m.translationPart(), .max = m.translationPart() };
            // 子形状多时逐个算太慢，用本地包围盒（会松一些）
            if (subs.len > 10) return self.local_bounds.scaled(scale).transformed(m);
            var b: Aabb = .empty;
            for (subs) |*sub| b = b.merge(sub.shape.worldBounds(m.mul(sub.localTransformNoScale(scale)), sub.transformScale(scale)));
            return b;
        }
        pub fn material(self: *const Self, id: SubShapeId) shape.Material {
            const p = self.subShapeIndex(id);
            return self.sub_shapes.items[p.index].shape.material(p.rest);
        }
        /// 从这一层到叶子最多占几位
        pub fn subShapeIdBits(self: *const Self) u6 {
            var child: u6 = 0;
            for (self.sub_shapes.items) |*sub| child = @max(child, sub.shape.subShapeIdBits());
            return self.ownBits() + child;
        }
        pub fn surfaceNormal(self: *const Self, id: SubShapeId, p: Vec3) Vec3 {
            const ix = self.subShapeIndex(id);
            const sub = &self.sub_shapes.items[ix.index];
            return sub.rotation.rotate(sub.shape.surfaceNormal(ix.rest, sub.pointToLocal(p)));
        }
        pub fn supportingFace(self: *const Self, id: SubShapeId, dir: Vec3, scale: Vec3, m: Mat4, out: *Face) void {
            const ix = self.subShapeIndex(id);
            const sub = &self.sub_shapes.items[ix.index];
            const local = sub.localTransformNoScale(scale);
            sub.shape.supportingFace(ix.rest, local.mulDirTransposed(dir), sub.transformScale(scale), m.mul(local), out);
        }
        pub fn isValidScale(self: *const Self, scale: Vec3) bool {
            if (scale_helpers.isZero(scale)) return false;
            for (self.sub_shapes.items) |*sub| {
                if (!sub.isValidScale(scale)) return false;
                if (!sub.shape.isValidScale(sub.transformScale(scale))) return false;
            }
            return true;
        }
        pub fn makeScaleValid(self: *const Self, scale_in: Vec3) Vec3 {
            const scale = scale_helpers.makeNonZero(scale_in);
            if (isValidScale(self, scale)) return scale;
            // 退成等比（保留各轴符号；还不行就只保留 x 的符号）
            const abs_uniform = scale_helpers.makeUniform(@abs(scale));
            const uniform = math.sign(scale) * abs_uniform;
            if (isValidScale(self, uniform)) return uniform;
            return math.scale(abs_uniform, if (scale[0] < 0) -1 else 1);
        }

        pub fn castRay(self: *const Self, _: *const Shape, ray: query.RayCast, creator: SubShapeIdCreator, hit: *query.RayCastResult) bool {
            var v: RayClosest = .{ .ray = ray, .inv = .init(ray.direction), .hit = hit, .creator = creator, .bits = self.ownBits() };
            self.walk(&v);
            return v.found;
        }
        pub fn castRayAll(self: *const Self, s: *const Shape, ray: query.RayCast, rs: query.RayCastSettings, creator: SubShapeIdCreator, collector: anytype, filter: anytype) void {
            if (!filter.shouldCollide(s, creator.id)) return;
            var v: RayAll(@TypeOf(collector), @TypeOf(filter)) = .{ .ray = ray, .inv = .init(ray.direction), .settings = rs, .collector = collector, .filter = filter, .creator = creator, .bits = self.ownBits() };
            self.walk(&v);
        }
        pub fn collidePoint(self: *const Self, s: *const Shape, p: Vec3, creator: SubShapeIdCreator, collector: anytype, filter: anytype) void {
            if (!filter.shouldCollide(s, creator.id)) return;
            var v: Point(@TypeOf(collector), @TypeOf(filter)) = .{ .point = p, .collector = collector, .filter = filter, .creator = creator, .bits = self.ownBits() };
            self.walk(&v);
        }

        fn releaseAll(self: *Self, gpa: Allocator) void {
            for (self.sub_shapes.items) |*sub| sub.shape.release();
            self.sub_shapes.deinit(gpa);
        }

        /// 子形状的质量加权平均位置
        fn massCenter(subs: []const SubShape) Vec3 {
            var mass: f32 = 0;
            var com: Vec3 = @splat(0);
            for (subs) |*sub| {
                const m = sub.shape.massProperties().mass;
                mass += m;
                com += math.scale(sub.position_com, m);
            }
            return if (mass > 0) com / @as(Vec3, @splat(mass)) else com;
        }

        fn minInnerRadius(subs: []const SubShape) f32 {
            var r = std.math.floatMax(f32);
            for (subs) |*sub| r = @min(r, sub.shape.innerRadius());
            return r;
        }

        fn fromSettings(gpa: Allocator, s: Settings) Allocator.Error!std.ArrayList(SubShape) {
            var subs: std.ArrayList(SubShape) = try .initCapacity(gpa, s.sub_shapes.len);
            for (s.sub_shapes) |ss| subs.appendAssumeCapacity(.init(ss, @splat(0)));
            return subs;
        }

        fn checkBits(self: *const Self) Error!void {
            var child: u32 = 0;
            for (self.sub_shapes.items) |*sub| child = @max(child, sub.shape.subShapeIdBits());
            if (bitsFor(self.sub_shapes.items.len) + child > SubShapeId.max_bits) return error.SubShapeIdOverflow;
        }
    };
}

/// 建好以后不能改的复合形状：子形状的包围盒建 4 叉 BVH，每片叶子一个子形状。
pub const StaticCompound = struct {
    sub_shapes: std.ArrayList(SubShape),
    center_of_mass: Vec3,
    local_bounds: Aabb,
    inner_radius: f32,
    tree: bvh.Tree,

    pub const Settings = compound_settings;

    const C = Common(StaticCompound);
    pub const has_sub_shapes = C.has_sub_shapes;
    pub const is_compound = C.is_compound;
    pub const subShapes = C.subShapes;
    pub const ownBits = C.ownBits;
    pub const subShapeIndex = C.subShapeIndex;
    pub const centerOfMass = C.centerOfMass;
    pub const localBounds = C.localBounds;
    pub const innerRadius = C.innerRadius;
    pub const volume = C.volume;
    pub const massProperties = C.massProperties;
    pub const worldBounds = C.worldBounds;
    pub const material = C.material;
    pub const subShapeIdBits = C.subShapeIdBits;
    pub const surfaceNormal = C.surfaceNormal;
    pub const supportingFace = C.supportingFace;
    pub const isValidScale = C.isValidScale;
    pub const makeScaleValid = C.makeScaleValid;
    pub const castRay = C.castRay;
    pub const castRayAll = C.castRayAll;
    pub const collidePoint = C.collidePoint;

    pub fn initAlloc(gpa: Allocator, s: compound_settings) Error!StaticCompound {
        if (s.sub_shapes.len == 0) return error.NoSubShapes;
        var self: StaticCompound = .{ .sub_shapes = try C.fromSettings(gpa, s), .center_of_mass = undefined, .local_bounds = .empty, .inner_radius = undefined, .tree = undefined };
        errdefer C.releaseAll(&self, gpa);
        try C.checkBits(&self);
        self.center_of_mass = C.massCenter(self.sub_shapes.items);
        self.inner_radius = C.minInnerRadius(self.sub_shapes.items);

        // 子形状挪到以质心为原点，算包围盒建树
        const n = self.sub_shapes.items.len;
        const item_bounds = try gpa.alloc(Aabb, n);
        defer gpa.free(item_bounds);
        const centers = try gpa.alloc(Vec3, n);
        defer gpa.free(centers);
        for (self.sub_shapes.items, item_bounds, centers) |*sub, *b, *c| {
            sub.position_com -= self.center_of_mass;
            b.* = sub.bounds();
            c.* = b.center();
            self.local_bounds = self.local_bounds.merge(b.*);
        }
        self.tree = bvh.Tree.build(gpa, item_bounds, centers, 1) catch |e| return switch (e) {
            error.TooManyItems => error.TooManySubShapes,
            error.OutOfMemory => error.OutOfMemory,
        };
        return self;
    }

    pub fn deinit(self: *StaticCompound, gpa: Allocator) void {
        self.tree.deinit(gpa);
        C.releaseAll(self, gpa);
        self.* = undefined;
    }

    /// 遍历子形状。visitor（指针）要有 `shouldAbort`、`shouldVisitNode`、`visitNodes`（约定见 bvh.Tree.walk，
    /// 包围盒在复合形状不缩放的质心坐标系里）和 `visitShape(sub: *const SubShape, index: u32)`。
    pub fn walk(self: *const StaticCompound, visitor: anytype) void {
        const W = struct {
            inner: @TypeOf(visitor),
            self: *const StaticCompound,
            pub fn shouldAbort(w: *const @This()) bool {
                return w.inner.shouldAbort();
            }
            pub fn shouldVisitNode(w: *const @This(), top: usize) bool {
                return w.inner.shouldVisitNode(top);
            }
            pub fn visitNodes(w: *@This(), b: *const Box4, ids: *[4]u32, top: usize) usize {
                return w.inner.visitNodes(b, ids, top);
            }
            pub fn visitLeaf(w: *@This(), first: u32, count: u32) void {
                for (w.self.tree.order[first..][0..count]) |i| {
                    w.inner.visitShape(&w.self.sub_shapes.items[i], i);
                    if (w.inner.shouldAbort()) return;
                }
            }
        };
        var w: W = .{ .inner = visitor, .self = self };
        self.tree.walk(&w);
    }
};

/// 可以增删改子形状的复合形状：子形状的包围盒按 4 个一组（SoA）存，查询逐组测。改完要自己调
/// adjustCenterOfMass（动态物体的质心变化大时），再通知用到它的物体形状变了。和查询并发改是数据竞争。
pub const MutableCompound = struct {
    gpa: Allocator,
    sub_shapes: std.ArrayList(SubShape),
    center_of_mass: Vec3,
    local_bounds: Aabb,
    inner_radius: f32,
    /// 第 i 组是子形状 [4i, 4i + 4) 的包围盒；超出个数的位置是空盒子
    blocks: std.ArrayList(Box4) = .empty,

    pub const Settings = compound_settings;

    const C = Common(MutableCompound);
    pub const has_sub_shapes = C.has_sub_shapes;
    pub const is_compound = C.is_compound;
    pub const subShapes = C.subShapes;
    pub const ownBits = C.ownBits;
    pub const subShapeIndex = C.subShapeIndex;
    pub const centerOfMass = C.centerOfMass;
    pub const localBounds = C.localBounds;
    pub const innerRadius = C.innerRadius;
    pub const volume = C.volume;
    pub const massProperties = C.massProperties;
    pub const worldBounds = C.worldBounds;
    pub const material = C.material;
    pub const subShapeIdBits = C.subShapeIdBits;
    pub const surfaceNormal = C.surfaceNormal;
    pub const supportingFace = C.supportingFace;
    pub const isValidScale = C.isValidScale;
    pub const makeScaleValid = C.makeScaleValid;
    pub const castRay = C.castRay;
    pub const castRayAll = C.castRayAll;
    pub const collidePoint = C.collidePoint;

    pub fn initAlloc(gpa: Allocator, s: compound_settings) Error!MutableCompound {
        var self: MutableCompound = .{ .gpa = gpa, .sub_shapes = try C.fromSettings(gpa, s), .center_of_mass = @splat(0), .local_bounds = .empty, .inner_radius = 0 };
        errdefer self.deinit(gpa);
        try C.checkBits(&self);
        self.adjustCenterOfMass();
        try self.updateBounds(0, self.sub_shapes.items.len);
        return self;
    }

    pub fn deinit(self: *MutableCompound, gpa: Allocator) void {
        self.blocks.deinit(gpa);
        C.releaseAll(self, gpa);
        self.* = undefined;
    }

    /// 加一个子形状（index 为 null 时加在最后），返回它的下标。后面的子形状下标和所有子形状编号都可能变。
    pub fn addShape(self: *MutableCompound, position: Vec3, rotation: Quat, s: *Shape, user_data: u32, index: ?u32) Error!u32 {
        const at: u32 = if (index) |i| @min(i, @as(u32, @intCast(self.sub_shapes.items.len))) else @intCast(self.sub_shapes.items.len);
        try self.sub_shapes.ensureUnusedCapacity(self.gpa, 1);
        try self.blocks.ensureTotalCapacity(self.gpa, (self.sub_shapes.items.len + 1 + 3) / 4);
        self.sub_shapes.insertAssumeCapacity(at, .init(.{ .shape = s, .position = position, .rotation = rotation, .user_data = user_data }, self.center_of_mass));
        self.updateBounds(at, self.sub_shapes.items.len - at) catch unreachable; // 容量已经留好
        return at;
    }

    pub fn removeShape(self: *MutableCompound, index: u32) void {
        const sub = self.sub_shapes.orderedRemove(index);
        sub.shape.release();
        // 后面的往前挪了一格，从这里起重算（组数可能变少）
        self.updateBounds(index, self.sub_shapes.items.len - index) catch unreachable; // 组数只会变少，不分配
    }

    /// 改一个子形状的位置和旋转（new_shape 不为 null 时连形状一起换）。
    pub fn modifyShape(self: *MutableCompound, index: u32, position: Vec3, rotation: Quat, new_shape: ?*Shape) void {
        const sub = &self.sub_shapes.items[index];
        if (new_shape) |ns| {
            _ = ns.acquire();
            sub.shape.release();
            sub.shape = ns;
        }
        sub.setTransform(position, rotation, self.center_of_mass);
        self.updateBounds(index, 1) catch unreachable; // 子形状数不变，不分配
    }

    /// 批量改从 start 起的位置和旋转（只重算一次包围盒）。
    pub fn modifyShapes(self: *MutableCompound, start: u32, positions: []const Vec3, rotations: []const Quat) void {
        std.debug.assert(positions.len == rotations.len and start + positions.len <= self.sub_shapes.items.len);
        for (self.sub_shapes.items[start..][0..positions.len], positions, rotations) |*sub, p, r| sub.setTransform(p, r, self.center_of_mass);
        self.updateBounds(start, positions.len) catch unreachable; // 子形状数不变，不分配
    }

    /// 重算质心，所有子形状挪到以它为原点。
    pub fn adjustCenterOfMass(self: *MutableCompound) void {
        const delta = C.massCenter(self.sub_shapes.items);
        for (self.sub_shapes.items) |*sub| sub.position_com -= delta;
        for (self.blocks.items) |*b| {
            const d: [3]f32 = delta;
            b.min_x -= @splat(d[0]);
            b.max_x -= @splat(d[0]);
            b.min_y -= @splat(d[1]);
            b.max_y -= @splat(d[1]);
            b.min_z -= @splat(d[2]);
            b.max_z -= @splat(d[2]);
        }
        if (self.sub_shapes.items.len > 0) self.local_bounds = self.local_bounds.translated(-delta);
        self.center_of_mass += delta;
    }

    /// 重算子形状 [start, start + n) 所在各组的包围盒，再算整体包围盒和内切半径。
    fn updateBounds(self: *MutableCompound, start: usize, n: usize) Allocator.Error!void {
        const len = self.sub_shapes.items.len;
        const num_blocks = (len + 3) / 4;
        if (self.blocks.items.len < num_blocks) {
            try self.blocks.resize(self.gpa, num_blocks);
        } else self.blocks.shrinkRetainingCapacity(num_blocks);
        // 至少重算 start 所在的组（删掉最后一个时 n = 0，但那一格要清成空盒子）
        const first = start / 4;
        const end = @min(num_blocks, @max((start + n + 3) / 4, first + 1));
        for (first..end) |bi| {
            var b: Box4 = .empty;
            for (0..4) |k| {
                const i = bi * 4 + k;
                if (i < len) b.set(k, self.sub_shapes.items[i].bounds());
            }
            self.blocks.items[bi] = b;
        }
        // 整体包围盒
        if (len == 0) {
            self.local_bounds = .{ .min = @splat(0), .max = @splat(0) };
        } else {
            var lb: Aabb = .empty;
            for (self.blocks.items) |*b| for (0..4) |k| {
                lb = lb.merge(b.get(k));
            };
            self.local_bounds = lb;
        }
        self.inner_radius = C.minInnerRadius(self.sub_shapes.items);
    }

    /// 遍历子形状（访问者的约定同 StaticCompound.walk）：每组 4 个当作一个节点交给 visitNodes，选中的从近到远访问。
    pub fn walk(self: *const MutableCompound, visitor: anytype) void {
        const len = self.sub_shapes.items.len;
        for (self.blocks.items, 0..) |*b, bi| {
            const base: u32 = @intCast(bi * 4);
            var ids: [4]u32 = .{ base, base + 1, base + 2, base + 3 };
            var k = visitor.visitNodes(b, &ids, 0);
            // 近的在后面
            while (k > 0) {
                k -= 1;
                if (ids[k] >= len or !visitor.shouldVisitNode(k)) continue;
                visitor.visitShape(&self.sub_shapes.items[ids[k]], ids[k]);
                if (visitor.shouldAbort()) return;
            }
        }
    }
};

const compound_settings = Settings;

// ─── 射线和点的访问者（两种复合形状共用） ───

const RayClosest = struct {
    ray: query.RayCast,
    inv: geometry.ray.InvDirection,
    hit: *query.RayCastResult,
    creator: SubShapeIdCreator,
    bits: u6,
    found: bool = false,
    dist: [stack_size]f32 = undefined,

    pub fn shouldAbort(v: *const RayClosest) bool {
        return v.hit.fraction <= 0;
    }
    pub fn shouldVisitNode(v: *const RayClosest, top: usize) bool {
        return v.dist[top] < v.hit.fraction;
    }
    pub fn visitNodes(v: *RayClosest, b: *const Box4, ids: *[4]u32, top: usize) usize {
        return aabox4.sortReverseAndKeep(b.rayDistance(v.ray.origin, v.inv), v.hit.fraction, ids, v.dist[top..][0..4]);
    }
    pub fn visitShape(v: *RayClosest, sub: *const SubShape, index: u32) void {
        if (sub.shape.castRay(sub.rayToLocal(v.ray), v.creator.push(index, v.bits), v.hit)) v.found = true;
    }
};

fn RayAll(comptime Collector: type, comptime Filter: type) type {
    return struct {
        ray: query.RayCast,
        inv: geometry.ray.InvDirection,
        settings: query.RayCastSettings,
        collector: Collector,
        filter: Filter,
        creator: SubShapeIdCreator,
        bits: u6,
        dist: [stack_size]f32 = undefined,

        pub fn shouldAbort(v: *const @This()) bool {
            return v.collector.shouldEarlyOut();
        }
        pub fn shouldVisitNode(v: *const @This(), top: usize) bool {
            return v.dist[top] < v.collector.earlyOutFraction();
        }
        pub fn visitNodes(v: *@This(), b: *const Box4, ids: *[4]u32, top: usize) usize {
            return aabox4.sortReverseAndKeep(b.rayDistance(v.ray.origin, v.inv), v.collector.earlyOutFraction(), ids, v.dist[top..][0..4]);
        }
        pub fn visitShape(v: *@This(), sub: *const SubShape, index: u32) void {
            sub.shape.castRayAll(sub.rayToLocal(v.ray), v.settings, v.creator.push(index, v.bits), v.collector, v.filter);
        }
    };
}

fn Point(comptime Collector: type, comptime Filter: type) type {
    return struct {
        point: Vec3,
        collector: Collector,
        filter: Filter,
        creator: SubShapeIdCreator,
        bits: u6,

        pub fn shouldAbort(v: *const @This()) bool {
            return v.collector.shouldEarlyOut();
        }
        pub fn shouldVisitNode(_: *const @This(), _: usize) bool {
            return true;
        }
        pub fn visitNodes(v: *@This(), b: *const Box4, ids: *[4]u32, _: usize) usize {
            return aabox4.compactTrue(b.containsPoint(v.point), ids);
        }
        pub fn visitShape(v: *@This(), sub: *const SubShape, index: u32) void {
            sub.shape.collidePoint(sub.pointToLocal(v.point), v.creator.push(index, v.bits), v.collector, v.filter);
        }
    };
}
