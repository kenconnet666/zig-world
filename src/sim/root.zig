//! sim：世界模拟（用户 2026-12-01 定：物理和导航合成一个包、里面分层）。
//! - `physics`：Jolt 的 Zig 移植（docs/design/physics.md）
//! - `navigation`：recastnavigation 的 Zig 移植（docs/design/navigation.md），不引用物理
//! - 适配层（这一层的文件）：把两者接起来，比如物理世界的静态形状建导航网格
//! 物理和导航各是一个构建模块，层之间的方向由构建图保证；外面只依赖 `sim`。
pub const physics = @import("physics");
pub const navigation = @import("navigation");

test {
    _ = physics;
    _ = navigation;
}
