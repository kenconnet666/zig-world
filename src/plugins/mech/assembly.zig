//! 机械文档里的装配和运动算例（docs/design/mech.md 的 M4 / M5）：零件（引用文档里的体、放在哪）、关节（配合坐标系按零件
//! 自己的坐标给）、关系（齿轮 / 齿条 / 螺旋 / 线性）、驱动；算例按运动学（每个时刻解位置）或动力学（重力 + 驱动，积分）跑，
//! 交出每一帧各零件的姿态、驱动需要的力 / 力矩、能量。求解在 physics.multibody。
//!
//!   "assembly": {
//!     "parts": [ { "name": "曲柄", "body": "曲柄", "position": [0, 0, 0] }, ... ],
//!     "joints": [ { "name": "主轴", "kind": "revolute", "b": "曲柄", "origin_a": [0, 0, 0], "axis_a": [0, 1, 0],
//!                   "origin_b": [0, 0, 0], "axis_b": [0, 1, 0] }, ... ],          // a 不写是地面（世界坐标）
//!     "drivers": [ { "joint": "主轴", "rate": 360 } ],                                // 转角按度、位移按毫米
//!     "study": { "mode": "kinematic", "duration": 2 }
//!   }
//!
//! 单位：长度 mm、时间 s、质量 kg（密度 kg/mm³，默认钢 7.85e-6）；驱动力报告成 N、力矩报告成 N·m。
const std = @import("std");
const Allocator = std.mem.Allocator;
const cad = @import("physics").cad;
const csg = @import("physics").csg;
const math = @import("core").math;
const mb = @import("physics").multibody;
const pose = mb.pose;
const Vec3 = pose.Vec3;

pub const Part = struct {
    name: []const u8,
    /// 文档里的体（按名字）
    body: []const u8,
    /// 放置：体的坐标原点放到 position，再绕 axis 转 angle 度
    position: [3]f64 = .{ 0, 0, 0 },
    axis: [3]f64 = .{ 0, 0, 1 },
    angle: f64 = 0,
    /// 固定在地面上
    grounded: bool = false,
    /// 密度（kg/mm³）
    density: f64 = 7.85e-6,
    /// 和地面接触的小球（体坐标的球心 x, y, z 和半径，mm）：脚底、轮子；算例有地面时起作用
    contacts: []const [4]f64 = &.{},
    friction: f64 = 0.8,

    pub const docs = .{ .name = "零件名（关节按它引用）", .body = "用文档里的哪个体（按名字）", .position = "放置：体的原点放到哪（mm）", .axis = "放置的转轴", .angle = "放置绕轴转的角（度）", .grounded = "固定在地面上", .density = "密度（文件里是 kg/mm³，默认钢 7.85e-6；面板按 g/cm³ 显示）", .contacts = "和地面接触的小球：[x, y, z, 半径]（体坐标，mm），脚底放四个角", .friction = "和地面的摩擦系数" };
    pub const property = .{ .name = .{ .label = "名字" }, .body = .{ .label = "体" }, .position = .{ .label = "位置" }, .axis = .{ .label = "转轴" }, .angle = .{ .label = "角度", .unit = "°" }, .grounded = .{ .label = "固定" }, .density = .{ .label = "密度", .unit = "g/cm³", .scale = 1e-6 }, .contacts = .{ .label = "接触球" }, .friction = .{ .label = "摩擦系数" } };
};

pub const JointDoc = struct {
    name: []const u8 = "",
    kind: mb.joint.Kind,
    /// 零件名；不写是地面（坐标是世界的）
    a: ?[]const u8 = null,
    b: []const u8,
    /// 两边的配合坐标系：原点和 z 轴（关节轴），按各自零件的坐标（放置之前的体坐标）
    origin_a: [3]f64 = .{ 0, 0, 0 },
    axis_a: [3]f64 = .{ 0, 0, 1 },
    origin_b: [3]f64 = .{ 0, 0, 0 },
    axis_b: [3]f64 = .{ 0, 0, 1 },
    /// A 上配合坐标系 x 轴的大致方向（销槽的槽方向、转角的零点；不写按最小转动带过去）
    xaxis_a: ?[3]f64 = null,
    /// distance 关节的距离（mm）
    distance: f64 = 0,
    /// angle 关节两根轴的夹角（度）
    angle: f64 = 90,
    /// 被动关节（销、铰链、液压缸两端）：关节力矩报告里不当成有电机（有步态 / 目标时其余没驱动的关节都算有电机）
    passive: bool = false,
    /// 摆动-扭转限位（球关节这类绕一点转的，动力学算例用）：b 的轴偏离 a 的轴最多多少度（圆锥），
    /// 绕轴的扭转在 [下限, 上限] 度里（multibody.joint.SwingTwist）
    swing_limit: ?f64 = null,
    twist_limit: ?[2]f64 = null,

    pub const docs = .{ .name = "关节名（驱动、关系按它引用）", .kind = "种类：fixed / revolute / cylindrical / slider / ball / universal（万向节：两边的 z 轴保持垂直）/ planar / distance / pin_slot（销槽：B 的原点沿 A 的 x 轴移动、绕 z 转）/ parallel / perpendicular / angle（只管两根 z 轴的方向）", .a = "第一个零件（不写是地面）", .b = "第二个零件", .origin_a = "第一个零件上配合坐标系的原点", .axis_a = "第一个零件上的关节轴", .origin_b = "第二个零件上配合坐标系的原点", .axis_b = "第二个零件上的关节轴", .xaxis_a = "第一个零件上配合坐标系 x 轴的大致方向：销槽的槽方向、转角的零点（不写按最小转动带过去）", .distance = "distance 关节的距离", .angle = "angle 关节两根轴的夹角（度；0 / 180 用 parallel）", .passive = "被动关节（销、铰链、液压缸两端）：有步态时也不当成有电机", .swing_limit = "摆动限位（度）：B 的关节轴偏离 A 的关节轴最多多少度（圆锥），球关节用；动力学算例里起作用", .twist_limit = "扭转限位（度）：绕关节轴的扭转范围 [下限, 上限]，球关节用；动力学算例里起作用" };
    pub const property = .{
        .name = .{ .label = "名字" },
        .kind = .{ .label = "种类", .labels = .{ .fixed = "固定", .revolute = "转动", .cylindrical = "圆柱", .slider = "滑动", .ball = "球", .universal = "万向节", .planar = "平面", .distance = "距离", .pin_slot = "销槽", .parallel = "平行", .perpendicular = "垂直", .angle = "角度" } },
        .a = .{ .label = "零件 A" },
        .b = .{ .label = "零件 B" },
        .origin_a = .{ .label = "A 上的原点" },
        .axis_a = .{ .label = "A 上的轴" },
        .origin_b = .{ .label = "B 上的原点" },
        .axis_b = .{ .label = "B 上的轴" },
        .xaxis_a = .{ .label = "A 上的 x 轴" },
        .distance = .{ .label = "距离", .unit = " mm" },
        .angle = .{ .label = "夹角", .unit = "°" },
        .passive = .{ .label = "被动" },
        .swing_limit = .{ .label = "摆动限位", .unit = "°", .min = 0 },
        .twist_limit = .{ .label = "扭转限位" },
    };
};

/// 关节种类的显示名（特征树）
pub fn kindName(k: mb.joint.Kind) []const u8 {
    return switch (k) {
        .fixed => "固定",
        .revolute => "转动",
        .cylindrical => "圆柱",
        .slider => "滑动",
        .ball => "球",
        .universal => "万向节",
        .planar => "平面",
        .distance => "距离",
        .pin_slot => "销槽",
        .parallel => "平行",
        .perpendicular => "垂直",
        .angle => "角度",
    };
}

pub const RelationDoc = struct {
    kind: mb.Relation.Kind,
    joint1: []const u8,
    /// screw 不用
    joint2: []const u8 = "",
    /// gear：转角比（皮带传动是正的）；rack：每弧度的行程（mm，= 节圆半径）；screw：导程 / 2π（mm）；linear：位移比
    ratio: f64,
    /// 行星架的关节（gear 用）：两个转角都相对行星架算
    carrier: ?[]const u8 = null,

    pub const docs = .{ .kind = "gear / rack / screw / linear", .joint1 = "输入关节", .joint2 = "输出关节", .ratio = "比例（太阳轮 → 行星轮 -Ns/Np，齿圈 → 行星轮 Nr/Np，皮带是正的）", .carrier = "行星架的关节：行星齿轮里两个转角都相对它算" };
};

pub const DriverDoc = struct {
    joint: []const u8,
    coordinate: enum { angle, displacement } = .angle,
    /// 相对装配好的位置：value + rate·t + amplitude·sin(2π·frequency·t + phase)；转角按度、位移按 mm
    value: f64 = 0,
    rate: f64 = 0,
    amplitude: f64 = 0,
    frequency: f64 = 0,
    phase: f64 = 0,
    /// 开头多少秒里渐入（速度、加速度从 0 开始）
    ease_in: f64 = 0,

    pub const docs = .{ .joint = "驱动哪个关节", .coordinate = "转角还是位移", .value = "起点（相对装配好的位置）", .rate = "速度（度/秒 或 mm/秒）", .amplitude = "正弦摆动的幅度", .frequency = "摆动的频率（Hz）", .phase = "摆动的相位（弧度）", .ease_in = "开头多少秒里渐入：起点不变，速度、加速度从 0 开始（不渐入时一开始就带着速度动）" };
    pub const property = .{ .joint = .{ .label = "关节" }, .coordinate = .{ .label = "坐标", .labels = .{ .angle = "转角", .displacement = "位移" } }, .value = .{ .label = "起点" }, .rate = .{ .label = "速度" }, .amplitude = .{ .label = "幅度" }, .frequency = .{ .label = "频率", .unit = " Hz" }, .phase = .{ .label = "相位" }, .ease_in = .{ .label = "渐入", .unit = " s", .min = 0 } };
};

