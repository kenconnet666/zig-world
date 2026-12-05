//! 形状和形状查询（P2，docs/design/physics/rigid.md）。
const shape = @import("shape.zig");
pub const Shape = shape.Shape;
pub const Kind = shape.Kind;
pub const Type = shape.Type;
pub const Settings = shape.Settings;
pub const Material = shape.Material;
pub const default_density = shape.default_density;
pub const no_filter = shape.no_filter;
pub const Empty = shape.Empty;
pub const Sphere = shape.Sphere;
pub const Box = shape.Box;
pub const Capsule = shape.Capsule;
pub const Cylinder = shape.Cylinder;
pub const Triangle = shape.Triangle;
pub const ConvexHull = shape.ConvexHull;
pub const Mesh = shape.Mesh;
pub const Scaled = shape.Scaled;
pub const RotatedTranslated = shape.RotatedTranslated;
pub const OffsetCenterOfMass = shape.OffsetCenterOfMass;
pub const InnerFrame = shape.InnerFrame;
pub const StaticCompound = shape.StaticCompound;
pub const MutableCompound = shape.MutableCompound;
pub const compound = @import("compound.zig");
pub const mesh = @import("mesh.zig");
pub const HeightField = shape.HeightField;
pub const height_field = @import("height_field.zig");

pub const support = @import("convex/support.zig");
pub const MassProperties = @import("mass.zig").MassProperties;
pub const scale = @import("scale.zig");
pub const query = @import("query.zig");

test {
    _ = @import("mass.zig");
    _ = @import("query.zig");
    _ = @import("scale.zig");
    _ = support;
    _ = @import("tests/convex.zig");
    _ = @import("tests/mesh.zig");
    _ = @import("tests/decorated.zig");
    _ = @import("tests/compound.zig");
    _ = @import("tests/height_field.zig");
    _ = @import("triangles.zig");
}
