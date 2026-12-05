//! 拓扑：点、边、环、面、壳、实体（truck-topology 的 Zig 移植，句柄池代替引用计数，见 docs/design/cad.md §3.4）。
const store = @import("store.zig");
pub const Store = store.Store;
pub const VertexId = store.VertexId;
pub const EdgeId = store.EdgeId;
pub const FaceId = store.FaceId;
pub const Edge = store.Edge;
pub const Face = store.Face;
pub const Wire = store.Wire;
pub const Shell = store.Shell;
pub const Solid = store.Solid;
pub const Error = store.Error;
pub const BoundaryView = store.BoundaryView;
pub const key = store.key;
pub const wire = @import("wire.zig");
pub const shell = @import("shell.zig");

test {
    _ = store;
    _ = wire;
    _ = shell;
}
