//! 机械文档（`.mech`，jsonc）：M0 的最小形状——几个零件（体），每个是一个基本体减去 / 加上别的基本体。
//! 特征树、草图、参数和装配在 M1～M4 接着加到这个格式里（同一份文档，agent 和人改的是同一份）。
//!
//!   {
//!     "units": "mm",
//!     "bodies": [
//!       { "name": "底座", "shape": { "box": { "min": [0, 0, 0], "max": [100, 60, 20] } },
//!         "subtract": [ { "cylinder": { "center": [50, 30, -1], "axis": [0, 0, 1], "radius": 10, "height": 22 } } ] }
//!     ]
//!   }
//!
//! `build` 在一个 cad.Model 里建出每个体的实体，网格化，交给视图（每个体一个网格，三角形的子编号是面的序号）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("core");
const cad = @import("physics").cad;
const Model = cad.model.Model;
pub const assembly = @import("assembly.zig");
const primitive = cad.model.primitive;
const Mat3x4d = core.math.Mat3x4d;
const Vec3 = @Vector(3, f64);

pub const Shape = union(enum) {
    // 各种的 `property` 是属性面板（kit.property.describe）的显示名和范围
    box: struct {
        min: [3]f64,
        max: [3]f64,
        pub const property = .{ .min = .{ .label = "角点 1" }, .max = .{ .label = "角点 2" } };
    },
    cylinder: struct {
        center: [3]f64,
        axis: [3]f64 = .{ 0, 0, 1 },
        radius: f64,
        height: f64,
        pub const property = .{ .center = .{ .label = "底面圆心" }, .axis = .{ .label = "轴向" }, .radius = .{ .label = "半径", .min = 0.001 }, .height = .{ .label = "高", .min = 0.001 } };
    },
    sphere: struct {
        center: [3]f64 = .{ 0, 0, 0 },
        radius: f64,
        pub const property = .{ .center = .{ .label = "球心" }, .radius = .{ .label = "半径", .min = 0.001 } };
    },
    torus: struct {
        center: [3]f64 = .{ 0, 0, 0 },
        large_radius: f64,
        small_radius: f64,
        pub const property = .{ .center = .{ .label = "中心" }, .large_radius = .{ .label = "大半径", .min = 0.001 }, .small_radius = .{ .label = "小半径", .min = 0.001 } };
    },
    /// 渐开线直齿轮（标准件，cad.parts）：端面中心、轴向、模数、齿数、压力角（度）、齿宽、轴孔半径
    gear: struct {
        center: [3]f64 = .{ 0, 0, 0 },
        axis: [3]f64 = .{ 0, 0, 1 },
        module: f64 = 2,
        teeth: u32 = 20,
        pressure_angle: f64 = 20,
        width: f64 = 10,
        bore: f64 = 0,
        /// 不是 0 时是内齿轮（齿圈，齿朝里）：外圆半径；这时 bore 不用
        rim: f64 = 0,
        pub const property = .{
            .rim = .{ .label = "齿圈外圆半径（内齿轮）", .min = 0, .unit = " mm" },
            .center = .{ .label = "端面中心" },
            .axis = .{ .label = "轴向" },
            .module = .{ .label = "模数", .min = 0.1, .unit = " mm" },
            .teeth = .{ .label = "齿数", .min = 6, .max = 400 },
            .pressure_angle = .{ .label = "压力角", .min = 10, .max = 35, .unit = "°" },
            .width = .{ .label = "齿宽", .min = 0.01, .unit = " mm" },
            .bore = .{ .label = "轴孔半径", .min = 0, .unit = " mm" },
        };
        pub const docs = .{ .module = "模数 m：分度圆直径 = m × 齿数，啮合的两个齿轮模数要一样，中心距 = m (z1 + z2) / 2", .teeth = "齿数（少于 17 齿实际会根切，这里没算）", .pressure_angle = "压力角（标准 20°）" };
    },
    /// 齿条（标准件）：节线起点、长度方向、齿尖朝向、模数、齿数、压力角（度）、齿宽、节线到底面
    rack: struct {
        origin: [3]f64 = .{ 0, 0, 0 },
        direction: [3]f64 = .{ 1, 0, 0 },
        up: [3]f64 = .{ 0, 0, 1 },
        module: f64 = 2,
        teeth: u32 = 20,
        pressure_angle: f64 = 20,
        width: f64 = 10,
        height: f64 = 10,
        pub const property = .{
            .origin = .{ .label = "节线起点" },
            .direction = .{ .label = "长度方向" },
            .up = .{ .label = "齿尖朝向" },
            .module = .{ .label = "模数", .min = 0.1, .unit = " mm" },
            .teeth = .{ .label = "齿数", .min = 1, .max = 1000 },
            .pressure_angle = .{ .label = "压力角", .min = 10, .max = 30, .unit = "°" },
            .width = .{ .label = "齿宽", .min = 0.01, .unit = " mm" },
            .height = .{ .label = "节线到底面", .min = 0.01, .unit = " mm" },
        };
        pub const docs = .{ .module = "模数：和啮合的齿轮一样；齿轮转一弧度齿条走一个分度圆半径（关系 rack 的 ratio）", .height = "节线到齿条底面（要大于齿根深 1.25 × 模数）" };
    },
    /// 六角头螺栓（标准件，ISO 4014）：头的支承面中心、朝杆尖的轴向、公称直径、杆长；头高、对边宽 0 是按标准查表
    bolt: struct {
        origin: [3]f64 = .{ 0, 0, 0 },
        axis: [3]f64 = .{ 0, 0, -1 },
        diameter: f64 = 10,
        length: f64 = 40,
        head_height: f64 = 0,
        across_flats: f64 = 0,
        pub const property = .{
            .origin = .{ .label = "支承面中心" },
            .axis = .{ .label = "朝杆尖" },
            .diameter = .{ .label = "公称直径", .min = 1, .unit = " mm" },
            .length = .{ .label = "杆长", .min = 0.1, .unit = " mm" },
            .head_height = .{ .label = "头高", .min = 0, .unit = " mm" },
            .across_flats = .{ .label = "对边宽", .min = 0, .unit = " mm" },
        };
        pub const docs = .{ .diameter = "公称直径（M10 写 10），螺纹按简化画法不造", .head_height = "0 是按 ISO 4014 查表", .across_flats = "0 是按 ISO 4014 查表" };
    },
    /// 六角螺母（标准件，ISO 4032）：端面中心、轴向、公称直径；高、对边宽 0 是按标准查表
    nut: struct {
        origin: [3]f64 = .{ 0, 0, 0 },
        axis: [3]f64 = .{ 0, 0, 1 },
        diameter: f64 = 10,
        height: f64 = 0,
        across_flats: f64 = 0,
        pub const property = .{
            .origin = .{ .label = "端面中心" },
            .axis = .{ .label = "轴向" },
            .diameter = .{ .label = "公称直径", .min = 1, .unit = " mm" },
            .height = .{ .label = "高", .min = 0, .unit = " mm" },
            .across_flats = .{ .label = "对边宽", .min = 0, .unit = " mm" },
        };
    },
    /// 深沟球轴承（标准件）：一侧端面中心、轴向、内径 d、外径 D、宽 B（内外圈 + 钢球）
    bearing: struct {
        center: [3]f64 = .{ 0, 0, 0 },
        axis: [3]f64 = .{ 0, 0, 1 },
        bore: f64 = 20,
        outer: f64 = 47,
        width: f64 = 14,
        pub const property = .{
            .center = .{ .label = "端面中心" },
            .axis = .{ .label = "轴向" },
            .bore = .{ .label = "内径 d", .min = 0.1, .unit = " mm" },
            .outer = .{ .label = "外径 D", .min = 0.1, .unit = " mm" },
            .width = .{ .label = "宽 B", .min = 0.1, .unit = " mm" },
        };
        pub const docs = .{ .bore = "内径（6204：20 / 47 / 14）" };
    },
    /// 液压缸（标准件）的缸筒或活塞杆：缸底中心、伸出方向、缸径、杆径、行程、伸出量；两个零件各用一个体
    hydraulic: struct {
        base: [3]f64 = .{ 0, 0, 0 },
        axis: [3]f64 = .{ 0, 0, 1 },
        bore: f64 = 40,
        rod: f64 = 20,
        stroke: f64 = 100,
        extension: f64 = 0,
        member: enum { barrel, rod } = .barrel,
        pub const property = .{
            .base = .{ .label = "缸底中心" },
            .axis = .{ .label = "伸出方向" },
            .bore = .{ .label = "缸径 D", .min = 1, .unit = " mm" },
            .rod = .{ .label = "杆径 d", .min = 0.5, .unit = " mm" },
            .stroke = .{ .label = "行程", .min = 0.1, .unit = " mm" },
            .extension = .{ .label = "伸出量", .min = 0, .unit = " mm" },
            .member = .{ .label = "零件", .labels = .{ .barrel = "缸筒", .rod = "活塞杆" } },
        };
        pub const docs = .{ .extension = "杆伸出多少（0～行程）：按装配的参考姿态写，运动时由滑动关节带着走", .member = "造缸筒还是活塞杆（两个体参数写成一样）" };
    },
    /// 连杆（标准件）：两个孔心、板面法向、板宽、厚度（对称分在孔心平面两侧）、孔径
    link: struct {
        start: [3]f64 = .{ 0, 0, 0 },
        end: [3]f64 = .{ 100, 0, 0 },
        normal: [3]f64 = .{ 0, 0, 1 },
        width: f64 = 20,
        thickness: f64 = 6,
        hole: f64 = 8,
        pub const property = .{
            .start = .{ .label = "孔心 1" },
            .end = .{ .label = "孔心 2" },
            .normal = .{ .label = "板面法向" },
            .width = .{ .label = "板宽", .min = 0.1, .unit = " mm" },
            .thickness = .{ .label = "厚度", .min = 0.1, .unit = " mm" },
            .hole = .{ .label = "孔径", .min = 0, .unit = " mm" },
        };
    },
    /// 圆柱螺旋弹簧（标准件）：底端中心、轴向、中径、丝径、节距、圈数；钢丝沿螺旋线扫掠
    spring: struct {
        center: [3]f64 = .{ 0, 0, 0 },
        axis: [3]f64 = .{ 0, 0, 1 },
        mean_diameter: f64 = 20,
        wire: f64 = 2,
        pitch: f64 = 6,
        turns: f64 = 5,
        left_hand: bool = false,
        pub const property = .{
            .center = .{ .label = "底端中心" },
            .axis = .{ .label = "轴向" },
            .mean_diameter = .{ .label = "中径 D", .min = 0.1, .unit = " mm" },
            .wire = .{ .label = "丝径 d", .min = 0.01, .unit = " mm" },
            .pitch = .{ .label = "节距", .min = 0.01, .unit = " mm" },
            .turns = .{ .label = "圈数", .min = 0.1 },
            .left_hand = .{ .label = "左旋" },
        };
        pub const docs = .{ .mean_diameter = "钢丝中心线的直径", .pitch = "每圈沿轴走多少（大于丝径）", .turns = "圈数（可以是小数）；刚度 k = G d⁴ / (8 D³ n)，给作用器填" };
    },
    /// 草图的闭合轮廓沿草图法向拉伸（负的往反方向）
    extrude: struct {
        sketch: []const u8,
        distance: f64,
        pub const property = .{ .sketch = .{ .label = "草图" }, .distance = .{ .label = "距离" } };
    },
    /// 孔（放进 subtract）：盲孔带钻尖、通孔、沉头、锥形沉头；写 screw（螺钉公称直径）时孔径按 ISO 273，screw_head 加圆柱头的沉头；
    /// 写 thread 是螺纹孔（简化画法：攻丝底孔 + 孔口倒角）
    hole: struct {
        center: [3]f64 = .{ 0, 0, 0 },
        axis: [3]f64 = .{ 0, 0, -1 },
        diameter: f64 = 6,
        depth: f64 = 10,
        through: bool = false,
        counterbore_diameter: f64 = 0,
        counterbore_depth: f64 = 0,
        countersink_diameter: f64 = 0,
        screw: f64 = 0,
        screw_head: bool = false,
        thread: f64 = 0,
        pub const property = .{
            .center = .{ .label = "孔口中心" },
            .axis = .{ .label = "钻入方向" },
            .diameter = .{ .label = "孔径", .min = 0.1, .unit = " mm" },
            .depth = .{ .label = "深度", .min = 0.1, .unit = " mm" },
            .through = .{ .label = "通孔" },
            .counterbore_diameter = .{ .label = "沉头直径", .min = 0, .unit = " mm" },
            .counterbore_depth = .{ .label = "沉头深度", .min = 0, .unit = " mm" },
            .countersink_diameter = .{ .label = "锥形沉头口径", .min = 0, .unit = " mm" },
            .screw = .{ .label = "螺钉直径", .min = 0, .unit = " mm" },
            .screw_head = .{ .label = "放螺钉头" },
            .thread = .{ .label = "螺纹（M）", .min = 0, .unit = " mm" },
        };
        pub const docs = .{ .depth = "圆柱部分的深度（不含钻尖）；通孔写得比零件厚", .through = "通孔不带钻尖", .screw = "螺钉公称直径（M8 写 8）：写了就按螺钉定孔径（1.1 d），忽略 diameter 和沉头尺寸", .screw_head = "按内六角圆柱头螺钉加沉头（≈ 1.5 d + 1、深 d）", .thread = "螺纹孔的公称直径（M6 写 6）：孔径取攻丝底孔 d − P（粗牙）、孔口 90° 倒角到 d，depth 是螺纹长（盲孔再多钻 3 个螺距）；忽略 diameter 和沉头尺寸" };
    },
    /// 放样：两个草图的外轮廓（各取第一个轮廓的外环，边数要一样）之间逐边连直纹面：锥形的四肢、过渡段
    loft: struct {
        from: []const u8,
        to: []const u8,
        pub const property = .{ .from = .{ .label = "起始草图" }, .to = .{ .label = "终止草图" } };
    },
    /// 草图的闭合轮廓绕轴旋转（角度，度）
    revolve: struct {
        sketch: []const u8,
        origin: [3]f64 = .{ 0, 0, 0 },
        axis: [3]f64 = .{ 0, 0, 1 },
        angle: f64 = 360,
        pub const property = .{ .sketch = .{ .label = "草图" }, .origin = .{ .label = "轴上一点" }, .axis = .{ .label = "轴向" }, .angle = .{ .label = "角度", .min = 0.001, .max = 360, .step = 15, .unit = "°" } };
    },
    /// 扫掠：截面草图的闭合轮廓沿路径草图里的一条链走一遍（管子、线缆、弯臂）
    sweep: struct {
        profile: []const u8,
        path: []const u8,
        pub const property = .{ .profile = .{ .label = "截面草图" }, .path = .{ .label = "路径草图" } };
    },

    /// 显示的种类名（特征树、属性面板）
    pub fn kindName(s: Shape) []const u8 {
        return switch (s) {
            .box => "长方体",
            .cylinder => "圆柱",
            .sphere => "球",
            .torus => "环体",
            .gear => "齿轮",
            .rack => "齿条",
            .bolt => "螺栓",
            .nut => "螺母",
            .bearing => "轴承",
            .hydraulic => |h| if (h.member == .barrel) "液压缸筒" else "活塞杆",
            .link => "连杆",
            .spring => "弹簧",
            .hole => "孔",
            .extrude => "拉伸",
            .loft => "放样",
            .revolve => "旋转",
            .sweep => "扫掠",
        };
    }

    pub const docs = .{
        .box = "长方体（两个对角点）",
        .cylinder = "圆柱（底面圆心、轴向、半径、高）",
        .sphere = "球",
        .torus = "环体（绕 z 轴）",
        .gear = "渐开线直齿轮（标准齿轮：模数、齿数、压力角、齿宽、轴孔；写 rim 是内齿轮的齿圈）",
        .rack = "齿条（和同模数、同压力角的齿轮啮合）",
        .bolt = "六角头螺栓（ISO 4014，螺纹不造）",
        .nut = "六角螺母（ISO 4032）",
        .bearing = "深沟球轴承（内外圈 + 钢球）",
        .hydraulic = "液压缸的缸筒或活塞杆（装配里用滑动关节连起来）",
        .link = "连杆（两头半圆、两个孔）",
        .spring = "圆柱螺旋弹簧（钢丝沿螺旋线扫掠，两头不并紧不磨平）",
        .hole = "孔的刀具（放进 subtract：盲孔带钻尖、通孔、沉头、锥形沉头，或按螺钉定尺寸）",

        .extrude = "拉伸草图的轮廓（sketch 是草图名，distance 沿草图法向，负的往反方向）",
        .loft = "放样（from 和 to 是两个草图名，各取第一个轮廓的外环，边数要一样；起点和绕向自动对齐）",
        .revolve = "旋转草图的轮廓（绕过 origin 的轴 axis 转 angle 度）",
        .sweep = "扫掠（profile 是截面草图、path 是路径草图：一条不闭合、不分叉、处处相切的线 / 圆弧 / 样条链，尖角处用圆弧过渡；" ++
            "从离截面草图原点近的那头扫起，截面画在哪里就从哪里开始，一般画在路径起点、垂直于起点处的走向）",
    };

    /// 抽壳要挖掉的腔：形状往里缩 thickness，开口的一面反而往外伸出 thickness（减的时候不和原来的面共面）
    fn cavity(s: Shape, m: *Model, sketches: []const BuiltSketch, sh: ShellDoc) !topo.Solid {
        const t = sh.thickness;
        if (!(t > 0)) return error.BadShell;
        switch (s) {
            .box => |b| {
                var lo: Vec3 = @min(@as(Vec3, b.min), @as(Vec3, b.max)) + @as(Vec3, @splat(t));
                var hi: Vec3 = @max(@as(Vec3, b.min), @as(Vec3, b.max)) - @as(Vec3, @splat(t));
                switch (sh.open) {
                    .top => hi[2] += 2 * t,
                    .bottom => lo[2] -= 2 * t,
                    .none => {},
                }
                if (@reduce(.Or, hi <= lo)) return error.ShellTooThick;
                return primitive.cuboid(m, lo, hi);
            },
            .cylinder => |c| {
                const a = normalized(c.axis);
                const r = c.radius - t;
                const z0: f64 = if (sh.open == .bottom) -t else t;
                const z1: f64 = if (sh.open == .top) c.height + t else c.height - t;
                if (!(r > 0) or !(z1 > z0)) return error.ShellTooThick;
                return primitive.cylinder(m, @as(Vec3, c.center) + a * @as(Vec3, @splat(z0)), a, r, z1 - z0);
            },
            .sphere => |p| {
                if (sh.open != .none) return error.ShellUnsupported; // 球没有顶面 / 底面
                if (!(p.radius > t)) return error.ShellTooThick;
                return primitive.sphere(m, p.center, p.radius - t);
            },
            .extrude => |e| {
                const sk = findSketch(sketches, e.sketch) orelse return error.UnknownSketch;
                const len = @abs(e.distance);
                const sign: f64 = if (e.distance < 0) -1 else 1;
                const z0: f64 = if (sh.open == .bottom) -t else t;
                const z1: f64 = if (sh.open == .top) len + t else len - t;
                if (!(z1 > z0)) return error.ShellTooThick;
                // 腔的底面放在草图平面沿拉伸方向挪 z0 的地方
                const n: Vec3 = sk.plane.normal;
                var plane = sk.plane;
                plane.origin = @as(Vec3, sk.plane.origin) + n * @as(Vec3, @splat(sign * z0));
                var fs = try cad.sketch.profile.offsetFaces(m, &sk.sketch, plane, t, e.distance < 0);
                defer fs.deinit(m.gpa);
                return sweepAll(m, fs.items, struct {
                    d: Vec3,
                    fn f(x: @This(), mm: *Model, face: topo.Face) !topo.Solid {
                        return cad.model.builder.tsweep(mm, face, x.d);
                    }
                }{ .d = n * @as(Vec3, @splat(sign * (z1 - z0))) });
            },
            else => return error.ShellUnsupported,
        }
    }

    /// tol：要求并的（螺栓）用的容差
    fn make(s: Shape, m: *Model, sketches: []const BuiltSketch, tol: f64) !topo.Solid {
        return switch (s) {
            .box => |b| primitive.cuboid(m, b.min, b.max),
            .cylinder => |c| primitive.cylinder(m, c.center, normalized(c.axis), c.radius, c.height),
            .sphere => |p| primitive.sphere(m, p.center, p.radius),
            .torus => |t| primitive.torus(m, t.center, t.large_radius, t.small_radius),
            .gear => |g| blk: {
                const spec: cad.parts.Gear = .{
                    .center = g.center,
                    .axis = normalized(g.axis),
                    .module = g.module,
                    .teeth = g.teeth,
                    .pressure_angle = std.math.degreesToRadians(g.pressure_angle),
                    .width = g.width,
                    .bore = g.bore,
                };
                break :blk if (g.rim > 0) cad.parts.internalGear(m, spec, g.rim) else cad.parts.spurGear(m, spec);
            },
            .rack => |r| cad.parts.rack(m, .{
                .origin = r.origin,
                .direction = r.direction,
                .up = r.up,
                .module = r.module,
                .teeth = r.teeth,
                .pressure_angle = std.math.degreesToRadians(r.pressure_angle),
                .width = r.width,
                .height = r.height,
            }),
            .bolt => |b| cad.parts.hexBolt(m, .{ .origin = b.origin, .axis = b.axis, .diameter = b.diameter, .length = b.length, .head_height = b.head_height, .across_flats = b.across_flats }, tol),
            .nut => |n| cad.parts.hexNut(m, .{ .origin = n.origin, .axis = n.axis, .diameter = n.diameter, .height = n.height, .across_flats = n.across_flats }),
            .bearing => |b| cad.parts.ballBearing(m, .{ .center = b.center, .axis = b.axis, .bore = b.bore, .outer = b.outer, .width = b.width }),
            .hydraulic => |h| {
                const c: cad.parts.HydraulicCylinder = .{ .base = h.base, .axis = h.axis, .bore = h.bore, .rod = h.rod, .stroke = h.stroke, .extension = h.extension };
                return if (h.member == .barrel) cad.parts.barrel(m, c) else cad.parts.rod(m, c);
            },
            .link => |l| cad.parts.link(m, .{ .start = l.start, .end = l.end, .normal = l.normal, .width = l.width, .thickness = l.thickness, .hole = l.hole }),
            .spring => |p| cad.parts.spring(m, .{ .center = p.center, .axis = normalized(p.axis), .mean_diameter = p.mean_diameter, .wire = p.wire, .pitch = p.pitch, .turns = p.turns, .left_hand = p.left_hand }),
            .hole => |h| cad.parts.hole(m, if (h.thread > 0) cad.parts.Hole.forThread(h.center, h.axis, h.thread, h.depth, h.through) else if (h.screw > 0) cad.parts.Hole.forScrew(h.center, h.axis, h.screw, h.depth, h.screw_head) else .{
                .center = h.center,
                .axis = h.axis,
                .diameter = h.diameter,
                .depth = h.depth,
                .through = h.through,
                .counterbore_diameter = h.counterbore_diameter,
                .counterbore_depth = h.counterbore_depth,
                .countersink_diameter = h.countersink_diameter,
            }),
            .extrude => |e| {
                const sk = findSketch(sketches, e.sketch) orelse return error.UnknownSketch;
                var fs = try cad.sketch.profile.faces(m, &sk.sketch, sk.plane, e.distance < 0);
                defer fs.deinit(m.gpa);
                const dir = @as(Vec3, sk.plane.normal) * @as(Vec3, @splat(e.distance));
                return sweepAll(m, fs.items, struct {
                    d: Vec3,
                    fn f(x: @This(), mm: *Model, face: topo.Face) !topo.Solid {
                        return cad.model.builder.tsweep(mm, face, x.d);
                    }
                }{ .d = dir });
            },
            .loft => |l| {
                var w: [2]topo.Wire = .{ .empty, .empty };
                defer for (&w) |*x| x.deinit(m.gpa);
                for ([_][]const u8{ l.from, l.to }, &w) |name, *out| {
                    const sk = findSketch(sketches, name) orelse return error.UnknownSketch;
                    var fs = try cad.sketch.profile.faces(m, &sk.sketch, sk.plane, false);
                    defer fs.deinit(m.gpa);
                    if (fs.items.len == 0) return error.EmptyProfile;
                    out.* = try m.boundary(fs.items[0], 0).toWire(m.gpa);
                }
                return cad.model.builder.loft(m, w[0].items, w[1].items);
            },
            .revolve => |r| {
                const sk = findSketch(sketches, r.sketch) orelse return error.UnknownSketch;
                var fs = try cad.sketch.profile.faces(m, &sk.sketch, sk.plane, false);
                defer fs.deinit(m.gpa);
                const angle = std.math.degreesToRadians(r.angle);
                return sweepAll(m, fs.items, struct {
                    o: Vec3,
                    a: Vec3,
                    angle: f64,
                    fn f(x: @This(), mm: *Model, face: topo.Face) !topo.Solid {
                        const div: usize = @max(2, @as(usize, @intFromFloat(@ceil(@abs(x.angle) / (std.math.pi / 2.0)))));
                        return cad.model.builder.rsweep(mm, face, x.o, x.a, x.angle, div);
                    }
                }{ .o = r.origin, .a = normalized(r.axis), .angle = angle });
            },
            .sweep => |w| {
                const ps = findSketch(sketches, w.profile) orelse return error.UnknownSketch;
                const pa = findSketch(sketches, w.path) orelse return error.UnknownSketch;
                var p = try cad.sketch.profile.path(m.gpa, &pa.sketch, pa.plane, ps.plane.origin);
                defer p.deinit(m.gpa);
                // 截面的法向和起点处的走向同侧，实体才朝外
                var fs = try cad.sketch.profile.faces(m, &ps.sketch, ps.plane, @reduce(.Add, @as(Vec3, ps.plane.normal) * p.tangent) < 0);
                defer fs.deinit(m.gpa);
                return sweepAll(m, fs.items, struct {
                    steps: []const cad.model.sweep.PathStep,
                    fn f(x: @This(), mm: *Model, face: topo.Face) !topo.Solid {
                        return cad.model.builder.pathSweep(mm, face, x.steps);
                    }
                }{ .steps = p.steps.items });
            },
        };
    }
};

