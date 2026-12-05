//! 图形管线：动态渲染（不建 VkRenderPass）、没有顶点输入（顶点数据由着色器按设备地址读）、所有管线共用设备的管线布局。
//! 移植自 world_engine `crates/gpu/src/pipeline.rs`。
//!
//! 和 Rust 版不同（自己定的）：不建 VkShaderModule，SPIR-V 直接挂在阶段的 pNext 上（Vulkan 1.4 的 maintenance5）；
//! 一个 SPIR-V 模块可以带多个入口（Slang 一个文件编出顶点和片元两个入口）。建管线走设备的管线缓存。
const std = @import("std");
const vk = @import("vk.zig");
const dev_mod = @import("device.zig");
const Device = dev_mod.Device;
const Error = dev_mod.Error;
const check = dev_mod.check;

pub const BlendMode = enum {
    @"opaque",
    /// 预乘透明度：`src + dst * (1 - src.a)`（界面和二维绘制都用这个）
    premultiplied_alpha,
};

pub const ShaderStage = struct {
    /// SPIR-V 字节码，4 字节对齐（`const spv: [N]u8 align(4) = @embedFile("x.spv").*;`）
    spirv: []align(4) const u8,
    entry: [*:0]const u8,
};

pub const Topology = enum { triangle_list, line_list, point_list };

/// 深度测试（反向深度：近的大，默认 GREATER_OR_EQUAL、清成 0）
pub const DepthDesc = struct {
    format: vk.Format = .d32_sfloat,
    write: bool = true,
    compare: vk.CompareOp = .greater_or_equal,
    /// 深度偏移（常数、斜率）：边线画在面上不闪
    bias: ?[2]f32 = null,
};

pub const GraphicsDesc = struct {
    name: [*:0]const u8,
    vertex: ShaderStage,
    fragment: ShaderStage,
    blend: BlendMode = .@"opaque",
    /// 颜色附件的格式（交换链是 B8G8R8A8_SRGB）
    color_format: vk.Format = .b8g8r8a8_srgb,
    /// 后面再接的颜色附件（如拾取用的整数 ID 图）：不混合
    extra_color_formats: []const vk.Format = &.{},
    depth: ?DepthDesc = null,
    topology: Topology = .triangle_list,
    /// 剔除背面（逆时针是正面）
    cull_back: bool = false,
};

const max_color_attachments = 4;