/// 作用器（只在动力学算例里起作用）：弹簧阻尼、恒力、PD 跟踪目标、限位。转角类按度、N·m、N·m/rad，位移类按 mm、N、N/mm
pub const ActuatorDoc = struct {
    joint: []const u8,
    coordinate: enum { angle, displacement } = .angle,
    stiffness: f64 = 0,
    damping: f64 = 0,
    /// 弹簧的自由位置（相对装配好的位置）
    rest: f64 = 0,
    force: f64 = 0,
    /// PD 跟踪的目标（相对装配好的位置）：target + target_rate·t + target_amplitude·sin(2π·target_frequency·t)
    target: f64 = 0,
    target_rate: f64 = 0,
    target_amplitude: f64 = 0,
    target_frequency: f64 = 0,
    kp: f64 = 0,
    kd: f64 = 0,
    max_effort: f64 = 0,
    /// 限位（相对装配好的位置）
    lower: ?f64 = null,
    upper: ?f64 = null,

    pub const docs = .{
        .joint = "作用在哪个关节",
        .coordinate = "转角还是位移",
        .stiffness = "弹簧刚度（N·m/rad 或 N/mm）",
        .damping = "阻尼（N·m·s/rad 或 N·s/mm）",
        .rest = "弹簧的自由位置（度或 mm）",
        .force = "恒定的力矩 / 力（N·m 或 N）",
        .target = "PD 跟踪的目标（度或 mm）",
        .target_rate = "目标的速度",
        .target_amplitude = "目标正弦摆动的幅度",
        .target_frequency = "目标摆动的频率（Hz）",
        .kp = "PD 的比例增益（同刚度的单位）",
        .kd = "PD 的微分增益（同阻尼的单位）；kp = 0、只给 kd 和目标速度就是电机的速度控制（力 = kd × (目标速度 - 速度)，配最大出力）",
        .max_effort = "最大出力（N·m 或 N，0 是不限）",
        .lower = "下限位（度或 mm）",
        .upper = "上限位（度或 mm）",
    };
    pub const property = .{
        .joint = .{ .label = "关节" },
        .coordinate = .{ .label = "坐标", .labels = .{ .angle = "转角", .displacement = "位移" } },
        .stiffness = .{ .label = "刚度" },
        .damping = .{ .label = "阻尼" },
        .rest = .{ .label = "自由位置" },
        .force = .{ .label = "恒力" },
        .target = .{ .label = "目标" },
        .target_rate = .{ .label = "目标速度" },
        .target_amplitude = .{ .label = "目标幅度" },
        .target_frequency = .{ .label = "目标频率", .unit = " Hz" },
        .kp = .{ .label = "比例增益" },
        .kd = .{ .label = "微分增益" },
        .max_effort = .{ .label = "最大出力" },
        .lower = .{ .label = "下限" },
        .upper = .{ .label = "上限" },
    };
};

/// 目标：零件上的点（或整个零件的姿态）跟着关键帧走（逆运动学）
pub const TargetDoc = struct {
    part: []const u8,
    /// 零件上的点（体坐标，mm）
    point: [3]f64 = .{ 0, 0, 0 },
    /// point：只管位置；pose：位置和朝向（朝向保持装配好时的样子）
    kind: enum { point, pose } = .point,
    /// 关键帧 [t（s）, x, y, z（世界坐标 mm）]
    keys: []const [4]f64 = &.{},
    /// 优先级：0 和关节一起必须满足；数越大越次要，够不着时只尽量近、不拽偏更重要的（multibody.priority）
    priority: u8 = 0,

    pub const docs = .{ .part = "哪个零件", .point = "零件上的点（体坐标 mm）", .kind = "point 只管位置，pose 连朝向一起", .keys = "关键帧 [t, x, y, z]（秒、世界坐标 mm）", .priority = "优先级：0 和关节一起必须满足；数越大越次要，够不着时只尽量近、不把更重要的目标拽偏。有目标时作用器的上下限、摆动-扭转限位在运动学里也起作用" };
    pub const property = .{ .part = .{ .label = "零件" }, .point = .{ .label = "点" }, .kind = .{ .label = "种类", .labels = .{ .point = "位置", .pose = "位置和朝向" } }, .keys = .{ .label = "关键帧" }, .priority = .{ .label = "优先级" } };
};

/// 步态：按步长、抬脚高度、周期生成骨盆和各脚的目标（physics.multibody.gait），起点是装配好的位置
pub const GaitDoc = struct {
    pelvis: []const u8,
    /// 骨盆上被拉着走的点（体坐标 mm）
    pelvis_point: [3]f64 = .{ 0, 0, 0 },
    feet: []const FootDoc = &.{},
    direction: [3]f64 = .{ 1, 0, 0 },
    /// 一步的长度（mm；步幅 = 2 × 步长）和抬脚高度
    step_length: f64 = 100,
    step_height: f64 = 30,
    /// 周期（s，每只脚摆动一次）和着地占周期的比例
    period: f64 = 1.2,
    duty: f64 = 0.6,
    cycles: usize = 2,
    /// 开始前站多久（s，把重心移到第一步的支撑脚上）；骨盆按 ZMP 规划，横摆和起步停步自己出来
    lead_in: f64 = 0,

    pub const FootDoc = struct {
        part: []const u8,
        /// 脚底的点（体坐标 mm）
        sole: [3]f64 = .{ 0, 0, 0 },
        /// 摆动开始的时刻（周期的比例 0..1）
        phase: f64 = 0,

        pub const docs = .{ .part = "脚的零件", .sole = "脚底的点（体坐标 mm）", .phase = "摆动开始的时刻（周期的比例）" };
    };

    pub const docs = .{ .pelvis = "骨盆的零件", .pelvis_point = "骨盆上被拉着走的点（体坐标 mm）", .feet = "各只脚", .direction = "前进方向", .step_length = "一步的长度（mm）", .step_height = "抬脚高度（mm）", .period = "周期（s）", .duty = "着地占周期的比例", .cycles = "走几个周期（之后收势半个周期）", .lead_in = "开始前站多久（s）：重心先移到第一步的支撑脚上" };
};

pub const Study = struct {
    mode: enum { kinematic, dynamic } = .kinematic,
    /// 时长和记录间隔（s）；动力学的积分步长另外不超过 1 ms
    duration: f64 = 2,
    step: f64 = 0.01,
    /// 重力（mm/s²）
    gravity: [3]f64 = .{ 0, 0, -9810 },
    /// 地面（z = ground 的平面，mm）：零件的接触球落在上面；不写是没有地面
    ground: ?f64 = null,
    /// 动力学算例里有步态 / 目标时关节伺服的增益（N·m/rad、N·m·s/rad）：先按运动学解出各关节的参考，再由伺服跟踪（见 simulate）
    servo_kp: f64 = 5000,
    servo_kd: f64 = 100,
    /// 伺服加上参考动作逆动力学的前馈力矩（计算力矩法）
    servo_feedforward: bool = true,
    /// 动力学步行的踝策略：质心比参考每偏 1 mm（速度每偏 1 mm/s），着地脚的踝俯仰 / 侧摆多少弧度（0 是不反馈）
    ankle_kp: f64 = 0.002,
    ankle_kd: f64 = 0.0005,

    pub const docs = .{ .mode = "kinematic（每个时刻解位置）或 dynamic（重力 + 驱动，积分）", .duration = "时长（s）", .step = "记录间隔（s）", .gravity = "重力（mm/s²）", .ground = "地面的高度（mm）：零件的接触球落在上面，动力学算例用", .servo_kp = "动力学步行 / 目标跟踪时关节伺服的刚度（N·m/rad）", .servo_kd = "关节伺服的阻尼（N·m·s/rad）" };
    pub const property = .{ .mode = .{ .label = "方式", .labels = .{ .kinematic = "运动学", .dynamic = "动力学" } }, .duration = .{ .label = "时长", .unit = " s", .min = 0.001 }, .step = .{ .label = "记录间隔", .unit = " s", .min = 0.0001 }, .gravity = .{ .label = "重力" }, .ground = .{ .label = "地面高度", .unit = " mm" } };
};

pub const Assembly = struct {
    parts: []const Part = &.{},
    joints: []const JointDoc = &.{},
    relations: []const RelationDoc = &.{},
    drivers: []const DriverDoc = &.{},
    actuators: []const ActuatorDoc = &.{},
    targets: []const TargetDoc = &.{},
    gait: ?GaitDoc = null,
    study: Study = .{},

    pub const docs = .{ .parts = "零件（文档里的体放到装配里）", .joints = "关节（配合）", .relations = "关系（齿轮、齿条、螺旋、线性）", .drivers = "驱动（按规律运动，反算需要的力矩）", .actuators = "作用器（弹簧阻尼、恒力、PD 跟踪、限位；动力学算例用）", .targets = "目标（零件上的点 / 姿态跟着关键帧走，逆运动学）", .gait = "步态（生成骨盆和各脚的目标）", .study = "运动算例" };
};

/// 零件的网格（建模的结果）：算质量属性用
pub const Mesh = struct { positions: []const [3]f32, triangles: []const [3]u32 };

/// 一帧：时刻、各零件体坐标系的姿态（体原点在世界里的位置 + 转动）、驱动的力 / 力矩（N、N·m）、能量（J）
pub const Frame = struct {
    t: f64,
    positions: []const [3]f64,
    rotations: []const pose.Quat,
    efforts: []const f64,
    /// 各作用器出的力 / 力矩（N、N·m；运动学算例里是 0）
    actuator_efforts: []const f64 = &.{},
    energy: f64,
    /// 约束误差：最大的残差（位置行 mm、方向行是轴的点积）。运动学是解完的，动力学是这个记录间隔里各步投影前的最大值（漂移）
    constraint_error: f64 = 0,
    /// 文档里各关节传的力（N）和力矩（N·m）：逆动力学，见 jointReport
    loads: []const Load = &.{},
    /// 文档里各关节的坐标：转角（rad，整圈展开的）和位移（mm），关节的位置 / 速度 / 加速度曲线用
    joints: []const [2]f64 = &.{},
    /// 平衡（有接触球的装配）：质心、ZMP、支撑多边形、稳定裕度
    balance: ?Balance = null,

    /// 这一帧各零件的姿态
    pub fn placement(f: *const Frame) Pose {
        return .{ .positions = f.positions, .rotations = f.rotations };
    }
};

/// 一帧的平衡（mm）：ZMP 离支撑多边形边界的距离是裕度，外面是负的（会绕边翻倒）
pub const Balance = struct {
    com: [3]f64,
    zmp: ?[2]f64,
    /// 着地点的凸包（逆时针）
    support: []const [2]f64,
    margin: f64,
};

pub const Load = mb.inverse.Load;

/// 两个零件第一次碰上（网格有交线）的时刻，和之后重叠得最多的那一刻的干涉体积（mm³，physics.csg 求交；
/// 网格不封闭、求不了时是 null）
pub const Clash = struct { a: usize, b: usize, t: f64, volume: ?f64 = null, worst_t: f64 = 0 };

/// 一个关节整段算例里载荷的峰值：力的大小、沿轴的力矩（电机）、力矩的大小（弯矩一起），
/// 沿轴的力（thrust，滑动关节的液压缸 / 直线电机看它），和选型要的：峰值速度（转动类 rad/s、滑动 m/s、球铰 / 万向节是相对角速度的大小）、峰值功率（W）、
/// 均方根（转动类是沿轴力矩 N·m、滑动是沿轴力 N、其余是力矩的大小；电机的额定力矩看它）
pub const Peak = struct { force: f64 = 0, axial: f64 = 0, moment: f64 = 0, thrust: f64 = 0, speed: f64 = 0, power: f64 = 0, rms: f64 = 0 };

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    /// 每个零件用哪个体（文档里的下标）
    part_body: []const usize,
    /// 每个零件的体积（mm³）和质量（kg）：零件清单用
    part_volume: []const f64 = &.{},
    part_mass: []const f64 = &.{},
    /// 每个零件的质心（体坐标，mm）：质心的位置 / 速度 / 加速度曲线用
    part_com: []const [3]f64 = &.{},
    frames: []const Frame,
    /// 文档里各关节的载荷峰值（关节力矩报告）
    peaks: []const Peak = &.{},
    /// 整段里最小的稳定裕度（mm）和那一刻；没有接触球时 null
    min_margin: ?struct { margin: f64, t: f64 } = null,
    /// 干涉：哪两个零件（没有关节直接连着的）在哪一刻第一次碰上
    clashes: []const Clash = &.{},
    /// 有驱动时的自由度（0 是运动完全确定）和机构本身的自由度（不算驱动）
    dof: usize = 0,
    mobility: usize = 0,
    /// 出了问题的说明（名字对不上、装配不上……）；有问题时 frames 可能只有装配好的那一帧或空
    problem: ?[]const u8 = null,

    pub fn deinit(r: *Result) void {
        r.arena.deinit();
    }

    /// 时刻 t 所在的帧（不插值，取不晚于 t 的最后一帧）
    pub fn frameAt(r: *const Result, t: f64) ?*const Frame {
        if (r.frames.len == 0) return null;
        var best = &r.frames[0];
        for (r.frames) |*f| {
            if (f.t > t + 1e-9) break;
            best = f;
        }
        return best;
    }
};