fn findSketch(sketches: []const BuiltSketch, name: []const u8) ?*const BuiltSketch {
    for (sketches) |*s| if (std.mem.eql(u8, s.name, name)) return s;
    return null;
}

/// 依次把体的 unite 或 subtract 里的形状（连同阵列出来的副本）并上 / 减去
fn applyTools(m: *Model, solid: *topo.Solid, body: Body, comptime which: @FieldType(PatternDoc, "of"), sketches: []const BuiltSketch, tol: f64, fail: *Failure) !void {
    const tools = if (which == .unite) body.unite else body.subtract;
    for (tools, 0..) |tool_shape, i| {
        fail.* = .{ .body = body.name, .step = if (which == .unite) .unite else .subtract, .index = i + 1, .kind = tool_shape.kindName() };
        var tool = try tool_shape.make(m, sketches, tol);
        defer tool.deinit(m.gpa);
        var prefix_buf: [32]u8 = undefined;
        try cad.model.naming.nameFaces(m, &tool, std.fmt.bufPrint(&prefix_buf, "{t}.{d}", .{ which, i }) catch unreachable, .feature);
        try combine(m, solid, &tool, which, tol);
        for (body.patterns) |p| if (p.of == which and p.tool == i) for (1..p.copies() + 1) |k| {
            var copy = try p.copy(m, &tool, k);
            defer copy.deinit(m.gpa);
            try combine(m, solid, &copy, which, tol);
        };
    }
}

