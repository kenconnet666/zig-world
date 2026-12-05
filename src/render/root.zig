//! render：编辑器够用的三维渲染（docs/design/mech.md 的 M0）——网格（带光照、选中面高亮）、线、地面网格、
//! ID 缓冲拾取、编辑器相机；画到离屏图交给 Viewport 组件。不知道 CAD，只画「网格 + 线 + 相机」的场景。
//! - `scene`：场景描述和插件用的 `Service`（函数表，跨热重载的 DLL 用）；
//! - `Camera`：环绕 / 平移 / 推拉 / 标准视图 / 居中（纯数学）；
//! - `Renderer`：Vulkan 渲染器；`HostService`：宿主把它包成 `Service`。
pub const scene = @import("scene.zig");
pub const Scene = scene.Scene;
pub const Service = scene.Service;
pub const MeshId = scene.MeshId;
pub const MeshData = scene.MeshData;
pub const Item = scene.Item;
pub const Lines = scene.Lines;
pub const Pick = scene.Pick;
pub const Texture = scene.Texture;
const camera = @import("camera.zig");
pub const Camera = camera.Camera;
pub const StandardView = camera.StandardView;
const renderer = @import("renderer.zig");
pub const Renderer = renderer.Renderer;
pub const HostService = @import("service.zig").HostService;

test {
    _ = scene;
    _ = camera;
    _ = renderer;
    _ = @import("service.zig");
    _ = @import("tests.zig");
}
