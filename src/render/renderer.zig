//! 三维渲染器：把 `Scene` 画到每个视口自己的离屏图（颜色 sRGB + 拾取用的 (编号, 子编号) + 深度），
//! 颜色图登记进 bindless 表交给二维界面当贴图用（Viewport 组件）。
//!
//! - 网格上传一次常驻：一块缓冲里依次是顶点（位置、法线）、三角形索引、每个三角形的子编号；着色器按地址读，
//!   按三角形数 × 3 画（不绑顶点和索引缓冲，和二维画布一样的做法）；
//! - 每帧的相机、每个物体的矩阵和颜色、线的顶点写进帧循环的上传区；
//! - 画完颜色图转成着色器可读，ID 和深度图停在 TRANSFER_SRC，拾取时拷一个像素回来（等显卡，点击时才用）。
//! 不知道 CAD：只画网格、线、地面网格。
const std = @import("std");
const gpu = @import("gpu").vulkan;
const vk = gpu.vk;
const math = @import("core").math;
const scene = @import("scene.zig");
const Mat4 = math.Mat4;

const log = std.log.scoped(.render);

pub const color_format: vk.Format = .r8g8b8a8_srgb;
pub const id_format: vk.Format = .r32g32_uint;
pub const depth_format: vk.Format = .d32_sfloat;

/// 和 scene.slang 的 FrameData 一一对应
const FrameData = extern struct {
    view_proj: [16]f32,
    inv_view_proj: [16]f32,
    eye: [4]f32,
    light: [4]f32,
    grid: [4]f32,
};

/// 和 scene.slang 的 Item 一一对应
const ItemData = extern struct {
    model: [16]f32,
    normal: [12]f32,
    color: [4]f32,
    highlight: [4]f32,
    info: [4]u32,
};

/// 和 scene.slang 的 Push 一一对应
const Push = extern struct {
    frame: u64,
    item: u64,
    vertices: u64 = 0,
    indices: u64 = 0,
    tags: u64 = 0,
};

const GpuMesh = struct {
    buffer: gpu.Buffer,
    vertex_count: u32,
    tri_count: u32,
    has_tags: bool,

    fn indices(m: GpuMesh) u64 {
        return m.buffer.address + @as(u64, m.vertex_count) * 24;
    }
    fn tags(m: GpuMesh) u64 {
        return m.indices() + @as(u64, m.tri_count) * 12;
    }
};

/// 一个视口的离屏目标
const Target = struct {
    color: gpu.Image,
    ids: gpu.Image,
    depth: gpu.Image,
    /// 颜色图在 bindless 表里的下标
    texture: u32,
    /// 画过（ID 和深度图里有东西、停在 TRANSFER_SRC）
    rendered: bool = false,
    /// 上一次画时的 viewProj 的逆（拾取把像素换回世界坐标）
    inv_view_proj: Mat4 = Mat4.identity,

    fn size(t: Target) [2]u32 {
        return .{ t.color.extent.width, t.color.extent.height };
    }
};

const scene_spv: [@embedFile("scene.spv").len]u8 align(4) = @embedFile("scene.spv").*;