/// solid 并上 / 减去 tool（就地换掉 solid）
fn combine(m: *Model, solid: *topo.Solid, tool: *const topo.Solid, which: @FieldType(PatternDoc, "of"), tol: f64) !void {
    const next = switch (which) {
        .unite => try cad.ops.unite(m, solid, tool, tol),
        .subtract => try cad.ops.subtract(m, solid, tool, tol),
    };
    solid.deinit(m.gpa);
    solid.* = next;
}

/// 每个轮廓面扫成一个实体，多个就并起来
fn sweepAll(m: *Model, faces: []const topo.Face, how: anytype) !topo.Solid {
    if (faces.len == 0) return error.EmptyProfile;
    var acc = try how.f(m, faces[0]);
    errdefer acc.deinit(m.gpa);
    for (faces[1..]) |f| {
        var next = try how.f(m, f);
        defer next.deinit(m.gpa);
        const u = try cad.ops.unite(m, &acc, &next, 0.1);
        acc.deinit(m.gpa);
        acc = u;
    }
    return acc;
}

/// 文档里的草图：点（草图坐标）、线（两个点的下标）、圆、圆弧（逆时针从起点到终点）和约束（下标同上）
pub const SketchDoc = struct {
    name: []const u8,
    plane: cad.sketch.Plane = .{},
    points: []const [2]f64 = &.{},
    lines: []const [2]u32 = &.{},
    circles: []const Circle = &.{},
    arcs: []const Arc = &.{},
    splines: []const Spline = &.{},
    constraints: []const cad.sketch.Constraint = &.{},

    pub const docs = .{
        .name = "草图名（特征按它引用）",
        .plane = "所在平面",
        .points = "点（草图坐标）",
        .lines = "线段（两个点的下标）",
        .circles = "圆（圆心点的下标、半径）",
        .arcs = "圆弧（圆心、起点、终点的下标，逆时针）",
        .splines = "样条（控制点的下标，至少两个；三次、两端夹紧的 B 样条，经过首尾两个控制点）",
        .constraints = "约束（实体按下标引用，如 { \"horizontal\": 0 }、{ \"length\": { \"l\": 1, \"value\": 40 } }）",
    };

    pub const Circle = struct { center: u32, radius: f64 };
    pub const Arc = struct { center: u32, start: u32, end: u32 };
    pub const Spline = struct { points: []const u32 };
};

/// 解好的草图：求解后的参数、诊断（自由度、每个实体的状态），和按状态分好的显示线段
pub const BuiltSketch = struct {
    name: []const u8,
    plane: cad.sketch.Plane,
    sketch: cad.sketch.Sketch,
    converged: bool,
    dof: usize = 0,
    conflicts: usize = 0,
    /// 欠约束 / 全约束 / 矛盾的实体的线段（世界坐标，两两一段）
    lines: [3]std.ArrayList([3]f32) = .{ .empty, .empty, .empty },

    pub fn deinit(s: *BuiltSketch, gpa: Allocator) void {
        s.sketch.deinit();
        for (&s.lines) |*l| l.deinit(gpa);
    }
};

/// 建草图、解约束、诊断（草图模式在界面线程上也用它）
pub fn buildSketch(gpa: Allocator, d: *const SketchDoc) !BuiltSketch {
    var s = cad.sketch.Sketch.init(gpa);
    errdefer s.deinit();
    for (d.points) |p| _ = try s.addPoint(p[0], p[1]);
    const np: u32 = @intCast(d.points.len);
    for (d.lines) |l| {
        if (l[0] >= np or l[1] >= np) return error.BadSketchIndex;
        _ = try s.addLine(@enumFromInt(l[0]), @enumFromInt(l[1]));
    }
    for (d.circles) |c| {
        if (c.center >= np) return error.BadSketchIndex;
        _ = try s.addCircle(@enumFromInt(c.center), c.radius);
    }
    for (d.arcs) |a| {
        if (a.center >= np or a.start >= np or a.end >= np) return error.BadSketchIndex;
        _ = try s.addArc(@enumFromInt(a.center), @enumFromInt(a.start), @enumFromInt(a.end));
    }
    for (d.splines) |sp| {
        if (sp.points.len < 2) return error.BadSketchIndex;
        var ids: [60]cad.sketch.PointId = undefined;
        if (sp.points.len > ids.len) return error.BadSketchIndex;
        for (sp.points, ids[0..sp.points.len]) |p, *o| {
            if (p >= np) return error.BadSketchIndex;
            o.* = @enumFromInt(p);
        }
        _ = try s.addSpline(ids[0..sp.points.len]);
    }
    for (d.constraints) |c| _ = try s.add(c);
    const r = try s.solve(.{});
    var out: BuiltSketch = .{ .name = d.name, .plane = d.plane, .sketch = s, .converged = r.status == .converged };
    errdefer {
        for (&out.lines) |*l| l.deinit(gpa);
    }
    var diag = try out.sketch.diagnose();
    defer diag.deinit(gpa);
    out.dof = diag.dof;
    out.conflicts = diag.conflicting.len;
    try sketchLines(gpa, &out.lines, d.plane, &out.sketch, &diag);
    return out;
}

/// 草图坐标 → 世界坐标（f32，给渲染）
pub fn toWorld(pl: cad.sketch.Plane, uv: [2]f64) [3]f32 {
    const w = pl.at(uv);
    return .{ @floatCast(w[0]), @floatCast(w[1]), @floatCast(w[2]) };
}

/// 一段圆弧近似成折线（两两一段），追加到 list
pub fn arcSegments(gpa: Allocator, list: *std.ArrayList([3]f32), pl: cad.sketch.Plane, c: [2]f64, radius: f64, t0: f64, sweep: f64) !void {
    const n: usize = @max(8, @as(usize, @intFromFloat(@ceil(@abs(sweep) / std.math.tau * 64))));
    for (0..n) |k| for ([_]usize{ k, k + 1 }) |q| {
        const t = t0 + sweep * @as(f64, @floatFromInt(q)) / @as(f64, @floatFromInt(n));
        try list.append(gpa, toWorld(pl, .{ c[0] + radius * @cos(t), c[1] + radius * @sin(t) }));
    };
}

/// 草图的显示线段（世界坐标，两两一段），按实体的约束状态分到 out[欠 / 全 / 矛盾]
pub fn sketchLines(gpa: Allocator, out: *[3]std.ArrayList([3]f32), plane: cad.sketch.Plane, sk: *const cad.sketch.Sketch, diag: *const cad.sketch.Diagnosis) !void {
    for (sk.lines.items, diag.lines) |l, st| {
        const list = &out[@intFromEnum(st)];
        try list.append(gpa, toWorld(plane, sk.point(l.a)));
        try list.append(gpa, toWorld(plane, sk.point(l.b)));
    }
    for (sk.circles.items, diag.circles) |c, st| try arcSegments(gpa, &out[@intFromEnum(st)], plane, sk.point(c.center), sk.params.items[c.radius], 0, std.math.tau);
    for (sk.arcs.items, diag.arcs) |a, st| {
        const c = sk.point(a.center);
        const p0 = sk.point(a.start);
        const p1 = sk.point(a.end);
        const t0 = std.math.atan2(p0[1] - c[1], p0[0] - c[0]);
        var sweep = std.math.atan2(p1[1] - c[1], p1[0] - c[0]) - t0;
        while (sweep <= 1e-12) sweep += std.math.tau;
        try arcSegments(gpa, &out[@intFromEnum(st)], plane, c, std.math.hypot(p0[0] - c[0], p0[1] - c[1]), t0, sweep);
    }
    for (diag.splines, 0..) |st, i| try splineSegments(gpa, &out[@intFromEnum(st)], plane, sk, @enumFromInt(i));
}

/// 一条样条近似成折线（两两一段），追加到 list
pub fn splineSegments(gpa: Allocator, list: *std.ArrayList([3]f32), pl: cad.sketch.Plane, sk: *const cad.sketch.Sketch, id: cad.sketch.SplineId) !void {
    const n = 48;
    for (0..n) |k| for ([_]usize{ k, k + 1 }) |q| {
        try list.append(gpa, toWorld(pl, sk.splinePoint(id, @as(f64, @floatFromInt(q)) / n)));
    };
}

const topo = cad.topo;

fn normalized(v: [3]f64) Vec3 {
    const x: Vec3 = v;
    return x / @as(Vec3, @splat(@sqrt(@reduce(.Add, x * x))));
}

/// 倒圆角：选一条棱倒半径 radius 的圆角（cad.ops.fillet：两头都是三个面交于一点的棱）。选棱见 EdgeRef
pub const FilletDoc = struct {
    edge: ?[2][]const u8 = null,
    near: ?[3]f64 = null,
    radius: f64,

    pub const docs = .{ .edge = edge_doc, .near = near_doc, .radius = "半径" };
};

/// 倒角：选一条棱倒距离 distance 的角（cad.ops.fillet.chamferEdge：两个平面之间的直棱）。选棱见 EdgeRef
pub const ChamferDoc = struct {
    edge: ?[2][]const u8 = null,
    near: ?[3]f64 = null,
    distance: f64,

    pub const docs = .{ .edge = edge_doc, .near = near_doc, .distance = "两边的面上各退多少" };
};

const edge_doc = "棱两侧面的名字（拓扑命名，前面的尺寸变了也对得上）：shape.* 是基本形状的面、unite.i.* / subtract.i.* 是第 i 个并上 / 减去的形状的面、" ++
    "shell.* 是抽壳的内壁、fillet.i / chamfer.i 是第 i 个倒圆角 / 倒角的面；角色是朝外法向 +x、-z……（平面）或曲面种类（nurbs、revolved……），" ++
    "重名的加 .1、.2。在视图里点选面，状态栏显示它的名字，如 [\"shape.+z\", \"shape.-x\"]";
const near_doc = "选棱的点：没写 edge 时取离它最近的棱；写了 edge 且同一对面有好几条棱时取离它最近的那条";

/// 实体里叫 name 的面（掏空的开口面）
fn faceNamed(m: *const Model, solid: *const topo.Solid, name: []const u8) ?topo.Face {
    for (solid.shells.items) |sh| for (sh.items) |f| {
        if (std.mem.eql(u8, cad.model.naming.faceName(m, f), name)) return f;
    };
    return null;
}

/// 按 edge（两侧面的名字）或 near 找棱
fn findEdge(m: *const Model, solid: *const topo.Solid, edge: ?[2][]const u8, near: ?[3]f64) ?topo.EdgeId {
    if (edge) |e| return cad.model.naming.edgeBetween(m, solid, e[0], e[1], if (near) |p| @as(Vec3, p) else null);
    const p = near orelse return null;
    return cad.ops.fillet.nearestEdge(m, solid, p);
}

/// 视口里点到的棱：两侧面的名字，同一对面有好几条棱时再带上点到的位置（写进 FilletDoc / ChamferDoc）
pub const EdgePick = struct { edge: ?[2][]const u8, near: ?[3]f64 };

/// 体 body 上离 point（世界坐标，点到的面上的点）不超过 max_dist 的最近的棱；面没有名字时退回只按 near 选
pub fn pickEdge(built: *const Built, body: usize, point: [3]f64, max_dist: f64) ?EdgePick {
    if (body >= built.bodies.items.len) return null;
    const m = &built.model;
    const solid = &built.bodies.items[body].solid;
    const p: Vec3 = point;
    const id = cad.ops.fillet.nearestEdge(m, solid, p) orelse return null;
    const c = m.curve(.{ .id = id });
    const r = c.range();
    var best = std.math.inf(f64);
    // 折线上取最近点量距离（只用来判断点得够不够近，不必精确）
    for (0..65) |k| {
        const q = c.subs(r[0] + (r[1] - r[0]) * @as(f64, @floatFromInt(k)) / 64) - p;
        best = @min(best, @sqrt(@reduce(.Add, q * q)));
    }
    if (best > max_dist) return null;
    const names = cad.model.naming.edgeFaceNames(m, solid, id) orelse return .{ .edge = null, .near = point };
    const unique = if (cad.model.naming.edgeBetween(m, solid, names[0], names[1], null)) |e| e.eql(id) else false;
    return .{ .edge = names, .near = if (unique) null else point };
}

/// 面的名字（状态栏显示，写倒圆角的 edge 用）
pub fn faceName(built: *const Built, body: usize, face: usize) []const u8 {
    return cad.model.naming.faceName(&built.model, built.bodies.items[body].faces.items[face]);
}

/// 阵列 / 镜像：把 unite 或 subtract 里第 tool 个形状（从 0 数）复制几份，副本跟着并上 / 减去：打一圈螺栓孔、
/// 一排凸台、把一侧的耳镜像到另一侧。直线：相邻两份差 offset；圆周：绕过 origin 的 axis 转，angle 是总角度
/// （360 是一圈均布，小于 360 时第一份和最后一份差 angle）；镜像：对过 origin、法向 axis 的平面，只多一份。
/// 自己定的：镜像也镜像形状而不是整个体（同常见 CAD 的镜像特征）——对称的底座镜像后和自己完全重合，
/// 重合的共面面边界也重合，布尔还不支持
pub const PatternDoc = struct {
    of: enum { subtract, unite } = .subtract,
    tool: u32 = 0,
    count: u32 = 2,
    kind: enum { linear, circular, mirror } = .linear,
    offset: [3]f64 = .{ 10, 0, 0 },
    origin: [3]f64 = .{ 0, 0, 0 },
    axis: [3]f64 = .{ 0, 0, 1 },
    angle: f64 = 360,

    pub const docs = .{ .of = "复制 subtract（孔、槽）还是 unite（凸台）里的形状", .tool = "第几个（从 0 数）", .count = "一共几份（含原来那份）", .kind = "直线 / 圆周 / 镜像", .offset = "直线阵列：相邻两份的位移", .origin = "圆周阵列：轴上一点；镜像：镜像面上一点", .axis = "圆周阵列：轴向；镜像：镜像面的法向", .angle = "圆周阵列：总角度（度，360 是一圈均布）" };

    /// 副本的份数（不含原来那份）
    pub fn copies(p: PatternDoc) usize {
        return if (p.kind == .mirror) 1 else @max(p.count, 1) - 1;
    }

    /// 第 k 份副本（1 起）
    pub fn copy(p: PatternDoc, m: *Model, tool: *const topo.Solid, k: usize) !topo.Solid {
        if (p.kind == .mirror) return cad.model.builder.mirrored(m, tool, p.origin, normalized(p.axis));
        return cad.model.builder.transformed(m, tool, p.transform(k));
    }

    /// 直线 / 圆周阵列第 k 份副本的变换（0 是原来那份）
    pub fn transform(p: PatternDoc, k: usize) Mat3x4d {
        const kf: f64 = @floatFromInt(k);
        switch (p.kind) {
            .linear, .mirror => return Mat3x4d.translation(@as(Vec3, p.offset) * @as(Vec3, @splat(kf))),
            .circular => {
                const whole = p.angle >= 360 - 1e-9;
                const n: f64 = @floatFromInt(if (whole) p.count else @max(p.count, 2) - 1);
                const a = std.math.degreesToRadians(p.angle) / n * kf;
                const o: Vec3 = p.origin;
                return Mat3x4d.translation(o).mul(Mat3x4d.rotation(normalized(p.axis), a)).mul(Mat3x4d.translation(-o));
            },
        }
    }
};

