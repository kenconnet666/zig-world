//! 建模：在拓扑存储里用点 / 线 / 圆弧 / 扫掠 / 基本体造形（truck-modeling 的 Zig 移植）。
pub const sweep = @import("sweep.zig");
pub const builder = @import("builder.zig");
pub const primitive = @import("primitive.zig");
pub const naming = @import("naming.zig");
pub const Model = sweep.Model;
pub const Error = sweep.Error;

test {
    _ = sweep;
    _ = builder;
    _ = primitive;
    _ = naming;
}