fn findName(comptime T: type, items: []const T, name: []const u8) ?usize {
    for (items, 0..) |x, i| if (std.mem.eql(u8, x.name, name)) return i;
    return null;
}

/// 建多体系统、跑算例。body_names / meshes 是文档里的体（下标对应）
pub fn run(gpa: Allocator, asm_doc: *const Assembly, body_names: []const []const u8, meshes: []const Mesh) !Result {
    var out: Result = .{ .arena = .init(gpa), .part_body = &.{}, .frames = &.{} };
    errdefer out.deinit();
    const a = out.arena.allocator();
    simulate(gpa, a, asm_doc, body_names, meshes, &out) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => if (out.problem == null) {
            out.problem = try a.print("运动算例出错：{t}", .{err});
        },
    };
    return out;
}

const PartInfo = struct { body: usize, com: Vec3, rot: pose.Quat };

/// 建好的多体系统的附带信息：各零件的体、质心、放置的转动，文档里的关节在系统里从哪个下标开始
const Setup = struct { infos: []PartInfo, joint_base: usize };

/// 建多体系统：零件（质量属性按网格）、接触球、固定在地面的、关节、关系，再装配一次（零件的初始放置不一定满足关节）。
/// 算例和视口里拖零件（drag）共用；出问题时说明写进 out.problem
fn setup(gpa: Allocator, a: Allocator, s: *mb.System, d: *const Assembly, body_names: []const []const u8, meshes: []const Mesh, out: *Result) !Setup {
    s.gravity = d.study.gravity;
    const infos = try a.alloc(PartInfo, d.parts.len);
    const part_body = try a.alloc(usize, d.parts.len);
    out.part_body = part_body;
    const part_volume = try a.alloc(f64, d.parts.len);
    const part_mass = try a.alloc(f64, d.parts.len);
    out.part_volume = part_volume;
    out.part_mass = part_mass;
    for (d.parts, infos, part_body, part_volume, part_mass) |p, *info, *pb, *pv, *pm| {
        const bi = for (body_names, 0..) |n, i| {
            if (std.mem.eql(u8, n, p.body)) break i;
        } else {
            out.problem = try a.print("零件「{s}」用的体「{s}」不存在", .{ p.name, p.body });
            return error.BadAssembly;
        };
        pb.* = bi;
        // 质量属性：体的网格（体坐标）
        const pos = try a.alloc([3]f64, meshes[bi].positions.len);
        for (pos, meshes[bi].positions) |*x, y| x.* = .{ y[0], y[1], y[2] };
        const mp = cad.mesh.analyze.massProperties(.{ .vertices = pos, .triangles = meshes[bi].triangles });
        if (!(mp.volume > 0)) {
            out.problem = try a.print("零件「{s}」的体积是 {d}：网格不封闭或法向朝里", .{ p.name, mp.volume });
            return error.BadAssembly;
        }
        const axis: Vec3 = p.axis;
        const rot = pose.axisAngle(axis / pose.splat(pose.len(axis)), std.math.degreesToRadians(p.angle));
        info.* = .{ .body = bi, .com = mp.centroid, .rot = rot };
        pv.* = mp.volume;
        pm.* = mp.volume * p.density;
        var inertia = mp.inertia;
        for (&inertia) |*row| for (row) |*x| {
            x.* *= p.density;
        };
        _ = try s.addBody(.{
            .name = p.name,
            .mass = mp.volume * p.density,
            .inertia = inertia,
            .p = @as(Vec3, p.position) + pose.rotate(rot, mp.centroid),
            .q = rot,
        });
    }
    const coms = try a.alloc([3]f64, infos.len);
    for (coms, infos) |*c, info| c.* = info.com;
    out.part_com = coms;
    // 地面接触：接触球的球心按体坐标给，换成相对质心
    s.ground = d.study.ground;
    s.contact_margin = 1; // mm
    for (d.parts, infos, 0..) |p, info, i| for (p.contacts) |c| {
        try s.contacts.append(gpa, .{ .body = @intCast(i), .local = Vec3{ c[0], c[1], c[2] } - info.com, .radius = c[3], .mu = p.friction });
    };
    // 固定在地面上的零件：和地面一个固定关节（地面那边的坐标系就是它现在的位置）
    for (s.bodies.items, d.parts, 0..) |b, p, i| if (p.grounded) {
        _ = try s.addJoint(.{ .kind = .fixed, .a = null, .b = @intCast(i), .frame_a = .{ .origin = b.p, .rotation = b.q } });
    };
    const joint_base = s.joints.items.len;
    for (d.joints) |j| {
        const bi = findName(Part, d.parts, j.b) orelse {
            out.problem = try a.print("关节「{s}」的零件「{s}」不存在", .{ j.name, j.b });
            return error.BadAssembly;
        };
        const ai: ?usize = if (j.a) |n| findName(Part, d.parts, n) orelse {
            out.problem = try a.print("关节「{s}」的零件「{s}」不存在", .{ j.name, n });
            return error.BadAssembly;
        } else null;
        // 配合坐标系的原点改成相对质心（刚体的参考点是质心）；地面那边是世界坐标
        const oa: Vec3 = if (ai) |k| @as(Vec3, j.origin_a) - infos[k].com else j.origin_a;
        const ob: Vec3 = @as(Vec3, j.origin_b) - infos[bi].com;
        const ji = try s.addJoint(.{
            .name = j.name,
            .kind = j.kind,
            .a = if (ai) |k| @intCast(k) else null,
            .b = @intCast(bi),
            .frame_a = if (j.xaxis_a) |x| .atX(oa, j.axis_a, x) else .at(oa, j.axis_a),
            .frame_b = .at(ob, j.axis_b),
            .value = if (j.kind == .angle) std.math.degreesToRadians(j.angle) else j.distance,
        });
        if (j.swing_limit != null or j.twist_limit != null) {
            const rad = std.math.degreesToRadians;
            try s.addSwingTwist(.{
                .joint = ji,
                .swing = if (j.swing_limit) |x| rad(x) else null,
                .twist_lower = if (j.twist_limit) |x| rad(x[0]) else null,
                .twist_upper = if (j.twist_limit) |x| rad(x[1]) else null,
            });
        }
    }
    const jointIndex = struct {
        fn f(dd: *const Assembly, base: usize, name: []const u8) ?u32 {
            for (dd.joints, 0..) |j, i| if (std.mem.eql(u8, j.name, name)) return @intCast(base + i);
            return null;
        }
    }.f;
    for (d.relations) |r| {
        const j1 = jointIndex(d, joint_base, r.joint1) orelse {
            out.problem = try a.print("关系用的关节「{s}」不存在", .{r.joint1});
            return error.BadAssembly;
        };
        const j2 = if (r.kind == .screw) j1 else jointIndex(d, joint_base, r.joint2) orelse {
            out.problem = try a.print("关系用的关节「{s}」不存在", .{r.joint2});
            return error.BadAssembly;
        };
        const carrier: ?u32 = if (r.carrier) |cn| jointIndex(d, joint_base, cn) orelse {
            out.problem = try a.print("关系用的行星架关节「{s}」不存在", .{cn});
            return error.BadAssembly;
        } else null;
        try s.addRelation(.{ .kind = r.kind, .joint1 = j1, .joint2 = j2, .ratio = r.ratio, .carrier = carrier });
    }
    // 先装配（零件的初始放置不一定满足关节），再按装配好的位置加驱动（驱动的 value 相对它）
    try s.begin();
    const st = try s.assemble(0);
    if (!st.converged) {
        out.problem = try a.print("装配不上：约束矛盾或者放置离得太远（残差 {e:.2}）", .{st.residual});
        return error.BadAssembly;
    }
    return .{ .infos = infos, .joint_base = joint_base };
}

/// 动力学里跟踪目标（见 simulate）：按记录间隔做一遍运动学，记下每个要伺服的关节两边的相对转动；然后回到起点、去掉目标、加上伺服。
/// 伺服的关节：文档里不是被动、不是固定、没有驱动和作用器的（有的按它们自己的规律走）；只管转动，滑动关节不伺服
/// 动力学步行的踝策略（自己定的，常见的最简单的平衡反馈）：质心和它的速度比参考超前 / 偏了多少，就把着地脚的踝伺服的参考
/// 俯仰 / 侧摆一点（脚尖 / 那一侧往下压），压力中心挪过去把质心拉回来。只开环跟踪时，计划的 ZMP 裕度只有十几毫米，
/// 一点跟踪误差就让支撑脚翻到边上、滑动，第一步就倒（两足实际碰到）
const Balancer = struct {
    feet: []const Foot,
    /// 参考的质心（每个记录时刻）和记录间隔
    com: []const Vec3,
    dt: f64,
    kp: f64,
    kd: f64,
    ground: f64,

    const Foot = struct { servo: usize, body: u32 };
    /// 踝的偏转上限（弧度）
    const max_tilt = 0.2;

    fn update(bl: *const Balancer, s: *mb.System, t: f64) void {
        const n = bl.com.len;
        if (n < 2) return;
        const u = std.math.clamp(t / bl.dt, 0, @as(f64, @floatFromInt(n - 1)));
        const i = @min(@as(usize, @intFromFloat(@floor(u))), n - 2);
        const f = u - @as(f64, @floatFromInt(i));
        const ref = bl.com[i] * pose.splat(1 - f) + bl.com[i + 1] * pose.splat(f);
        const vref = (bl.com[i + 1] - bl.com[i]) / pose.splat(bl.dt);
        var mass: f64 = 0;
        var c: Vec3 = .{ 0, 0, 0 };
        var v: Vec3 = .{ 0, 0, 0 };
        for (s.bodies.items) |b| {
            mass += b.mass;
            c += b.p * pose.splat(b.mass);
            v += b.v * pose.splat(b.mass);
        }
        c /= pose.splat(mass);
        v /= pose.splat(mass);
        const e = c - ref;
        const ev = v - vref;
        // 质心超前（+x）：脚绕自己的 y 转正角（脚尖往下压）；偏向 +y：绕 x 转负角（+y 那侧往下压）
        const pitch = std.math.clamp(bl.kp * e[0] + bl.kd * ev[0], -max_tilt, max_tilt);
        const roll = std.math.clamp(-(bl.kp * e[1] + bl.kd * ev[1]), -max_tilt, max_tilt);
        const tilt = pose.mul(pose.axisAngle(.{ 1, 0, 0 }, roll), pose.axisAngle(.{ 0, 1, 0 }, pitch));
        for (bl.feet) |ft| {
            const down = for (s.contacts.items) |ct| {
                if (ct.body != ft.body) continue;
                const b = s.bodies.items[ct.body];
                if ((b.p + pose.rotate(b.q, ct.local))[2] - ct.radius - bl.ground < 1) break true;
            } else false;
            s.servos.items[ft.servo].offset = if (down) tilt else pose.identity;
        }
    }
};