/// 抽壳：壁厚和开口的那一面（长方体 / 圆柱的 top 是 +z / 轴向的顶端，拉伸的 top 是远的那一端、bottom 是草图所在的一端）
pub const ShellDoc = struct {
    thickness: f64 = 2,
    open: enum { top, bottom, none } = .top,

    pub const docs = .{ .thickness = "壁厚", .open = "开口的一面：top / bottom / none（封闭的空心）" };
    pub const property = .{ .thickness = .{ .label = "壁厚", .min = 0.001, .unit = " mm" }, .open = .{ .label = "开口", .labels = .{ .top = "顶面", .bottom = "底面", .none = "不开口" } } };
};

/// 掏空：整个体（含并上、减去、倒圆角、倒角之后的结果）往里偏移壁厚，open 里的面开口（cad.ops.hollow）
pub const HollowDoc = struct {
    thickness: f64 = 2,
    open: []const []const u8 = &.{},

    pub const docs = .{ .thickness = "壁厚（比特征小：偏移以后拓扑不变）", .open = "开口的面的名字（视图里点选面、状态栏显示名字，如 \"shape.+z\"；要是只有一个环的平面），不写就是封闭的空心" };
    pub const property = .{ .thickness = .{ .label = "壁厚", .min = 0.001, .unit = " mm" } };
};

pub const Body = struct {
    name: []const u8 = "",
    shape: Shape,
    /// 抽壳（作用在基本形状上，在并上、减去之前：壳上再加凸台、打孔）：长方体、圆柱、球、拉伸
    shell: ?ShellDoc = null,
    /// 依次减去的形状（在并上之后：孔能切穿加上去的部分）
    subtract: []const Shape = &.{},
    /// 依次并上的形状（先做）
    unite: []const Shape = &.{},
    /// 阵列 / 镜像：复制 unite / subtract 里的形状（和它一起做）
    patterns: []const PatternDoc = &.{},
    /// 依次倒的圆角（最后做：减出来的槽、口的棱也能倒）
    fillets: []const FilletDoc = &.{},
    /// 依次倒的角（在倒圆角之后）
    chamfers: []const ChamferDoc = &.{},
    /// 掏空（最后做，任意形状）
    hollow: ?HollowDoc = null,
    /// 显示颜色（sRGB 0～1），不写用默认的钢灰
    color: ?[3]f32 = null,

    pub const docs = .{ .name = "名字", .shape = "基本形状", .shell = "抽壳：壁厚和开口的一面（长方体、圆柱、球、拉伸；在并上、减去之前做）", .subtract = "依次减去的形状（在并上之后做）", .unite = "依次并上的形状（先做）", .patterns = "阵列 / 镜像：把 unite / subtract 里的一个形状按直线 / 圆周复制几份，或对平面镜像一份", .fillets = "依次倒的圆角（在减去之后）：按点选离它最近的棱", .chamfers = "依次倒的角（在倒圆角之后，两个平面之间的直棱）：按点选离它最近的棱", .hollow = "掏空（最后做，任意形状：整个体往里偏移壁厚，open 列出开口的面）；和 shell 的区别：shell 只作用在基本形状上、在并上和减去之前", .color = "显示颜色（sRGB 0～1）" };
};

/// 参数：名字和值。值可以写数，也可以写引用前面参数的表达式（"=w / 2"）；文档里任何数字的位置都能写 "=表达式"
pub const Parameter = struct {
    name: []const u8,
    value: f64 = 0,

    pub const property = .{ .name = .{ .label = "名字" }, .value = .{ .label = "值" } };
    pub const docs = .{ .name = "名字（字母、数字、下划线、中文）", .value = "值：数，或 \"=表达式\"（只能引用前面的参数）" };
};

/// 参数在文本里的原样：名字和值的原文（数照写，表达式带 "="）。参数面板显示和编辑它（解码后的 Parameter.value 只剩算好的数）
pub const ParamSource = struct { name: []const u8, text: []const u8 };

/// 文本里 parameters 的原样（解析不了、没有时是空的）
pub fn parameterSources(a: Allocator, text: []const u8) []const ParamSource {
    var diag: core.jsonc.Diagnostic = .{};
    const root = core.jsonc.parse(a, text, &diag) catch return &.{};
    const ps = root.get("parameters") orelse return &.{};
    if (ps.data != .array) return &.{};
    var out: std.ArrayList(ParamSource) = .empty;
    for (ps.data.array) |p| {
        const name = p.get("name") orelse continue;
        const val = p.get("value") orelse continue;
        if (name.data != .string) continue;
        const t = switch (val.data) {
            .number => |s| s,
            .string => |s| s,
            else => continue,
        };
        out.append(a, .{ .name = name.data.string, .text = t }) catch return out.items;
    }
    return out.items;
}

/// 按顺序算参数的原文（数或 "=表达式"，只能引用前面的）；算不了时 null，which 是第几个
pub fn evalParameters(a: Allocator, src: []const ParamSource, which: *usize) !?[]Parameter {
    const out = try a.alloc(Parameter, src.len);
    var vars: std.ArrayList(core.expr.Var) = .empty;
    for (src, out, 0..) |s, *o, i| {
        const t = std.mem.trim(u8, s.text, " ");
        const x = if (t.len > 0 and t[0] == '=') blk: {
            var f: core.expr.Failure = .{};
            break :blk core.expr.eval(t[1..], vars.items, &f) catch null;
        } else std.fmt.parseFloat(f64, t) catch null;
        if (x == null or !std.math.isFinite(x.?)) {
            which.* = i;
            return null;
        }
        o.* = .{ .name = s.name, .value = x.? };
        try vars.append(a, .{ .name = s.name, .value = x.? });
    }
    return out;
}

pub const Document = struct {
    /// 编辑器用的 JSON Schema（docs/mech.schema.json 的相对路径），建模不看
    @"$schema": []const u8 = "",
    units: enum { mm, m } = .mm,
    /// 参数表（按顺序算）：文档里的数字写成 "=表达式" 就引用它们
    parameters: []const Parameter = &.{},
    sketches: []const SketchDoc = &.{},
    bodies: []const Body = &.{},
    /// 装配和运动算例（assembly.zig）
    assembly: ?assembly.Assembly = null,
    /// 网格化的弦高（文档单位）
    tessellation: f64 = 0.05,

    pub const description = "机械文档";
    pub const docs = .{ .@"$schema" = "这个文件的 JSON Schema（编辑器里补全、悬停看说明、写错标红），如 \"../../mech.schema.json\"", .parameters = "参数表：文档里任何数字都能写成 \"=表达式\" 引用它们（四则、^、括号、sin / cos 按度、sqrt、min / max……）", .units = "长度单位", .sketches = "草图（按名字被拉伸 / 旋转引用）", .bodies = "零件（体）", .assembly = "装配：零件的放置、关节、驱动和运动算例", .tessellation = "网格化的弦高（文档单位）" };
};

/// 机械文档的 JSON Schema（从类型生成，数字的位置也能写 "=表达式"）：`zig build gen-schemas` 写到 docs/mech.schema.json
pub fn writeSchema(w: *std.Io.Writer) !void {
    try core.typed.writeSchema(Document, w, .{ .title = "zig-world 机械文档（.mech）", .number_expressions = true });
}

/// 解析文档（结果引用 arena 和 text）；出错时 diag 里有行列号和说明
pub fn parse(arena: Allocator, text: []const u8, diag: *core.jsonc.Diagnostic) !Document {
    const v = try core.jsonc.parse(arena, text, diag);
    return core.typed.decode(Document, arena, text, try substitute(arena, text, v, diag), diag);
}

const Value = core.jsonc.Value;

/// 参数和表达式（在按类型解码之前、在语法树上做，字段类型不用变）：按顺序算 parameters，
/// 再把整棵树里 "=" 开头的字符串换成算出来的数。算错时 diag 指到那个字符串。
/// 自己定的：用 "=" 开头标表达式（同电子表格），别的字符串（名字、草图名）照旧
pub fn substitute(arena: Allocator, text: []const u8, root: Value, diag: *core.jsonc.Diagnostic) !Value {
    var vars: std.ArrayList(core.expr.Var) = .empty;
    if (root.get("parameters")) |ps| if (ps.data == .array) for (ps.data.array) |p| {
        const name = p.get("name") orelse continue;
        if (name.data != .string) continue;
        const val = p.get("value") orelse continue;
        const x: f64 = switch (val.data) {
            .number => |s| std.fmt.parseFloat(f64, s) catch 0,
            .string => |s| try evalAt(text, val.at, if (s.len > 0 and s[0] == '=') s[1..] else s, vars.items, diag),
            else => continue,
        };
        try vars.append(arena, .{ .name = name.data.string, .value = x });
    };
    return replaceExpressions(arena, text, root, vars.items, diag);
}

fn replaceExpressions(arena: Allocator, text: []const u8, v: Value, vars: []const core.expr.Var, diag: *core.jsonc.Diagnostic) !Value {
    switch (v.data) {
        .string => |s| if (s.len > 0 and s[0] == '=') {
            const x = try evalAt(text, v.at, s[1..], vars, diag);
            return .{ .at = v.at, .data = .{ .number = try arena.print("{d}", .{x}) } };
        },
        .array => |items| {
            const out = try arena.alloc(Value, items.len);
            for (items, out) |x, *y| y.* = try replaceExpressions(arena, text, x, vars, diag);
            return .{ .at = v.at, .data = .{ .array = out } };
        },
        .object => |members| {
            const out = try arena.alloc(core.jsonc.Member, members.len);
            for (members, out) |x, *y| y.* = .{ .key = x.key, .key_at = x.key_at, .value = try replaceExpressions(arena, text, x.value, vars, diag) };
            return .{ .at = v.at, .data = .{ .object = out } };
        },
        else => {},
    }
    return v;
}

/// 算一个表达式；出错时 diag 指到字符串里出错的地方（字符串从引号后、"=" 后算起）
fn evalAt(text: []const u8, at: u32, src: []const u8, vars: []const core.expr.Var, diag: *core.jsonc.Diagnostic) !f64 {
    var f: core.expr.Failure = .{};
    const x = core.expr.eval(src, vars, &f) catch {
        const prefix: usize = if (at < text.len and text[at] == '"' and at + 1 < text.len and text[at + 1] == '=') 2 else 1;
        diag.set(text, at + prefix + f.at, "表达式「{s}」：{s}", .{ src, f.message });
        return error.SyntaxError;
    };
    if (!std.math.isFinite(x)) {
        diag.set(text, at, "表达式「{s}」的结果不是有限的数（除以 0？）", .{src});
        return error.SyntaxError;
    }
    return x;
}

/// 一个体建好、网格化之后的样子
pub const BuiltBody = struct {
    name: []const u8,
    color: [3]f32,
    solid: topo.Solid,
    /// 实体的面（按壳的顺序，三角形的子编号就是这里的下标）
    faces: topo.Shell = .empty,
    positions: std.ArrayList([3]f32) = .empty,
    normals: std.ArrayList([3]f32) = .empty,
    triangles: std.ArrayList([3]u32) = .empty,
    tags: std.ArrayList(u32) = .empty,
    /// 边线（两两一段）
    edges: std.ArrayList([3]f32) = .empty,
    /// 棱：两侧面不光滑相接的边（画出来的那些；圆柱的接缝、分成两片的孔壁中间的边不在里面）。配合推断只用它们
    sharp: std.ArrayList(topo.EdgeId) = .empty,
    bounds: [2][3]f64 = .{ @splat(std.math.inf(f64)), @splat(-std.math.inf(f64)) },

    fn deinit(b: *BuiltBody, gpa: Allocator) void {
        b.solid.deinit(gpa);
        b.faces.deinit(gpa);
        b.positions.deinit(gpa);
        b.normals.deinit(gpa);
        b.triangles.deinit(gpa);
        b.tags.deinit(gpa);
        b.edges.deinit(gpa);
        b.sharp.deinit(gpa);
    }

    /// e 是不是棱（见 sharp）
    pub fn isSharp(b: *const BuiltBody, e: topo.EdgeId) bool {
        for (b.sharp.items) |x| if (x.eql(e)) return true;
        return false;
    }
};

/// 建好的整个文档：一个 cad.Model 和每个体
pub const Built = struct {
    model: Model,
    sketches: std.ArrayList(BuiltSketch) = .empty,
    bodies: std.ArrayList(BuiltBody) = .empty,
    /// 运动算例的结果（文档有 assembly 时）
    study: ?assembly.Result = null,

    pub fn deinit(b: *Built) void {
        const gpa = b.model.gpa;
        if (b.study) |*s| s.deinit();
        for (b.bodies.items) |*x| x.deinit(gpa);
        b.bodies.deinit(gpa);
        for (b.sketches.items) |*x| x.deinit(gpa);
        b.sketches.deinit(gpa);
        b.model.deinit();
    }

    /// 所有体的包围盒
    pub fn bounds(b: *const Built) [2][3]f64 {
        var r: [2][3]f64 = .{ @splat(std.math.inf(f64)), @splat(-std.math.inf(f64)) };
        for (b.bodies.items) |x| for (0..3) |k| {
            r[0][k] = @min(r[0][k], x.bounds[0][k]);
            r[1][k] = @max(r[1][k], x.bounds[1][k]);
        };
        return r;
    }
};

