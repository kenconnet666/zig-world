//! 二维绘制（L2）：画布（录制、裁剪、剔除；只有数据）和它的 Vulkan 渲染（`render.zig`，含 Slug 矢量路径）。
//! 移植自 world_engine `crates/canvas` 和 `crates/render2d`。
const geometry = @import("geometry.zig");
pub const Rect = geometry.Rect;
pub const Color = geometry.Color;
const canvas = @import("canvas.zig");
pub const Canvas = canvas.Canvas;
pub const Prim = canvas.Prim;
pub const kind_path = canvas.kind_path;
pub const Radii = canvas.Radii;
pub const Fill = canvas.Fill;
pub const RectStyle = canvas.RectStyle;
pub const PathTransform = canvas.PathTransform;
pub const Sector = canvas.Sector;
pub const DrawList = canvas.DrawList;
pub const Texture = canvas.Texture;
pub const ImageFit = canvas.ImageFit;
pub const ImageView = canvas.ImageView;
pub const path = @import("path.zig");
/// 矢量图标（描边路径）和描边转填充
pub const vector = @import("vector.zig");
pub const Vector = vector.Vector;
const outline = @import("outline.zig");
pub const OutlineStore = outline.OutlineStore;
pub const OutlineId = outline.OutlineId;
const render = @import("render.zig");
pub const Renderer = render.Renderer;
pub const premultiplySrgb = render.premultiplySrgb;
const bitmap = @import("bitmap.zig");
pub const Bitmap = bitmap.Bitmap;
pub const BitmapCache = bitmap.BitmapCache;

test {
    _ = render;
    _ = geometry;
    _ = canvas;
    _ = path;
    _ = vector;
    _ = outline;
    _ = bitmap;
}
