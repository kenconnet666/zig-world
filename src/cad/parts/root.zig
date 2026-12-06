//! 标准件生成器（mech.md 的 M6）：按标准参数直接造出实体。在建模和布尔之上一层（有的件要并起来）。
//! - gear.zig：渐开线直齿轮
const gear = @import("gear.zig");

pub const Gear = gear.Gear;
pub const spurGear = gear.spurGear;

test {
    _ = gear;
}