/// 默认的钢灰（sRGB）
const default_color: [3]f32 = .{ 0.62, 0.66, 0.72 };

/// 建模失败时停在哪：哪个体、哪一步（只报错误名时不知道是九个体里的哪个、哪次布尔：M7 做机甲时碰到）
pub const Failure = struct {
    body: []const u8 = "",
    /// 基本形状 / 减去 / 并上 / 倒圆角 / 网格化
    step: enum { shape, shell, subtract, unite, fillet, chamfer, hollow, mesh, assembly } = .shape,
    /// 减去 / 并上 / 倒圆角的第几个（从 1 数）和它的种类
    index: usize = 0,
    kind: []const u8 = "",

    /// 给人看的说明
    pub fn describe(f: Failure, a: Allocator, err: anyerror) []const u8 {
        return switch (f.step) {
            .shape => a.print("体「{s}」的基本形状（{s}）建不出来：{t}", .{ f.body, f.kind, err }),
            .shell => a.print("体「{s}」抽壳失败（{s}）：{t}", .{ f.body, f.kind, err }),
            .subtract => a.print("体「{s}」减去第 {d} 个形状（{s}）时布尔失败：{t}", .{ f.body, f.index, f.kind, err }),
            .unite => a.print("体「{s}」并上第 {d} 个形状（{s}）时布尔失败：{t}", .{ f.body, f.index, f.kind, err }),
            .fillet => a.print("体「{s}」的第 {d} 个倒圆角失败：{t}", .{ f.body, f.index, err }),
            .chamfer => a.print("体「{s}」的第 {d} 个倒角失败：{t}", .{ f.body, f.index, err }),
            .hollow => a.print("体「{s}」掏空失败（{s}）：{t}", .{ f.body, f.kind, err }),
            .mesh => a.print("体「{s}」网格化失败：{t}", .{ f.body, err }),
            .assembly => a.print("装配的算例出错：{t}", .{err}),
        } catch "建模失败";
    }
};

/// 建模、布尔、网格化
pub fn build(gpa: Allocator, doc: *const Document) !Built {
    var f: Failure = .{};
    return buildReporting(gpa, doc, &f);
}

/// 同 build，失败时把停在哪写进 fail
pub fn buildReporting(gpa: Allocator, doc: *const Document, fail: *Failure) !Built {
    var out: Built = .{ .model = Model.init(gpa) };
    errdefer out.deinit();
    const m = &out.model;
    for (doc.sketches) |*sd| {
        var s = try buildSketch(gpa, sd);
        errdefer s.deinit(gpa);
        try out.sketches.append(gpa, s);
    }
    for (doc.bodies) |body| {
        fail.* = .{ .body = body.name, .kind = body.shape.kindName() };
        var solid = try body.shape.make(m, out.sketches.items, doc.tessellation);
        errdefer solid.deinit(gpa);
        try cad.model.naming.nameFaces(m, &solid, "shape", .feature);
        if (body.shell) |sh| {
            fail.* = .{ .body = body.name, .step = .shell, .kind = body.shape.kindName() };
            var cav = try body.shape.cavity(m, out.sketches.items, sh);
            defer cav.deinit(gpa);
            try cad.model.naming.nameFaces(m, &cav, "shell", .feature);
            try combine(m, &solid, &cav, .subtract, doc.tessellation);
        }
        // 先并后减（自己定的：孔、槽要能切穿加上去的凸台和贴板，原来先减时机甲头上的观察缝切不到头）
        try applyTools(m, &solid, body, .unite, out.sketches.items, doc.tessellation, fail);
        try applyTools(m, &solid, body, .subtract, out.sketches.items, doc.tessellation, fail);
        var name_buf: [32]u8 = undefined;
        for (body.fillets, 1..) |fd, i| {
            fail.* = .{ .body = body.name, .step = .fillet, .index = i, .kind = "倒圆角" };
            const edge = findEdge(m, &solid, fd.edge, fd.near) orelse return error.EdgeNotFound;
            // 倒圆角面逼近滚球面的容差取网格弦高的一半
            const next = try cad.ops.filletEdge(m, &solid, edge, fd.radius, doc.tessellation / 2);
            solid.deinit(gpa);
            solid = next;
            try cad.model.naming.nameFaces(m, &solid, std.fmt.bufPrint(&name_buf, "fillet.{d}", .{i - 1}) catch unreachable, .new_faces);
        }
        for (body.chamfers, 1..) |cd, i| {
            fail.* = .{ .body = body.name, .step = .chamfer, .index = i, .kind = "倒角" };
            const edge = findEdge(m, &solid, cd.edge, cd.near) orelse return error.EdgeNotFound;
            const next = try cad.ops.fillet.chamferEdge(m, &solid, edge, cd.distance);
            solid.deinit(gpa);
            solid = next;
            try cad.model.naming.nameFaces(m, &solid, std.fmt.bufPrint(&name_buf, "chamfer.{d}", .{i - 1}) catch unreachable, .new_faces);
        }
        if (body.hollow) |h| {
            fail.* = .{ .body = body.name, .step = .hollow, .kind = if (h.open.len > 0) "开口的面是只有一个环的平面，壁厚比特征小" else "壁厚比特征小" };
            var open: std.ArrayList(topo.Face) = .empty;
            defer open.deinit(gpa);
            for (h.open) |name| {
                const f = faceNamed(m, &solid, name) orelse {
                    fail.kind = name;
                    return error.FaceNotFound;
                };
                try open.append(gpa, f);
            }
            const next = try cad.ops.hollow.hollow(m, &solid, h.thickness, open.items);
            solid.deinit(gpa);
            solid = next;
        }
        try out.bodies.append(gpa, .{ .name = body.name, .color = body.color orelse default_color, .solid = solid });
        fail.step = .mesh;
        try tessellate(m, &out.bodies.items[out.bodies.items.len - 1], doc.tessellation);
    }
    if (doc.assembly) |*asm_doc| {
        fail.* = .{ .step = .assembly };
        const n = out.bodies.items.len;
        const names = try gpa.alloc([]const u8, n);
        defer gpa.free(names);
        const meshes = try gpa.alloc(assembly.Mesh, n);
        defer gpa.free(meshes);
        for (out.bodies.items, names, meshes) |*b, *nm, *ms| {
            nm.* = b.name;
            ms.* = .{ .positions = b.positions.items, .triangles = b.triangles.items };
        }
        out.study = try assembly.run(gpa, asm_doc, names, meshes);
    }
    return out;
}

fn tessellate(m: *Model, b: *BuiltBody, tol: f64) !void {
    const gpa = m.gpa;
    for (b.solid.shells.items) |sh| try b.faces.appendSlice(gpa, sh.items);
    var cache: cad.mesh.tessellate.EdgeCache = .{ .m = m, .tol = tol };
    defer cache.deinit();
    var sm = try cad.mesh.tessellate.tessellateShellWith(m, b.faces.items, .exact, &cache);
    defer sm.deinit(gpa);
    for (sm.faces.items, 0..) |fm_opt, fi| {
        const fm = fm_opt orelse continue;
        const base: u32 = @intCast(b.positions.items.len);
        for (fm.positions.items, fm.normals.items) |p, n| {
            try b.positions.append(gpa, .{ @floatCast(p[0]), @floatCast(p[1]), @floatCast(p[2]) });
            try b.normals.append(gpa, .{ @floatCast(n[0]), @floatCast(n[1]), @floatCast(n[2]) });
            for (0..3) |k| {
                b.bounds[0][k] = @min(b.bounds[0][k], p[k]);
                b.bounds[1][k] = @max(b.bounds[1][k], p[k]);
            }
        }
        for (fm.triangles.items) |t| {
            try b.triangles.append(gpa, .{ t[0] + base, t[1] + base, t[2] + base });
            try b.tags.append(gpa, @intCast(fi));
        }
    }
    // 边线：只画棱（两侧面不光滑相接的边，圆柱接缝这类不画），用网格化时的折线（和三角形严丝合缝）
    var sharp = try cad.mesh.tessellate.featureEdges(m, b.faces.items, &sm, &cache, std.math.degreesToRadians(1.0));
    defer sharp.deinit(gpa);
    for (sharp.items) |e| {
        try b.sharp.append(gpa, e.id);
        const poly = try cache.polyline(e);
        for (0..poly.len -| 1) |k| {
            const a = poly[k];
            const c = poly[k + 1];
            try b.edges.append(gpa, .{ @floatCast(a[0]), @floatCast(a[1]), @floatCast(a[2]) });
            try b.edges.append(gpa, .{ @floatCast(c[0]), @floatCast(c[1]), @floatCast(c[2]) });
        }
    }
}

/// 建好的文档写成 STEP（一个零件、每个体一个实体，在建模坐标里；装配的放置不写）；结果用 gpa 分配
pub fn writeStep(gpa: Allocator, built: *const Built, name: []const u8) ![]u8 {
    const bodies = try gpa.alloc(cad.step.Body, built.bodies.items.len);
    defer gpa.free(bodies);
    for (built.bodies.items, bodies) |*b, *o| o.* = .{ .name = b.name, .solid = &b.solid };
    return cad.step.write(gpa, &built.model, bodies, .{ .name = name });
}

/// 面的曲面种类（状态栏、agent 看选中了什么）
pub fn surfaceKind(built: *const Built, body: usize, face: usize) []const u8 {
    const f = built.bodies.items[body].faces.items[face];
    return switch (built.model.surface(f).*) {
        .plane => "平面",
        .bspline => "B 样条曲面",
        .nurbs => "NURBS 曲面",
        .revolved => "旋转面",
        .fillet => "倒圆角面",
    };
}

const testing = std.testing;

test "机械文档：示例 slider_crank（曲柄滑块的装配和运动算例）建得出来，滑块在导轨上来回、行程 = 2 × 曲柄长" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/examples/mech/slider_crank.mech", arena.allocator(), .limited(1 << 20));
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(arena.allocator(), text, &diag);
    var built = try build(gpa, &doc);
    defer built.deinit();
    const s = built.study.?;
    if (s.problem) |p| {
        std.log.warn("study: {s}", .{p});
        return error.TestUnexpectedResult;
    }
    try testing.expectEqual(@as(usize, 0), s.dof);
    try testing.expectEqual(@as(usize, 201), s.frames.len);
    // 滑块（第 3 个零件）的 x 在 400 - 100 = 300 和 400 + 100 = 500 之间来回（曲柄转一整圈：2 s × 180°/s）
    var lo: f64 = std.math.inf(f64);
    var hi: f64 = -std.math.inf(f64);
    for (s.frames) |f| {
        lo = @min(lo, f.positions[2][0]);
        hi = @max(hi, f.positions[2][0]);
        // 导轨固定不动
        try testing.expectApproxEqAbs(@as(f64, 0), f.positions[3][0], 1e-6);
    }
    try testing.expectApproxEqAbs(@as(f64, 200), hi - lo, 0.5);
    try testing.expectApproxEqAbs(@as(f64, 400), hi, 0.5);
}

test "机械文档：示例 biped（两足按步态走两个周期）每帧解得出，骨盆前进两个步幅，脚落地时贴着地面" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/examples/mech/biped.mech", arena.allocator(), .limited(1 << 20));
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(arena.allocator(), text, &diag);
    var built = try build(gpa, &doc);
    defer built.deinit();
    const s = built.study.?;
    if (s.problem) |p| {
        std.log.warn("study: {s}", .{p});
        return error.TestUnexpectedResult;
    }
    try testing.expectEqual(@as(usize, 241), s.frames.len);
    // 有目标之后完全确定（每条腿 6 个自由度对 6 个目标约束）
    try testing.expectEqual(@as(usize, 0), s.dof);
    const last = s.frames[s.frames.len - 1];
    // 两个周期、步幅 200、起步和收步各半步：两只脚各走了 300 mm、脚底中点并拢在 x = 340；收势后质心停在两脚中点的正上方
    const com = last.balance.?.com;
    // （规划假定骨盆和质心的水平偏差不变，腿的姿势变了偏差会差几毫米）
    try testing.expectApproxEqAbs(@as(f64, 340), com[0], 5);
    try testing.expectApproxEqAbs(@as(f64, 0), com[1], 5);
    // 最后两只脚都着地：脚的原点（踝）在 z = 60
    try testing.expectApproxEqAbs(@as(f64, 60), last.positions[3][2], 0.5);
    try testing.expectApproxEqAbs(@as(f64, 60), last.positions[6][2], 0.5);
    // 关节力矩报告：骨盆只靠两个髋托着、高度不变，两个髋给大腿的竖直力加起来 = -骨盆重（120×260×100 mm，密度 1.5e-5）
    const pelvis_weight = 120.0 * 260 * 100 * 1.5e-5 * 9.81;
    for (s.frames) |f| try testing.expectApproxEqRel(-pelvis_weight, f.loads[0].force[2] + f.loads[3].force[2], 1e-3);
    // 膝的电机力矩：单脚支撑时上半身的重量压在弯着的膝上（量到峰值约 99 N·m）
    try testing.expect(s.peaks[1].axial > 10 and s.peaks[1].axial < 1000);
    // 平衡：每帧都有支撑多边形；骨盆按 ZMP 规划后整段 ZMP 都在支撑多边形里（手写横摆时最小裕度 -99 mm）
    for (s.frames) |f| try testing.expect(f.balance.?.support.len >= 3);
    try testing.expect(s.min_margin.?.margin > 0);
}