fn trackTargets(gpa: Allocator, a: Allocator, s: *mb.System, d: *const Assembly, infos: []const PartInfo, joint_base: usize, nsteps: usize, out: *Result) !?Balancer {
    var servo_joints: std.ArrayList(usize) = .empty;
    for (d.joints, joint_base..) |jd, ji| {
        if (jd.passive or jd.kind == .fixed or jd.kind == .slider) continue;
        const driven = for (s.drivers.items) |dr| {
            if (dr.joint == ji) break true;
        } else for (s.actuators.items) |ac| {
            if (ac.joint == ji) break true;
        } else false;
        if (!driven) try servo_joints.append(a, ji);
    }
    const start = try a.dupe(mb.Body, s.bodies.items);
    const rel = try a.alloc([]pose.Quat, servo_joints.items.len);
    for (rel) |*r| r.* = try a.alloc(pose.Quat, nsteps + 1);
    const prev = try a.alloc([2]mb.Body, s.bodies.items.len);
    const ref_frames = try a.alloc(Frame, nsteps + 1);
    for (0..nsteps + 1) |k| {
        const t = @as(f64, @floatFromInt(k)) * d.study.step;
        if (k > 0) {
            if (k >= 2) {
                for (s.bodies.items, prev) |*b, p| {
                    b.p = p[1].p * pose.splat(2) - p[0].p;
                    b.q = pose.normalize(pose.mul(pose.mul(p[1].q, pose.conj(p[0].q)), p[1].q));
                }
                s.updateAngles();
            }
            const r = try s.assemble(t);
            if (!r.converged) {
                out.problem = try a.print("动力学跟踪的参考：t = {d:.3} s 运动学解不出位置", .{t});
                return error.BadAssembly;
            }
        }
        for (servo_joints.items, rel) |ji, r| {
            const j = s.joints.items[ji];
            const qa = if (j.a) |ia| s.bodies.items[ia].q else pose.identity;
            r[k] = pose.mul(pose.conj(qa), s.bodies.items[j.b].q);
        }
        ref_frames[k] = try snapshot(a, s, infos, t, &.{});
        for (prev, s.bodies.items) |*p, b| p.* = .{ p[1], b };
    }
    // 前馈：参考动作的逆动力学（同关节力矩报告：伺服的关节锁死、着地的脚焊在地面上），关节传给 b 的力矩换到 a 的本体系
    const lock = try a.alloc(bool, s.joints.items.len);
    @memset(lock, false);
    for (servo_joints.items) |ji| lock[ji] = true;
    for (s.actuators.items) |ac| lock[ac.joint] = true;
    var scratch: Result = .{ .arena = .init(gpa), .part_body = &.{}, .frames = &.{} };
    defer scratch.deinit();
    try jointReport(gpa, a, s, infos, ref_frames, joint_base, lock, true, &scratch);
    const torque = try a.alloc([][3]f64, servo_joints.items.len);
    for (servo_joints.items, torque) |ji, *tq| {
        tq.* = try a.alloc([3]f64, nsteps + 1);
        const fa = s.joints.items[ji].frame_a.rotation;
        for (tq.*, ref_frames) |*x, fr| x.* = if (d.study.servo_feedforward and fr.loads.len > 0) pose.rotate(fa, @as(Vec3, fr.loads[ji - joint_base].moment) * pose.splat(1e6)) else .{ 0, 0, 0 };
    }
    // 回到起点（站着不动），目标换成伺服（增益换成 mm、kg、s：N·m = 1e6）
    @memcpy(s.bodies.items, start);
    for (s.bodies.items) |*b| {
        b.v = .{ 0, 0, 0 };
        b.w = .{ 0, 0, 0 };
    }
    s.updateAngles();
    s.targets.clearRetainingCapacity();
    var feet: std.ArrayList(Balancer.Foot) = .empty;
    for (servo_joints.items, rel, torque) |ji, r, tq| {
        const j = s.joints.items[ji];
        if (d.gait) |g| for (g.feet) |fd| if (findName(Part, d.parts, fd.part)) |fi| if (fi == j.b) {
            try feet.append(a, .{ .servo = s.servos.items.len, .body = j.b });
        };
        try s.servos.append(gpa, .{ .a = j.a, .b = j.b, .dt = d.study.step, .rel = r, .torque = tq, .kp = d.study.servo_kp * 1e6, .kd = d.study.servo_kd * 1e6 });
    }
    if (feet.items.len == 0 or (d.study.ankle_kp == 0 and d.study.ankle_kd == 0)) return null;
    const com = try a.alloc(Vec3, ref_frames.len);
    for (com, ref_frames) |*c, fr| c.* = if (fr.balance) |b| b.com else return null;
    return .{ .feet = feet.items, .com = com, .dt = d.study.step, .kp = d.study.ankle_kp, .kd = d.study.ankle_kd, .ground = d.study.ground orelse 0 };
}

/// 各零件体坐标系的姿态（同 Frame：体原点在世界里的位置 + 转动）
pub const Pose = struct { positions: []const [3]f64, rotations: []const pose.Quat };

/// 视口里拖零件（M4 的「拖动」）：零件 part 上体坐标的点 local 拉到世界里的 target，只按关节和关系解
/// （驱动、目标、步态、算例都不管），起点是 start（上一次拖完的姿态；null 是装配好的位置）。拉不到的方向取最小二乘
/// （够不着就停在最近处），其余零件取最小范数（只动必须动的）：拖曲柄，连杆、摇杆跟着走。结果在 a 里
pub fn drag(gpa: Allocator, a: Allocator, d: *const Assembly, body_names: []const []const u8, meshes: []const Mesh, start: ?Pose, part: usize, local: [3]f64, target: [3]f64) !Pose {
    var s = mb.System.init(gpa);
    defer s.deinit();
    var tmp: Result = .{ .arena = .init(gpa), .part_body = &.{}, .frames = &.{} };
    defer tmp.deinit();
    const su = try setup(gpa, tmp.arena.allocator(), &s, d, body_names, meshes, &tmp);
    if (part >= s.bodies.items.len) return error.BadPart;
    if (start) |st| if (st.positions.len == s.bodies.items.len) for (s.bodies.items, st.positions, st.rotations, su.infos) |*b, p, q, info| {
        b.p = @as(Vec3, p) + pose.rotate(q, info.com);
        b.q = q;
    };
    const keys = try tmp.arena.allocator().alloc(mb.target.Key, 1);
    keys[0] = .{ .t = 0, .p = target, .q = s.bodies.items[part].q };
    try s.targets.append(gpa, .{ .name = "拖动", .body = @intCast(part), .frame = .{ .origin = @as(Vec3, local) - su.infos[part].com }, .kind = .point, .path = .{ .keys = keys } });
    try s.begin();
    const st = try s.assemble(0);
    // 够不着：最小二乘把误差分摊到了关节上（关节被拉开）。去掉目标、从这里只按关节再解一次，回到离它最近的合法位置
    if (!st.converged) {
        s.targets.clearRetainingCapacity();
        try s.begin();
        _ = try s.assemble(0);
    }
    const positions = try a.alloc([3]f64, s.bodies.items.len);
    const rotations = try a.alloc(pose.Quat, s.bodies.items.len);
    for (s.bodies.items, su.infos, positions, rotations) |b, info, *p, *q| {
        p.* = b.p - pose.rotate(b.q, info.com);
        q.* = b.q;
    }
    return .{ .positions = positions, .rotations = rotations };
}