pub const Renderer = struct {
    dev: *gpu.Device,
    mesh_pipe: gpu.Pipeline,
    line_pipe: gpu.Pipeline,
    /// 不做深度测试的线（Lines.on_top）
    overlay_pipe: gpu.Pipeline,
    grid_pipe: gpu.Pipeline,
    /// 下标 + 1 是 MeshId；null 是空位
    meshes: std.ArrayList(?GpuMesh) = .empty,
    free: std.ArrayList(u32) = .empty,
    targets: std.AutoHashMapUnmanaged(u64, Target) = .empty,

    pub fn init(dev: *gpu.Device) gpu.Error!Renderer {
        const spirv: []align(4) const u8 = &scene_spv;
        const extra = [_]vk.Format{id_format};
        var mesh_pipe = try gpu.Pipeline.initGraphics(dev, .{
            .name = "scene mesh",
            .vertex = .{ .spirv = spirv, .entry = "meshVs" },
            .fragment = .{ .spirv = spirv, .entry = "meshFs" },
            .color_format = color_format,
            .extra_color_formats = &extra,
            .depth = .{ .format = depth_format },
        });
        errdefer mesh_pipe.deinit(dev);
        var line_pipe = try gpu.Pipeline.initGraphics(dev, .{
            .name = "scene lines",
            .vertex = .{ .spirv = spirv, .entry = "lineVs" },
            .fragment = .{ .spirv = spirv, .entry = "lineFs" },
            .color_format = color_format,
            .extra_color_formats = &extra,
            .blend = .premultiplied_alpha,
            // 边线画在面上：往相机方向偏一点（反向深度，偏移为正）
            .depth = .{ .format = depth_format, .write = false, .bias = .{ 2, 2 } },
            .topology = .line_list,
        });
        errdefer line_pipe.deinit(dev);
        var overlay_pipe = try gpu.Pipeline.initGraphics(dev, .{
            .name = "scene overlay lines",
            .vertex = .{ .spirv = spirv, .entry = "lineVs" },
            .fragment = .{ .spirv = spirv, .entry = "lineFs" },
            .color_format = color_format,
            .extra_color_formats = &extra,
            .blend = .premultiplied_alpha,
            .depth = .{ .format = depth_format, .write = false, .compare = .always },
            .topology = .line_list,
        });
        errdefer overlay_pipe.deinit(dev);
        var grid_pipe = try gpu.Pipeline.initGraphics(dev, .{
            .name = "scene grid",
            .vertex = .{ .spirv = spirv, .entry = "gridVs" },
            .fragment = .{ .spirv = spirv, .entry = "gridFs" },
            .color_format = color_format,
            .extra_color_formats = &extra,
            .blend = .premultiplied_alpha,
            .depth = .{ .format = depth_format, .write = false },
        });
        errdefer grid_pipe.deinit(dev);
        return .{ .dev = dev, .mesh_pipe = mesh_pipe, .line_pipe = line_pipe, .overlay_pipe = overlay_pipe, .grid_pipe = grid_pipe };
    }

    /// 销毁（调用方保证 GPU 已空闲）
    pub fn deinit(r: *Renderer) void {
        const dev = r.dev;
        for (r.meshes.items) |*m| if (m.*) |*x| x.buffer.deinit(dev);
        r.meshes.deinit(dev.gpa);
        r.free.deinit(dev.gpa);
        var it = r.targets.valueIterator();
        while (it.next()) |t| destroyTarget(dev, t);
        r.targets.deinit(dev.gpa);
        r.mesh_pipe.deinit(dev);
        r.line_pipe.deinit(dev);
        r.overlay_pipe.deinit(dev);
        r.grid_pipe.deinit(dev);
        r.* = undefined;
    }

    fn destroyTarget(dev: *gpu.Device, t: *Target) void {
        dev.bindless.release(.sampled_image, t.texture);
        t.color.deinit(dev);
        t.ids.deinit(dev);
        t.depth.deinit(dev);
    }

    // ─── 网格 ───

    pub fn upload(r: *Renderer, data: *const scene.MeshData) gpu.Error!scene.MeshId {
        std.debug.assert(data.positions.len == data.normals.len);
        const nv = data.positions.len;
        const nt = data.triangles.len;
        const has_tags = data.tags.len == nt and nt > 0;
        const size: u64 = nv * 24 + nt * 12 + (if (has_tags) nt * 4 else 0);
        var buffer = try gpu.Buffer.init(r.dev, .{ .size = size, .memory = .upload, .name = "scene mesh" });
        errdefer buffer.deinit(r.dev);
        const dst = buffer.mapped().?;
        const verts: [*][6]f32 = @ptrCast(@alignCast(dst));
        for (data.positions, data.normals, 0..) |p, n, i| verts[i] = .{ p[0], p[1], p[2], n[0], n[1], n[2] };
        buffer.write(nv * 24, data.triangles);
        if (has_tags) buffer.write(nv * 24 + nt * 12, data.tags);
        const gm: GpuMesh = .{ .buffer = buffer, .vertex_count = @intCast(nv), .tri_count = @intCast(nt), .has_tags = has_tags };
        const gpa = r.dev.gpa;
        if (r.free.pop()) |slot| {
            r.meshes.items[slot] = gm;
            return @enumFromInt(slot + 1);
        }
        r.meshes.append(gpa, gm) catch return error.OutOfHostMemory;
        return @enumFromInt(r.meshes.items.len);
    }

    /// 释放网格（在飞的帧可能还在读：交给延迟销毁）
    pub fn release(r: *Renderer, frames: *gpu.FrameLoop, id: scene.MeshId) void {
        const slot = @intFromEnum(id) -% 1;
        if (id == .none or slot >= r.meshes.items.len) return;
        const m = r.meshes.items[slot] orelse return;
        frames.retire(r.dev, .{ .buffer = m.buffer });
        r.meshes.items[slot] = null;
        r.free.append(r.dev.gpa, @intCast(slot)) catch {};
    }

    fn meshOf(r: *const Renderer, id: scene.MeshId) ?GpuMesh {
        const slot = @intFromEnum(id) -% 1;
        if (id == .none or slot >= r.meshes.items.len) return null;
        return r.meshes.items[slot];
    }

    // ─── 目标 ───

    /// view 的离屏目标按 size 备好（尺寸变了换新的，旧的交给延迟销毁），返回颜色图的贴图
    pub fn target(r: *Renderer, frames: *gpu.FrameLoop, view: u64, size: [2]u32) gpu.Error!scene.Texture {
        const gpa = r.dev.gpa;
        const e = r.targets.getOrPut(gpa, view) catch return error.OutOfHostMemory;
        if (e.found_existing) {
            const t = e.value_ptr;
            if (t.size()[0] == size[0] and t.size()[1] == size[1]) return .{ .index = t.texture, .width = size[0], .height = size[1] };
            frames.retire(r.dev, .{ .image = t.color });
            frames.retire(r.dev, .{ .image = t.ids });
            frames.retire(r.dev, .{ .image = t.depth });
            frames.retire(r.dev, .{ .bindless_slot = .{ .binding = .sampled_image, .index = t.texture } });
        }
        e.value_ptr.* = makeTarget(r.dev, size) catch |err| {
            _ = r.targets.remove(view);
            return err;
        };
        return .{ .index = e.value_ptr.texture, .width = size[0], .height = size[1] };
    }

    fn makeTarget(dev: *gpu.Device, size: [2]u32) gpu.Error!Target {
        var color = try gpu.Image.init(dev, .{ .width = size[0], .height = size[1], .format = color_format, .usage = .{ .color_attachment = true, .sampled = true, .transfer_src = true }, .name = "scene color" });
        errdefer color.deinit(dev);
        var ids = try gpu.Image.init(dev, .{ .width = size[0], .height = size[1], .format = id_format, .usage = .{ .color_attachment = true, .transfer_src = true }, .name = "scene ids" });
        errdefer ids.deinit(dev);
        var depth = try gpu.Image.init(dev, .{ .width = size[0], .height = size[1], .format = depth_format, .usage = .{ .depth_stencil_attachment = true, .transfer_src = true }, .name = "scene depth" });
        errdefer depth.deinit(dev);
        const texture = try dev.bindless.addSampledImage(color.view);
        return .{ .color = color, .ids = ids, .depth = depth, .texture = texture };
    }

    /// 不再画的视口（编辑器关了）：目标交给延迟销毁
    pub fn dropTarget(r: *Renderer, frames: *gpu.FrameLoop, view: u64) void {
        const kv = r.targets.fetchRemove(view) orelse return;
        frames.retire(r.dev, .{ .image = kv.value.color });
        frames.retire(r.dev, .{ .image = kv.value.ids });
        frames.retire(r.dev, .{ .image = kv.value.depth });
        frames.retire(r.dev, .{ .bindless_slot = .{ .binding = .sampled_image, .index = kv.value.texture } });
    }

    // ─── 画 ───

    /// 把 s 画进 view 的目标（先 `target` 备好）；录在 f 里，要在二维绘制开始之前（不能在 beginRendering 里面）
    pub fn render(r: *Renderer, f: *gpu.Frame, view: u64, s: *const scene.Scene) gpu.Error!void {
        const t = r.targets.getPtr(view) orelse return;
        const dev = r.dev;
        const cmd = f.cmd;
        const extent = t.color.extent;
        // 三张图都从「不要旧内容」转成附件（上一帧的采样 / 拷贝按队列顺序先完成）
        gpu.barrier(dev, cmd, t.color.handle, gpu.fullRange(&t.color), .undefined, .color_attachment_optimal, .{ .fragment_shader = true }, .{}, .{ .color_attachment_output = true }, .{ .color_attachment_write = true });
        gpu.barrier(dev, cmd, t.ids.handle, gpu.fullRange(&t.ids), .undefined, .color_attachment_optimal, .{ .copy = true }, .{}, .{ .color_attachment_output = true }, .{ .color_attachment_write = true });
        gpu.barrier(dev, cmd, t.depth.handle, gpu.fullRange(&t.depth), .undefined, .depth_attachment_optimal, .{ .copy = true }, .{}, .{ .early_fragment_tests = true, .late_fragment_tests = true }, .{ .depth_stencil_attachment_write = true, .depth_stencil_attachment_read = true });
        const bg = s.background;
        const colors = [_]gpu.Attachment{
            .{ .view = t.color.view, .clear = .{ .color = .{ .float32 = .{ bg[0] * bg[3], bg[1] * bg[3], bg[2] * bg[3], bg[3] } } } },
            .{ .view = t.ids.view, .clear = .{ .color = .{ .uint32 = .{ 0, 0, 0, 0 } } } },
        };
        f.beginRenderingTo(extent, &colors, .{ .view = t.depth.view, .clear = .{ .depth_stencil = .{ .depth = 0, .stencil = 0 } } });

        const view_m: Mat4 = .{ .cols = @bitCast(s.camera.view) };
        const proj_m: Mat4 = .{ .cols = @bitCast(s.camera.proj) };
        const vp = proj_m.mul(view_m);
        t.inv_view_proj = vp.inverse() orelse Mat4.identity;
        const e = s.camera.eye;
        const fd: FrameData = .{
            .view_proj = vp.toArray(),
            .inv_view_proj = t.inv_view_proj.toArray(),
            .eye = .{ e[0], e[1], e[2], 1 },
            .light = .{ s.light[0], s.light[1], s.light[2], 0 },
            .grid = .{ s.grid_spacing, if (s.grid) 1 else 0, 0, 0 },
        };
        const frame_addr = f.upload(&[_]FrameData{fd});
        if (frame_addr == 0) return error.OutOfDeviceMemory;

        f.bindPipeline(r.mesh_pipe);
        for (s.items) |it| {
            const m = r.meshOf(it.mesh) orelse continue;
            if (m.tri_count == 0) continue;
            const model: Mat4 = .{ .cols = @bitCast(it.transform) };
            const nm = (model.inversed3x3() orelse Mat4.identity).transposed3x3();
            const item: ItemData = .{
                .model = it.transform,
                .normal = .{ nm.cols[0][0], nm.cols[0][1], nm.cols[0][2], 0, nm.cols[1][0], nm.cols[1][1], nm.cols[1][2], 0, nm.cols[2][0], nm.cols[2][1], nm.cols[2][2], 0 },
                .color = it.color,
                .highlight = it.highlight_color,
                .info = .{ it.id, it.highlight, @intFromBool(m.has_tags), 0 },
            };
            const item_addr = f.upload(&[_]ItemData{item});
            if (item_addr == 0) return error.OutOfDeviceMemory;
            f.pushConstants(Push{ .frame = frame_addr, .item = item_addr, .vertices = m.buffer.address, .indices = m.indices(), .tags = if (m.has_tags) m.tags() else 0 });
            f.draw(m.tri_count * 3, 1);
        }

        try r.drawLines(f, frame_addr, s.lines, false);
        if (s.grid) {
            f.bindPipeline(r.grid_pipe);
            f.pushConstants(Push{ .frame = frame_addr, .item = 0 });
            f.draw(3, 1);
        }
        // 画在最上面的辅助线最后画（网格也盖不住）
        try r.drawLines(f, frame_addr, s.lines, true);
        f.endRendering();
        gpu.barrier(dev, cmd, t.color.handle, gpu.fullRange(&t.color), .color_attachment_optimal, .shader_read_only_optimal, .{ .color_attachment_output = true }, .{ .color_attachment_write = true }, .{ .fragment_shader = true }, .{ .shader_sampled_read = true });
        gpu.barrier(dev, cmd, t.ids.handle, gpu.fullRange(&t.ids), .color_attachment_optimal, .transfer_src_optimal, .{ .color_attachment_output = true }, .{ .color_attachment_write = true }, .{ .copy = true }, .{ .transfer_read = true });
        gpu.barrier(dev, cmd, t.depth.handle, gpu.fullRange(&t.depth), .depth_attachment_optimal, .transfer_src_optimal, .{ .late_fragment_tests = true }, .{ .depth_stencil_attachment_write = true }, .{ .copy = true }, .{ .transfer_read = true });
        t.rendered = true;
    }

    /// 画 on_top 等于 top 的那些线（深度测试的用边线管线，画在最上面的用叠加管线）
    fn drawLines(r: *Renderer, f: *gpu.Frame, frame_addr: u64, lines: []const scene.Lines, top: bool) gpu.Error!void {
        var bound = false;
        for (lines) |l| {
            if (l.on_top != top or l.points.len < 2) continue;
            if (!bound) {
                f.bindPipeline(if (top) r.overlay_pipe else r.line_pipe);
                bound = true;
            }
            const n = l.points.len & ~@as(usize, 1);
            const verts = r.dev.gpa.alloc([8]f32, n) catch return error.OutOfHostMemory;
            defer r.dev.gpa.free(verts);
            for (l.points[0..n], verts) |p, *v| v.* = .{ p[0], p[1], p[2], 1, l.color[0], l.color[1], l.color[2], l.color[3] };
            const va = f.upload(verts);
            const item_addr = f.upload(&[_]ItemData{std.mem.zeroInit(ItemData, .{ .info = .{ l.id, 0, 0, 0 } })});
            if (va == 0 or item_addr == 0) return error.OutOfDeviceMemory;
            f.pushConstants(Push{ .frame = frame_addr, .item = item_addr, .vertices = va });
            f.draw(@intCast(n), 1);
        }
    }

    /// view 上一次画出的图里 (x, y) 处的编号、子编号和世界坐标；空白处 null。拷一个像素回来、等显卡做完
    pub fn pick(r: *Renderer, view: u64, x: u32, y: u32) gpu.Error!?scene.Pick {
        const t = r.targets.getPtr(view) orelse return null;
        if (!t.rendered) return null;
        const size = t.size();
        if (x >= size[0] or y >= size[1]) return null;
        var buf = try gpu.Buffer.init(r.dev, .{ .size = 16, .usage = .{ .transfer_dst = true }, .memory = .readback, .name = "scene pick" });
        defer buf.deinit(r.dev);
        try r.dev.submitAndWait(struct {
            t: *const Target,
            buf: vk.Buffer,
            x: u32,
            y: u32,
            pub fn record(c: @This(), d: *gpu.Device, cmd: vk.CommandBuffer) void {
                const offset: vk.Offset3D = .{ .x = @intCast(c.x), .y = @intCast(c.y), .z = 0 };
                const one: vk.Extent3D = .{ .width = 1, .height = 1, .depth = 1 };
                const regions = [_]struct { img: vk.Image, aspect: vk.ImageAspectFlags, at: u64 }{
                    .{ .img = c.t.ids.handle, .aspect = .{ .color = true }, .at = 0 },
                    .{ .img = c.t.depth.handle, .aspect = .{ .depth = true }, .at = 8 },
                };
                for (regions) |g| {
                    const region: vk.BufferImageCopy = .{
                        .buffer_offset = g.at,
                        .buffer_row_length = 0,
                        .buffer_image_height = 0,
                        .image_subresource = .{ .aspect_mask = g.aspect, .mip_level = 0, .base_array_layer = 0, .layer_count = 1 },
                        .image_offset = offset,
                        .image_extent = one,
                    };
                    d.dvk.cmdCopyImageToBuffer(cmd, g.img, .transfer_src_optimal, c.buf, 1, @ptrCast(&region));
                }
                const host: vk.MemoryBarrier2 = .{ .src_stage_mask = .{ .copy = true }, .src_access_mask = .{ .transfer_write = true }, .dst_stage_mask = .{ .host = true }, .dst_access_mask = .{ .host_read = true } };
                d.dvk.cmdPipelineBarrier2(cmd, &.{ .memory_barrier_count = 1, .p_memory_barriers = @ptrCast(&host) });
            }
        }{ .t = t, .buf = buf.handle, .x = x, .y = y });
        const bytes = try buf.readAfterWait(r.dev);
        const id = std.mem.readInt(u32, bytes[0..4], .little);
        if (id == 0) return null;
        const tag = std.mem.readInt(u32, bytes[4..8], .little);
        const depth: f32 = @bitCast(std.mem.readInt(u32, bytes[8..12], .little));
        // 像素中心 → NDC（Vulkan：y 向下）→ 世界
        const ndc: math.Vec4 = .{
            (@as(f32, @floatFromInt(x)) + 0.5) / @as(f32, @floatFromInt(size[0])) * 2 - 1,
            (@as(f32, @floatFromInt(y)) + 0.5) / @as(f32, @floatFromInt(size[1])) * 2 - 1,
            depth,
            1,
        };
        const w = t.inv_view_proj.mulVec(ndc);
        return .{ .id = id, .tag = tag, .point = .{ w[0] / w[3], w[1] / w[3], w[2] / w[3] } };
    }
};