test "机械文档：biped 换成动力学算例——关节伺服跟踪运动学解出的步态，骨盆自由、只靠脚着地：不倒、往前走" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/examples/mech/biped.mech", a, .limited(1 << 20));
    // 默认的伺服增益（5000 N·m/rad、100 N·m·s/rad）、前馈、踝策略（0.002 rad/mm、0.0005 rad·s/mm）。
    // 试过的：没有踝策略时第一步单脚支撑就翻（ZMP 裕度只有十几毫米，支撑脚翻到边上、滑动）；伺服更硬（15000）反而第一步就倒
    // （两脚着地时硬伺服隔着地面互相顶，脚滑）；踝增益加大到 0.005 会过冲
    const dynamic = try std.mem.replaceOwned(u8, a, text, "\"mode\": \"kinematic\"", "\"mode\": \"dynamic\"");
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(a, dynamic, &diag);
    try testing.expect(doc.assembly.?.study.mode == .dynamic);
    var built = try build(gpa, &doc);
    defer built.deinit();
    const s = built.study.?;
    // 骨盆一直在 700 mm 以上（站着是 760）
    for (s.frames) |f| try testing.expect(f.positions[0][2] > 700);
    // 往前走了（计划的终点质心 x = 340，量到骨盆 361）；横向漂了（量到最多约 130 mm：还没有落脚点反馈）
    const last = s.frames[s.frames.len - 1];
    try testing.expect(last.positions[0][0] > 250 and last.positions[0][0] < 450);
    for (s.frames) |f| try testing.expect(@abs(f.positions[0][1]) < 200);
}

test "机械文档：示例 mecha_anvil（M7 机甲一号）建得出来、按步态边走边出拳，自由度 0、整段不翻倒" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/examples/mech/mecha_anvil.mech", arena.allocator(), .limited(1 << 20));
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(arena.allocator(), text, &diag);
    var fail: Failure = .{};
    var built = buildReporting(gpa, &doc, &fail) catch |err| {
        std.log.warn("{s}", .{fail.describe(arena.allocator(), err)});
        return err;
    };
    defer built.deinit();
    const s = built.study.?;
    if (s.problem) |p| {
        std.log.warn("study: {s}", .{p});
        return error.TestUnexpectedResult;
    }
    try testing.expectEqual(@as(usize, 0), s.dof);
    const mm = s.min_margin.?;
    if (mm.margin <= 0) std.log.warn("最小裕度 {d:.1} mm（t = {d:.2} s）", .{ mm.margin, mm.t });
    try testing.expect(mm.margin > 0);
    // 每帧的关节载荷都是有限数
    for (s.frames) |f| for (f.loads, 0..) |l, i| if (!std.math.isFinite(l.axial()) or !std.math.isFinite(l.forceMagnitude())) {
        std.log.warn("t = {d:.2} 关节 {d} 的载荷不是有限数", .{ f.t, i });
        return error.TestUnexpectedResult;
    };
    // 没有干涉（原来肩部上臂和躯干重叠、出拳时桩捣进上臂：干涉检查查出来后改了设计）
    try testing.expectEqual(@as(usize, 0), s.clashes.len);
}

test "机械文档：示例 mecha_falcon（M7 机甲二号）建得出来、边走边用液压缸展翼，自由度 0、整段不翻倒，液压缸出力" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/examples/mech/mecha_falcon.mech", arena.allocator(), .limited(1 << 20));
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(arena.allocator(), text, &diag);
    var fail: Failure = .{};
    var built = buildReporting(gpa, &doc, &fail) catch |err| {
        std.log.warn("{s}", .{fail.describe(arena.allocator(), err)});
        return err;
    };
    defer built.deinit();
    const s = built.study.?;
    if (s.problem) |p| {
        std.log.warn("study: {s}", .{p});
        return error.TestUnexpectedResult;
    }
    try testing.expectEqual(@as(usize, 0), s.dof);
    const mm = s.min_margin.?;
    if (mm.margin <= 0) std.log.warn("最小裕度 {d:.1} mm（t = {d:.2} s）", .{ mm.margin, mm.t });
    try testing.expect(mm.margin > 0);
    // 没有干涉（原来两根缸在背后交叉、收拢的翼压着缸、展翼时扫到往后摆的左臂）
    try testing.expectEqual(@as(usize, 0), s.clashes.len);
    // 展翼到最大（t = 2.5 s）时左翼外展：翼尖（翼坐标 (0, 0, -1300)）往外（+y）走了很多
    const f = s.frameAt(2.5).?;
    const wing = 8; // 第 9 个零件是左翼
    const tip = @as(@Vector(3, f64), f.positions[wing]) + @import("physics").multibody.pose.rotate(f.rotations[wing], .{ 0, 0, -1300 });
    try testing.expect(tip[1] > 250 + 900);
    // 液压缸要出力（驱动行的逆动力学）
    try testing.expect(s.peaks.len > 0 and @abs(f.efforts[0]) > 1);
}

/// 读示例、建模、跑算例（测试用）；算例有问题时报出来
fn buildExample(gpa: std.mem.Allocator, a: std.mem.Allocator, name: []const u8) !Built {
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, try a.print("docs/examples/mech/{s}.mech", .{name}), a, .limited(1 << 20));
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(a, text, &diag);
    var built = try build(gpa, &doc);
    errdefer built.deinit();
    if (built.study) |s| if (s.problem) |p| {
        std.log.warn("{s}: {s}", .{ name, p });
        return error.TestUnexpectedResult;
    };
    return built;
}

/// 零件绕 z 转过的角（度，在 (-180, 180]）
fn zTurn(q: @import("physics").multibody.pose.Quat) f64 {
    return std.math.radiansToDegrees(2 * std.math.atan2(q[3], q[0]));
}

test "机械文档：示例 four_bar（曲柄摇杆）装配后自由度 1、驱动后 0，曲柄转整圈时连杆两端的孔距始终 180、摇杆来回摆" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var built = try buildExample(gpa, arena.allocator(), "four_bar");
    defer built.deinit();
    const s = built.study.?;
    try testing.expectEqual(@as(usize, 1), s.mobility);
    try testing.expectEqual(@as(usize, 0), s.dof);
    const pose = @import("physics").multibody.pose;
    var lo: f64 = 180;
    var hi: f64 = -180;
    for (s.frames) |f| {
        const crank_tip = @as(@Vector(3, f64), f.positions[1]) + pose.rotate(f.rotations[1], .{ 60, 0, 0 });
        const rocker_tip = @as(@Vector(3, f64), f.positions[3]) + pose.rotate(f.rotations[3], .{ 150, 0, 0 });
        try testing.expectApproxEqAbs(@as(f64, 180), pose.len(rocker_tip - crank_tip), 1e-3);
        const r = zTurn(f.rotations[3]);
        lo = @min(lo, r);
        hi = @max(hi, r);
    }
    // 摇杆摆动的范围：极限位置在曲柄和连杆共线时，摆角一两十度到六七十度，不会转整圈
    try testing.expect(hi - lo > 20 and hi - lo < 120);
    try testing.expectEqual(@as(usize, 0), s.clashes.len);
}

test "机械文档：示例 planetary（行星齿轮，内齿圈固定）行星架 = 太阳轮 × 30/96，行星轮相对行星架 × -30/18，齿不干涉" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var built = try buildExample(gpa, arena.allocator(), "planetary");
    defer built.deinit();
    const s = built.study.?;
    try testing.expectEqual(@as(usize, 0), s.dof);
    // 1 s：太阳轮 90°、行星架 28.125°、行星轮 1 转过 28.125 + (90 - 28.125) × (-30/18) = -75°（加上放置的 10°）；齿圈不动
    const f = s.frameAt(1).?;
    try testing.expectApproxEqAbs(@as(f64, 90), zTurn(f.rotations[0]), 0.01);
    try testing.expectApproxEqAbs(@as(f64, 2.7272727), zTurn(f.rotations[1]), 0.01);
    try testing.expectApproxEqAbs(@as(f64, 28.125), zTurn(f.rotations[2]), 0.01);
    try testing.expectApproxEqAbs(@as(f64, -65), zTurn(f.rotations[3]), 0.01);
    // 齿对上了：整段里太阳轮、行星轮、齿圈之间没有干涉（行星轮和行星架用关节连着不查）
    for (s.clashes) |c| std.log.warn("clash {d} {d} t={d} v={?d}", .{ c.a, c.b, c.t, c.volume });
    try testing.expectEqual(@as(usize, 0), s.clashes.len);
}

test "机械文档：抽壳——长方体开顶、圆柱开底、球封闭空心、带孔的拉伸草图开顶（再并上凸台），体积对；太厚报错" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\{ "tessellation": 0.05,
        \\  "sketches": [ { "name": "板", "points": [[0, 0], [60, 0], [60, 40], [0, 40], [20, 20]],
        \\                  "lines": [[0, 1], [1, 2], [2, 3], [3, 0]], "circles": [ { "center": 4, "radius": 8 } ] } ],
        \\  "bodies": [
        \\    { "name": "盒", "shape": { "box": { "min": [0, 0, 0], "max": [100, 60, 40] } }, "shell": { "thickness": 3 } },
        \\    { "name": "杯", "shape": { "cylinder": { "center": [0, 0, 0], "radius": 20, "height": 30 } }, "shell": { "open": "bottom" } },
        \\    { "name": "球壳", "shape": { "sphere": { "radius": 10 } }, "shell": { "thickness": 1, "open": "none" } },
        \\    { "name": "壳", "shape": { "extrude": { "sketch": "板", "distance": 20 } }, "shell": { "thickness": 2 },
        \\      "unite": [ { "box": { "min": [45, 5, 0], "max": [55, 15, 10] } } ] } ] }
    ;
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(a, text, &diag);
    var fail: Failure = .{};
    var built = buildReporting(gpa, &doc, &fail) catch |err| {
        std.log.warn("{s}", .{fail.describe(a, err)});
        return err;
    };
    defer built.deinit();
    const pi = std.math.pi;
    // 壳：外形 (60×40 - 圆 r 8) × 20 减去腔 (56×36 - 圆 r 10) × 18（底厚 2、顶开口），再并上腔里的凸台 10×10×(10 - 2)
    const want = [_]f64{
        100 * 60 * 40 - 94 * 54 * 37,
        pi * (20 * 20 * 30 - 18 * 18 * 28),
        4.0 / 3.0 * pi * (1000 - 729),
        (2400 - 64 * pi) * 20 - (56 * 36 - 100 * pi) * 18 + 10 * 10 * 8,
    };
    // 球壳放宽：内球的网格是内接多面体、体积偏小，壳就偏大（弦高 0.05、半径 9 时 0.4%）
    for (built.bodies.items, want, [_]f64{ 3e-3, 3e-3, 1e-2, 3e-3 }) |*b, w, rel| {
        const v = (try cad.mesh.tessellate.solidVolume(&built.model, &b.solid, 0.05)) orelse return error.TestUnexpectedResult;
        try testing.expectApproxEqRel(w, v, rel);
    }
    // 太厚：腔没了
    const thick = try parse(a, "{ \"bodies\": [ { \"shape\": { \"box\": { \"min\": [0, 0, 0], \"max\": [10, 10, 10] } }, \"shell\": { \"thickness\": 6 } } ] }", &diag);
    try testing.expectError(error.ShellTooThick, build(gpa, &thick));
}

test "机械文档：示例 gear_pair（两个渐开线齿轮啮合）建得出来，大齿轮按 -20/31 反向转" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/examples/mech/gear_pair.mech", arena.allocator(), .limited(1 << 20));
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(arena.allocator(), text, &diag);
    var built = try build(gpa, &doc);
    defer built.deinit();
    try testing.expectEqual(@as(usize, 2), built.bodies.items.len);
    const s = built.study.?;
    if (s.problem) |p| {
        std.log.warn("study: {s}", .{p});
        return error.TestUnexpectedResult;
    }
    try testing.expectEqual(@as(usize, 0), s.dof);
    // 4 s：小齿轮转 360°，大齿轮转 -360 × 20 / 31 = -232.26°（绕 z，四元数 (cos θ/2, 0, 0, sin θ/2)）
    const q = s.frames[s.frames.len - 1].rotations[1];
    const turned = std.math.radiansToDegrees(2 * std.math.atan2(q[3], q[0]));
    try testing.expectApproxEqAbs(-232.258 + 360.0, @mod(turned, 360.0), 0.01);
}

test "机械文档：示例 base_plate（底座五个孔 + 轴承座）建得出来，拓扑和网格封闭、体积对" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/examples/mech/base_plate.mech", arena.allocator(), .limited(1 << 20));
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(arena.allocator(), text, &diag);
    const t0 = std.Io.Clock.awake.now(testing.io);
    var built = try build(gpa, &doc);
    defer built.deinit();
    std.log.info("base_plate built in {d} ms", .{@divTrunc(t0.untilNow(testing.io, .awake).nanoseconds, 1_000_000)});
    try testing.expectEqual(@as(usize, 2), built.bodies.items.len);
    // 轴承座的棱：上下各两个圆（内外）；圆柱的接缝不算，所以所有边线点的 z 只有 15 和 45
    for (built.bodies.items[1].edges.items) |p| try testing.expect(@abs(p[2] - 15) < 1e-6 or @abs(p[2] - 45) < 1e-6);
    const pi = std.math.pi;
    const plate = 120.0 * 80 * 15 - pi * (4 * 25 + 144) * 15;
    for (built.bodies.items) |b| try cad.topo.shell.checkSolid(&built.model, &.{b.solid.shells.items[0].items});
    const v = (try cad.mesh.tessellate.solidVolume(&built.model, &built.bodies.items[0].solid, doc.tessellation)) orelse return error.PlateMeshNotClosed;
    try testing.expectApproxEqRel(plate, v, 2e-3);
    // 轴承座：外径 25、内径 16、高 30 的管（网格的多边形比圆小：弦高 0.2 时外圆少的比内孔多，约 0.6%）
    const seat = pi * (25 * 25 - 16 * 16) * 30;
    const v2 = (try cad.mesh.tessellate.solidVolume(&built.model, &built.bodies.items[1].solid, doc.tessellation)) orelse return error.SeatMeshNotClosed;
    try testing.expectApproxEqRel(seat, v2, 1e-2);
}

