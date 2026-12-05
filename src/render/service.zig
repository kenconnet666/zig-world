//! 宿主那一侧的渲染服务：把 `Renderer` 包成插件用的 `scene.Service`。
//! 每帧：宿主建界面前 `beginFrame`（清掉上一帧登记的场景），插件建界面时 `draw` 登记场景、拿贴图，
//! 宿主在二维绘制开始前 `renderAll` 把登记的场景画进各自的离屏图。很久没画的视口（编辑器关了）回收它的目标。
const std = @import("std");
const gpu = @import("gpu").vulkan;
const scene = @import("scene.zig");
const Renderer = @import("renderer.zig").Renderer;

const log = std.log.scoped(.render);

/// 多少帧没画就回收视口的离屏图
const drop_after_frames = 600;

pub const HostService = struct {
    renderer: Renderer,
    frames: *gpu.FrameLoop,
    /// 这一帧登记的场景：登记时把切片（物体、线和线的点）复制到 arena。不借调用方的内存：登记在建界面时、画在界面建完后，
    /// 中间调用方可能已经释放了（草图编辑器同一帧里重新求解、换掉线段数组，实际碰到过读已释放的内存）
    pending: std.ArrayList(struct { view: u64, scene: scene.Scene }) = .empty,
    arena: ?std.heap.ArenaAllocator = null,
    /// 视口最后一次登记是第几帧
    seen: std.AutoHashMapUnmanaged(u64, u64) = .empty,
    frame: u64 = 0,
    /// 每次打开显卡对象加一：插件看到它变了就重新上传网格（最小化时显卡对象整体归还过）
    generation: u32,

    pub fn init(dev: *gpu.Device, frames: *gpu.FrameLoop, generation: u32) gpu.Error!HostService {
        return .{ .renderer = try Renderer.init(dev), .frames = frames, .generation = generation };
    }

    /// 调用方保证 GPU 已空闲
    pub fn deinit(h: *HostService) void {
        const gpa = h.renderer.dev.gpa;
        h.pending.deinit(gpa);
        if (h.arena) |*a| a.deinit();
        h.seen.deinit(gpa);
        h.renderer.deinit();
    }

    pub fn service(h: *HostService) scene.Service {
        return .{ .ptr = h, .vtable = &vtable, .generation = h.generation };
    }

    pub fn beginFrame(h: *HostService) void {
        h.pending.clearRetainingCapacity();
        if (h.arena) |*a| _ = a.reset(.retain_capacity) else h.arena = .init(h.renderer.dev.gpa);
        h.frame += 1;
    }

    pub fn hasPending(h: *const HostService) bool {
        return h.pending.items.len > 0;
    }

    /// 把这一帧登记的场景画进各自的离屏图（在二维的 beginRendering 之前调）；回收很久没画的视口
    pub fn renderAll(h: *HostService, f: *gpu.Frame) void {
        for (h.pending.items) |p| h.renderer.render(f, p.view, &p.scene) catch |err| log.warn("render view {x}: {t}", .{ p.view, err });
        h.pending.clearRetainingCapacity();
        var stale: [16]u64 = undefined;
        var n: usize = 0;
        var it = h.seen.iterator();
        while (it.next()) |e| if (h.frame - e.value_ptr.* > drop_after_frames and n < stale.len) {
            stale[n] = e.key_ptr.*;
            n += 1;
        };
        for (stale[0..n]) |v| {
            _ = h.seen.remove(v);
            h.renderer.dropTarget(h.frames, v);
        }
    }

    const vtable: scene.Service.VTable = .{ .upload = upload, .release = release, .draw = draw, .pick = pick };

    fn self(ptr: *anyopaque) *HostService {
        return @ptrCast(@alignCast(ptr));
    }

    fn upload(ptr: *anyopaque, data: *const scene.MeshData) ?scene.MeshId {
        return self(ptr).renderer.upload(data) catch |err| {
            log.warn("upload mesh: {t}", .{err});
            return null;
        };
    }

    fn release(ptr: *anyopaque, mesh: scene.MeshId) void {
        const h = self(ptr);
        h.renderer.release(h.frames, mesh);
    }

    fn draw(ptr: *anyopaque, view: u64, size: [2]u32, s: *const scene.Scene) ?scene.Texture {
        const h = self(ptr);
        if (size[0] == 0 or size[1] == 0) return null;
        const gpa = h.renderer.dev.gpa;
        const tex = h.renderer.target(h.frames, view, size) catch |err| {
            log.warn("render target {d}x{d}: {t}", .{ size[0], size[1], err });
            return null;
        };
        h.seen.put(gpa, view, h.frame) catch {};
        const copy = h.own(s) catch return null;
        // 同一个视口一帧登记两次：后一次算数
        for (h.pending.items) |*p| if (p.view == view) {
            p.scene = copy;
            return tex;
        };
        h.pending.append(gpa, .{ .view = view, .scene = copy }) catch return null;
        return tex;
    }

    /// 场景里的切片复制到这一帧的 arena
    fn own(h: *HostService, s: *const scene.Scene) !scene.Scene {
        if (h.arena == null) h.arena = .init(h.renderer.dev.gpa);
        const a = h.arena.?.allocator();
        var out = s.*;
        out.items = try a.dupe(scene.Item, s.items);
        const lines = try a.dupe(scene.Lines, s.lines);
        for (lines) |*l| l.points = try a.dupe([3]f32, l.points);
        out.lines = lines;
        return out;
    }

    fn pick(ptr: *anyopaque, view: u64, x: u32, y: u32) ?scene.Pick {
        return self(ptr).renderer.pick(view, x, y) catch |err| {
            log.warn("pick: {t}", .{err});
            return null;
        };
    }
};