fn simulate(gpa: Allocator, a: Allocator, d: *const Assembly, body_names: []const []const u8, meshes: []const Mesh, out: *Result) !void {
    var s = mb.System.init(gpa);
    defer s.deinit();
    const su = try setup(gpa, a, &s, d, body_names, meshes, out);
    const infos = su.infos;
    const joint_base = su.joint_base;
    const jointIndex = struct {
        fn f(dd: *const Assembly, base: usize, name: []const u8) ?u32 {
            for (dd.joints, 0..) |j, i| if (std.mem.eql(u8, j.name, name)) return @intCast(base + i);
            return null;
        }
    }.f;
    try s.begin();
    out.mobility = try s.degreesOfFreedom(0, false);
    // 目标和步态：起点是装配好的位置（零件上的点换成相对质心）
    for (d.targets) |td| {
        const pi = findName(Part, d.parts, td.part) orelse {
            out.problem = try a.print("目标的零件「{s}」不存在", .{td.part});
            return error.BadAssembly;
        };
        const b = s.bodies.items[pi];
        const keys = try a.alloc(mb.target.Key, td.keys.len);
        for (keys, td.keys) |*k, x| k.* = .{ .t = x[0], .p = .{ x[1], x[2], x[3] }, .q = b.q };
        try s.targets.append(gpa, .{ .name = td.part, .body = @intCast(pi), .frame = .{ .origin = @as(Vec3, td.point) - infos[pi].com }, .kind = if (td.kind == .point) .point else .pose, .path = .{ .keys = keys }, .priority = td.priority });
    }
    if (d.gait) |gd| {
        const world = struct {
            fn of(body: mb.Body, local: Vec3) [3]f64 {
                return body.p + pose.rotate(body.q, local);
            }
        };
        const pv = findName(Part, d.parts, gd.pelvis) orelse {
            out.problem = try a.print("步态的骨盆零件「{s}」不存在", .{gd.pelvis});
            return error.BadAssembly;
        };
        const feet = try a.alloc(mb.gait.Foot, gd.feet.len);
        for (feet, gd.feet) |*f, fd| {
            const fi = findName(Part, d.parts, fd.part) orelse {
                out.problem = try a.print("步态的脚「{s}」不存在", .{fd.part});
                return error.BadAssembly;
            };
            const local = @as(Vec3, fd.sole) - infos[fi].com;
            f.* = .{ .body = @intCast(fi), .frame = .{ .origin = local }, .start = world.of(s.bodies.items[fi], local), .rotation = s.bodies.items[fi].q, .phase = fd.phase };
        }
        const plocal = @as(Vec3, gd.pelvis_point) - infos[pv].com;
        const targets = try mb.gait.generate(a, .{
            .pelvis = @intCast(pv),
            .pelvis_frame = .{ .origin = plocal },
            .pelvis_start = world.of(s.bodies.items[pv], plocal),
            .pelvis_rotation = s.bodies.items[pv].q,
            .feet = feet,
            .direction = gd.direction,
            .step_length = gd.step_length,
            .step_height = gd.step_height,
            .period = gd.period,
            .duty = gd.duty,
            .cycles = gd.cycles,
            .lead_in = gd.lead_in,
            // 骨盆按质心的 ZMP 规划走：装配好时的质心和它离地面的高度（mm、mm/s²）
            .com_start = mb.balance.centerOfMass(s.bodies.items),
            .com_height = mb.balance.centerOfMass(s.bodies.items)[2] - (d.study.ground orelse 0),
            .gravity = -d.study.gravity[2],
        });
        try s.targets.appendSlice(gpa, targets);
    }
    for (d.drivers) |dr| {
        const ji = jointIndex(d, joint_base, dr.joint) orelse {
            out.problem = try a.print("驱动的关节「{s}」不存在", .{dr.joint});
            return error.BadAssembly;
        };
        const c = s.jointCoordinates(ji);
        const k: f64 = if (dr.coordinate == .angle) std.math.pi / 180.0 else 1;
        try s.addDriver(.{ .joint = ji, .coordinate = if (dr.coordinate == .angle) .angle else .displacement, .motion = .{
            .value = (if (dr.coordinate == .angle) c.angle else c.displacement) + dr.value * k,
            .rate = dr.rate * k,
            .amplitude = dr.amplitude * k,
            .frequency = dr.frequency,
            .phase = dr.phase,
            .ease = dr.ease_in,
        } });
    }
    // 作用器：位置类的量（自由位置、目标、限位）相对装配好的位置；力和刚度换成 mm、kg、s（N = 1e3 kg·mm/s²，N·m = 1e6）
    for (d.actuators) |ad| {
        const ji = jointIndex(d, joint_base, ad.joint) orelse {
            out.problem = try a.print("作用器的关节「{s}」不存在", .{ad.joint});
            return error.BadAssembly;
        };
        const c = s.jointCoordinates(ji);
        const angle = ad.coordinate == .angle;
        const base = if (angle) c.angle else c.displacement;
        const k: f64 = if (angle) std.math.pi / 180.0 else 1;
        const f: f64 = if (angle) 1e6 else 1e3;
        try s.addActuator(.{
            .joint = ji,
            .coordinate = if (angle) .angle else .displacement,
            .stiffness = ad.stiffness * f,
            .damping = ad.damping * f,
            .rest = base + ad.rest * k,
            .force = ad.force * f,
            .target = .{ .value = base + ad.target * k, .rate = ad.target_rate * k, .amplitude = ad.target_amplitude * k, .frequency = ad.target_frequency },
            .kp = ad.kp * f,
            .kd = ad.kd * f,
            .max_effort = ad.max_effort * f,
            .lower = if (ad.lower) |x| base + x * k else null,
            .upper = if (ad.upper) |x| base + x * k else null,
        });
    }
    try s.begin();
    out.dof = try s.degreesOfFreedom(0, true);
    // 先按 t = 0 的驱动和目标解一次（驱动带相位时 t = 0 不在装配好的位置上：原来第 0 帧是装配姿势、第 1 帧一下跳过去，
    // 差分出的加速度把 ZMP、关节力矩算飞了，M7 机甲的肘部碰到）
    if (s.drivers.items.len > 0 or s.targets.items.len > 0) {
        const r0 = try s.assemble(0);
        if (!r0.converged) {
            out.problem = try a.print("t = 0 解不出位置：驱动或目标的起点够不着（残差 {e:.2}）", .{r0.residual});
            return error.BadAssembly;
        }
    }
    const nsteps: usize = @intFromFloat(@ceil(d.study.duration / d.study.step));
    // 动力学里的步态 / 目标：不当硬约束（那样骨盆和脚是被轨迹拽着走的），而是先按运动学解出每个记录时刻各关节两边的相对转动，
    // 再从 t = 0 的姿态出发、去掉目标，由关节伺服（PD）跟踪这些参考：骨盆自由、只靠脚和地面的接触，站不站得住是算出来的（M6 的「PD 跟踪的动力学步行」）
    const tracked = d.study.mode == .dynamic and s.targets.items.len > 0;
    var balancer: ?Balancer = if (tracked) try trackTargets(gpa, a, &s, d, infos, joint_base, nsteps, out) else null;
    // 跑：每隔 step 记一帧
    var frames: std.ArrayList(Frame) = .empty;
    const efforts = try a.alloc(f64, s.drivers.items.len);
    @memset(efforts, 0);
    const act_efforts = try a.alloc(f64, s.actuators.items.len);
    @memset(act_efforts, 0);
    // 运动学：前两帧的姿态，外推当下一帧的初值（牛顿迭代少一半以上）
    const prev = try a.alloc([2]mb.Body, s.bodies.items.len);
    for (0..nsteps + 1) |k| {
        const t = @as(f64, @floatFromInt(k)) * d.study.step;
        var err: f64 = 0;
        if (k > 0) switch (d.study.mode) {
            .kinematic => {
                if (k >= 2) {
                    for (s.bodies.items, prev) |*b, p| {
                        b.p = p[1].p * pose.splat(2) - p[0].p;
                        b.q = pose.normalize(pose.mul(pose.mul(p[1].q, pose.conj(p[0].q)), p[1].q));
                    }
                    s.updateAngles();
                }
                const r = try s.assemble(t);
                if (!r.converged) {
                    out.problem = try a.print("t = {d:.3} s 解不出位置（机构卡死或驱动超出行程）", .{t});
                    break;
                }
                err = r.residual;
            },
            .dynamic => {
                // 积分步长不超过 1 ms，记录间隔里走几步
                const sub: usize = @max(1, @as(usize, @intFromFloat(@ceil(d.study.step / 1e-3))));
                const h = d.study.step / @as(f64, @floatFromInt(sub));
                for (0..sub) |i| {
                    const ti = t - d.study.step + @as(f64, @floatFromInt(i)) * h;
                    if (balancer) |*bl| bl.update(&s, ti);
                    var r = try mb.dynamics.step(&s, ti, h, .{});
                    defer r.deinit(gpa);
                    err = @max(err, r.drift);
                    for (efforts, r.efforts, s.drivers.items) |*e, x, dr| e.* = x / (if (dr.coordinate == .angle) @as(f64, 1e6) else 1e3);
                    for (act_efforts, r.actuator_efforts, s.actuators.items) |*e, x, ac| e.* = x / (if (ac.coordinate == .angle) @as(f64, 1e6) else 1e3);
                }
            },
        };
        var fr = try snapshot(a, &s, infos, t, efforts);
        fr.actuator_efforts = try a.dupe(f64, act_efforts);
        fr.constraint_error = err;
        const coords = try a.alloc([2]f64, d.joints.len);
        for (coords, joint_base..) |*c, ji| {
            const q = s.jointCoordinates(@intCast(ji));
            c.* = .{ q.angle, q.displacement };
        }
        fr.joints = coords;
        try frames.append(a, fr);
        for (prev, s.bodies.items) |*p, b| p.* = .{ p[1], b };
    }
    out.frames = frames.items;
    // 哪些关节有电机（锁死、传全部分量）：有目标、步态的（人形、腿）除了被动关节都有；有作用器的有。
    // 有驱动的关节不锁：驱动那一行出力（也锁上时两者冗余，最小范数把电机力矩分掉一半）
    const lock = try a.alloc(bool, s.joints.items.len);
    @memset(lock, s.targets.items.len > 0 or tracked);
    for (d.joints, joint_base..) |jd, ji| if (jd.passive) {
        lock[ji] = false;
    };
    for (s.actuators.items) |ac| lock[ac.joint] = true;
    for (s.drivers.items) |dr| lock[dr.joint] = false;
    try jointReport(gpa, a, &s, infos, frames.items, joint_base, lock, d.study.mode == .kinematic, out);
    try interference(gpa, a, d, meshes, out.part_body, frames.items, out);
}

/// 重叠体积不到较小那个零件体积的这个比例的算贴着（接触）、不报：网格的弦和曲面有偏差，贴着转的齿面（内齿圈的齿面
/// 朝行星轮是凹的，弦会鼓进对方）会有十万分之几的假重叠（行星示例：0.0225 mm³ 对零件 9700 mm³）
pub const contact_ratio = 1e-5;

/// 每对零件最多算几帧的重叠体积（见 interference）
const volume_samples = 8;

/// 干涉的查法（算例每帧、视口里拖机构时每步都用）：各体的网格（f64、体坐标）和 BVH 建一次，某个姿态下先用零件网格的包围盒
/// （体坐标的八个角变换过去）筛，重叠的再用两个体的 BVH 按相对变换查有没有相交的三角形（cad.mesh.analyze.intersects）；
/// 有关节直接连着的两个零件跳过（关节处本来就贴着）。只答「表面相交了没有」，重叠体积另算（overlapVolume）。
/// 网格拷一份：拖机构时它活得比一次建模的结果久也不怕
pub const ClashCheck = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    part_body: []const usize,
    /// 有关节连着的对（np × np）
    linked: []bool,
    /// 各零件网格在体坐标里的包围盒、当前姿态下的世界包围盒
    local: [][2][3]f64,
    world: [][2][3]f64,
    body_mesh: []math.TriMesh,
    body_bvh: []cad.mesh.analyze.Bvh,

    pub fn init(gpa: Allocator, d: *const Assembly, meshes: []const Mesh, part_body: []const usize) !ClashCheck {
        var c: ClashCheck = .{ .gpa = gpa, .arena = .init(gpa), .part_body = &.{}, .linked = &.{}, .local = &.{}, .world = &.{}, .body_mesh = &.{}, .body_bvh = &.{} };
        errdefer c.deinit();
        const a = c.arena.allocator();
        const np = part_body.len;
        c.part_body = try a.dupe(usize, part_body);
        c.linked = try a.alloc(bool, np * np);
        @memset(c.linked, false);
        for (d.joints) |j| {
            const bi = findName(Part, d.parts, j.b) orelse continue;
            const ai = if (j.a) |n| findName(Part, d.parts, n) orelse continue else continue;
            if (ai >= np or bi >= np) continue;
            c.linked[ai * np + bi] = true;
            c.linked[bi * np + ai] = true;
        }
        c.local = try a.alloc([2][3]f64, np);
        c.world = try a.alloc([2][3]f64, np);
        for (c.local, part_body) |*bx, body| {
            bx.* = .{ @splat(std.math.inf(f64)), @splat(-std.math.inf(f64)) };
            for (meshes[body].positions) |p| for (0..3) |k| {
                bx[0][k] = @min(bx[0][k], p[k]);
                bx[1][k] = @max(bx[1][k], p[k]);
            };
        }
        c.body_mesh = try a.alloc(math.TriMesh, meshes.len);
        c.body_bvh = try a.alloc(cad.mesh.analyze.Bvh, meshes.len);
        @memset(c.body_bvh, .{});
        for (meshes, c.body_mesh, c.body_bvh) |src, *dst, *bvh| {
            const vs = try a.alloc([3]f64, src.positions.len);
            for (vs, src.positions) |*v, p| v.* = .{ p[0], p[1], p[2] };
            dst.* = .{ .vertices = vs, .triangles = try a.dupe([3]u32, src.triangles) };
            bvh.* = try cad.mesh.analyze.Bvh.build(gpa, dst.*);
        }
        return c;
    }

    pub fn deinit(c: *ClashCheck) void {
        for (c.body_bvh) |*b| b.deinit(c.gpa);
        c.arena.deinit();
    }

    /// 姿态 p 下表面相交的零件对（i < k），追加到 out（gpa）
    pub fn touching(c: *ClashCheck, p: Pose, out: *std.ArrayList([2]usize)) !void {
        const np = c.part_body.len;
        if (p.positions.len != np) return;
        for (c.world, c.local, 0..) |*w, bx, i| {
            w.* = .{ @splat(std.math.inf(f64)), @splat(-std.math.inf(f64)) };
            for (0..8) |corner| {
                const q: Vec3 = .{ bx[corner & 1][0], bx[(corner >> 1) & 1][1], bx[(corner >> 2) & 1][2] };
                const x: [3]f64 = @as(Vec3, p.positions[i]) + pose.rotate(p.rotations[i], q);
                for (0..3) |k| {
                    w[0][k] = @min(w[0][k], x[k]);
                    w[1][k] = @max(w[1][k], x[k]);
                }
            }
        }
        for (0..np) |i| for (i + 1..np) |k| {
            if (c.linked[i * np + k]) continue;
            const wi = c.world[i];
            const wk = c.world[k];
            if (wi[1][0] < wk[0][0] or wk[1][0] < wi[0][0] or wi[1][1] < wk[0][1] or wk[1][1] < wi[0][1] or wi[1][2] < wk[0][2] or wk[1][2] < wi[0][2]) continue;
            // k 的体坐标 → i 的体坐标
            const qi_inv = pose.conj(p.rotations[i]);
            const q = pose.mul(qi_inv, p.rotations[k]);
            const rel: math.Mat3x4d = .{ .cols = .{ pose.rotate(q, .{ 1, 0, 0 }), pose.rotate(q, .{ 0, 1, 0 }), pose.rotate(q, .{ 0, 0, 1 }), pose.rotate(qi_inv, @as(Vec3, p.positions[k]) - @as(Vec3, p.positions[i])) } };
            const bi = c.part_body[i];
            const bk = c.part_body[k];
            if (try cad.mesh.analyze.intersects(c.gpa, c.body_mesh[bi], &c.body_bvh[bi], c.body_mesh[bk], &c.body_bvh[bk], rel)) try out.append(c.gpa, .{ i, k });
        };
    }

    /// 姿态 p 下零件 i、k 重叠部分的体积（mm³，overlapVolume）；网格不封闭、求不了时 null
    pub fn overlap(c: *ClashCheck, p: Pose, i: usize, k: usize) !?f64 {
        var meshes: [2]math.TriMesh = undefined;
        var bufs: [2][][3]f64 = .{ &.{}, &.{} };
        defer for (bufs) |b| c.gpa.free(b);
        for ([2]usize{ i, k }, &meshes, &bufs) |pi, *m, *buf| {
            const src = c.body_mesh[c.part_body[pi]];
            buf.* = try c.gpa.alloc([3]f64, src.vertices.len);
            for (buf.*, src.vertices) |*o, v| o.* = @as(Vec3, p.positions[pi]) + pose.rotate(p.rotations[pi], v);
            m.* = .{ .vertices = buf.*, .triangles = src.triangles };
        }
        return overlapVolume(c.gpa, meshes[0], meshes[1]);
    }

};

