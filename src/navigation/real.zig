//! 导航的浮点类型（用户 2026-12-01 定，见 docs/design/precision.md：导航的瓦片存绝对坐标、跨瓦片在同一个坐标系里算，
//! 所以算法、瓦片数据、层头里的浮点数里外都是双精度）。`V3` 和 `math.Vec3d` 是同一个类型。
pub const Real = f64;
pub const V3 = @Vector(3, Real);
