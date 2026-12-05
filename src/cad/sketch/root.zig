//! 草图：二维实体（点、线、圆、圆弧）和约束、求解、诊断（自由度、欠 / 全约束、冗余 / 矛盾）、拖动（mech.md 的 M1）。
const sketch = @import("sketch.zig");
pub const Sketch = sketch.Sketch;
pub const Status = sketch.Status;
pub const Diagnosis = sketch.Diagnosis;
pub const Constraint = sketch.Constraint;
pub const PointId = sketch.PointId;
pub const LineId = sketch.LineId;
pub const CircleId = sketch.CircleId;
pub const ArcId = sketch.ArcId;
pub const Round = sketch.Round;
pub const dual = @import("dual.zig");
/// 草图 → 平面上的轮廓面（拉伸 / 旋转的截面）
pub const profile = @import("profile.zig");
pub const Plane = profile.Plane;

test {
    _ = sketch;
    _ = dual;
    _ = profile;
    _ = @import("constraint.zig");
}