/// 干涉检查：每帧按 ClashCheck 查哪些零件表面相交，
/// 每对记第一次碰上的时刻（表面相交才算碰上；一开始就整个包在另一个里面的不报）和之后重叠最多的体积，只是贴着的不报。
/// 体积用 csg 求交，贵（行星示例一帧一对几十毫秒）：只在表面相交的帧算，每对最多抽 volume_samples 帧（第一次碰上那帧必算，
/// 之后隔 frames.len / volume_samples 帧算一次），所以最大体积和它的时刻是抽样的近似
fn interference(gpa: Allocator, a: Allocator, d: *const Assembly, meshes: []const Mesh, part_body: []const usize, frames: []const Frame, out: *Result) !void {
    const np = part_body.len;
    if (np < 2 or frames.len == 0) return;
    var check = try ClashCheck.init(gpa, d, meshes, part_body);
    defer check.deinit();
    // 每对零件在 list 里的下标（还没碰上时 null）
    const clash_of = try a.alloc(?u32, np * np);
    @memset(clash_of, null);
    var list: std.ArrayList(Clash) = .empty;
    var pairs: std.ArrayList([2]usize) = .empty;
    defer pairs.deinit(gpa);
    const stride = @max(1, frames.len / volume_samples);
    for (frames, 0..) |*f, fi| {
        pairs.clearRetainingCapacity();
        try check.touching(f.placement(), &pairs);
        for (pairs.items) |pr| {
            const i = pr[0];
            const k = pr[1];
            const ci: u32 = clash_of[i * np + k] orelse blk: {
                try list.append(a, .{ .a = i, .b = k, .t = f.t, .worst_t = f.t });
                clash_of[i * np + k] = @intCast(list.items.len - 1);
                break :blk @intCast(list.items.len - 1);
            };
            const c = &list.items[ci];
            if (c.t != f.t and fi % stride != 0) continue;
            // 碰上了：记抽到的帧里最大的重叠体积
            if (try check.overlap(f.placement(), i, k)) |v| if (c.volume == null or v > c.volume.?) {
                c.volume = v;
                c.worst_t = f.t;
            };
        }
    }
    // 只是贴着的去掉（体积求不出来的留着：宁可多报）
    var kept: usize = 0;
    for (list.items) |c| {
        if (c.volume) |v| if (v <= contact_ratio * @min(out.part_volume[c.a], out.part_volume[c.b])) continue;
        list.items[kept] = c;
        kept += 1;
    }
    out.clashes = list.items[0..kept];
}

/// 两个封闭网格（世界坐标）重叠部分的体积：焊合重复的点后交给 physics.csg 求交；不是流形（不封闭）时 null
fn overlapVolume(gpa: Allocator, ma: math.TriMesh, mk: math.TriMesh) !?f64 {
    const wa = try cad.mesh.tessellate.weld(gpa, ma);
    defer wa.free(gpa);
    const wk = try cad.mesh.tessellate.weld(gpa, mk);
    defer wk.free(gpa);
    var pa = try csg.Manifold.fromTriMesh(gpa, wa);
    defer pa.deinit();
    var pk = try csg.Manifold.fromTriMesh(gpa, wk);
    defer pk.deinit();
    if (pa.status() != .no_error or pk.status() != .no_error) return null;
    var x = try pa.boolean(&pk, .intersect);
    defer x.deinit();
    return if (x.status() == .no_error) x.volume() else null;
}

/// 这一帧的平衡：着地的接触点（离地不到 1 mm）的凸包、ZMP、裕度
fn balanceOf(a: Allocator, s: *const mb.System, accel: []const mb.inverse.Accel, gz: f64) !Balance {
    const bal = mb.balance;
    var pts: std.ArrayList(bal.Point) = .empty;
    for (s.contacts.items) |ct| {
        const b = s.bodies.items[ct.body];
        const c = b.p + pose.rotate(b.q, ct.local);
        if (c[2] - ct.radius - gz < 1) try pts.append(a, .{ c[0], c[1] });
    }
    const buf = try a.alloc(bal.Point, pts.items.len + 1);
    const hull = bal.convexHull(pts.items, buf);
    const com = bal.centerOfMass(s.bodies.items);
    const z = bal.zmp(s.bodies.items, accel, s.gravity, gz);
    return .{ .com = com, .zmp = z, .support = hull, .margin = if (z) |p| bal.margin(p, hull) else -std.math.inf(f64) };
}

/// 关节力矩报告（逆动力学）：按记录的帧做差分得到各刚体的速度、加速度，接触球离地不到 1 mm 的刚体当支撑（焊在地面上），
/// 每帧解一次各关节的力和力矩，记进帧里，再取整段的峰值。动力学算例也一样（记录间隔里的冲击被抹平）
fn jointReport(gpa: Allocator, a: Allocator, s: *mb.System, infos: []const PartInfo, frames: []Frame, joint_base: usize, lock: []const bool, kinematic: bool, out: *Result) !void {
    const n = frames.len;
    const nj = s.joints.items.len - joint_base;
    const peaks = try a.alloc(Peak, nj);
    @memset(peaks, .{});
    out.peaks = peaks;
    if (n < 3 or nj == 0) return;
    const com = struct {
        fn f(fr: *const Frame, info: PartInfo, i: usize) Vec3 {
            return @as(Vec3, fr.positions[i]) + pose.rotate(fr.rotations[i], info.com);
        }
    }.f;
    const accel = try a.alloc(mb.inverse.Accel, s.bodies.items.len);
    var support: std.ArrayList(u32) = .empty;
    var cache: mb.inverse.Cache = .{};
    defer cache.deinit(gpa);
    for (frames, 0..) |*fr, k| {
        // 中心差分（两头用相邻的那一帧的）
        const c = std.math.clamp(k, 1, n - 2);
        const f0 = &frames[c - 1];
        const f1 = &frames[c];
        const f2 = &frames[c + 1];
        const h1 = f1.t - f0.t;
        const h2 = f2.t - f1.t;
        for (s.bodies.items, infos, accel, 0..) |*b, info, *acc, i| {
            const v1 = (com(f1, info, i) - com(f0, info, i)) / pose.splat(h1);
            const v2 = (com(f2, info, i) - com(f1, info, i)) / pose.splat(h2);
            const w1 = pose.log(pose.mul(f1.rotations[i], pose.conj(f0.rotations[i]))) / pose.splat(h1);
            const w2 = pose.log(pose.mul(f2.rotations[i], pose.conj(f1.rotations[i]))) / pose.splat(h2);
            const hm = pose.splat((h1 + h2) / 2);
            acc.* = .{ .lin = (v2 - v1) / hm, .ang = (w2 - w1) / hm };
            b.p = com(fr, info, i);
            b.q = fr.rotations[i];
            // 这一帧的速度：在 c 帧的两段之间按这帧的位置插（k 是两头时取一侧的）
            b.v = if (k < c) v1 else if (k > c) v2 else (v1 + v2) / pose.splat(2);
            b.w = if (k < c) w1 else if (k > c) w2 else (w1 + w2) / pose.splat(2);
        }
        // 支撑：接触球离地不到 1 mm 的刚体（算例没设地面高度时按 z = 0：运动学算例用不着地面，忘了写就没有支撑、报告全是错的：实际碰到）
        support.clearRetainingCapacity();
        const gz = s.ground orelse 0;
        for (s.contacts.items) |ct| {
            const b = s.bodies.items[ct.body];
            if ((b.p + pose.rotate(b.q, ct.local))[2] - ct.radius - gz < 1) {
                if (std.mem.findScalar(u32, support.items, ct.body) == null) try support.append(a, ct.body);
            }
        }
        if (s.contacts.items.len > 0) {
            const b = try balanceOf(a, s, accel, gz);
            fr.balance = b;
            if (out.min_margin == null or b.margin < out.min_margin.?.margin) out.min_margin = .{ .margin = b.margin, .t = fr.t };
        }
        var res = try mb.inverse.jointLoads(gpa, s, fr.t, accel, .{ .lock = lock, .support = support.items, .cache = &cache });
        defer res.deinit(gpa);
        const loads = res.loads;
        // 约束托不住这个运动：说清楚（只报第一帧）
        if (res.imbalance > 0.01 and out.problem == null) {
            out.problem = try a.print("关节力矩报告：t = {d:.2} s 时力不平衡（{d:.0}%）：没有支撑或支撑不够（接触球不着地、没固定的零件、关节没有电机 / 驱动），这时的载荷不可信", .{ fr.t, res.imbalance * 100 });
        }
        // mm、kg、s 换成 N、N·m
        const doc_loads = try a.alloc(Load, nj);
        for (doc_loads, loads[joint_base..], peaks, s.joints.items[joint_base..]) |*o, l, *pk, jt| {
            o.* = .{ .force = @as(Vec3, l.force) / pose.splat(1e3), .moment = @as(Vec3, l.moment) / pose.splat(1e6), .axial_force = l.axial_force / 1e3 };
            pk.force = @max(pk.force, o.forceMagnitude());
            pk.axial = @max(pk.axial, @abs(o.axial()));
            pk.moment = @max(pk.moment, o.momentMagnitude());
            pk.thrust = @max(pk.thrust, @abs(o.axial_force));
            // 关节的相对速度（a 侧坐标系的 z 轴上）和功率
            const bb = &s.bodies.items[jt.b];
            const ba: ?*const mb.Body = if (jt.a) |ai| &s.bodies.items[ai] else null;
            const qa = if (ba) |x| x.q else pose.identity;
            const fa = pose.mul(qa, jt.frame_a.rotation);
            const z = pose.rotate(fa, .{ 0, 0, 1 });
            const pt = bb.p + pose.rotate(bb.q, jt.frame_b.origin);
            const vb = bb.v + pose.cross(bb.w, pt - bb.p);
            const va: Vec3 = if (ba) |x| x.v + pose.cross(x.w, pt - x.p) else .{ 0, 0, 0 };
            const wrel = bb.w - (if (ba) |x| x.w else Vec3{ 0, 0, 0 });
            const v_axial = pose.dot(vb - va, z) / 1e3; // m/s
            const w_axial = pose.dot(wrel, z);
            const power = @abs(o.axial_force * v_axial + pose.dot(o.moment, pose.rotate(pose.conj(fa), wrel)));
            const speed, const level = if (jt.kind.hasAngle()) .{ @abs(w_axial), o.axial() } else if (jt.kind == .slider) .{ @abs(v_axial), o.axial_force } else .{ pose.len(wrel), o.momentMagnitude() };
            pk.speed = @max(pk.speed, speed);
            pk.power = @max(pk.power, power);
            pk.rms += level * level; // 先累加平方，最后除帧数开方
        }
        fr.loads = doc_loads;
        // 运动学算例没有积分出的驱动力：用逆动力学的沿轴力矩 / 力填上（原来时间轴上全是 0，M7 看机甲时发现）
        if (kinematic) {
            const eff = try a.alloc(f64, s.drivers.items.len);
            for (eff, s.drivers.items) |*e, d| {
                const l = if (d.joint >= joint_base) doc_loads[d.joint - joint_base] else Load{};
                e.* = if (d.coordinate == .angle) l.axial() else l.axial_force;
            }
            fr.efforts = eff;
        }
    }
    for (peaks) |*pk| pk.rms = @sqrt(pk.rms / @as(f64, @floatFromInt(n)));
}

