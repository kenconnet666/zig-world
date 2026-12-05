//! 场景描述（纯数据，插件每帧交给宿主）和渲染服务的接口。插件跑在热重载的 DLL 里、显卡在宿主，
//! 所以接口是一张函数表（`Service`），场景里只有句柄和切片。
//!
//!   const tex = svc.draw(view_id, state.last_size, &.{ .camera = cam.matrices(aspect), .items = items });
//!   const v = g.viewport("零件", .{ .texture = if (tex) |t| .{ .index = t.index, .width = t.width, .height = t.height } else null });
//!   state.last_size = v.size;
//!   if (v.clicked) if (svc.pick(view_id, x, y)) |hit| select(hit.id, hit.tag);
//!
//! 场景里的切片只需要在 `draw` 调用期间有效（宿主登记时复制一份）；宿主在应用建完界面后、画二维之前把三维画到离屏图。
//! 这些类型宿主和 DLL 各编一份：改了形状要重启宿主（`Service.version` 对不上时插件不用它）。
const std = @import("std");

/// 接口版本：改了下面任何一个类型的形状就加一
pub const version: u32 = 1;

/// 上传到显卡的网格（0 是没有）
pub const MeshId = enum(u32) { none = 0, _ };

/// 要上传的网格：顶点位置和法线等长；每个三角形一个子编号（拾取到哪个面；空的是都没有）
pub const MeshData = struct {
    positions: []const [3]f32,
    normals: []const [3]f32,
    triangles: []const [3]u32,
    tags: []const u32 = &.{},
};

pub const no_tag: u32 = 0xFFFF_FFFF;

/// 场景里的一个网格体
pub const Item = struct {
    mesh: MeshId,
    /// 模型矩阵（列主序）
    transform: [16]f32 = identity,
    /// 线性颜色
    color: [4]f32 = .{ 0.62, 0.66, 0.72, 1 },
    /// 拾取编号（0 是不能拾取）
    id: u32 = 0,
    /// 高亮哪个子编号的三角形（选中的面）和高亮色
    highlight: u32 = no_tag,
    highlight_color: [4]f32 = .{ 0.95, 0.55, 0.12, 1 },
};

/// 一组线段（points 两两一段）
pub const Lines = struct {
    points: []const [3]f32,
    color: [4]f32 = .{ 0.08, 0.08, 0.1, 1 },
    id: u32 = 0,
    /// 画在最上面（不做深度测试）：支撑多边形、质心这类分析的辅助线，在实体里面也要看得见
    on_top: bool = false,
};

pub const identity: [16]f32 = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };

/// 相机矩阵（列主序）：观察和投影（Vulkan 裁剪空间、反向深度）
pub const CameraMatrices = struct {
    view: [16]f32,
    proj: [16]f32,
    eye: [3]f32,
};

pub const Scene = struct {
    camera: CameraMatrices,
    items: []const Item = &.{},
    lines: []const Lines = &.{},
    /// 地面网格（z = 0）和格距
    grid: bool = true,
    grid_spacing: f32 = 0.1,
    /// 背景（线性颜色）
    background: [4]f32 = .{ 0.16, 0.17, 0.19, 1 },
    /// 指向主光源的方向（世界坐标）
    light: [3]f32 = .{ 0.4, -0.6, 0.7 },
};

/// 离屏图在 bindless 表里的下标和尺寸（和 ui.HostTexture 一样的布局）
pub const Texture = extern struct { index: u32 = 0, width: u32 = 0, height: u32 = 0 };

/// 拾取结果：物体编号、三角形的子编号、世界坐标里的点
pub const Pick = struct { id: u32, tag: u32, point: [3]f32 };

/// 渲染服务（宿主给）
pub const Service = struct {
    ptr: *anyopaque,
    vtable: *const VTable,
    version: u32 = version,
    /// 显卡对象的代数：变了（窗口最小化时宿主归还过显卡对象）就要重新上传网格，旧的 MeshId 作废
    generation: u32 = 0,

    pub const VTable = struct {
        upload: *const fn (ptr: *anyopaque, data: *const MeshData) ?MeshId,
        release: *const fn (ptr: *anyopaque, mesh: MeshId) void,
        draw: *const fn (ptr: *anyopaque, view: u64, size: [2]u32, scene: *const Scene) ?Texture,
        pick: *const fn (ptr: *anyopaque, view: u64, x: u32, y: u32) ?Pick,
    };

    /// 上传一个网格；显存不够时 null
    pub fn upload(s: Service, data: *const MeshData) ?MeshId {
        return s.vtable.upload(s.ptr, data);
    }
    /// 不再用的网格（显卡在飞的帧画完才真释放）
    pub fn release(s: Service, mesh: MeshId) void {
        s.vtable.release(s.ptr, mesh);
    }
    /// 这一帧画 view（插件自己取的编号，如视口组件的 id）：按 size 备好离屏图、记下场景，
    /// 返回这张图的贴图（画好的内容在这一帧二维绘制前写进去）；size 是 0 时 null
    pub fn draw(s: Service, view: u64, size: [2]u32, scene: *const Scene) ?Texture {
        return s.vtable.draw(s.ptr, view, size, scene);
    }
    /// view 上一次画出的图里 (x, y)（物理像素）是什么；空白处 null。会等显卡（点击时用，不要每帧调）
    pub fn pick(s: Service, view: u64, x: u32, y: u32) ?Pick {
        return s.vtable.pick(s.ptr, view, x, y);
    }
};
