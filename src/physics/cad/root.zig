//! cad：B-rep 内核（truck 的 Zig 移植，用户 2026-12-05 定）：精确几何、拓扑、建模、布尔、网格化、STEP。
//! 方案见 docs/design/cad.md。在 physics 包里（用户 2026-12-05 定并进来），和 csg、multibody、刚体共用 core.math 的类型；不知道界面和显卡。
pub const geom = @import("geom/root.zig");
pub const topo = @import("topo/root.zig");
pub const model = @import("model/root.zig");
pub const mesh = @import("mesh/root.zig");
pub const ops = @import("ops/root.zig");
pub const sketch = @import("sketch/root.zig");
pub const step = @import("step/root.zig");
pub const parts = @import("parts/root.zig");

test {
    _ = geom;
    _ = topo;
    _ = model;
    _ = mesh;
    _ = ops;
    _ = sketch;
    _ = step;
    _ = parts;
}
