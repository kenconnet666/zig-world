//! 弹簧（软约束）：约束部件用它算软度和偏置。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Constraints/SpringSettings.h、ConstraintPart/SpringPart.h（MIT）；
//! 推导见 Erin Catto, GDC 2011 "Soft Constraints: Reinventing The Spring"。
const std = @import("std");

/// 弹簧怎么给（上游 ESpringMode）
pub const SpringMode = enum(u8) {
    /// 频率（Hz）和阻尼比（0 无阻尼、1 临界阻尼）
    frequency_and_damping,
    /// 刚度 k 和阻尼 c：F = -k·x - c·v（线性 N/m、N·s/m；角度 N·m/rad、N·m·s/rad）
    stiffness_and_damping,
    /// 刚度、阻尼都除以有效质量 / 惯量（加速度模式，和质量无关、好调）
    mass_normalized_stiffness_and_damping,
};

/// 线性或角度弹簧的设置（上游 SpringSettings）
pub const SpringSettings = struct {
    mode: SpringMode = .frequency_and_damping,
    /// frequency_and_damping 时是频率（Hz）；≤ 0 时约束是硬的（阻尼不用）。其余两种模式是刚度
    frequency_or_stiffness: f32 = 0,
    damping: f32 = 0,

    /// 有刚度；没有时约束是硬的
    pub fn hasStiffness(s: SpringSettings) bool {
        return s.frequency_or_stiffness > 0;
    }

    /// 有刚度或阻尼（弹簧起作用）
    pub fn hasStiffnessOrDamping(s: SpringSettings) bool {
        return s.frequency_or_stiffness > 0 or (s.mode != .frequency_and_damping and s.damping > 0);
    }
};

/// 马达的状态（上游 EMotorState）
pub const MotorState = enum(u8) {
    off,
    /// 驱动到目标速度，只受最大力 / 力矩限制
    velocity,
    /// 驱动到目标位置：F = k·(目标 - 当前) - c·当前速度
    position,
    /// 位置和速度都驱动：F = k·(目标位置 - 当前) + c·(目标速度 - 当前速度)
    position_and_velocity,
};

/// 马达的设置（上游 MotorSettings）
pub const MotorSettings = struct {
    /// 驱动到目标位置的弹簧（速度马达不用）
    spring: SpringSettings = .{ .frequency_or_stiffness = 2, .damping = 1 },
    /// 线性马达的最小 / 最大力（N），角度马达的最小 / 最大力矩（N·m）
    min_force_limit: f32 = -std.math.floatMax(f32),
    max_force_limit: f32 = std.math.floatMax(f32),
    min_torque_limit: f32 = -std.math.floatMax(f32),
    max_torque_limit: f32 = std.math.floatMax(f32),

    pub fn isValid(m: MotorSettings) bool {
        return m.spring.frequency_or_stiffness >= 0 and m.spring.damping >= 0 and m.min_force_limit <= m.max_force_limit and m.min_torque_limit <= m.max_torque_limit;
    }
};

/// 约束部件里的弹簧状态（上游 SpringPart）：拉格朗日乘子 λ = -K⁻¹·(J·v + b)，b = 软度·累计冲量 + 偏置
pub const SpringPart = struct {
    bias: f32 = 0,
    softness: f32 = 0,

    /// 关掉弹簧，只用给定的偏置
    pub fn setBias(p: *SpringPart, bias: f32) void {
        p.softness = 0;
        p.bias = bias;
    }

    /// 按刚度 k、阻尼 c 算（隐式欧拉，无条件稳定、自带一点阻尼），返回新的有效质量
    pub fn stiffnessAndDamping(p: *SpringPart, dt: f32, inv_effective_mass: f32, bias: f32, c: f32, stiffness: f32, damping: f32) f32 {
        std.debug.assert(stiffness > 0 or damping > 0);
        // 软度 γ = 1 / (dt·(c + dt·k))（冲量形式，除了一次 dt）
        p.softness = 1 / (dt * (damping + dt * stiffness));
        // Baumgarte 偏置 b = dt·k·γ·C
        p.bias = bias + dt * stiffness * p.softness * c;
        // K = J·M⁻¹·Jᵀ + γ
        return 1 / (inv_effective_mass + p.softness);
    }

    /// 按频率和阻尼比算
    pub fn frequencyAndDamping(p: *SpringPart, dt: f32, inv_effective_mass: f32, bias: f32, c: f32, frequency: f32, damping: f32) f32 {
        std.debug.assert(frequency > 0);
        const effective_mass = 1 / inv_effective_mass;
        const omega = 2 * std.math.pi * frequency;
        const k = effective_mass * (omega * omega);
        const cd = 2 * effective_mass * damping * omega;
        return p.stiffnessAndDamping(dt, inv_effective_mass, bias, c, k, cd);
    }

    pub fn withSettings(p: *SpringPart, dt: f32, inv_effective_mass: f32, bias: f32, c: f32, s: SpringSettings) f32 {
        return switch (s.mode) {
            .frequency_and_damping => p.frequencyAndDamping(dt, inv_effective_mass, bias, c, s.frequency_or_stiffness, s.damping),
            .stiffness_and_damping => p.stiffnessAndDamping(dt, inv_effective_mass, bias, c, s.frequency_or_stiffness, s.damping),
            .mass_normalized_stiffness_and_damping => p.stiffnessAndDamping(dt, inv_effective_mass, bias, c, s.frequency_or_stiffness / inv_effective_mass, s.damping / inv_effective_mass),
        };
    }

    pub fn isActive(p: SpringPart) bool {
        return p.softness != 0;
    }

    /// 总偏置：软度·累计冲量 + 偏置
    pub fn totalBias(p: SpringPart, total_lambda: f32) f32 {
        return p.softness * total_lambda + p.bias;
    }
};