test "机械文档：示例 bracket（L 截面拉伸打孔、V 槽皮带轮旋转）——两个草图都全约束，两个体拓扑和网格都封闭" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/examples/mech/bracket.mech", arena.allocator(), .limited(1 << 20));
    var diag: core.jsonc.Diagnostic = .{};
    const doc = parse(arena.allocator(), text, &diag) catch |e| {
        std.debug.print("bracket.mech: {s}\n", .{diag.message()});
        return e;
    };
    var built = try build(gpa, &doc);
    defer built.deinit();
    for (built.sketches.items) |sk| {
        try testing.expect(sk.converged);
        try testing.expectEqual(@as(usize, 0), sk.dof);
        try testing.expectEqual(@as(usize, 0), sk.conflicts);
    }
    for (built.bodies.items) |b| {
        try cad.topo.shell.checkSolid(&built.model, &.{b.solid.shells.items[0].items});
        _ = (try cad.mesh.tessellate.solidVolume(&built.model, &b.solid, doc.tessellation)) orelse return error.MeshNotClosed;
    }
    // L 截面面积 60×8 + 8×42 = 816，拉伸 40，减三个孔
    const pi = std.math.pi;
    const v = (try cad.mesh.tessellate.solidVolume(&built.model, &built.bodies.items[0].solid, doc.tessellation)).?;
    try testing.expectApproxEqRel(816 * 40 - pi * 3.5 * 3.5 * 8 * 2 - pi * 36 * 8, v, 5e-3);
}

test "机械文档：草图（坐标随手写、靠约束定形）拉伸成体，带孔；草图全约束、体积对" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text =
        \\{
        \\  "sketches": [{
        \\    "name": "板",
        \\    "points": [[0, 0], [38, 2], [41, 27], [-1, 31], [21, 14]],
        \\    "lines": [[0, 1], [1, 2], [2, 3], [3, 0]],
        \\    "circles": [{ "center": 4, "radius": 4 }],
        \\    "constraints": [
        \\      { "fixed": { "p": 0, "at": [0, 0] } },
        \\      { "horizontal": 0 }, { "vertical": 1 }, { "horizontal": 2 }, { "vertical": 3 },
        \\      { "length": { "l": 0, "value": 40 } }, { "length": { "l": 1, "value": 30 } },
        \\      { "fixed": { "p": 4, "at": [20, 15] } }, { "radius": { "r": { "circle": 0 }, "value": 5 } }
        \\    ]
        \\  }],
        \\  "bodies": [{ "name": "板", "shape": { "extrude": { "sketch": "板", "distance": 6 } } }],
        \\  "tessellation": 0.05
        \\}
    ;
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(arena.allocator(), text, &diag);
    var built = try build(gpa, &doc);
    defer built.deinit();
    const sk = built.sketches.items[0];
    try testing.expect(sk.converged);
    try testing.expectEqual(@as(usize, 0), sk.dof);
    try testing.expect(sk.lines[@intFromEnum(cad.sketch.Status.full)].items.len > 0);
    const v = (try cad.mesh.tessellate.solidVolume(&built.model, &built.bodies.items[0].solid, 0.05)) orelse return error.TestUnexpectedResult;
    try testing.expectApproxEqRel((40 * 30 - std.math.pi * 25) * 6, v, 2e-3);
}

test "机械文档：倒圆角——长方体打孔后四条竖棱都倒 r = 5，体积对、面里有倒圆角面" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text =
        \\{ "tessellation": 0.2, "bodies": [ { "name": "块", "shape": { "box": { "min": [-20, -10, 0], "max": [20, 10, 10] } },
        \\  "subtract": [ { "cylinder": { "center": [0, 0, -5], "radius": 3, "height": 20 } } ],
        \\  "fillets": [ { "near": [-20, -10, 5], "radius": 5 }, { "near": [20, -10, 5], "radius": 5 },
        \\               { "near": [20, 10, 5], "radius": 5 }, { "near": [-20, 10, 5], "radius": 5 } ] } ] }
    ;
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(arena.allocator(), text, &diag);
    var fail: Failure = .{};
    var built = buildReporting(gpa, &doc, &fail) catch |err| {
        std.log.warn("{s}", .{fail.describe(arena.allocator(), err)});
        return err;
    };
    defer built.deinit();
    const b = &built.bodies.items[0];
    const vol = (try cad.mesh.tessellate.solidVolume(&built.model, &b.solid, 0.01)).?;
    const expected = 40.0 * 20 * 10 - std.math.pi * 9 * 10 - 4 * (1 - std.math.pi / 4.0) * 25 * 10;
    try testing.expectApproxEqRel(expected, vol, 3e-3);
    var fillets: usize = 0;
    for (b.faces.items, 0..) |_, fi| {
        if (std.mem.eql(u8, surfaceKind(&built, 0, fi), "倒圆角面")) fillets += 1;
    }
    try testing.expectEqual(@as(usize, 4), fillets);
}

test "机械文档：拓扑命名——倒圆角按两侧面的名字选棱，改了长方体的宽度还在同一条棱上（按点选的跑到别的棱上）；孔的面叫 subtract.0.*" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // 圆角那条竖棱在 x = w、y = 20：倒完以后「fillet.0」面的 x 最大是 w
    const Case = struct { w: f64, by_name: bool };
    for ([_]Case{ .{ .w = 40, .by_name = true }, .{ .w = 70, .by_name = true }, .{ .w = 70, .by_name = false } }) |cs| {
        const fillet = if (cs.by_name) "{ \"edge\": [\"shape.+x\", \"shape.+y\"], \"radius\": 3 }" else "{ \"near\": [40, 20, 5], \"radius\": 3 }";
        const text = try a.print(
            \\{{ "tessellation": 0.2, "parameters": [ {{ "name": "w", "value": {d} }} ],
            \\  "bodies": [ {{ "name": "块", "shape": {{ "box": {{ "min": [0, 0, 0], "max": ["=w", 20, 10] }} }},
            \\    "subtract": [ {{ "cylinder": {{ "center": [10, 10, -5], "radius": 3, "height": 20 }} }} ],
            \\    "fillets": [ {s} ] }} ] }}
        , .{ cs.w, fillet });
        var diag: core.jsonc.Diagnostic = .{};
        const doc = try parse(a, text, &diag);
        var built = try build(gpa, &doc);
        defer built.deinit();
        const b = &built.bodies.items[0];
        var max_x: f64 = -std.math.inf(f64);
        var max_y: f64 = -std.math.inf(f64);
        var z: [2]f64 = .{ std.math.inf(f64), -std.math.inf(f64) };
        var saw_hole = false;
        for (b.faces.items, 0..) |_, fi| {
            const name = faceName(&built, 0, fi);
            if (std.mem.startsWith(u8, name, "subtract.0.")) saw_hole = true;
            if (!std.mem.eql(u8, name, "fillet.0")) continue;
            for (b.triangles.items, b.tags.items) |t, tag| if (tag == fi) for (t) |vi| {
                max_x = @max(max_x, b.positions.items[vi][0]);
                max_y = @max(max_y, b.positions.items[vi][1]);
                z = .{ @min(z[0], b.positions.items[vi][2]), @max(z[1], b.positions.items[vi][2]) };
            };
        }
        try testing.expect(saw_hole);
        if (cs.by_name) {
            // 竖棱的圆角：贴着 x = w、y = 20，从底到顶
            try testing.expectApproxEqAbs(cs.w, max_x, 1e-3);
            try testing.expectApproxEqAbs(@as(f64, 20), max_y, 1e-3);
            try testing.expectApproxEqAbs(@as(f64, 10), z[1] - z[0], 1e-3);
        } else {
            // 宽度变了，点 (40, 20, 5) 落在 +y 面的中间：离它最近的是 +y 面和顶面 / 底面之间的水平棱（圆角只跨 3 mm 高），不是那条竖棱
            try testing.expect(z[1] - z[0] < 5);
        }
    }
}

test "机械文档：扫掠——圆截面沿「直线 + 圆弧 + 直线」和沿样条走，体积是截面积 × 路径长；尖角报 PathNotTangent" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    // 截面：半径 2 的圆，画在 yz 平面（法向 +x），圆心在原点 = 路径起点
    const profile =
        \\{ "name": "圆", "plane": { "x": [0, 1, 0], "normal": [1, 0, 0] }, "points": [[0, 0]], "circles": [{ "center": 0, "radius": 2 }] }
    ;
    const Case = struct { path: []const u8, length: ?f64 };
    const cases = [_]Case{
        // 沿 x 走 20、半径 10 的圆弧转 90°、再沿 y 走 20（路径从远的那头画起也行：从离截面近的一头扫）
        .{ .path = 
        \\{ "name": "路", "points": [[30, 30], [30, 10], [20, 10], [20, 0], [0, 0]], "lines": [[0, 1], [3, 4]], "arcs": [{ "center": 2, "start": 3, "end": 1 }] }
        , .length = 40 + 5 * std.math.pi },
        // 样条：长度按采样算
        .{ .path = 
        \\{ "name": "路", "points": [[0, 0], [10, 0], [20, 10], [30, 10]], "splines": [{ "points": [0, 1, 2, 3] }] }
        , .length = null },
        // 拐直角：不相切
        .{ .path = 
        \\{ "name": "路", "points": [[0, 0], [20, 0], [20, 20]], "lines": [[0, 1], [1, 2]] }
        , .length = 0 },
    };
    for (cases) |cs| {
        const text = try std.fmt.allocPrint(a,
            \\{{ "tessellation": 0.02, "sketches": [ {s}, {s} ],
            \\  "bodies": [ {{ "name": "管", "shape": {{ "sweep": {{ "profile": "圆", "path": "路" }} }} }} ] }}
        , .{ profile, cs.path });
        var diag: core.jsonc.Diagnostic = .{};
        const doc = try parse(a, text, &diag);
        if (cs.length == 0) {
            try testing.expectError(error.PathNotTangent, build(gpa, &doc));
            continue;
        }
        var built = try build(gpa, &doc);
        defer built.deinit();
        const len = cs.length orelse blk: {
            const sk = &built.sketches.items[1].sketch;
            var l: f64 = 0;
            var prev = sk.splinePoint(@enumFromInt(0), 0);
            for (1..4001) |k| {
                const p = sk.splinePoint(@enumFromInt(0), @as(f64, @floatFromInt(k)) / 4000);
                l += std.math.hypot(p[0] - prev[0], p[1] - prev[1]);
                prev = p;
            }
            break :blk l;
        };
        // 网格化的弦高误差让体积偏小（半径 2、容差 0.01 时约 0.4%），这里用细一点的容差
        const vol = (try cad.mesh.tessellate.solidVolume(&built.model, &built.bodies.items[0].solid, 0.004)).?;
        try testing.expectApproxEqRel(std.math.pi * 4 * len, vol, 2e-3);
    }
}

test "机械文档：示例 enclosure——四条竖棱 R6 的盒子掏空开顶面，体积对得上，内腔的面叫 hollow.*；开口面的名字写错报 FaceNotFound" {
    // 掏空见 cad.ops.hollow
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var built = try buildExample(gpa, a, "enclosure");
    defer built.deinit();
    const b = &built.bodies.items[0];
    const corner = 1 - std.math.pi / 4.0;
    const outer = 80.0 * 50 * 30 - 4 * corner * 36 * 30;
    const inner = 76.0 * 46 * 28 - 4 * corner * 16 * 28;
    const vol = (try cad.mesh.tessellate.solidVolume(&built.model, &b.solid, 0.01)) orelse return error.TestUnexpectedResult;
    try testing.expectApproxEqRel(outer - inner, vol, 3e-3);
    var saw_inner_bottom = false;
    for (b.faces.items, 0..) |_, fi| {
        if (std.mem.eql(u8, faceName(&built, 0, fi), "hollow.shape.-z")) saw_inner_bottom = true;
    }
    try testing.expect(saw_inner_bottom);
    // 开口面写错
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/examples/mech/enclosure.mech", a, .limited(1 << 20));
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(a, try std.mem.replaceOwned(u8, a, text, "\"open\": [\"shape.+z\"]", "\"open\": [\"shape.+w\"]"), &diag);
    try testing.expectError(error.FaceNotFound, build(gpa, &doc));
}

test "机械文档：视口里点棱（pickEdge）取到棱两侧面的名字，太远的不算" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text =
        \\{ "tessellation": 0.2, "bodies": [ { "shape": { "box": { "min": [0, 0, 0], "max": [40, 20, 10] } } } ] }
    ;
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(arena.allocator(), text, &diag);
    var built = try build(gpa, &doc);
    defer built.deinit();
    // 顶面上靠 +y 那条棱旁边 0.3 mm 的点
    const e = pickEdge(&built, 0, .{ 20, 19.7, 10 }, 1).?;
    const names = e.edge.?;
    const top = std.mem.eql(u8, names[0], "shape.+z") or std.mem.eql(u8, names[1], "shape.+z");
    const side = std.mem.eql(u8, names[0], "shape.+y") or std.mem.eql(u8, names[1], "shape.+y");
    try testing.expect(top and side);
    try testing.expect(e.near == null);
    // 顶面中间：离哪条棱都远
    try testing.expect(pickEdge(&built, 0, .{ 20, 10, 10 }, 1) == null);
}

