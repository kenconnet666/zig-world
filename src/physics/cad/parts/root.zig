//! 标准件生成器（mech.md 的 M6）：按标准参数直接造出实体。在建模和布尔之上一层（有的件要并起来）。
//! - gear.zig：渐开线直齿轮、内齿轮（齿圈）、齿条
//! - fastener.zig：六角头螺栓、六角螺母（标准尺寸查表）
//! - bearing.zig：深沟球轴承（内外圈 + 钢球）
//! - hydraulic.zig：液压缸的缸筒、活塞杆
//! - link.zig：连杆
//! - spring.zig：圆柱螺旋弹簧（钢丝沿螺旋线扫掠）
//! - hole.zig：孔的刀具（盲孔带钻尖、沉头、锥形沉头，按螺钉给尺寸）
//! - profile.zig：共用的坐标系、轮廓、拉伸 / 旋转
const gear = @import("gear.zig");
const fastener = @import("fastener.zig");
const bearing = @import("bearing.zig");
const hydraulic = @import("hydraulic.zig");
const link_mod = @import("link.zig");
const hole_mod = @import("hole.zig");
const spring_mod = @import("spring.zig");
pub const profile = @import("profile.zig");

pub const Gear = gear.Gear;
pub const spurGear = gear.spurGear;
pub const internalGear = gear.internalGear;
pub const Rack = gear.Rack;
pub const rack = gear.rack;
pub const Bolt = fastener.Bolt;
pub const Nut = fastener.Nut;
pub const hexBolt = fastener.hexBolt;
pub const hexNut = fastener.hexNut;
pub const standardSize = fastener.standardSize;
pub const Bearing = bearing.Bearing;
pub const ballBearing = bearing.ballBearing;
pub const HydraulicCylinder = hydraulic.Cylinder;
pub const barrel = hydraulic.barrel;
pub const rod = hydraulic.rod;
pub const Link = link_mod.Link;
pub const link = link_mod.link;
pub const Hole = hole_mod.Hole;
pub const hole = hole_mod.hole;
pub const Spring = spring_mod.Spring;
pub const spring = spring_mod.spring;

test {
    _ = gear;
    _ = fastener;
    _ = bearing;
    _ = hydraulic;
    _ = link_mod;
    _ = hole_mod;
    _ = spring_mod;
}