/// 按帧的一个量 x（时刻 t）对时间的一阶、二阶导数：中心差分（帧间隔不匀也对），两头的帧是 null。曲线用（a 分配）
pub fn derivatives(a: Allocator, t: []const f64, x: []const f64) !struct { v: []?f64, acc: []?f64 } {
    const n = @min(t.len, x.len);
    const v = try a.alloc(?f64, n);
    const acc = try a.alloc(?f64, n);
    @memset(v, null);
    @memset(acc, null);
    if (n < 3) return .{ .v = v, .acc = acc };
    for (1..n - 1) |k| {
        const h0 = t[k] - t[k - 1];
        const h1 = t[k + 1] - t[k];
        if (!(h0 > 0 and h1 > 0)) continue;
        const s0 = (x[k] - x[k - 1]) / h0;
        const s1 = (x[k + 1] - x[k]) / h1;
        // 不匀的三点公式：两段斜率按对边的长度加权（二次插值在中点的导数）
        v[k] = (s0 * h1 + s1 * h0) / (h0 + h1);
        acc[k] = 2 * (s1 - s0) / (h0 + h1);
    }
    return .{ .v = v, .acc = acc };
}

test "装配：曲线的中心差分——x = t² 的速度是 2t、加速度是 2（帧间隔不匀也对），两头是 null" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const t = [_]f64{ 0, 0.1, 0.3, 0.4, 0.7 };
    var x: [5]f64 = undefined;
    for (&x, t) |*xi, ti| xi.* = ti * ti;
    const d = try derivatives(arena.allocator(), &t, &x);
    try std.testing.expect(d.v[0] == null and d.acc[4] == null);
    for (1..4) |k| {
        try std.testing.expectApproxEqAbs(2 * t[k], d.v[k].?, 1e-12);
        try std.testing.expectApproxEqAbs(@as(f64, 2), d.acc[k].?, 1e-9);
    }
}

/// 记下各零件体坐标系的姿态（质心位置减去转过去的质心偏移）
fn snapshot(a: Allocator, s: *const mb.System, infos: []const PartInfo, t: f64, efforts: []const f64) !Frame {
    const positions = try a.alloc([3]f64, infos.len);
    const rotations = try a.alloc(pose.Quat, infos.len);
    for (s.bodies.items, infos, positions, rotations) |b, info, *p, *r| {
        p.* = b.p - pose.rotate(b.q, info.com);
        r.* = b.q;
    }
    // 能量：mm、kg 的单位换成焦耳（÷ 1e6）
    return .{ .t = t, .positions = positions, .rotations = rotations, .efforts = try a.dupe(f64, efforts), .energy = s.energy() / 1e6 };
}

/// 零件的姿态写成列主序的 4×4 变换（给渲染）
pub fn transform(f: Pose, part: usize) [16]f32 {
    const m = pose.matrix(f.rotations[part]);
    const p = f.positions[part];
    var out: [16]f32 = undefined;
    for (0..3) |c| {
        for (0..3) |r| out[c * 4 + r] = @floatCast(m[r][c]);
        out[c * 4 + 3] = 0;
    }
    out[12] = @floatCast(p[0]);
    out[13] = @floatCast(p[1]);
    out[14] = @floatCast(p[2]);
    out[15] = 1;
    return out;
}

// ─── 测试 ───

const testing = std.testing;

/// 测试用的长方体网格（[lo, hi]，外法向；回放、拖动的测试也用）
pub fn boxMesh(a: Allocator, lo: [3]f32, hi: [3]f32) !Mesh {
    const p = try a.alloc([3]f32, 8);
    for (p, 0..) |*x, i| x.* = .{ if (i & 1 != 0) hi[0] else lo[0], if (i & 2 != 0) hi[1] else lo[1], if (i & 4 != 0) hi[2] else lo[2] };
    const t = try a.dupe([3]u32, &.{
        .{ 0, 2, 1 }, .{ 1, 2, 3 }, .{ 4, 5, 6 }, .{ 5, 7, 6 }, .{ 0, 1, 4 }, .{ 1, 5, 4 },
        .{ 2, 6, 3 }, .{ 3, 6, 7 }, .{ 0, 4, 2 }, .{ 2, 4, 6 }, .{ 1, 3, 5 }, .{ 3, 7, 5 },
    });
    return .{ .positions = p, .triangles = t };
}

test "装配：视口里拖零件——拖曲柄的末端转 90°，滑块跟着走、关节保持；拉到够不着的地方停在最近处，固定的导轨不动" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 曲柄 100（绕 y 转）、连杆 300、滑块沿 x；导轨固定
    const meshes = [_]Mesh{ try boxMesh(a, .{ 0, -5, -5 }, .{ 100, 5, 5 }), try boxMesh(a, .{ 0, 5, -5 }, .{ 300, 15, 5 }), try boxMesh(a, .{ -10, 15, -10 }, .{ 10, 25, 10 }), try boxMesh(a, .{ 150, 15, -20 }, .{ 450, 25, -12 }) };
    const names = [_][]const u8{ "曲柄", "连杆", "滑块", "导轨" };
    const d: Assembly = .{
        .parts = &.{ .{ .name = "曲柄", .body = "曲柄" }, .{ .name = "连杆", .body = "连杆", .position = .{ 100, 0, 0 } }, .{ .name = "滑块", .body = "滑块", .position = .{ 400, 0, 0 } }, .{ .name = "导轨", .body = "导轨", .grounded = true } },
        .joints = &.{
            .{ .name = "主轴", .kind = .revolute, .b = "曲柄", .axis_a = .{ 0, 1, 0 }, .axis_b = .{ 0, 1, 0 } },
            .{ .name = "曲柄销", .kind = .revolute, .a = "曲柄", .b = "连杆", .origin_a = .{ 100, 0, 0 }, .axis_a = .{ 0, 1, 0 }, .axis_b = .{ 0, 1, 0 } },
            .{ .name = "滑块销", .kind = .revolute, .a = "连杆", .b = "滑块", .origin_a = .{ 300, 0, 0 }, .axis_a = .{ 0, 1, 0 }, .axis_b = .{ 0, 1, 0 } },
            .{ .name = "导轨滑动", .kind = .slider, .a = "导轨", .b = "滑块", .axis_a = .{ 1, 0, 0 }, .axis_b = .{ 1, 0, 0 } },
        },
    };
    // 曲柄末端 (100, 0, 0) 拉到 (0, 0, 100)：绕 y 转 90°（x 轴转到 -z 是正向，这里往 +z 拉）
    const p1 = try drag(testing.allocator, a, &d, &names, &meshes, null, 0, .{ 100, 0, 0 }, .{ 0, 0, 100 });
    const tip = @as(Vec3, p1.positions[0]) + pose.rotate(p1.rotations[0], .{ 100, 0, 0 });
    try testing.expectApproxEqAbs(@as(f64, 0), tip[0], 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 100), tip[2], 1e-6);
    // 滑块在 x = √(300² - 100²)（曲柄竖直时），还在导轨上（z = 0）
    try testing.expectApproxEqAbs(@sqrt(300.0 * 300.0 - 100.0 * 100.0), p1.positions[2][0], 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 0), p1.positions[2][2], 1e-6);
    // 接着拖：拉到够不着的 (300, 0, 0)：关节照样严格满足（末端在半径 100 的圆上），末端停在 (100, 0, 0) 附近
    //（先按最小二乘靠过去再只按关节投回去，不是严格的最近点：差 1% 以内）
    const p2 = try drag(testing.allocator, a, &d, &names, &meshes, p1, 0, .{ 100, 0, 0 }, .{ 300, 0, 0 });
    const tip2 = @as(Vec3, p2.positions[0]) + pose.rotate(p2.rotations[0], .{ 100, 0, 0 });
    try testing.expectApproxEqAbs(@as(f64, 100), std.math.hypot(tip2[0], tip2[2]), 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 100), tip2[0], 1);
    // 滑块还在导轨上、连杆长度不变
    try testing.expectApproxEqAbs(@as(f64, 0), p2.positions[2][2], 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 300), std.math.hypot(p2.positions[2][0] - tip2[0], p2.positions[2][2] - tip2[2]), 1e-6);
    // 固定的导轨始终在原处
    for (p2.positions[3]) |x| try testing.expectApproxEqAbs(@as(f64, 0), x, 1e-9);
}