test "机械文档：标准件（齿条、螺栓、螺母、轴承、缸筒 / 活塞杆、连杆）都建得出来，网格封闭、体积是正的，种类名对" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text =
        \\{ "tessellation": 0.2, "bodies": [
        \\  { "name": "齿条", "shape": { "rack": { "teeth": 8 } } },
        \\  { "name": "螺栓", "shape": { "bolt": { "diameter": 8, "length": 30 } } },
        \\  { "name": "螺母", "shape": { "nut": { "diameter": 8 } } },
        \\  { "name": "轴承", "shape": { "bearing": {} } },
        \\  { "name": "缸", "shape": { "hydraulic": { "extension": 30 } } },
        \\  { "name": "杆", "shape": { "hydraulic": { "extension": 30, "member": "rod" } } },
        \\  { "name": "连杆", "shape": { "link": {} } },
        \\  { "name": "弹簧", "shape": { "spring": { "turns": 3 } } } ] }
    ;
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(arena.allocator(), text, &diag);
    var fail: Failure = .{};
    var built = buildReporting(gpa, &doc, &fail) catch |err| {
        std.log.warn("{s}", .{fail.describe(arena.allocator(), err)});
        return err;
    };
    defer built.deinit();
    try testing.expectEqual(@as(usize, 8), built.bodies.items.len);
    for (built.bodies.items) |*b| {
        const v = (try cad.mesh.tessellate.solidVolume(&built.model, &b.solid, 0.2)) orelse return error.TestUnexpectedResult;
        try testing.expect(v > 0);
    }
    try testing.expectEqualStrings("活塞杆", doc.bodies[5].shape.kindName());
    try testing.expectEqualStrings("轴承", doc.bodies[3].shape.kindName());
}

test "机械文档：阵列和镜像——法兰一圈 6 个孔（圆周阵列）、一排 3 个凸台（直线阵列）、一侧的耳镜像到另一侧，体积对" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text =
        \\{ "tessellation": 0.1, "bodies": [
        \\  { "name": "法兰", "shape": { "cylinder": { "center": [0, 0, 0], "radius": 50, "height": 10 } },
        \\    "subtract": [ { "cylinder": { "center": [35, 0, -1], "radius": 5, "height": 12 } } ],
        \\    "patterns": [ { "kind": "circular", "count": 6 } ] },
        \\  { "name": "板", "shape": { "box": { "min": [0, 0, 0], "max": [100, 20, 5] } },
        \\    "unite": [ { "box": { "min": [10, 5, 4], "max": [20, 15, 15] } }, { "box": { "min": [-10, 5, 0], "max": [1, 15, 5] } } ],
        \\    "patterns": [ { "of": "unite", "tool": 0, "count": 3, "offset": [30, 0, 0] },
        \\                  { "of": "unite", "tool": 1, "kind": "mirror", "origin": [50, 0, 0], "axis": [1, 0, 0] } ] } ] }
    ;
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(arena.allocator(), text, &diag);
    var fail: Failure = .{};
    var built = buildReporting(gpa, &doc, &fail) catch |err| {
        std.log.warn("{s}", .{fail.describe(arena.allocator(), err)});
        return err;
    };
    defer built.deinit();
    const pi = std.math.pi;
    const v0 = (try cad.mesh.tessellate.solidVolume(&built.model, &built.bodies.items[0].solid, 0.02)).?;
    try testing.expectApproxEqRel(pi * 2500 * 10 - 6 * pi * 25 * 10, v0, 3e-3);
    // 板 100×20×5 + 3 个凸台（高出板 10：10×10×10，和板重叠 1）+ 左耳 10×10×5（和板重叠 1×10×5），
    // 耳对 x = 50 镜像到右边（x 99–110）
    const plate = 100.0 * 20 * 5;
    const boss = 10.0 * 10 * 10;
    const ear = 10.0 * 10 * 5;
    const v1 = (try cad.mesh.tessellate.solidVolume(&built.model, &built.bodies.items[1].solid, 0.02)).?;
    try testing.expectApproxEqRel(plate + 3 * boss + 2 * ear, v1, 1e-6);
}

test "机械文档：放样——z = 0 的 20×20 方和 z = 30 的 10×10 方之间，体积是方台公式" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text =
        \\{ "tessellation": 0.1,
        \\  "sketches": [
        \\    { "name": "底", "points": [[-10, -10], [10, -10], [10, 10], [-10, 10]], "lines": [[0, 1], [1, 2], [2, 3], [3, 0]] },
        \\    { "name": "顶", "plane": { "origin": [0, 0, 30] }, "points": [[-5, -5], [5, -5], [5, 5], [-5, 5]], "lines": [[0, 1], [1, 2], [2, 3], [3, 0]] } ],
        \\  "bodies": [ { "name": "臂", "shape": { "loft": { "from": "底", "to": "顶" } } } ] }
    ;
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(arena.allocator(), text, &diag);
    var fail: Failure = .{};
    var built = buildReporting(gpa, &doc, &fail) catch |err| {
        std.log.warn("{s}", .{fail.describe(arena.allocator(), err)});
        return err;
    };
    defer built.deinit();
    const v = (try cad.mesh.tessellate.solidVolume(&built.model, &built.bodies.items[0].solid, 0.05)).?;
    try testing.expectApproxEqRel(30.0 / 3.0 * (400 + 100 + 200), v, 1e-9);
    try testing.expectEqualStrings("放样", doc.bodies[0].shape.kindName());
}

test "机械文档：孔——厚 15 的板上按 M8 打沉头孔（孔 9、沉头 13 深 8），体积 = 板 - 沉头 - 通孔" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text =
        \\{ "tessellation": 0.05, "bodies": [ { "name": "板", "shape": { "box": { "min": [0, 0, 0], "max": [40, 40, 15] } },
        \\  "subtract": [ { "hole": { "center": [20, 20, 15], "screw": 8, "screw_head": true, "depth": 20 } } ] } ] }
    ;
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(arena.allocator(), text, &diag);
    var fail: Failure = .{};
    var built = buildReporting(gpa, &doc, &fail) catch |err| {
        std.log.warn("{s}", .{fail.describe(arena.allocator(), err)});
        return err;
    };
    defer built.deinit();
    const pi = std.math.pi;
    const v = (try cad.mesh.tessellate.solidVolume(&built.model, &built.bodies.items[0].solid, 0.01)).?;
    try testing.expectApproxEqRel(40 * 40 * 15 - pi * 6.5 * 6.5 * 8 - pi * 4.5 * 4.5 * 7, v, 2e-3);
}

test "机械文档：参数和表达式——改板宽，靠边的孔跟着走、阵列间距跟着变，体积都对；写错名字时报到行列" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const template =
        \\{{ "parameters": [ {{ "name": "w", "value": {d} }}, {{ "name": "边距", "value": 15 }}, {{ "name": "r", "value": "=边距 / 3" }} ],
        \\  "tessellation": 0.05, "bodies": [ {{ "name": "板", "shape": {{ "box": {{ "min": [0, 0, 0], "max": ["=w", 80, 15] }} }},
        \\  "subtract": [ {{ "cylinder": {{ "center": ["=边距", "=边距", -1], "radius": "=r", "height": 17 }} }} ],
        \\  "patterns": [ {{ "tool": 0, "count": 3, "offset": ["=(w - 2 * 边距) / 2", 0, 0] }} ] }} ] }}
    ;
    const pi = std.math.pi;
    for ([_]f64{ 120, 200 }) |w| {
        const text = try a.print(template, .{w});
        var diag: core.jsonc.Diagnostic = .{};
        const doc = parse(a, text, &diag) catch |err| {
            std.log.warn("{d}:{d} {s}", .{ diag.line, diag.column, diag.message() });
            return err;
        };
        try testing.expectApproxEqAbs(@as(f64, 5), doc.parameters[2].value, 1e-12);
        var built = try build(gpa, &doc);
        defer built.deinit();
        const v = (try cad.mesh.tessellate.solidVolume(&built.model, &built.bodies.items[0].solid, 0.01)).?;
        try testing.expectApproxEqRel(w * 80 * 15 - 3 * pi * 25 * 15, v, 2e-3);
        // 最右边的孔离右边也是 15：板的包围盒和孔的位置一起变
        try testing.expectApproxEqAbs(w, built.bodies.items[0].bounds[1][0], 1e-9);
    }
    var diag: core.jsonc.Diagnostic = .{};
    try testing.expectError(error.SyntaxError, parse(a, "{\n  \"bodies\": [ { \"shape\": { \"sphere\": { \"radius\": \"=h * 2\" } } } ] }", &diag));
    try testing.expectEqual(@as(u32, 2), diag.line);
    try testing.expect(std.mem.find(u8, diag.message(), "不认识的名字") != null);
}

test "机械文档：JSON Schema 和类型一致（docs/mech.schema.json 是最新生成的）" {
    const gpa = testing.allocator;
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try writeSchema(&out.writer);
    try out.writer.writeByte('\n');
    const committed = try std.Io.Dir.cwd().readFileAlloc(testing.io, "docs/mech.schema.json", gpa, .limited(16 << 20));
    defer gpa.free(committed);
    if (!std.mem.eql(u8, committed, out.written())) {
        // 新生成的落一份，和提交的比一比是哪里变了
        std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = ".zig-cache/mech.schema.json", .data = out.written() }) catch {};
        std.debug.print("docs/mech.schema.json 过期了：文档的类型改过，跑 zig build gen-schemas 重新生成\n", .{});
        return error.TestUnexpectedResult;
    }
}

test "机械文档：示例都能导出 STEP（每个体一个 MANIFOLD_SOLID_BREP）" {
    const gpa = testing.allocator;
    const io = testing.io;
    const cwd = std.Io.Dir.cwd();
    cwd.createDirPath(io, ".zig-cache/step") catch {};
    for ([_][]const u8{ "base_plate", "bracket", "gear_pair", "planetary", "four_bar", "mecha_anvil", "mecha_falcon", "pipe", "enclosure" }) |name| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const text = try cwd.readFileAlloc(io, try a.print("docs/examples/mech/{s}.mech", .{name}), a, .limited(1 << 20));
        var diag: core.jsonc.Diagnostic = .{};
        var doc = try parse(a, text, &diag);
        doc.assembly = null; // 只要体
        const t0 = std.Io.Clock.awake.now(io);
        var built = try build(gpa, &doc);
        defer built.deinit();
        const t1 = std.Io.Clock.awake.now(io);
        const step = writeStep(gpa, &built, name) catch |err| {
            std.log.warn("{s}: {t}", .{ name, err });
            return err;
        };
        std.log.info("{s}: build {d} ms, step {d} ms, {d} KB", .{ name, @divTrunc(t0.durationTo(t1).nanoseconds, 1000000), @divTrunc(t1.untilNow(io, .awake).nanoseconds, 1000000), step.len / 1024 });
        defer gpa.free(step);
        // 落一份给 OpenCascade 读回核对（不进仓库）
        cwd.writeFile(io, .{ .sub_path = try a.print(".zig-cache/step/{s}.step", .{name}), .data = step }) catch {};
        var solids: usize = 0;
        for (built.bodies.items) |b| solids += b.solid.shells.items.len;
        try testing.expectEqual(solids, std.mem.count(u8, step, "MANIFOLD_SOLID_BREP("));
        // 读回来：实体个数、每个的体积和建模的网格体积差不到 1%
        var m2 = Model.init(gpa);
        defer m2.deinit();
        var back = try cad.step.read(&m2, step);
        defer back.deinit(gpa);
        for (back.notes.items) |n| std.log.warn("{s}: {s}", .{ name, n });
        try testing.expectEqual(solids, back.bodies.items.len);
        for (back.bodies.items, built.bodies.items) |b, orig| {
            // 原来的体积：建模时的网格（显示用的那份）
            const pos = try a.alloc([3]f64, orig.positions.items.len);
            for (pos, orig.positions.items) |*x, y| x.* = .{ y[0], y[1], y[2] };
            const v0 = cad.mesh.analyze.massProperties(.{ .vertices = pos, .triangles = orig.triangles.items }).volume;
            const v1 = (try cad.mesh.tessellate.solidVolumeWith(&m2, &b.solid, doc.tessellation, .robust)) orelse {
                std.log.warn("{s}: {s} does not tessellate after reading back", .{ name, b.name });
                var sm = try cad.mesh.tessellate.tessellateSolid(&m2, &b.solid, doc.tessellation, .robust);
                defer sm.deinit(gpa);
                for (sm.faces.items, b.solid.shells.items[0].items) |fm, fc| if (fm == null) std.log.warn("  face {t} reversed {} loops {d} not tessellated", .{ m2.surface(fc).*, fc.reversed, m2.boundaryCount(fc) });
                std.log.warn("  original: exact {?d} robust {?d}; read back condition {t}", .{ try cad.mesh.tessellate.solidVolume(&built.model, &orig.solid, doc.tessellation), try cad.mesh.tessellate.solidVolumeWith(&built.model, &orig.solid, doc.tessellation, .robust), try cad.topo.shell.condition(&m2, b.solid.shells.items[0].items) });
                return error.TestUnexpectedResult;
            };
            try testing.expectApproxEqRel(v0, v1, 1e-2);
        }
    }
}

test "机械文档：解析、建模（长方体打孔）、网格化，面的子编号和面数对得上" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const text =
        \\{
        \\  // 底座打一个通孔
        \\  "bodies": [
        \\    { "name": "底座", "shape": { "box": { "min": [0, 0, 0], "max": [100, 60, 20] } },
        \\      "subtract": [ { "cylinder": { "center": [50, 30, -1], "radius": 10, "height": 22 } } ] }
        \\  ],
        \\  "tessellation": 0.2
        \\}
    ;
    var diag: core.jsonc.Diagnostic = .{};
    const doc = try parse(arena.allocator(), text, &diag);
    var built = try build(gpa, &doc);
    defer built.deinit();
    try testing.expectEqual(@as(usize, 1), built.bodies.items.len);
    const b = built.bodies.items[0];
    try testing.expectEqual(@as(usize, 8), b.faces.items.len);
    try testing.expect(b.triangles.items.len > 0 and b.edges.items.len > 0);
    for (b.tags.items) |t| try testing.expect(t < b.faces.items.len);
    try testing.expectApproxEqAbs(@as(f64, 100), b.bounds[1][0], 1e-9);
    // 坏文档：报行列号
    try testing.expectError(error.InvalidValue, parse(arena.allocator(), "{ \"bodies\": [ { \"shape\": { \"cone\": {} } } ] }", &diag));
}