pub const Pipeline = struct {
    handle: vk.Pipeline,

    pub fn initGraphics(dev: *const Device, desc: GraphicsDesc) Error!Pipeline {
        const vs_code = try spirvInfo(desc.vertex.spirv, desc.name);
        const fs_code = try spirvInfo(desc.fragment.spirv, desc.name);
        const stages = [_]vk.PipelineShaderStageCreateInfo{
            .{ .p_next = &vs_code, .stage = .{ .vertex = true }, .module = .null_handle, .p_name = desc.vertex.entry },
            .{ .p_next = &fs_code, .stage = .{ .fragment = true }, .module = .null_handle, .p_name = desc.fragment.entry },
        };
        const vertex_input: vk.PipelineVertexInputStateCreateInfo = .{};
        const input_assembly: vk.PipelineInputAssemblyStateCreateInfo = .{ .topology = switch (desc.topology) {
            .triangle_list => .triangle_list,
            .line_list => .line_list,
            .point_list => .point_list,
        } };
        const viewport: vk.PipelineViewportStateCreateInfo = .{ .viewport_count = 1, .scissor_count = 1 };
        const bias = if (desc.depth) |d| d.bias else null;
        const raster: vk.PipelineRasterizationStateCreateInfo = .{
            .polygon_mode = .fill,
            .cull_mode = .{ .back = desc.cull_back },
            .front_face = .counter_clockwise,
            .depth_bias_enable = if (bias != null) vk.TRUE else vk.FALSE,
            .depth_bias_constant_factor = if (bias) |b| b[0] else 0,
            .depth_bias_clamp = 0,
            .depth_bias_slope_factor = if (bias) |b| b[1] else 0,
            .line_width = 1,
        };
        const multisample: vk.PipelineMultisampleStateCreateInfo = .{ .rasterization_samples = .{ .@"1" = true }, .min_sample_shading = 0 };
        const rgba: vk.ColorComponentFlags = .{ .r = true, .g = true, .b = true, .a = true };
        const attachment: vk.PipelineColorBlendAttachmentState = switch (desc.blend) {
            .@"opaque" => .{ .src_color_blend_factor = .one, .dst_color_blend_factor = .zero, .color_blend_op = .add, .src_alpha_blend_factor = .one, .dst_alpha_blend_factor = .zero, .alpha_blend_op = .add, .color_write_mask = rgba },
            .premultiplied_alpha => .{ .blend_enable = vk.TRUE, .src_color_blend_factor = .one, .dst_color_blend_factor = .one_minus_src_alpha, .color_blend_op = .add, .src_alpha_blend_factor = .one, .dst_alpha_blend_factor = .one_minus_src_alpha, .alpha_blend_op = .add, .color_write_mask = rgba },
        };
        // 第一个颜色附件按 blend，后面的（整数格式不能混合）一律不混合
        const n_colors = 1 + desc.extra_color_formats.len;
        std.debug.assert(n_colors <= max_color_attachments);
        var attachments: [max_color_attachments]vk.PipelineColorBlendAttachmentState = undefined;
        var formats: [max_color_attachments]vk.Format = undefined;
        attachments[0] = attachment;
        formats[0] = desc.color_format;
        for (desc.extra_color_formats, 1..) |f, i| {
            attachments[i] = .{ .src_color_blend_factor = .one, .dst_color_blend_factor = .zero, .color_blend_op = .add, .src_alpha_blend_factor = .one, .dst_alpha_blend_factor = .zero, .alpha_blend_op = .add, .color_write_mask = rgba };
            formats[i] = f;
        }
        const blend: vk.PipelineColorBlendStateCreateInfo = .{ .logic_op = .copy, .attachment_count = @intCast(n_colors), .p_attachments = &attachments, .blend_constants = .{ 0, 0, 0, 0 } };
        const depth_state: vk.PipelineDepthStencilStateCreateInfo = if (desc.depth) |d| .{
            .depth_test_enable = vk.TRUE,
            .depth_write_enable = if (d.write) vk.TRUE else vk.FALSE,
            .depth_compare_op = d.compare,
            .depth_bounds_test_enable = vk.FALSE,
            .stencil_test_enable = vk.FALSE,
            .front = std.mem.zeroes(vk.StencilOpState),
            .back = std.mem.zeroes(vk.StencilOpState),
            .min_depth_bounds = 0,
            .max_depth_bounds = 1,
        } else std.mem.zeroes(vk.PipelineDepthStencilStateCreateInfo);
        const dynamic_states = [_]vk.DynamicState{ .viewport, .scissor };
        const dynamic: vk.PipelineDynamicStateCreateInfo = .{ .dynamic_state_count = dynamic_states.len, .p_dynamic_states = &dynamic_states };
        const rendering: vk.PipelineRenderingCreateInfo = .{ .view_mask = 0, .color_attachment_count = @intCast(n_colors), .p_color_attachment_formats = &formats, .depth_attachment_format = if (desc.depth) |d| d.format else .undefined, .stencil_attachment_format = .undefined };
        const info: vk.GraphicsPipelineCreateInfo = .{
            .p_next = &rendering,
            .stage_count = stages.len,
            .p_stages = &stages,
            .p_vertex_input_state = &vertex_input,
            .p_input_assembly_state = &input_assembly,
            .p_viewport_state = &viewport,
            .p_rasterization_state = &raster,
            .p_multisample_state = &multisample,
            .p_color_blend_state = &blend,
            .p_depth_stencil_state = if (desc.depth != null) &depth_state else null,
            .p_dynamic_state = &dynamic,
            .layout = dev.pipeline_layout,
            .render_pass = .null_handle,
            .subpass = 0,
            .base_pipeline_index = -1,
        };
        var handle: vk.Pipeline = .null_handle;
        try check(dev.dvk.createGraphicsPipelines(dev.device, dev.pipeline_cache.handle, 1, @ptrCast(&info), null, @ptrCast(&handle)), "vkCreateGraphicsPipelines");
        dev.setName(.pipeline, @intFromEnum(handle), desc.name);
        return .{ .handle = handle };
    }

    /// 调用方保证 GPU 已不再用它
    pub fn deinit(p: *Pipeline, dev: *const Device) void {
        dev.dvk.destroyPipeline(dev.device, p.handle, null);
        p.handle = .null_handle;
    }
};

/// 查魔数和长度，包成挂在阶段 pNext 上的模块信息
fn spirvInfo(spirv: []align(4) const u8, name: [*:0]const u8) Error!vk.ShaderModuleCreateInfo {
    if (spirv.len < 20 or spirv.len % 4 != 0 or !std.mem.eql(u8, spirv[0..4], &.{ 0x03, 0x02, 0x23, 0x07 })) {
        std.log.scoped(.gpu).err("invalid SPIR-V for pipeline {s}", .{name});
        return error.InvalidShader;
    }
    return .{ .code_size = spirv.len, .p_code = @ptrCast(spirv.ptr) };
}