test "装配：电机速度控制（作用器只给 kd 和目标速度）把飞轮带到 360°/s，能量 = ½ I ω²，约束误差记下来且很小" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 飞轮 100 × 100 × 10 mm（钢 0.785 kg，I_z = m (a² + b²) / 12），绕竖直的 z 轴转（重力不出力矩）
    const meshes = [_]Mesh{try boxMesh(a, .{ -50, -50, -5 }, .{ 50, 50, 5 })};
    const names = [_][]const u8{"飞轮"};
    const d: Assembly = .{
        .parts = &.{.{ .name = "飞轮", .body = "飞轮" }},
        .joints = &.{.{ .name = "轴", .kind = .revolute, .b = "飞轮" }},
        // kd 0.01 N·m·s/rad：时间常数 I / kd ≈ 0.13 s
        .actuators = &.{.{ .joint = "轴", .target_rate = 360, .kd = 0.01 }},
        .study = .{ .mode = .dynamic, .duration = 1.2, .step = 0.01 },
    };
    var r = try run(testing.allocator, &d, &names, &meshes);
    defer r.deinit();
    try testing.expect(r.problem == null);
    const f1 = r.frames[r.frames.len - 1];
    const f0 = r.frames[r.frames.len - 2];
    const turn = struct {
        fn z(q: pose.Quat) f64 {
            return 2 * std.math.atan2(q[3], q[0]);
        }
    }.z;
    var dth = turn(f1.rotations[0]) - turn(f0.rotations[0]);
    if (dth < -std.math.pi) dth += std.math.tau;
    const w = dth / (f1.t - f0.t);
    try testing.expectApproxEqRel(@as(f64, std.math.tau), w, 0.02);
    const mass: f64 = 100.0 * 100 * 10 * 7.85e-6;
    const inertia = mass * (0.1 * 0.1 + 0.1 * 0.1) / 12; // kg·m²
    try testing.expectApproxEqRel(0.5 * inertia * std.math.tau * std.math.tau, f1.energy, 0.05);
    for (r.frames[1..]) |f| try testing.expect(f.constraint_error < 1e-3);
}

test "装配：PD 作用器把一根水平伸出的臂转到 30° 托住（动力学），出力 ≈ 重力矩；运动学算例里作用器不出力" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 臂 200 × 20 × 20 mm（钢，约 0.628 kg），绕 y 轴的转动关节在原点
    const meshes = [_]Mesh{try boxMesh(a, .{ 0, -10, -10 }, .{ 200, 10, 10 })};
    const names = [_][]const u8{"臂"};
    var d: Assembly = .{
        .parts = &.{.{ .name = "臂", .body = "臂" }},
        .joints = &.{.{ .name = "肩", .kind = .revolute, .b = "臂", .axis_a = .{ 0, -1, 0 }, .axis_b = .{ 0, -1, 0 } }},
        // 绕 -y 转正角是抬起（x 往 +z 转）；kp 500 N·m/rad、kd 20
        .actuators = &.{.{ .joint = "肩", .target = 30, .kp = 500, .kd = 20 }},
        .study = .{ .mode = .dynamic, .duration = 1.5, .step = 0.01 },
    };
    var r = try run(testing.allocator, &d, &names, &meshes);
    defer r.deinit();
    try testing.expect(r.problem == null);
    const last = r.frames[r.frames.len - 1];
    // 末端（体坐标 (200, 0, 0)）抬到 sin 30° × 200 = 100 mm 左右（静差 = 重力矩 / kp，很小）
    const tip = last.positions[0] + pose.rotate(last.rotations[0], .{ 200, 0, 0 });
    try testing.expectApproxEqAbs(@as(f64, 100), tip[2], 3);
    // 出力 ≈ m g (L/2) cos 30°
    const mass = 200.0 * 20 * 20 * 7.85e-6;
    try testing.expectApproxEqRel(mass * 9.81 * 0.1 * @cos(std.math.pi / 6.0), last.actuator_efforts[0], 0.05);
    d.study.mode = .kinematic;
    var kin = try run(testing.allocator, &d, &names, &meshes);
    defer kin.deinit();
    try testing.expectEqual(@as(f64, 0), kin.frames[kin.frames.len - 1].actuator_efforts[0]);
}

test "装配：干涉检查——滑块朝固定方块走，间隙走完之后报出第一次碰上的时刻；有关节连着的不报" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const meshes = [_]Mesh{ try boxMesh(a, .{ 0, 0, 0 }, .{ 10, 10, 10 }), try boxMesh(a, .{ 0, 0, 0 }, .{ 10, 10, 10 }) };
    const names = [_][]const u8{ "块", "滑块" };
    const d: Assembly = .{
        .parts = &.{ .{ .name = "块", .body = "块", .grounded = true }, .{ .name = "滑块", .body = "滑块", .position = .{ 20, 0, 0 } } },
        // 滑块沿 -x 以 100 mm/s 走：10 mm 的间隙 0.1 s 走完
        .joints = &.{.{ .name = "滑轨", .kind = .slider, .b = "滑块", .axis_a = .{ -1, 0, 0 }, .axis_b = .{ -1, 0, 0 } }},
        .drivers = &.{.{ .joint = "滑轨", .coordinate = .displacement, .rate = 100 }},
        .study = .{ .duration = 0.3, .step = 0.02 },
    };
    var r = try run(testing.allocator, &d, &names, &meshes);
    defer r.deinit();
    try testing.expect(r.problem == null);
    try testing.expectEqual(@as(usize, 1), r.clashes.len);
    // 贴上的那一刻（0.1 s，浮点上已经重叠一点点）起报
    try testing.expect(r.clashes[0].t >= 0.1 - 1e-9 and r.clashes[0].t <= 0.12 + 1e-9);
    // 干涉体积（csg 求交）：0.2 s 时滑块走了 20 mm，和方块整个重合，10³
    try testing.expectApproxEqRel(@as(f64, 1000), r.clashes[0].volume.?, 1e-6);
    try testing.expectApproxEqAbs(@as(f64, 0.2), r.clashes[0].worst_t, 1e-9);
    // 两个零件用关节连着时不报（关节处本来就贴着）
    var d2 = d;
    d2.joints = &.{ d.joints[0], .{ .name = "连着", .kind = .distance, .a = "块", .b = "滑块", .distance = 20 } };
    d2.drivers = &.{};
    var r2 = try run(testing.allocator, &d2, &names, &meshes);
    defer r2.deinit();
    try testing.expectEqual(@as(usize, 0), r2.clashes.len);
}

test "装配：曲柄滑块（零件引用体、关节按零件坐标），运动学转一圈滑块位置对解析式；动力学的驱动力矩不是 0" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 曲柄 100 长（沿 x，从原点起）、连杆 300 长、滑块
    const meshes = [_]Mesh{
        try boxMesh(a, .{ 0, -5, -5 }, .{ 100, 5, 5 }),
        try boxMesh(a, .{ 0, -5, -5 }, .{ 300, 5, 5 }),
        try boxMesh(a, .{ -20, -10, -10 }, .{ 20, 10, 10 }),
    };
    const names = [_][]const u8{ "曲柄", "连杆", "滑块" };
    var d: Assembly = .{
        .parts = &.{
            .{ .name = "曲柄", .body = "曲柄" },
            .{ .name = "连杆", .body = "连杆", .position = .{ 100, 0, 0 } },
            .{ .name = "滑块", .body = "滑块", .position = .{ 400, 0, 0 } },
        },
        .joints = &.{
            .{ .name = "主轴", .kind = .revolute, .b = "曲柄", .axis_a = .{ 0, 1, 0 }, .axis_b = .{ 0, 1, 0 } },
            .{ .name = "曲柄销", .kind = .revolute, .a = "曲柄", .b = "连杆", .origin_a = .{ 100, 0, 0 }, .axis_a = .{ 0, 1, 0 }, .axis_b = .{ 0, 1, 0 } },
            .{ .name = "滑块销", .kind = .revolute, .a = "连杆", .b = "滑块", .origin_a = .{ 300, 0, 0 }, .axis_a = .{ 0, 1, 0 }, .axis_b = .{ 0, 1, 0 } },
            .{ .name = "导轨", .kind = .slider, .b = "滑块", .axis_a = .{ 1, 0, 0 }, .axis_b = .{ 1, 0, 0 } },
        },
        .drivers = &.{.{ .joint = "主轴", .rate = 360 }},
        .study = .{ .duration = 1, .step = 0.05 },
    };
    var r = try run(testing.allocator, &d, &names, &meshes);
    defer r.deinit();
    try testing.expect(r.problem == null);
    try testing.expectEqual(@as(usize, 1), r.mobility);
    try testing.expectEqual(@as(usize, 0), r.dof);
    try testing.expectEqual(@as(usize, 21), r.frames.len);
    for (r.frames) |f| {
        // 曲柄绕 +y 转 θ = 2πt：曲柄端在 (100 cosθ, 0, -100 sinθ)，滑块的 x = 100 cosθ + sqrt(300² - (100 sinθ)²)
        const th = std.math.tau * f.t;
        const x = 100 * @cos(th) + @sqrt(300 * 300 - 100 * 100 * @sin(th) * @sin(th));
        try testing.expectApproxEqAbs(x, f.positions[2][0], 1e-4);
    }
    // 动力学（有重力）：电机要出力矩
    d.study = .{ .mode = .dynamic, .duration = 0.2, .step = 0.02 };
    var dyn = try run(testing.allocator, &d, &names, &meshes);
    defer dyn.deinit();
    try testing.expect(dyn.problem == null);
    try testing.expect(@abs(dyn.frames[dyn.frames.len - 1].efforts[0]) > 1e-4);
    // 逆动力学：同样的运动按运动学算一遍，主轴沿轴的力矩 = 动力学里驱动要出的力矩
    d.study.mode = .kinematic;
    var kin = try run(testing.allocator, &d, &names, &meshes);
    defer kin.deinit();
    // 三者一致：逆动力学的力矩、动力学驱动出的力矩、能量收支 dE/dt ÷ ω（动力学漏了 J̇v 时差 40%：实际碰到）
    for (kin.frames[2 .. kin.frames.len - 1], dyn.frames[2 .. dyn.frames.len - 1], 2..) |kf, df, k| {
        const power = (dyn.frames[k + 1].energy - dyn.frames[k - 1].energy) / (2 * 0.02) / std.math.tau;
        try testing.expectApproxEqRel(df.efforts[0], kf.loads[0].axial(), 0.02);
        try testing.expectApproxEqRel(power, kf.loads[0].axial(), 0.02);
    }
    try testing.expect(kin.peaks[0].axial > 0.03);
    // 选型的量：曲柄按驱动的转速转（峰值速度 = 驱动转速），功率 = 力矩 × 转速的峰值附近，均方根在 0 和峰值之间
    try testing.expectApproxEqRel(std.math.tau, kin.peaks[0].speed, 0.02);
    try testing.expect(kin.peaks[0].rms > 0 and kin.peaks[0].rms <= kin.peaks[0].axial);
    try testing.expect(kin.peaks[0].power > 0 and kin.peaks[0].power <= kin.peaks[0].axial * kin.peaks[0].speed * 1.05);
    // 名字写错：说清楚
    d.joints = &.{.{ .name = "主轴", .kind = .revolute, .b = "曲柄x" }};
    var bad = try run(testing.allocator, &d, &names, &meshes);
    defer bad.deinit();
    try testing.expect(std.mem.find(u8, bad.problem.?, "曲柄x") != null);
}
