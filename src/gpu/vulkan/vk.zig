//! 生成的，不要手改。生成：`zig build gen-vk`（tools/gen/vk，输入 third_party/vulkan/vk.xml）。
//! 核心 1.4 以内，扩展见生成器里的清单。
const std = @import("std");

pub fn makeApiVersion(variant: u32, major: u32, minor: u32, patch: u32) u32 {
    return (variant << 29) | (major << 22) | (minor << 12) | patch;
}
pub const api_version_1_4 = makeApiVersion(0, 1, 4, 0);
pub const TRUE: Bool32 = 1;
pub const FALSE: Bool32 = 0;

/// 位掩码的方法（每个 Flags 类型都有）
pub fn FlagsMixin(comptime F: type) type {
    const Int = @typeInfo(F).@"struct".backing_integer.?;
    return struct {
        pub fn toInt(f: F) Int {
            return @bitCast(f);
        }
        pub fn fromInt(i: Int) F {
            return @bitCast(i);
        }
        pub fn merge(a: F, b: F) F {
            return fromInt(toInt(a) | toInt(b));
        }
        pub fn intersect(a: F, b: F) F {
            return fromInt(toInt(a) & toInt(b));
        }
        pub fn subtract(a: F, b: F) F {
            return fromInt(toInt(a) & ~toInt(b));
        }
        pub fn contains(a: F, b: F) bool {
            return toInt(a) & toInt(b) == toInt(b);
        }
        pub fn isEmpty(a: F) bool {
            return toInt(a) == 0;
        }
    };
}

pub const lod_clamp_none: f32 = 1000.0;
pub const queue_family_ignored: u32 = ~@as(u32, 0);
pub const remaining_array_layers: u32 = ~@as(u32, 0);
pub const remaining_mip_levels: u32 = ~@as(u32, 0);
pub const whole_size: u64 = ~@as(u64, 0);
pub const max_memory_types: u32 = 32;
pub const max_physical_device_name_size: u32 = 256;
pub const uuid_size: u32 = 16;
pub const max_extension_name_size: u32 = 256;
pub const max_description_size: u32 = 256;
pub const max_memory_heaps: u32 = 16;
pub const attachment_unused: u32 = ~@as(u32, 0);
pub const subpass_external: u32 = ~@as(u32, 0);
pub const max_device_group_size: u32 = 32;
pub const luid_size: u32 = 8;
pub const queue_family_external: u32 = ~@as(u32, 1);
pub const max_driver_name_size: u32 = 256;
pub const max_driver_info_size: u32 = 256;
pub const max_global_priority_size: u32 = 16;
pub const khr_surface_spec_version: comptime_int = 25;
pub const khr_surface_extension_name: [:0]const u8 = "VK_KHR_surface";
pub const khr_win32_surface_spec_version: comptime_int = 6;
pub const khr_win32_surface_extension_name: [:0]const u8 = "VK_KHR_win32_surface";
pub const khr_get_surface_capabilities_2_spec_version: comptime_int = 1;
pub const khr_get_surface_capabilities_2_extension_name: [:0]const u8 = "VK_KHR_get_surface_capabilities2";
pub const khr_swapchain_spec_version: comptime_int = 70;
pub const khr_swapchain_extension_name: [:0]const u8 = "VK_KHR_swapchain";
pub const khr_surface_maintenance_1_spec_version: comptime_int = 1;
pub const khr_surface_maintenance_1_extension_name: [:0]const u8 = "VK_KHR_surface_maintenance1";
pub const khr_swapchain_maintenance_1_spec_version: comptime_int = 1;
pub const khr_swapchain_maintenance_1_extension_name: [:0]const u8 = "VK_KHR_swapchain_maintenance1";
pub const khr_present_mode_fifo_latest_ready_spec_version: comptime_int = 1;
pub const khr_present_mode_fifo_latest_ready_extension_name: [:0]const u8 = "VK_KHR_present_mode_fifo_latest_ready";
pub const khr_present_id_2_spec_version: comptime_int = 1;
pub const khr_present_id_2_extension_name: [:0]const u8 = "VK_KHR_present_id2";
pub const khr_present_wait_2_spec_version: comptime_int = 1;
pub const khr_present_wait_2_extension_name: [:0]const u8 = "VK_KHR_present_wait2";
pub const ext_debug_utils_spec_version: comptime_int = 2;
pub const ext_debug_utils_extension_name: [:0]const u8 = "VK_EXT_debug_utils";
pub const ext_layer_settings_spec_version: comptime_int = 2;
pub const ext_layer_settings_extension_name: [:0]const u8 = "VK_EXT_layer_settings";
pub const ext_memory_budget_spec_version: comptime_int = 1;
pub const ext_memory_budget_extension_name: [:0]const u8 = "VK_EXT_memory_budget";
pub const ext_memory_priority_spec_version: comptime_int = 1;
pub const ext_memory_priority_extension_name: [:0]const u8 = "VK_EXT_memory_priority";
pub const ext_pageable_device_local_memory_spec_version: comptime_int = 1;
pub const ext_pageable_device_local_memory_extension_name: [:0]const u8 = "VK_EXT_pageable_device_local_memory";
pub const khr_deferred_host_operations_spec_version: comptime_int = 4;
pub const khr_deferred_host_operations_extension_name: [:0]const u8 = "VK_KHR_deferred_host_operations";
pub const khr_acceleration_structure_spec_version: comptime_int = 13;
pub const khr_acceleration_structure_extension_name: [:0]const u8 = "VK_KHR_acceleration_structure";
pub const khr_ray_query_spec_version: comptime_int = 1;
pub const khr_ray_query_extension_name: [:0]const u8 = "VK_KHR_ray_query";
pub const ext_mesh_shader_spec_version: comptime_int = 1;
pub const ext_mesh_shader_extension_name: [:0]const u8 = "VK_EXT_mesh_shader";
pub const ext_descriptor_buffer_spec_version: comptime_int = 1;
pub const ext_descriptor_buffer_extension_name: [:0]const u8 = "VK_EXT_descriptor_buffer";
pub const ext_descriptor_heap_spec_version: comptime_int = 1;
pub const ext_descriptor_heap_extension_name: [:0]const u8 = "VK_EXT_descriptor_heap";
pub const khr_calibrated_timestamps_spec_version: comptime_int = 1;
pub const khr_calibrated_timestamps_extension_name: [:0]const u8 = "VK_KHR_calibrated_timestamps";

pub const SampleMask = u32;
pub const Bool32 = u32;
pub const Flags = u32;
pub const Flags64 = u64;
pub const DeviceSize = u64;
pub const DeviceAddress = u64;
pub const FramebufferCreateFlags = packed struct(u32) {
    imageless: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const QueryPoolCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const RenderPassCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const SamplerCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    descriptor_buffer_capture_replay_ext: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PipelineLayoutCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PipelineCacheCreateFlags = packed struct(u32) {
    externally_synchronized: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PipelineDepthStencilStateCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PipelineDynamicStateCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PipelineColorBlendStateCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PipelineMultisampleStateCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PipelineRasterizationStateCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PipelineViewportStateCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PipelineTessellationStateCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PipelineInputAssemblyStateCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PipelineVertexInputStateCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PipelineShaderStageCreateFlags = packed struct(u32) {
    allow_varying_subgroup_size: bool = false,
    require_full_subgroups: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const DescriptorSetLayoutCreateFlags = packed struct(u32) {
    push_descriptor: bool = false,
    update_after_bind_pool: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    descriptor_buffer_ext: bool = false,
    embedded_immutable_samplers_ext: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const BufferViewCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const InstanceCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const DeviceCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const DeviceQueueCreateFlags = packed struct(u32) {
    protected: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const QueueFlags = packed struct(u32) {
    graphics: bool = false,
    compute: bool = false,
    transfer: bool = false,
    sparse_binding: bool = false,
    protected: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const MemoryPropertyFlags = packed struct(u32) {
    device_local: bool = false,
    host_visible: bool = false,
    host_coherent: bool = false,
    host_cached: bool = false,
    lazily_allocated: bool = false,
    protected: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const MemoryHeapFlags = packed struct(u32) {
    device_local: bool = false,
    multi_instance: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const AccessFlags = packed struct(u32) {
    indirect_command_read: bool = false,
    index_read: bool = false,
    vertex_attribute_read: bool = false,
    uniform_read: bool = false,
    input_attachment_read: bool = false,
    shader_read: bool = false,
    shader_write: bool = false,
    color_attachment_read: bool = false,
    color_attachment_write: bool = false,
    depth_stencil_attachment_read: bool = false,
    depth_stencil_attachment_write: bool = false,
    transfer_read: bool = false,
    transfer_write: bool = false,
    host_read: bool = false,
    host_write: bool = false,
    memory_read: bool = false,
    memory_write: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    acceleration_structure_read_khr: bool = false,
    acceleration_structure_write_khr: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
    pub const none: @This() = @bitCast(@as(u32, 0x0));
};
pub const BufferUsageFlags = packed struct(u32) {
    transfer_src: bool = false,
    transfer_dst: bool = false,
    uniform_texel_buffer: bool = false,
    storage_texel_buffer: bool = false,
    uniform_buffer: bool = false,
    storage_buffer: bool = false,
    index_buffer: bool = false,
    vertex_buffer: bool = false,
    indirect_buffer: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    shader_device_address: bool = false,
    _reserved_bit_18: bool = false,
    acceleration_structure_build_input_read_only_khr: bool = false,
    acceleration_structure_storage_khr: bool = false,
    sampler_descriptor_buffer_ext: bool = false,
    resource_descriptor_buffer_ext: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    push_descriptors_descriptor_buffer_ext: bool = false,
    _reserved_bit_27: bool = false,
    descriptor_heap_ext: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const BufferCreateFlags = packed struct(u32) {
    sparse_binding: bool = false,
    sparse_residency: bool = false,
    sparse_aliased: bool = false,
    protected: bool = false,
    device_address_capture_replay: bool = false,
    descriptor_buffer_capture_replay_ext: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const ShaderStageFlags = packed struct(u32) {
    vertex: bool = false,
    tessellation_control: bool = false,
    tessellation_evaluation: bool = false,
    geometry: bool = false,
    fragment: bool = false,
    compute: bool = false,
    task_ext: bool = false,
    mesh_ext: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
    pub const all_graphics: @This() = @bitCast(@as(u32, 0x1f));
    pub const all: @This() = @bitCast(@as(u32, 0x7fffffff));
};
pub const ImageUsageFlags = packed struct(u32) {
    transfer_src: bool = false,
    transfer_dst: bool = false,
    sampled: bool = false,
    storage: bool = false,
    color_attachment: bool = false,
    depth_stencil_attachment: bool = false,
    transient_attachment: bool = false,
    input_attachment: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    host_transfer: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const ImageCreateFlags = packed struct(u32) {
    sparse_binding: bool = false,
    sparse_residency: bool = false,
    sparse_aliased: bool = false,
    mutable_format: bool = false,
    cube_compatible: bool = false,
    @"2d_array_compatible": bool = false,
    split_instance_bind_regions: bool = false,
    block_texel_view_compatible: bool = false,
    extended_usage: bool = false,
    disjoint: bool = false,
    alias: bool = false,
    protected: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    descriptor_heap_capture_replay_ext: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
    pub const descriptor_buffer_capture_replay_ext: @This() = .{ .descriptor_heap_capture_replay_ext = true };
};
pub const ImageViewCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    descriptor_buffer_capture_replay_ext: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PipelineCreateFlags = packed struct(u32) {
    disable_optimization: bool = false,
    allow_derivatives: bool = false,
    derivative: bool = false,
    view_index_from_device_index: bool = false,
    dispatch_base: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    fail_on_pipeline_compile_required: bool = false,
    early_return_on_failure: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    no_protected_access: bool = false,
    _reserved_bit_28: bool = false,
    descriptor_buffer_ext: bool = false,
    protected_access_only: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const ColorComponentFlags = packed struct(u32) {
    r: bool = false,
    g: bool = false,
    b: bool = false,
    a: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const FenceCreateFlags = packed struct(u32) {
    signaled: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const SemaphoreCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const FormatFeatureFlags = packed struct(u32) {
    sampled_image: bool = false,
    storage_image: bool = false,
    storage_image_atomic: bool = false,
    uniform_texel_buffer: bool = false,
    storage_texel_buffer: bool = false,
    storage_texel_buffer_atomic: bool = false,
    vertex_buffer: bool = false,
    color_attachment: bool = false,
    color_attachment_blend: bool = false,
    depth_stencil_attachment: bool = false,
    blit_src: bool = false,
    blit_dst: bool = false,
    sampled_image_filter_linear: bool = false,
    _reserved_bit_13: bool = false,
    transfer_src: bool = false,
    transfer_dst: bool = false,
    sampled_image_filter_minmax: bool = false,
    midpoint_chroma_samples: bool = false,
    sampled_image_ycbcr_conversion_linear_filter: bool = false,
    sampled_image_ycbcr_conversion_separate_reconstruction_filter: bool = false,
    sampled_image_ycbcr_conversion_chroma_reconstruction_explicit: bool = false,
    sampled_image_ycbcr_conversion_chroma_reconstruction_explicit_forceable: bool = false,
    disjoint: bool = false,
    cosited_chroma_samples: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    acceleration_structure_vertex_buffer_khr: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const QueryControlFlags = packed struct(u32) {
    precise: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const QueryResultFlags = packed struct(u32) {
    @"64": bool = false,
    wait: bool = false,
    with_availability: bool = false,
    partial: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const ShaderModuleCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const EventCreateFlags = packed struct(u32) {
    device_only: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const CommandPoolCreateFlags = packed struct(u32) {
    transient: bool = false,
    reset_command_buffer: bool = false,
    protected: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const CommandPoolResetFlags = packed struct(u32) {
    release_resources: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const CommandBufferResetFlags = packed struct(u32) {
    release_resources: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const CommandBufferUsageFlags = packed struct(u32) {
    one_time_submit: bool = false,
    render_pass_continue: bool = false,
    simultaneous_use: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const QueryPipelineStatisticFlags = packed struct(u32) {
    input_assembly_vertices: bool = false,
    input_assembly_primitives: bool = false,
    vertex_shader_invocations: bool = false,
    geometry_shader_invocations: bool = false,
    geometry_shader_primitives: bool = false,
    clipping_invocations: bool = false,
    clipping_primitives: bool = false,
    fragment_shader_invocations: bool = false,
    tessellation_control_shader_patches: bool = false,
    tessellation_evaluation_shader_invocations: bool = false,
    compute_shader_invocations: bool = false,
    task_shader_invocations_ext: bool = false,
    mesh_shader_invocations_ext: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const MemoryMapFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const MemoryUnmapFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const ImageAspectFlags = packed struct(u32) {
    color: bool = false,
    depth: bool = false,
    stencil: bool = false,
    metadata: bool = false,
    plane_0: bool = false,
    plane_1: bool = false,
    plane_2: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
    pub const none: @This() = @bitCast(@as(u32, 0x0));
};
pub const SparseMemoryBindFlags = packed struct(u32) {
    metadata: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const SparseImageFormatFlags = packed struct(u32) {
    single_miptail: bool = false,
    aligned_mip_size: bool = false,
    nonstandard_block_size: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const SubpassDescriptionFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PipelineStageFlags = packed struct(u32) {
    top_of_pipe: bool = false,
    draw_indirect: bool = false,
    vertex_input: bool = false,
    vertex_shader: bool = false,
    tessellation_control_shader: bool = false,
    tessellation_evaluation_shader: bool = false,
    geometry_shader: bool = false,
    fragment_shader: bool = false,
    early_fragment_tests: bool = false,
    late_fragment_tests: bool = false,
    color_attachment_output: bool = false,
    compute_shader: bool = false,
    transfer: bool = false,
    bottom_of_pipe: bool = false,
    host: bool = false,
    all_graphics: bool = false,
    all_commands: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    task_shader_ext: bool = false,
    mesh_shader_ext: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    acceleration_structure_build_khr: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
    pub const none: @This() = @bitCast(@as(u32, 0x0));
};
pub const SampleCountFlags = packed struct(u32) {
    @"1": bool = false,
    @"2": bool = false,
    @"4": bool = false,
    @"8": bool = false,
    @"16": bool = false,
    @"32": bool = false,
    @"64": bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const AttachmentDescriptionFlags = packed struct(u32) {
    may_alias: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const StencilFaceFlags = packed struct(u32) {
    front: bool = false,
    back: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
    pub const front_and_back: @This() = @bitCast(@as(u32, 0x3));
    pub const stencil_front_and_back: @This() = front_and_back;
};
pub const CullModeFlags = packed struct(u32) {
    front: bool = false,
    back: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
    pub const none: @This() = @bitCast(@as(u32, 0x0));
    pub const front_and_back: @This() = @bitCast(@as(u32, 0x3));
};
pub const DescriptorPoolCreateFlags = packed struct(u32) {
    free_descriptor_set: bool = false,
    update_after_bind: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const DescriptorPoolResetFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const DependencyFlags = packed struct(u32) {
    by_region: bool = false,
    view_local: bool = false,
    device_group: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const SubgroupFeatureFlags = packed struct(u32) {
    basic: bool = false,
    vote: bool = false,
    arithmetic: bool = false,
    ballot: bool = false,
    shuffle: bool = false,
    shuffle_relative: bool = false,
    clustered: bool = false,
    quad: bool = false,
    _reserved_bit_8: bool = false,
    rotate: bool = false,
    rotate_clustered: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const GeometryFlagsKHR = packed struct(u32) {
    @"opaque": bool = false,
    no_duplicate_any_hit_invocation: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const GeometryInstanceFlagsKHR = packed struct(u32) {
    triangle_facing_cull_disable: bool = false,
    triangle_flip_facing: bool = false,
    force_opaque: bool = false,
    force_no_opaque: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
    pub const triangle_front_counterclockwise: @This() = .{ .triangle_flip_facing = true };
};
pub const BuildAccelerationStructureFlagsKHR = packed struct(u32) {
    allow_update: bool = false,
    allow_compaction: bool = false,
    prefer_fast_trace: bool = false,
    prefer_fast_build: bool = false,
    low_memory: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PrivateDataSlotCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const AccelerationStructureCreateFlagsKHR = packed struct(u32) {
    device_address_capture_replay: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    descriptor_buffer_capture_replay_ext: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const DescriptorUpdateTemplateCreateFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PipelineCreationFeedbackFlags = packed struct(u32) {
    valid: bool = false,
    application_pipeline_cache_hit: bool = false,
    base_pipeline_acceleration: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const SemaphoreWaitFlags = packed struct(u32) {
    any: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const AccessFlags2 = packed struct(u64) {
    indirect_command_read: bool = false,
    index_read: bool = false,
    vertex_attribute_read: bool = false,
    uniform_read: bool = false,
    input_attachment_read: bool = false,
    shader_read: bool = false,
    shader_write: bool = false,
    color_attachment_read: bool = false,
    color_attachment_write: bool = false,
    depth_stencil_attachment_read: bool = false,
    depth_stencil_attachment_write: bool = false,
    transfer_read: bool = false,
    transfer_write: bool = false,
    host_read: bool = false,
    host_write: bool = false,
    memory_read: bool = false,
    memory_write: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    shader_sampled_read: bool = false,
    shader_storage_read: bool = false,
    shader_storage_write: bool = false,
    _reserved_bit_35: bool = false,
    _reserved_bit_36: bool = false,
    _reserved_bit_37: bool = false,
    _reserved_bit_38: bool = false,
    _reserved_bit_39: bool = false,
    _reserved_bit_40: bool = false,
    descriptor_buffer_read_ext: bool = false,
    _reserved_bit_42: bool = false,
    _reserved_bit_43: bool = false,
    _reserved_bit_44: bool = false,
    _reserved_bit_45: bool = false,
    _reserved_bit_46: bool = false,
    _reserved_bit_47: bool = false,
    _reserved_bit_48: bool = false,
    _reserved_bit_49: bool = false,
    _reserved_bit_50: bool = false,
    _reserved_bit_51: bool = false,
    _reserved_bit_52: bool = false,
    _reserved_bit_53: bool = false,
    _reserved_bit_54: bool = false,
    _reserved_bit_55: bool = false,
    _reserved_bit_56: bool = false,
    sampler_heap_read_ext: bool = false,
    resource_heap_read_ext: bool = false,
    _reserved_bit_59: bool = false,
    _reserved_bit_60: bool = false,
    _reserved_bit_61: bool = false,
    _reserved_bit_62: bool = false,
    _reserved_bit_63: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
    pub const none: @This() = @bitCast(@as(u64, 0x0));
};
pub const PipelineStageFlags2 = packed struct(u64) {
    top_of_pipe: bool = false,
    draw_indirect: bool = false,
    vertex_input: bool = false,
    vertex_shader: bool = false,
    tessellation_control_shader: bool = false,
    tessellation_evaluation_shader: bool = false,
    geometry_shader: bool = false,
    fragment_shader: bool = false,
    early_fragment_tests: bool = false,
    late_fragment_tests: bool = false,
    color_attachment_output: bool = false,
    compute_shader: bool = false,
    all_transfer: bool = false,
    bottom_of_pipe: bool = false,
    host: bool = false,
    all_graphics: bool = false,
    all_commands: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    copy: bool = false,
    resolve: bool = false,
    blit: bool = false,
    clear: bool = false,
    index_input: bool = false,
    vertex_attribute_input: bool = false,
    pre_rasterization_shaders: bool = false,
    _reserved_bit_39: bool = false,
    _reserved_bit_40: bool = false,
    _reserved_bit_41: bool = false,
    _reserved_bit_42: bool = false,
    _reserved_bit_43: bool = false,
    _reserved_bit_44: bool = false,
    _reserved_bit_45: bool = false,
    _reserved_bit_46: bool = false,
    _reserved_bit_47: bool = false,
    _reserved_bit_48: bool = false,
    _reserved_bit_49: bool = false,
    _reserved_bit_50: bool = false,
    _reserved_bit_51: bool = false,
    _reserved_bit_52: bool = false,
    _reserved_bit_53: bool = false,
    _reserved_bit_54: bool = false,
    _reserved_bit_55: bool = false,
    _reserved_bit_56: bool = false,
    _reserved_bit_57: bool = false,
    _reserved_bit_58: bool = false,
    _reserved_bit_59: bool = false,
    _reserved_bit_60: bool = false,
    _reserved_bit_61: bool = false,
    _reserved_bit_62: bool = false,
    _reserved_bit_63: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
    pub const none: @This() = @bitCast(@as(u64, 0x0));
    pub const transfer: @This() = .{ .all_transfer = true };
};
pub const FormatFeatureFlags2 = packed struct(u64) {
    sampled_image: bool = false,
    storage_image: bool = false,
    storage_image_atomic: bool = false,
    uniform_texel_buffer: bool = false,
    storage_texel_buffer: bool = false,
    storage_texel_buffer_atomic: bool = false,
    vertex_buffer: bool = false,
    color_attachment: bool = false,
    color_attachment_blend: bool = false,
    depth_stencil_attachment: bool = false,
    blit_src: bool = false,
    blit_dst: bool = false,
    sampled_image_filter_linear: bool = false,
    sampled_image_filter_cubic: bool = false,
    transfer_src: bool = false,
    transfer_dst: bool = false,
    sampled_image_filter_minmax: bool = false,
    midpoint_chroma_samples: bool = false,
    sampled_image_ycbcr_conversion_linear_filter: bool = false,
    sampled_image_ycbcr_conversion_separate_reconstruction_filter: bool = false,
    sampled_image_ycbcr_conversion_chroma_reconstruction_explicit: bool = false,
    sampled_image_ycbcr_conversion_chroma_reconstruction_explicit_forceable: bool = false,
    disjoint: bool = false,
    cosited_chroma_samples: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    acceleration_structure_vertex_buffer_khr: bool = false,
    _reserved_bit_30: bool = false,
    storage_read_without_format: bool = false,
    storage_write_without_format: bool = false,
    sampled_image_depth_comparison: bool = false,
    _reserved_bit_34: bool = false,
    _reserved_bit_35: bool = false,
    _reserved_bit_36: bool = false,
    _reserved_bit_37: bool = false,
    _reserved_bit_38: bool = false,
    _reserved_bit_39: bool = false,
    _reserved_bit_40: bool = false,
    _reserved_bit_41: bool = false,
    _reserved_bit_42: bool = false,
    _reserved_bit_43: bool = false,
    _reserved_bit_44: bool = false,
    _reserved_bit_45: bool = false,
    host_image_transfer: bool = false,
    _reserved_bit_47: bool = false,
    _reserved_bit_48: bool = false,
    _reserved_bit_49: bool = false,
    _reserved_bit_50: bool = false,
    _reserved_bit_51: bool = false,
    _reserved_bit_52: bool = false,
    _reserved_bit_53: bool = false,
    _reserved_bit_54: bool = false,
    _reserved_bit_55: bool = false,
    _reserved_bit_56: bool = false,
    _reserved_bit_57: bool = false,
    _reserved_bit_58: bool = false,
    _reserved_bit_59: bool = false,
    _reserved_bit_60: bool = false,
    _reserved_bit_61: bool = false,
    _reserved_bit_62: bool = false,
    _reserved_bit_63: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const RenderingFlags = packed struct(u32) {
    contents_secondary_command_buffers: bool = false,
    suspending: bool = false,
    resuming: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PipelineCreateFlags2 = packed struct(u64) {
    disable_optimization: bool = false,
    allow_derivatives: bool = false,
    derivative: bool = false,
    view_index_from_device_index: bool = false,
    dispatch_base: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    fail_on_pipeline_compile_required: bool = false,
    early_return_on_failure: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    no_protected_access: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    protected_access_only: bool = false,
    _reserved_bit_31: bool = false,
    _reserved_bit_32: bool = false,
    _reserved_bit_33: bool = false,
    _reserved_bit_34: bool = false,
    _reserved_bit_35: bool = false,
    descriptor_heap_ext: bool = false,
    _reserved_bit_37: bool = false,
    _reserved_bit_38: bool = false,
    _reserved_bit_39: bool = false,
    _reserved_bit_40: bool = false,
    _reserved_bit_41: bool = false,
    _reserved_bit_42: bool = false,
    _reserved_bit_43: bool = false,
    _reserved_bit_44: bool = false,
    _reserved_bit_45: bool = false,
    _reserved_bit_46: bool = false,
    _reserved_bit_47: bool = false,
    _reserved_bit_48: bool = false,
    _reserved_bit_49: bool = false,
    _reserved_bit_50: bool = false,
    _reserved_bit_51: bool = false,
    _reserved_bit_52: bool = false,
    _reserved_bit_53: bool = false,
    _reserved_bit_54: bool = false,
    _reserved_bit_55: bool = false,
    _reserved_bit_56: bool = false,
    _reserved_bit_57: bool = false,
    _reserved_bit_58: bool = false,
    _reserved_bit_59: bool = false,
    _reserved_bit_60: bool = false,
    _reserved_bit_61: bool = false,
    _reserved_bit_62: bool = false,
    _reserved_bit_63: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const BufferUsageFlags2 = packed struct(u64) {
    transfer_src: bool = false,
    transfer_dst: bool = false,
    uniform_texel_buffer: bool = false,
    storage_texel_buffer: bool = false,
    uniform_buffer: bool = false,
    storage_buffer: bool = false,
    index_buffer: bool = false,
    vertex_buffer: bool = false,
    indirect_buffer: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    shader_device_address: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    descriptor_heap_ext: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    _reserved_bit_32: bool = false,
    _reserved_bit_33: bool = false,
    _reserved_bit_34: bool = false,
    _reserved_bit_35: bool = false,
    _reserved_bit_36: bool = false,
    _reserved_bit_37: bool = false,
    _reserved_bit_38: bool = false,
    _reserved_bit_39: bool = false,
    _reserved_bit_40: bool = false,
    _reserved_bit_41: bool = false,
    _reserved_bit_42: bool = false,
    _reserved_bit_43: bool = false,
    _reserved_bit_44: bool = false,
    _reserved_bit_45: bool = false,
    _reserved_bit_46: bool = false,
    _reserved_bit_47: bool = false,
    _reserved_bit_48: bool = false,
    _reserved_bit_49: bool = false,
    _reserved_bit_50: bool = false,
    _reserved_bit_51: bool = false,
    _reserved_bit_52: bool = false,
    _reserved_bit_53: bool = false,
    _reserved_bit_54: bool = false,
    _reserved_bit_55: bool = false,
    _reserved_bit_56: bool = false,
    _reserved_bit_57: bool = false,
    _reserved_bit_58: bool = false,
    _reserved_bit_59: bool = false,
    _reserved_bit_60: bool = false,
    _reserved_bit_61: bool = false,
    _reserved_bit_62: bool = false,
    _reserved_bit_63: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const TensorViewCreateFlagsARM = packed struct(u64) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    _reserved_bit_32: bool = false,
    _reserved_bit_33: bool = false,
    _reserved_bit_34: bool = false,
    _reserved_bit_35: bool = false,
    _reserved_bit_36: bool = false,
    _reserved_bit_37: bool = false,
    _reserved_bit_38: bool = false,
    _reserved_bit_39: bool = false,
    _reserved_bit_40: bool = false,
    _reserved_bit_41: bool = false,
    _reserved_bit_42: bool = false,
    _reserved_bit_43: bool = false,
    _reserved_bit_44: bool = false,
    _reserved_bit_45: bool = false,
    _reserved_bit_46: bool = false,
    _reserved_bit_47: bool = false,
    _reserved_bit_48: bool = false,
    _reserved_bit_49: bool = false,
    _reserved_bit_50: bool = false,
    _reserved_bit_51: bool = false,
    _reserved_bit_52: bool = false,
    _reserved_bit_53: bool = false,
    _reserved_bit_54: bool = false,
    _reserved_bit_55: bool = false,
    _reserved_bit_56: bool = false,
    _reserved_bit_57: bool = false,
    _reserved_bit_58: bool = false,
    _reserved_bit_59: bool = false,
    _reserved_bit_60: bool = false,
    _reserved_bit_61: bool = false,
    _reserved_bit_62: bool = false,
    _reserved_bit_63: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const SpirvResourceTypeFlagsEXT = packed struct(u32) {
    sampler: bool = false,
    sampled_image: bool = false,
    read_only_image: bool = false,
    read_write_image: bool = false,
    combined_sampled_image: bool = false,
    uniform_buffer: bool = false,
    read_only_storage_buffer: bool = false,
    read_write_storage_buffer: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
    pub const all: @This() = @bitCast(@as(u32, 0x7fffffff));
};
pub const CompositeAlphaFlagsKHR = packed struct(u32) {
    @"opaque": bool = false,
    pre_multiplied: bool = false,
    post_multiplied: bool = false,
    inherit: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const SurfaceTransformFlagsKHR = packed struct(u32) {
    identity: bool = false,
    rotate_90: bool = false,
    rotate_180: bool = false,
    rotate_270: bool = false,
    horizontal_mirror: bool = false,
    horizontal_mirror_rotate_90: bool = false,
    horizontal_mirror_rotate_180: bool = false,
    horizontal_mirror_rotate_270: bool = false,
    inherit: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const SwapchainCreateFlagsKHR = packed struct(u32) {
    split_instance_bind_regions: bool = false,
    protected: bool = false,
    _reserved_bit_2: bool = false,
    deferred_memory_allocation: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    present_id_2: bool = false,
    present_wait_2: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const Win32SurfaceCreateFlagsKHR = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PeerMemoryFeatureFlags = packed struct(u32) {
    copy_src: bool = false,
    copy_dst: bool = false,
    generic_src: bool = false,
    generic_dst: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const MemoryAllocateFlags = packed struct(u32) {
    device_mask: bool = false,
    device_address: bool = false,
    device_address_capture_replay: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const DeviceGroupPresentModeFlagsKHR = packed struct(u32) {
    local: bool = false,
    remote: bool = false,
    sum: bool = false,
    local_multi_device: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const CommandPoolTrimFlags = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const ExternalMemoryHandleTypeFlags = packed struct(u32) {
    opaque_fd: bool = false,
    opaque_win32: bool = false,
    opaque_win32_kmt: bool = false,
    d3d11_texture: bool = false,
    d3d11_texture_kmt: bool = false,
    d3d12_heap: bool = false,
    d3d12_resource: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const ExternalMemoryFeatureFlags = packed struct(u32) {
    dedicated_only: bool = false,
    exportable: bool = false,
    importable: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const ExternalSemaphoreHandleTypeFlags = packed struct(u32) {
    opaque_fd: bool = false,
    opaque_win32: bool = false,
    opaque_win32_kmt: bool = false,
    d3d12_fence: bool = false,
    sync_fd: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
    pub const d3d11_fence: @This() = .{ .d3d12_fence = true };
};
pub const ExternalSemaphoreFeatureFlags = packed struct(u32) {
    exportable: bool = false,
    importable: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const SemaphoreImportFlags = packed struct(u32) {
    temporary: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const ExternalFenceHandleTypeFlags = packed struct(u32) {
    opaque_fd: bool = false,
    opaque_win32: bool = false,
    opaque_win32_kmt: bool = false,
    sync_fd: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const ExternalFenceFeatureFlags = packed struct(u32) {
    exportable: bool = false,
    importable: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const FenceImportFlags = packed struct(u32) {
    temporary: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const DebugUtilsMessageSeverityFlagsEXT = packed struct(u32) {
    verbose: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    info: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    warning: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    @"error": bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const DebugUtilsMessageTypeFlagsEXT = packed struct(u32) {
    general: bool = false,
    validation: bool = false,
    performance: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const DebugUtilsMessengerCreateFlagsEXT = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const DebugUtilsMessengerCallbackDataFlagsEXT = packed struct(u32) {
    _reserved_bit_0: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const DescriptorBindingFlags = packed struct(u32) {
    update_after_bind: bool = false,
    update_unused_while_pending: bool = false,
    partially_bound: bool = false,
    variable_descriptor_count: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const ResolveModeFlags = packed struct(u32) {
    sample_zero: bool = false,
    average: bool = false,
    min: bool = false,
    max: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
    pub const none: @This() = @bitCast(@as(u32, 0x0));
};
pub const ToolPurposeFlags = packed struct(u32) {
    validation: bool = false,
    profiling: bool = false,
    tracing: bool = false,
    additional_features: bool = false,
    modifying_features: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const SubmitFlags = packed struct(u32) {
    protected: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const HostImageCopyFlags = packed struct(u32) {
    memcpy: bool = false,
    _reserved_bit_1: bool = false,
    _reserved_bit_2: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
};
pub const PresentScalingFlagsKHR = packed struct(u32) {
    one_to_one: bool = false,
    aspect_ratio_stretch: bool = false,
    stretch: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
    pub const one_to_one_ext: @This() = .{ .one_to_one = true };
    pub const aspect_ratio_stretch_ext: @This() = .{ .aspect_ratio_stretch = true };
    pub const stretch_ext: @This() = .{ .stretch = true };
};
pub const PresentGravityFlagsKHR = packed struct(u32) {
    min: bool = false,
    max: bool = false,
    centered: bool = false,
    _reserved_bit_3: bool = false,
    _reserved_bit_4: bool = false,
    _reserved_bit_5: bool = false,
    _reserved_bit_6: bool = false,
    _reserved_bit_7: bool = false,
    _reserved_bit_8: bool = false,
    _reserved_bit_9: bool = false,
    _reserved_bit_10: bool = false,
    _reserved_bit_11: bool = false,
    _reserved_bit_12: bool = false,
    _reserved_bit_13: bool = false,
    _reserved_bit_14: bool = false,
    _reserved_bit_15: bool = false,
    _reserved_bit_16: bool = false,
    _reserved_bit_17: bool = false,
    _reserved_bit_18: bool = false,
    _reserved_bit_19: bool = false,
    _reserved_bit_20: bool = false,
    _reserved_bit_21: bool = false,
    _reserved_bit_22: bool = false,
    _reserved_bit_23: bool = false,
    _reserved_bit_24: bool = false,
    _reserved_bit_25: bool = false,
    _reserved_bit_26: bool = false,
    _reserved_bit_27: bool = false,
    _reserved_bit_28: bool = false,
    _reserved_bit_29: bool = false,
    _reserved_bit_30: bool = false,
    _reserved_bit_31: bool = false,
    const M = FlagsMixin(@This());
    pub const toInt = M.toInt;
    pub const fromInt = M.fromInt;
    pub const merge = M.merge;
    pub const intersect = M.intersect;
    pub const subtract = M.subtract;
    pub const contains = M.contains;
    pub const isEmpty = M.isEmpty;
    pub const min_ext: @This() = .{ .min = true };
    pub const max_ext: @This() = .{ .max = true };
    pub const centered_ext: @This() = .{ .centered = true };
};
pub const Instance = enum(usize) { null_handle = 0, _ };
pub const PhysicalDevice = enum(usize) { null_handle = 0, _ };
pub const Device = enum(usize) { null_handle = 0, _ };
pub const Queue = enum(usize) { null_handle = 0, _ };
pub const CommandBuffer = enum(usize) { null_handle = 0, _ };
pub const DeviceMemory = enum(u64) { null_handle = 0, _ };
pub const CommandPool = enum(u64) { null_handle = 0, _ };
pub const Buffer = enum(u64) { null_handle = 0, _ };
pub const BufferView = enum(u64) { null_handle = 0, _ };
pub const Image = enum(u64) { null_handle = 0, _ };
pub const ImageView = enum(u64) { null_handle = 0, _ };
pub const ShaderModule = enum(u64) { null_handle = 0, _ };
pub const Pipeline = enum(u64) { null_handle = 0, _ };
pub const PipelineLayout = enum(u64) { null_handle = 0, _ };
pub const Sampler = enum(u64) { null_handle = 0, _ };
pub const DescriptorSet = enum(u64) { null_handle = 0, _ };
pub const DescriptorSetLayout = enum(u64) { null_handle = 0, _ };
pub const DescriptorPool = enum(u64) { null_handle = 0, _ };
pub const Fence = enum(u64) { null_handle = 0, _ };
pub const Semaphore = enum(u64) { null_handle = 0, _ };
pub const Event = enum(u64) { null_handle = 0, _ };
pub const QueryPool = enum(u64) { null_handle = 0, _ };
pub const Framebuffer = enum(u64) { null_handle = 0, _ };
pub const RenderPass = enum(u64) { null_handle = 0, _ };
pub const PipelineCache = enum(u64) { null_handle = 0, _ };
pub const DescriptorUpdateTemplate = enum(u64) { null_handle = 0, _ };
pub const SamplerYcbcrConversion = enum(u64) { null_handle = 0, _ };
pub const AccelerationStructureKHR = enum(u64) { null_handle = 0, _ };
pub const AccelerationStructureNV = enum(u64) { null_handle = 0, _ };
pub const DeferredOperationKHR = enum(u64) { null_handle = 0, _ };
pub const PrivateDataSlot = enum(u64) { null_handle = 0, _ };
pub const TensorARM = enum(u64) { null_handle = 0, _ };
pub const SurfaceKHR = enum(u64) { null_handle = 0, _ };
pub const SwapchainKHR = enum(u64) { null_handle = 0, _ };
pub const DebugUtilsMessengerEXT = enum(u64) { null_handle = 0, _ };
pub const AttachmentLoadOp = enum(i32) {
    load = 0,
    clear = 1,
    dont_care = 2,
    none = 1000400000,
    _,
};
pub const AttachmentStoreOp = enum(i32) {
    store = 0,
    dont_care = 1,
    none = 1000301000,
    _,
};
pub const BlendFactor = enum(i32) {
    zero = 0,
    one = 1,
    src_color = 2,
    one_minus_src_color = 3,
    dst_color = 4,
    one_minus_dst_color = 5,
    src_alpha = 6,
    one_minus_src_alpha = 7,
    dst_alpha = 8,
    one_minus_dst_alpha = 9,
    constant_color = 10,
    one_minus_constant_color = 11,
    constant_alpha = 12,
    one_minus_constant_alpha = 13,
    src_alpha_saturate = 14,
    src1_color = 15,
    one_minus_src1_color = 16,
    src1_alpha = 17,
    one_minus_src1_alpha = 18,
    _,
};
pub const BlendOp = enum(i32) {
    add = 0,
    subtract = 1,
    reverse_subtract = 2,
    min = 3,
    max = 4,
    _,
};
pub const BorderColor = enum(i32) {
    float_transparent_black = 0,
    int_transparent_black = 1,
    float_opaque_black = 2,
    int_opaque_black = 3,
    float_opaque_white = 4,
    int_opaque_white = 5,
    _,
};
pub const PipelineCacheHeaderVersion = enum(i32) {
    one = 1,
    _,
};
pub const ComponentSwizzle = enum(i32) {
    identity = 0,
    zero = 1,
    one = 2,
    r = 3,
    g = 4,
    b = 5,
    a = 6,
    _,
};
pub const CommandBufferLevel = enum(i32) {
    primary = 0,
    secondary = 1,
    _,
};
pub const CompareOp = enum(i32) {
    never = 0,
    less = 1,
    equal = 2,
    less_or_equal = 3,
    greater = 4,
    not_equal = 5,
    greater_or_equal = 6,
    always = 7,
    _,
};
pub const DescriptorType = enum(i32) {
    sampler = 0,
    combined_image_sampler = 1,
    sampled_image = 2,
    storage_image = 3,
    uniform_texel_buffer = 4,
    storage_texel_buffer = 5,
    uniform_buffer = 6,
    storage_buffer = 7,
    uniform_buffer_dynamic = 8,
    storage_buffer_dynamic = 9,
    input_attachment = 10,
    inline_uniform_block = 1000138000,
    acceleration_structure_khr = 1000150000,
    _,
};
pub const DynamicState = enum(i32) {
    viewport = 0,
    scissor = 1,
    line_width = 2,
    depth_bias = 3,
    blend_constants = 4,
    depth_bounds = 5,
    stencil_compare_mask = 6,
    stencil_write_mask = 7,
    stencil_reference = 8,
    cull_mode = 1000267000,
    front_face = 1000267001,
    primitive_topology = 1000267002,
    viewport_with_count = 1000267003,
    scissor_with_count = 1000267004,
    vertex_input_binding_stride = 1000267005,
    depth_test_enable = 1000267006,
    depth_write_enable = 1000267007,
    depth_compare_op = 1000267008,
    depth_bounds_test_enable = 1000267009,
    stencil_test_enable = 1000267010,
    stencil_op = 1000267011,
    rasterizer_discard_enable = 1000377001,
    depth_bias_enable = 1000377002,
    primitive_restart_enable = 1000377004,
    line_stipple = 1000259000,
    _,
};
pub const PolygonMode = enum(i32) {
    fill = 0,
    line = 1,
    point = 2,
    _,
};
pub const Format = enum(i32) {
    undefined = 0,
    r4g4_unorm_pack8 = 1,
    r4g4b4a4_unorm_pack16 = 2,
    b4g4r4a4_unorm_pack16 = 3,
    r5g6b5_unorm_pack16 = 4,
    b5g6r5_unorm_pack16 = 5,
    r5g5b5a1_unorm_pack16 = 6,
    b5g5r5a1_unorm_pack16 = 7,
    a1r5g5b5_unorm_pack16 = 8,
    r8_unorm = 9,
    r8_snorm = 10,
    r8_uscaled = 11,
    r8_sscaled = 12,
    r8_uint = 13,
    r8_sint = 14,
    r8_srgb = 15,
    r8g8_unorm = 16,
    r8g8_snorm = 17,
    r8g8_uscaled = 18,
    r8g8_sscaled = 19,
    r8g8_uint = 20,
    r8g8_sint = 21,
    r8g8_srgb = 22,
    r8g8b8_unorm = 23,
    r8g8b8_snorm = 24,
    r8g8b8_uscaled = 25,
    r8g8b8_sscaled = 26,
    r8g8b8_uint = 27,
    r8g8b8_sint = 28,
    r8g8b8_srgb = 29,
    b8g8r8_unorm = 30,
    b8g8r8_snorm = 31,
    b8g8r8_uscaled = 32,
    b8g8r8_sscaled = 33,
    b8g8r8_uint = 34,
    b8g8r8_sint = 35,
    b8g8r8_srgb = 36,
    r8g8b8a8_unorm = 37,
    r8g8b8a8_snorm = 38,
    r8g8b8a8_uscaled = 39,
    r8g8b8a8_sscaled = 40,
    r8g8b8a8_uint = 41,
    r8g8b8a8_sint = 42,
    r8g8b8a8_srgb = 43,
    b8g8r8a8_unorm = 44,
    b8g8r8a8_snorm = 45,
    b8g8r8a8_uscaled = 46,
    b8g8r8a8_sscaled = 47,
    b8g8r8a8_uint = 48,
    b8g8r8a8_sint = 49,
    b8g8r8a8_srgb = 50,
    a8b8g8r8_unorm_pack32 = 51,
    a8b8g8r8_snorm_pack32 = 52,
    a8b8g8r8_uscaled_pack32 = 53,
    a8b8g8r8_sscaled_pack32 = 54,
    a8b8g8r8_uint_pack32 = 55,
    a8b8g8r8_sint_pack32 = 56,
    a8b8g8r8_srgb_pack32 = 57,
    a2r10g10b10_unorm_pack32 = 58,
    a2r10g10b10_snorm_pack32 = 59,
    a2r10g10b10_uscaled_pack32 = 60,
    a2r10g10b10_sscaled_pack32 = 61,
    a2r10g10b10_uint_pack32 = 62,
    a2r10g10b10_sint_pack32 = 63,
    a2b10g10r10_unorm_pack32 = 64,
    a2b10g10r10_snorm_pack32 = 65,
    a2b10g10r10_uscaled_pack32 = 66,
    a2b10g10r10_sscaled_pack32 = 67,
    a2b10g10r10_uint_pack32 = 68,
    a2b10g10r10_sint_pack32 = 69,
    r16_unorm = 70,
    r16_snorm = 71,
    r16_uscaled = 72,
    r16_sscaled = 73,
    r16_uint = 74,
    r16_sint = 75,
    r16_sfloat = 76,
    r16g16_unorm = 77,
    r16g16_snorm = 78,
    r16g16_uscaled = 79,
    r16g16_sscaled = 80,
    r16g16_uint = 81,
    r16g16_sint = 82,
    r16g16_sfloat = 83,
    r16g16b16_unorm = 84,
    r16g16b16_snorm = 85,
    r16g16b16_uscaled = 86,
    r16g16b16_sscaled = 87,
    r16g16b16_uint = 88,
    r16g16b16_sint = 89,
    r16g16b16_sfloat = 90,
    r16g16b16a16_unorm = 91,
    r16g16b16a16_snorm = 92,
    r16g16b16a16_uscaled = 93,
    r16g16b16a16_sscaled = 94,
    r16g16b16a16_uint = 95,
    r16g16b16a16_sint = 96,
    r16g16b16a16_sfloat = 97,
    r32_uint = 98,
    r32_sint = 99,
    r32_sfloat = 100,
    r32g32_uint = 101,
    r32g32_sint = 102,
    r32g32_sfloat = 103,
    r32g32b32_uint = 104,
    r32g32b32_sint = 105,
    r32g32b32_sfloat = 106,
    r32g32b32a32_uint = 107,
    r32g32b32a32_sint = 108,
    r32g32b32a32_sfloat = 109,
    r64_uint = 110,
    r64_sint = 111,
    r64_sfloat = 112,
    r64g64_uint = 113,
    r64g64_sint = 114,
    r64g64_sfloat = 115,
    r64g64b64_uint = 116,
    r64g64b64_sint = 117,
    r64g64b64_sfloat = 118,
    r64g64b64a64_uint = 119,
    r64g64b64a64_sint = 120,
    r64g64b64a64_sfloat = 121,
    b10g11r11_ufloat_pack32 = 122,
    e5b9g9r9_ufloat_pack32 = 123,
    d16_unorm = 124,
    x8_d24_unorm_pack32 = 125,
    d32_sfloat = 126,
    s8_uint = 127,
    d16_unorm_s8_uint = 128,
    d24_unorm_s8_uint = 129,
    d32_sfloat_s8_uint = 130,
    bc1_rgb_unorm_block = 131,
    bc1_rgb_srgb_block = 132,
    bc1_rgba_unorm_block = 133,
    bc1_rgba_srgb_block = 134,
    bc2_unorm_block = 135,
    bc2_srgb_block = 136,
    bc3_unorm_block = 137,
    bc3_srgb_block = 138,
    bc4_unorm_block = 139,
    bc4_snorm_block = 140,
    bc5_unorm_block = 141,
    bc5_snorm_block = 142,
    bc6h_ufloat_block = 143,
    bc6h_sfloat_block = 144,
    bc7_unorm_block = 145,
    bc7_srgb_block = 146,
    etc2_r8g8b8_unorm_block = 147,
    etc2_r8g8b8_srgb_block = 148,
    etc2_r8g8b8a1_unorm_block = 149,
    etc2_r8g8b8a1_srgb_block = 150,
    etc2_r8g8b8a8_unorm_block = 151,
    etc2_r8g8b8a8_srgb_block = 152,
    eac_r11_unorm_block = 153,
    eac_r11_snorm_block = 154,
    eac_r11g11_unorm_block = 155,
    eac_r11g11_snorm_block = 156,
    astc_4x4_unorm_block = 157,
    astc_4x4_srgb_block = 158,
    astc_5x4_unorm_block = 159,
    astc_5x4_srgb_block = 160,
    astc_5x5_unorm_block = 161,
    astc_5x5_srgb_block = 162,
    astc_6x5_unorm_block = 163,
    astc_6x5_srgb_block = 164,
    astc_6x6_unorm_block = 165,
    astc_6x6_srgb_block = 166,
    astc_8x5_unorm_block = 167,
    astc_8x5_srgb_block = 168,
    astc_8x6_unorm_block = 169,
    astc_8x6_srgb_block = 170,
    astc_8x8_unorm_block = 171,
    astc_8x8_srgb_block = 172,
    astc_10x5_unorm_block = 173,
    astc_10x5_srgb_block = 174,
    astc_10x6_unorm_block = 175,
    astc_10x6_srgb_block = 176,
    astc_10x8_unorm_block = 177,
    astc_10x8_srgb_block = 178,
    astc_10x10_unorm_block = 179,
    astc_10x10_srgb_block = 180,
    astc_12x10_unorm_block = 181,
    astc_12x10_srgb_block = 182,
    astc_12x12_unorm_block = 183,
    astc_12x12_srgb_block = 184,
    g8b8g8r8_422_unorm = 1000156000,
    b8g8r8g8_422_unorm = 1000156001,
    g8_b8_r8_3plane_420_unorm = 1000156002,
    g8_b8r8_2plane_420_unorm = 1000156003,
    g8_b8_r8_3plane_422_unorm = 1000156004,
    g8_b8r8_2plane_422_unorm = 1000156005,
    g8_b8_r8_3plane_444_unorm = 1000156006,
    r10x6_unorm_pack16 = 1000156007,
    r10x6g10x6_unorm_2pack16 = 1000156008,
    r10x6g10x6b10x6a10x6_unorm_4pack16 = 1000156009,
    g10x6b10x6g10x6r10x6_422_unorm_4pack16 = 1000156010,
    b10x6g10x6r10x6g10x6_422_unorm_4pack16 = 1000156011,
    g10x6_b10x6_r10x6_3plane_420_unorm_3pack16 = 1000156012,
    g10x6_b10x6r10x6_2plane_420_unorm_3pack16 = 1000156013,
    g10x6_b10x6_r10x6_3plane_422_unorm_3pack16 = 1000156014,
    g10x6_b10x6r10x6_2plane_422_unorm_3pack16 = 1000156015,
    g10x6_b10x6_r10x6_3plane_444_unorm_3pack16 = 1000156016,
    r12x4_unorm_pack16 = 1000156017,
    r12x4g12x4_unorm_2pack16 = 1000156018,
    r12x4g12x4b12x4a12x4_unorm_4pack16 = 1000156019,
    g12x4b12x4g12x4r12x4_422_unorm_4pack16 = 1000156020,
    b12x4g12x4r12x4g12x4_422_unorm_4pack16 = 1000156021,
    g12x4_b12x4_r12x4_3plane_420_unorm_3pack16 = 1000156022,
    g12x4_b12x4r12x4_2plane_420_unorm_3pack16 = 1000156023,
    g12x4_b12x4_r12x4_3plane_422_unorm_3pack16 = 1000156024,
    g12x4_b12x4r12x4_2plane_422_unorm_3pack16 = 1000156025,
    g12x4_b12x4_r12x4_3plane_444_unorm_3pack16 = 1000156026,
    g16b16g16r16_422_unorm = 1000156027,
    b16g16r16g16_422_unorm = 1000156028,
    g16_b16_r16_3plane_420_unorm = 1000156029,
    g16_b16r16_2plane_420_unorm = 1000156030,
    g16_b16_r16_3plane_422_unorm = 1000156031,
    g16_b16r16_2plane_422_unorm = 1000156032,
    g16_b16_r16_3plane_444_unorm = 1000156033,
    g8_b8r8_2plane_444_unorm = 1000330000,
    g10x6_b10x6r10x6_2plane_444_unorm_3pack16 = 1000330001,
    g12x4_b12x4r12x4_2plane_444_unorm_3pack16 = 1000330002,
    g16_b16r16_2plane_444_unorm = 1000330003,
    a4r4g4b4_unorm_pack16 = 1000340000,
    a4b4g4r4_unorm_pack16 = 1000340001,
    astc_4x4_sfloat_block = 1000066000,
    astc_5x4_sfloat_block = 1000066001,
    astc_5x5_sfloat_block = 1000066002,
    astc_6x5_sfloat_block = 1000066003,
    astc_6x6_sfloat_block = 1000066004,
    astc_8x5_sfloat_block = 1000066005,
    astc_8x6_sfloat_block = 1000066006,
    astc_8x8_sfloat_block = 1000066007,
    astc_10x5_sfloat_block = 1000066008,
    astc_10x6_sfloat_block = 1000066009,
    astc_10x8_sfloat_block = 1000066010,
    astc_10x10_sfloat_block = 1000066011,
    astc_12x10_sfloat_block = 1000066012,
    astc_12x12_sfloat_block = 1000066013,
    a1b5g5r5_unorm_pack16 = 1000470000,
    a8_unorm = 1000470001,
    _,
};
pub const FrontFace = enum(i32) {
    counter_clockwise = 0,
    clockwise = 1,
    _,
};
pub const ImageLayout = enum(i32) {
    undefined = 0,
    general = 1,
    color_attachment_optimal = 2,
    depth_stencil_attachment_optimal = 3,
    depth_stencil_read_only_optimal = 4,
    shader_read_only_optimal = 5,
    transfer_src_optimal = 6,
    transfer_dst_optimal = 7,
    preinitialized = 8,
    depth_read_only_stencil_attachment_optimal = 1000117000,
    depth_attachment_stencil_read_only_optimal = 1000117001,
    depth_attachment_optimal = 1000241000,
    depth_read_only_optimal = 1000241001,
    stencil_attachment_optimal = 1000241002,
    stencil_read_only_optimal = 1000241003,
    read_only_optimal = 1000314000,
    attachment_optimal = 1000314001,
    rendering_local_read = 1000232000,
    present_src_khr = 1000001002,
    _,
};
pub const ImageTiling = enum(i32) {
    optimal = 0,
    linear = 1,
    _,
};
pub const ImageType = enum(i32) {
    @"1d" = 0,
    @"2d" = 1,
    @"3d" = 2,
    _,
};
pub const ImageViewType = enum(i32) {
    @"1d" = 0,
    @"2d" = 1,
    @"3d" = 2,
    cube = 3,
    @"1d_array" = 4,
    @"2d_array" = 5,
    cube_array = 6,
    _,
};
pub const SharingMode = enum(i32) {
    exclusive = 0,
    concurrent = 1,
    _,
};
pub const IndexType = enum(i32) {
    uint16 = 0,
    uint32 = 1,
    uint8 = 1000265000,
    none_khr = 1000165000,
    _,
};
pub const LogicOp = enum(i32) {
    clear = 0,
    @"and" = 1,
    and_reverse = 2,
    copy = 3,
    and_inverted = 4,
    no_op = 5,
    xor = 6,
    @"or" = 7,
    nor = 8,
    equivalent = 9,
    invert = 10,
    or_reverse = 11,
    copy_inverted = 12,
    or_inverted = 13,
    nand = 14,
    set = 15,
    _,
};
pub const PhysicalDeviceType = enum(i32) {
    other = 0,
    integrated_gpu = 1,
    discrete_gpu = 2,
    virtual_gpu = 3,
    cpu = 4,
    _,
};
pub const PipelineBindPoint = enum(i32) {
    graphics = 0,
    compute = 1,
    _,
};
pub const PrimitiveTopology = enum(i32) {
    point_list = 0,
    line_list = 1,
    line_strip = 2,
    triangle_list = 3,
    triangle_strip = 4,
    triangle_fan = 5,
    line_list_with_adjacency = 6,
    line_strip_with_adjacency = 7,
    triangle_list_with_adjacency = 8,
    triangle_strip_with_adjacency = 9,
    patch_list = 10,
    _,
};
pub const QueryType = enum(i32) {
    occlusion = 0,
    pipeline_statistics = 1,
    timestamp = 2,
    acceleration_structure_compacted_size_khr = 1000150000,
    acceleration_structure_serialization_size_khr = 1000150001,
    mesh_primitives_generated_ext = 1000328000,
    _,
};
pub const SubpassContents = enum(i32) {
    @"inline" = 0,
    secondary_command_buffers = 1,
    _,
};
pub const Result = enum(i32) {
    success = 0,
    not_ready = 1,
    timeout = 2,
    event_set = 3,
    event_reset = 4,
    incomplete = 5,
    error_out_of_host_memory = -1,
    error_out_of_device_memory = -2,
    error_initialization_failed = -3,
    error_device_lost = -4,
    error_memory_map_failed = -5,
    error_layer_not_present = -6,
    error_extension_not_present = -7,
    error_feature_not_present = -8,
    error_incompatible_driver = -9,
    error_too_many_objects = -10,
    error_format_not_supported = -11,
    error_fragmented_pool = -12,
    error_unknown = -13,
    error_validation_failed = -1000011001,
    error_out_of_pool_memory = -1000069000,
    error_invalid_external_handle = -1000072003,
    error_invalid_opaque_capture_address = -1000257000,
    error_fragmentation = -1000161000,
    pipeline_compile_required = 1000297000,
    error_not_permitted = -1000174001,
    error_surface_lost_khr = -1000000000,
    error_native_window_in_use_khr = -1000000001,
    suboptimal_khr = 1000001003,
    error_out_of_date_khr = -1000001004,
    thread_idle_khr = 1000268000,
    thread_done_khr = 1000268001,
    operation_deferred_khr = 1000268002,
    operation_not_deferred_khr = 1000268003,
    _,
};
pub const StencilOp = enum(i32) {
    keep = 0,
    zero = 1,
    replace = 2,
    increment_and_clamp = 3,
    decrement_and_clamp = 4,
    invert = 5,
    increment_and_wrap = 6,
    decrement_and_wrap = 7,
    _,
};
pub const StructureType = enum(i32) {
    application_info = 0,
    instance_create_info = 1,
    device_queue_create_info = 2,
    device_create_info = 3,
    submit_info = 4,
    memory_allocate_info = 5,
    mapped_memory_range = 6,
    bind_sparse_info = 7,
    fence_create_info = 8,
    semaphore_create_info = 9,
    event_create_info = 10,
    query_pool_create_info = 11,
    buffer_create_info = 12,
    buffer_view_create_info = 13,
    image_create_info = 14,
    image_view_create_info = 15,
    shader_module_create_info = 16,
    pipeline_cache_create_info = 17,
    pipeline_shader_stage_create_info = 18,
    pipeline_vertex_input_state_create_info = 19,
    pipeline_input_assembly_state_create_info = 20,
    pipeline_tessellation_state_create_info = 21,
    pipeline_viewport_state_create_info = 22,
    pipeline_rasterization_state_create_info = 23,
    pipeline_multisample_state_create_info = 24,
    pipeline_depth_stencil_state_create_info = 25,
    pipeline_color_blend_state_create_info = 26,
    pipeline_dynamic_state_create_info = 27,
    graphics_pipeline_create_info = 28,
    compute_pipeline_create_info = 29,
    pipeline_layout_create_info = 30,
    sampler_create_info = 31,
    descriptor_set_layout_create_info = 32,
    descriptor_pool_create_info = 33,
    descriptor_set_allocate_info = 34,
    write_descriptor_set = 35,
    copy_descriptor_set = 36,
    framebuffer_create_info = 37,
    render_pass_create_info = 38,
    command_pool_create_info = 39,
    command_buffer_allocate_info = 40,
    command_buffer_inheritance_info = 41,
    command_buffer_begin_info = 42,
    render_pass_begin_info = 43,
    buffer_memory_barrier = 44,
    image_memory_barrier = 45,
    memory_barrier = 46,
    loader_instance_create_info = 47,
    loader_device_create_info = 48,
    bind_buffer_memory_info = 1000157000,
    bind_image_memory_info = 1000157001,
    memory_dedicated_requirements = 1000127000,
    memory_dedicated_allocate_info = 1000127001,
    memory_allocate_flags_info = 1000060000,
    device_group_command_buffer_begin_info = 1000060004,
    device_group_submit_info = 1000060005,
    device_group_bind_sparse_info = 1000060006,
    bind_buffer_memory_device_group_info = 1000060013,
    bind_image_memory_device_group_info = 1000060014,
    physical_device_group_properties = 1000070000,
    device_group_device_create_info = 1000070001,
    buffer_memory_requirements_info_2 = 1000146000,
    image_memory_requirements_info_2 = 1000146001,
    image_sparse_memory_requirements_info_2 = 1000146002,
    memory_requirements_2 = 1000146003,
    sparse_image_memory_requirements_2 = 1000146004,
    physical_device_features_2 = 1000059000,
    physical_device_properties_2 = 1000059001,
    format_properties_2 = 1000059002,
    image_format_properties_2 = 1000059003,
    physical_device_image_format_info_2 = 1000059004,
    queue_family_properties_2 = 1000059005,
    physical_device_memory_properties_2 = 1000059006,
    sparse_image_format_properties_2 = 1000059007,
    physical_device_sparse_image_format_info_2 = 1000059008,
    image_view_usage_create_info = 1000117002,
    protected_submit_info = 1000145000,
    physical_device_protected_memory_features = 1000145001,
    physical_device_protected_memory_properties = 1000145002,
    device_queue_info_2 = 1000145003,
    physical_device_external_image_format_info = 1000071000,
    external_image_format_properties = 1000071001,
    physical_device_external_buffer_info = 1000071002,
    external_buffer_properties = 1000071003,
    physical_device_id_properties = 1000071004,
    external_memory_buffer_create_info = 1000072000,
    external_memory_image_create_info = 1000072001,
    export_memory_allocate_info = 1000072002,
    physical_device_external_fence_info = 1000112000,
    external_fence_properties = 1000112001,
    export_fence_create_info = 1000113000,
    export_semaphore_create_info = 1000077000,
    physical_device_external_semaphore_info = 1000076000,
    external_semaphore_properties = 1000076001,
    physical_device_subgroup_properties = 1000094000,
    physical_device_16bit_storage_features = 1000083000,
    physical_device_variable_pointers_features = 1000120000,
    descriptor_update_template_create_info = 1000085000,
    physical_device_maintenance_3_properties = 1000168000,
    descriptor_set_layout_support = 1000168001,
    sampler_ycbcr_conversion_create_info = 1000156000,
    sampler_ycbcr_conversion_info = 1000156001,
    bind_image_plane_memory_info = 1000156002,
    image_plane_memory_requirements_info = 1000156003,
    physical_device_sampler_ycbcr_conversion_features = 1000156004,
    sampler_ycbcr_conversion_image_format_properties = 1000156005,
    device_group_render_pass_begin_info = 1000060003,
    physical_device_point_clipping_properties = 1000117000,
    render_pass_input_attachment_aspect_create_info = 1000117001,
    pipeline_tessellation_domain_origin_state_create_info = 1000117003,
    render_pass_multiview_create_info = 1000053000,
    physical_device_multiview_features = 1000053001,
    physical_device_multiview_properties = 1000053002,
    physical_device_shader_draw_parameters_features = 1000063000,
    physical_device_driver_properties = 1000196000,
    physical_device_vulkan_1_1_features = 49,
    physical_device_vulkan_1_1_properties = 50,
    physical_device_vulkan_1_2_features = 51,
    physical_device_vulkan_1_2_properties = 52,
    image_format_list_create_info = 1000147000,
    physical_device_vulkan_memory_model_features = 1000211000,
    physical_device_host_query_reset_features = 1000261000,
    physical_device_timeline_semaphore_features = 1000207000,
    physical_device_timeline_semaphore_properties = 1000207001,
    semaphore_type_create_info = 1000207002,
    timeline_semaphore_submit_info = 1000207003,
    semaphore_wait_info = 1000207004,
    semaphore_signal_info = 1000207005,
    physical_device_buffer_device_address_features = 1000257000,
    buffer_device_address_info = 1000244001,
    buffer_opaque_capture_address_create_info = 1000257002,
    memory_opaque_capture_address_allocate_info = 1000257003,
    device_memory_opaque_capture_address_info = 1000257004,
    physical_device_8bit_storage_features = 1000177000,
    physical_device_shader_atomic_int64_features = 1000180000,
    physical_device_shader_float16_int8_features = 1000082000,
    physical_device_float_controls_properties = 1000197000,
    descriptor_set_layout_binding_flags_create_info = 1000161000,
    physical_device_descriptor_indexing_features = 1000161001,
    physical_device_descriptor_indexing_properties = 1000161002,
    descriptor_set_variable_descriptor_count_allocate_info = 1000161003,
    descriptor_set_variable_descriptor_count_layout_support = 1000161004,
    physical_device_scalar_block_layout_features = 1000221000,
    physical_device_sampler_filter_minmax_properties = 1000130000,
    sampler_reduction_mode_create_info = 1000130001,
    physical_device_uniform_buffer_standard_layout_features = 1000253000,
    physical_device_shader_subgroup_extended_types_features = 1000175000,
    attachment_description_2 = 1000109000,
    attachment_reference_2 = 1000109001,
    subpass_description_2 = 1000109002,
    subpass_dependency_2 = 1000109003,
    render_pass_create_info_2 = 1000109004,
    subpass_begin_info = 1000109005,
    subpass_end_info = 1000109006,
    physical_device_depth_stencil_resolve_properties = 1000199000,
    subpass_description_depth_stencil_resolve = 1000199001,
    image_stencil_usage_create_info = 1000246000,
    physical_device_imageless_framebuffer_features = 1000108000,
    framebuffer_attachments_create_info = 1000108001,
    framebuffer_attachment_image_info = 1000108002,
    render_pass_attachment_begin_info = 1000108003,
    physical_device_separate_depth_stencil_layouts_features = 1000241000,
    attachment_reference_stencil_layout = 1000241001,
    attachment_description_stencil_layout = 1000241002,
    physical_device_vulkan_1_3_features = 53,
    physical_device_vulkan_1_3_properties = 54,
    physical_device_tool_properties = 1000245000,
    physical_device_private_data_features = 1000295000,
    device_private_data_create_info = 1000295001,
    private_data_slot_create_info = 1000295002,
    memory_barrier_2 = 1000314000,
    buffer_memory_barrier_2 = 1000314001,
    image_memory_barrier_2 = 1000314002,
    dependency_info = 1000314003,
    submit_info_2 = 1000314004,
    semaphore_submit_info = 1000314005,
    command_buffer_submit_info = 1000314006,
    physical_device_synchronization_2_features = 1000314007,
    copy_buffer_info_2 = 1000337000,
    copy_image_info_2 = 1000337001,
    copy_buffer_to_image_info_2 = 1000337002,
    copy_image_to_buffer_info_2 = 1000337003,
    buffer_copy_2 = 1000337006,
    image_copy_2 = 1000337007,
    buffer_image_copy_2 = 1000337009,
    physical_device_texture_compression_astc_hdr_features = 1000066000,
    format_properties_3 = 1000360000,
    physical_device_maintenance_4_features = 1000413000,
    physical_device_maintenance_4_properties = 1000413001,
    device_buffer_memory_requirements = 1000413002,
    device_image_memory_requirements = 1000413003,
    pipeline_creation_feedback_create_info = 1000192000,
    physical_device_shader_terminate_invocation_features = 1000215000,
    physical_device_shader_demote_to_helper_invocation_features = 1000276000,
    physical_device_pipeline_creation_cache_control_features = 1000297000,
    physical_device_zero_initialize_workgroup_memory_features = 1000325000,
    physical_device_image_robustness_features = 1000335000,
    physical_device_subgroup_size_control_properties = 1000225000,
    pipeline_shader_stage_required_subgroup_size_create_info = 1000225001,
    physical_device_subgroup_size_control_features = 1000225002,
    physical_device_inline_uniform_block_features = 1000138000,
    physical_device_inline_uniform_block_properties = 1000138001,
    write_descriptor_set_inline_uniform_block = 1000138002,
    descriptor_pool_inline_uniform_block_create_info = 1000138003,
    physical_device_shader_integer_dot_product_features = 1000280000,
    physical_device_shader_integer_dot_product_properties = 1000280001,
    physical_device_texel_buffer_alignment_properties = 1000281001,
    blit_image_info_2 = 1000337004,
    resolve_image_info_2 = 1000337005,
    image_blit_2 = 1000337008,
    image_resolve_2 = 1000337010,
    rendering_info = 1000044000,
    rendering_attachment_info = 1000044001,
    pipeline_rendering_create_info = 1000044002,
    physical_device_dynamic_rendering_features = 1000044003,
    command_buffer_inheritance_rendering_info = 1000044004,
    physical_device_vulkan_1_4_features = 55,
    physical_device_vulkan_1_4_properties = 56,
    device_queue_global_priority_create_info = 1000174000,
    physical_device_global_priority_query_features = 1000388000,
    queue_family_global_priority_properties = 1000388001,
    physical_device_index_type_uint8_features = 1000265000,
    memory_map_info = 1000271000,
    memory_unmap_info = 1000271001,
    physical_device_maintenance_5_features = 1000470000,
    physical_device_maintenance_5_properties = 1000470001,
    device_image_subresource_info = 1000470004,
    subresource_layout_2 = 1000338002,
    image_subresource_2 = 1000338003,
    buffer_usage_flags_2_create_info = 1000470006,
    physical_device_maintenance_6_features = 1000545000,
    physical_device_maintenance_6_properties = 1000545001,
    bind_memory_status = 1000545002,
    physical_device_host_image_copy_features = 1000270000,
    physical_device_host_image_copy_properties = 1000270001,
    memory_to_image_copy = 1000270002,
    image_to_memory_copy = 1000270003,
    copy_image_to_memory_info = 1000270004,
    copy_memory_to_image_info = 1000270005,
    host_image_layout_transition_info = 1000270006,
    copy_image_to_image_info = 1000270007,
    subresource_host_memcpy_size = 1000270008,
    host_image_copy_device_performance_query = 1000270009,
    physical_device_shader_subgroup_rotate_features = 1000416000,
    physical_device_shader_float_controls_2_features = 1000528000,
    physical_device_shader_expect_assume_features = 1000544000,
    pipeline_create_flags_2_create_info = 1000470005,
    physical_device_push_descriptor_properties = 1000080000,
    bind_descriptor_sets_info = 1000545003,
    push_constants_info = 1000545004,
    push_descriptor_set_info = 1000545005,
    push_descriptor_set_with_template_info = 1000545006,
    physical_device_pipeline_protected_access_features = 1000466000,
    pipeline_robustness_create_info = 1000068000,
    physical_device_pipeline_robustness_features = 1000068001,
    physical_device_pipeline_robustness_properties = 1000068002,
    physical_device_line_rasterization_features = 1000259000,
    pipeline_rasterization_line_state_create_info = 1000259001,
    physical_device_line_rasterization_properties = 1000259002,
    physical_device_vertex_attribute_divisor_properties = 1000525000,
    pipeline_vertex_input_divisor_state_create_info = 1000190001,
    physical_device_vertex_attribute_divisor_features = 1000190002,
    rendering_area_info = 1000470003,
    physical_device_dynamic_rendering_local_read_features = 1000232000,
    rendering_attachment_location_info = 1000232001,
    rendering_input_attachment_index_info = 1000232002,
    win32_surface_create_info_khr = 1000009000,
    physical_device_surface_info_2_khr = 1000119000,
    surface_capabilities_2_khr = 1000119001,
    surface_format_2_khr = 1000119002,
    swapchain_create_info_khr = 1000001000,
    present_info_khr = 1000001001,
    device_group_present_capabilities_khr = 1000060007,
    image_swapchain_create_info_khr = 1000060008,
    bind_image_memory_swapchain_info_khr = 1000060009,
    acquire_next_image_info_khr = 1000060010,
    device_group_present_info_khr = 1000060011,
    device_group_swapchain_create_info_khr = 1000060012,
    surface_present_mode_khr = 1000274000,
    surface_present_scaling_capabilities_khr = 1000274001,
    surface_present_mode_compatibility_khr = 1000274002,
    physical_device_swapchain_maintenance_1_features_khr = 1000275000,
    swapchain_present_fence_info_khr = 1000275001,
    swapchain_present_modes_create_info_khr = 1000275002,
    swapchain_present_mode_info_khr = 1000275003,
    swapchain_present_scaling_create_info_khr = 1000275004,
    release_swapchain_images_info_khr = 1000275005,
    physical_device_present_mode_fifo_latest_ready_features_khr = 1000361000,
    surface_capabilities_present_id_2_khr = 1000479000,
    present_id_2_khr = 1000479001,
    physical_device_present_id_2_features_khr = 1000479002,
    surface_capabilities_present_wait_2_khr = 1000480000,
    physical_device_present_wait_2_features_khr = 1000480001,
    present_wait_2_info_khr = 1000480002,
    debug_utils_object_name_info_ext = 1000128000,
    debug_utils_object_tag_info_ext = 1000128001,
    debug_utils_label_ext = 1000128002,
    debug_utils_messenger_callback_data_ext = 1000128003,
    debug_utils_messenger_create_info_ext = 1000128004,
    layer_settings_create_info_ext = 1000496000,
    physical_device_memory_budget_properties_ext = 1000237000,
    physical_device_memory_priority_features_ext = 1000238000,
    memory_priority_allocate_info_ext = 1000238001,
    physical_device_pageable_device_local_memory_features_ext = 1000412000,
    write_descriptor_set_acceleration_structure_khr = 1000150007,
    acceleration_structure_build_geometry_info_khr = 1000150000,
    acceleration_structure_device_address_info_khr = 1000150002,
    acceleration_structure_geometry_aabbs_data_khr = 1000150003,
    acceleration_structure_geometry_instances_data_khr = 1000150004,
    acceleration_structure_geometry_triangles_data_khr = 1000150005,
    acceleration_structure_geometry_khr = 1000150006,
    acceleration_structure_version_info_khr = 1000150009,
    copy_acceleration_structure_info_khr = 1000150010,
    copy_acceleration_structure_to_memory_info_khr = 1000150011,
    copy_memory_to_acceleration_structure_info_khr = 1000150012,
    physical_device_acceleration_structure_features_khr = 1000150013,
    physical_device_acceleration_structure_properties_khr = 1000150014,
    acceleration_structure_create_info_khr = 1000150017,
    acceleration_structure_build_sizes_info_khr = 1000150020,
    physical_device_ray_query_features_khr = 1000348013,
    physical_device_mesh_shader_features_ext = 1000328000,
    physical_device_mesh_shader_properties_ext = 1000328001,
    physical_device_descriptor_buffer_properties_ext = 1000316000,
    physical_device_descriptor_buffer_density_map_properties_ext = 1000316001,
    physical_device_descriptor_buffer_features_ext = 1000316002,
    descriptor_address_info_ext = 1000316003,
    descriptor_get_info_ext = 1000316004,
    buffer_capture_descriptor_data_info_ext = 1000316005,
    image_capture_descriptor_data_info_ext = 1000316006,
    image_view_capture_descriptor_data_info_ext = 1000316007,
    sampler_capture_descriptor_data_info_ext = 1000316008,
    opaque_capture_descriptor_data_create_info_ext = 1000316010,
    descriptor_buffer_binding_info_ext = 1000316011,
    descriptor_buffer_binding_push_descriptor_buffer_handle_ext = 1000316012,
    acceleration_structure_capture_descriptor_data_info_ext = 1000316009,
    texel_buffer_descriptor_info_ext = 1000135000,
    image_descriptor_info_ext = 1000135001,
    resource_descriptor_info_ext = 1000135002,
    bind_heap_info_ext = 1000135003,
    push_data_info_ext = 1000135004,
    descriptor_set_and_binding_mapping_ext = 1000135005,
    shader_descriptor_set_and_binding_mapping_info_ext = 1000135006,
    opaque_capture_data_create_info_ext = 1000135007,
    physical_device_descriptor_heap_properties_ext = 1000135008,
    physical_device_descriptor_heap_features_ext = 1000135009,
    command_buffer_inheritance_descriptor_heap_info_ext = 1000135010,
    calibrated_timestamp_info_khr = 1000184000,
    tensor_view_create_info_arm = 1000460001,
    _,
    pub const physical_device_variable_pointer_features: @This() = .physical_device_variable_pointers_features;
    pub const physical_device_shader_draw_parameter_features: @This() = .physical_device_shader_draw_parameters_features;
};
pub const SystemAllocationScope = enum(i32) {
    command = 0,
    object = 1,
    cache = 2,
    device = 3,
    instance = 4,
    _,
};
pub const InternalAllocationType = enum(i32) {
    executable = 0,
    _,
};
pub const SamplerAddressMode = enum(i32) {
    repeat = 0,
    mirrored_repeat = 1,
    clamp_to_edge = 2,
    clamp_to_border = 3,
    mirror_clamp_to_edge = 4,
    _,
};
pub const Filter = enum(i32) {
    nearest = 0,
    linear = 1,
    _,
};
pub const SamplerMipmapMode = enum(i32) {
    nearest = 0,
    linear = 1,
    _,
};
pub const VertexInputRate = enum(i32) {
    vertex = 0,
    instance = 1,
    _,
};
pub const ObjectType = enum(i32) {
    unknown = 0,
    instance = 1,
    physical_device = 2,
    device = 3,
    queue = 4,
    semaphore = 5,
    command_buffer = 6,
    fence = 7,
    device_memory = 8,
    buffer = 9,
    image = 10,
    event = 11,
    query_pool = 12,
    buffer_view = 13,
    image_view = 14,
    shader_module = 15,
    pipeline_cache = 16,
    pipeline_layout = 17,
    render_pass = 18,
    pipeline = 19,
    descriptor_set_layout = 20,
    sampler = 21,
    descriptor_pool = 22,
    descriptor_set = 23,
    framebuffer = 24,
    command_pool = 25,
    descriptor_update_template = 1000085000,
    sampler_ycbcr_conversion = 1000156000,
    private_data_slot = 1000295000,
    surface_khr = 1000000000,
    swapchain_khr = 1000001000,
    debug_utils_messenger_ext = 1000128000,
    deferred_operation_khr = 1000268000,
    acceleration_structure_khr = 1000150000,
    _,
};
pub const DescriptorUpdateTemplateType = enum(i32) {
    descriptor_set = 0,
    push_descriptors = 1,
    _,
};
pub const PointClippingBehavior = enum(i32) {
    all_clip_planes = 0,
    user_clip_planes_only = 1,
    _,
};
pub const QueueGlobalPriority = enum(i32) {
    low = 128,
    medium = 256,
    high = 512,
    realtime = 1024,
    _,
};
pub const TimeDomainKHR = enum(i32) {
    device = 0,
    clock_monotonic = 1,
    clock_monotonic_raw = 2,
    query_performance_counter = 3,
    _,
};
pub const SemaphoreType = enum(i32) {
    binary = 0,
    timeline = 1,
    _,
};
pub const BuildAccelerationStructureModeKHR = enum(i32) {
    build = 0,
    update = 1,
    _,
};
pub const CopyAccelerationStructureModeKHR = enum(i32) {
    clone = 0,
    compact = 1,
    serialize = 2,
    deserialize = 3,
    _,
};
pub const AccelerationStructureTypeKHR = enum(i32) {
    top_level = 0,
    bottom_level = 1,
    generic = 2,
    _,
};
pub const GeometryTypeKHR = enum(i32) {
    triangles = 0,
    aabbs = 1,
    instances = 2,
    _,
};
pub const AccelerationStructureBuildTypeKHR = enum(i32) {
    host = 0,
    device = 1,
    host_or_device = 2,
    _,
};
pub const AccelerationStructureCompatibilityKHR = enum(i32) {
    compatible = 0,
    incompatible = 1,
    _,
};
pub const LineRasterizationMode = enum(i32) {
    default = 0,
    rectangular = 1,
    bresenham = 2,
    rectangular_smooth = 3,
    _,
};
pub const PipelineRobustnessBufferBehavior = enum(i32) {
    device_default = 0,
    disabled = 1,
    robust_buffer_access = 2,
    robust_buffer_access_2 = 3,
    _,
};
pub const PipelineRobustnessImageBehavior = enum(i32) {
    device_default = 0,
    disabled = 1,
    robust_image_access = 2,
    robust_image_access_2 = 3,
    _,
};
pub const DescriptorMappingSourceEXT = enum(i32) {
    heap_with_constant_offset = 0,
    heap_with_push_index = 1,
    heap_with_indirect_index = 2,
    heap_with_indirect_index_array = 3,
    resource_heap_data = 4,
    push_data = 5,
    push_address = 6,
    indirect_address = 7,
    _,
};
pub const ColorSpaceKHR = enum(i32) {
    srgb_nonlinear = 0,
    _,
    pub const colorspace_srgb_nonlinear: @This() = .srgb_nonlinear;
};
pub const PresentModeKHR = enum(i32) {
    immediate = 0,
    mailbox = 1,
    fifo = 2,
    fifo_relaxed = 3,
    fifo_latest_ready = 1000361000,
    _,
};
pub const TessellationDomainOrigin = enum(i32) {
    upper_left = 0,
    lower_left = 1,
    _,
};
pub const SamplerYcbcrModelConversion = enum(i32) {
    rgb_identity = 0,
    ycbcr_identity = 1,
    ycbcr_709 = 2,
    ycbcr_601 = 3,
    ycbcr_2020 = 4,
    _,
};
pub const SamplerYcbcrRange = enum(i32) {
    itu_full = 0,
    itu_narrow = 1,
    _,
};
pub const ChromaLocation = enum(i32) {
    cosited_even = 0,
    midpoint = 1,
    _,
};
pub const SamplerReductionMode = enum(i32) {
    weighted_average = 0,
    min = 1,
    max = 2,
    _,
};
pub const ShaderFloatControlsIndependence = enum(i32) {
    @"32_bit_only" = 0,
    all = 1,
    none = 2,
    _,
};
pub const LayerSettingTypeEXT = enum(i32) {
    bool32 = 0,
    int32 = 1,
    int64 = 2,
    uint32 = 3,
    uint64 = 4,
    float32 = 5,
    float64 = 6,
    string = 7,
    _,
};
pub const VendorId = enum(i32) {
    khronos = 65536,
    viv = 65537,
    vsi = 65538,
    kazan = 65539,
    codeplay = 65540,
    mesa = 65541,
    pocl = 65542,
    mobileye = 65543,
    ape = 65544,
    _,
};
pub const DriverId = enum(i32) {
    amd_proprietary = 1,
    amd_open_source = 2,
    mesa_radv = 3,
    nvidia_proprietary = 4,
    intel_proprietary_windows = 5,
    intel_open_source_mesa = 6,
    imagination_proprietary = 7,
    qualcomm_proprietary = 8,
    arm_proprietary = 9,
    google_swiftshader = 10,
    ggp_proprietary = 11,
    broadcom_proprietary = 12,
    mesa_llvmpipe = 13,
    moltenvk = 14,
    coreavi_proprietary = 15,
    juice_proprietary = 16,
    verisilicon_proprietary = 17,
    mesa_turnip = 18,
    mesa_v3dv = 19,
    mesa_panvk = 20,
    samsung_proprietary = 21,
    mesa_venus = 22,
    mesa_dozen = 23,
    mesa_nvk = 24,
    imagination_open_source_mesa = 25,
    mesa_honeykrisp = 26,
    vulkan_sc_emulation_on_vulkan = 27,
    mesa_kosmickrisp = 28,
    mesa_gfxstream = 29,
    ape_soft = 30,
    reserved_31 = 31,
    _,
};
pub const PfnInternalAllocationNotification = *const fn (p_user_data: *anyopaque, size: usize, allocation_type: InternalAllocationType, allocation_scope: SystemAllocationScope) callconv(.c) void;
pub const PfnInternalFreeNotification = *const fn (p_user_data: *anyopaque, size: usize, allocation_type: InternalAllocationType, allocation_scope: SystemAllocationScope) callconv(.c) void;
pub const PfnReallocationFunction = *const fn (p_user_data: *anyopaque, p_original: *anyopaque, size: usize, alignment: usize, allocation_scope: SystemAllocationScope) callconv(.c) ?*anyopaque;
pub const PfnAllocationFunction = *const fn (p_user_data: *anyopaque, size: usize, alignment: usize, allocation_scope: SystemAllocationScope) callconv(.c) ?*anyopaque;
pub const PfnFreeFunction = *const fn (p_user_data: *anyopaque, p_memory: *anyopaque) callconv(.c) void;
pub const PfnVoidFunction = *const fn () callconv(.c) void;
pub const PfnDebugUtilsMessengerCallbackEXT = *const fn (message_severity: DebugUtilsMessageSeverityFlagsEXT, message_types: DebugUtilsMessageTypeFlagsEXT, p_callback_data: *const DebugUtilsMessengerCallbackDataEXT, p_user_data: *anyopaque) callconv(.c) Bool32;
pub const BaseOutStructure = extern struct {
    s_type: StructureType,
    p_next: ?*BaseOutStructure = null,
};
pub const BaseInStructure = extern struct {
    s_type: StructureType,
    p_next: ?*const BaseInStructure = null,
};
pub const Offset2D = extern struct {
    x: i32,
    y: i32,
};
pub const Offset3D = extern struct {
    x: i32,
    y: i32,
    z: i32,
};
pub const Extent2D = extern struct {
    width: u32,
    height: u32,
};
pub const Extent3D = extern struct {
    width: u32,
    height: u32,
    depth: u32,
};
pub const Viewport = extern struct {
    x: f32,
    y: f32,
    width: f32,
    height: f32,
    min_depth: f32,
    max_depth: f32,
};
pub const Rect2D = extern struct {
    offset: Offset2D,
    extent: Extent2D,
};
pub const ClearRect = extern struct {
    rect: Rect2D,
    base_array_layer: u32,
    layer_count: u32,
};
pub const ComponentMapping = extern struct {
    r: ComponentSwizzle,
    g: ComponentSwizzle,
    b: ComponentSwizzle,
    a: ComponentSwizzle,
};
pub const PhysicalDeviceProperties = extern struct {
    api_version: u32 = 0,
    driver_version: u32 = 0,
    vendor_id: u32 = 0,
    device_id: u32 = 0,
    device_type: PhysicalDeviceType = std.mem.zeroes(PhysicalDeviceType),
    device_name: [max_physical_device_name_size]u8 = std.mem.zeroes([max_physical_device_name_size]u8),
    pipeline_cache_uuid: [uuid_size]u8 = std.mem.zeroes([uuid_size]u8),
    limits: PhysicalDeviceLimits = std.mem.zeroes(PhysicalDeviceLimits),
    sparse_properties: PhysicalDeviceSparseProperties = std.mem.zeroes(PhysicalDeviceSparseProperties),
};
pub const ExtensionProperties = extern struct {
    extension_name: [max_extension_name_size]u8 = std.mem.zeroes([max_extension_name_size]u8),
    spec_version: u32 = 0,
};
pub const LayerProperties = extern struct {
    layer_name: [max_extension_name_size]u8 = std.mem.zeroes([max_extension_name_size]u8),
    spec_version: u32 = 0,
    implementation_version: u32 = 0,
    description: [max_description_size]u8 = std.mem.zeroes([max_description_size]u8),
};
pub const ApplicationInfo = extern struct {
    s_type: StructureType = .application_info,
    p_next: ?*const anyopaque = null,
    p_application_name: ?[*:0]const u8 = null,
    application_version: u32,
    p_engine_name: ?[*:0]const u8 = null,
    engine_version: u32,
    api_version: u32,
};
pub const AllocationCallbacks = extern struct {
    p_user_data: ?*anyopaque = null,
    pfn_allocation: ?PfnAllocationFunction = null,
    pfn_reallocation: ?PfnReallocationFunction = null,
    pfn_free: ?PfnFreeFunction = null,
    pfn_internal_allocation: ?PfnInternalAllocationNotification = null,
    pfn_internal_free: ?PfnInternalFreeNotification = null,
};
pub const DeviceQueueCreateInfo = extern struct {
    s_type: StructureType = .device_queue_create_info,
    p_next: ?*const anyopaque = null,
    flags: DeviceQueueCreateFlags = .{},
    queue_family_index: u32,
    queue_count: u32,
    p_queue_priorities: ?[*]const f32 = null,
};
pub const DeviceCreateInfo = extern struct {
    s_type: StructureType = .device_create_info,
    p_next: ?*const anyopaque = null,
    flags: DeviceCreateFlags = .{},
    queue_create_info_count: u32 = 0,
    p_queue_create_infos: ?[*]const DeviceQueueCreateInfo = null,
    enabled_layer_count: u32 = 0,
    pp_enabled_layer_names: ?[*]const [*:0]const u8 = null,
    enabled_extension_count: u32 = 0,
    pp_enabled_extension_names: ?[*]const [*:0]const u8 = null,
    p_enabled_features: ?*const PhysicalDeviceFeatures = null,
};
pub const InstanceCreateInfo = extern struct {
    s_type: StructureType = .instance_create_info,
    p_next: ?*const anyopaque = null,
    flags: InstanceCreateFlags = .{},
    p_application_info: ?*const ApplicationInfo = null,
    enabled_layer_count: u32 = 0,
    pp_enabled_layer_names: ?[*]const [*:0]const u8 = null,
    enabled_extension_count: u32 = 0,
    pp_enabled_extension_names: ?[*]const [*:0]const u8 = null,
};
pub const QueueFamilyProperties = extern struct {
    queue_flags: QueueFlags = .{},
    queue_count: u32 = 0,
    timestamp_valid_bits: u32 = 0,
    min_image_transfer_granularity: Extent3D = std.mem.zeroes(Extent3D),
};
pub const PhysicalDeviceMemoryProperties = extern struct {
    memory_type_count: u32 = 0,
    memory_types: [max_memory_types]MemoryType = std.mem.zeroes([max_memory_types]MemoryType),
    memory_heap_count: u32 = 0,
    memory_heaps: [max_memory_heaps]MemoryHeap = std.mem.zeroes([max_memory_heaps]MemoryHeap),
};
pub const MemoryAllocateInfo = extern struct {
    s_type: StructureType = .memory_allocate_info,
    p_next: ?*const anyopaque = null,
    allocation_size: DeviceSize,
    memory_type_index: u32,
};
pub const MemoryRequirements = extern struct {
    size: DeviceSize = 0,
    alignment: DeviceSize = 0,
    memory_type_bits: u32 = 0,
};
pub const SparseImageFormatProperties = extern struct {
    aspect_mask: ImageAspectFlags = .{},
    image_granularity: Extent3D = std.mem.zeroes(Extent3D),
    flags: SparseImageFormatFlags = .{},
};
pub const SparseImageMemoryRequirements = extern struct {
    format_properties: SparseImageFormatProperties = std.mem.zeroes(SparseImageFormatProperties),
    image_mip_tail_first_lod: u32 = 0,
    image_mip_tail_size: DeviceSize = 0,
    image_mip_tail_offset: DeviceSize = 0,
    image_mip_tail_stride: DeviceSize = 0,
};
pub const MemoryType = extern struct {
    property_flags: MemoryPropertyFlags = .{},
    heap_index: u32 = 0,
};
pub const MemoryHeap = extern struct {
    size: DeviceSize = 0,
    flags: MemoryHeapFlags = .{},
};
pub const MappedMemoryRange = extern struct {
    s_type: StructureType = .mapped_memory_range,
    p_next: ?*const anyopaque = null,
    memory: DeviceMemory,
    offset: DeviceSize,
    size: DeviceSize,
};
pub const FormatProperties = extern struct {
    linear_tiling_features: FormatFeatureFlags = .{},
    optimal_tiling_features: FormatFeatureFlags = .{},
    buffer_features: FormatFeatureFlags = .{},
};
pub const ImageFormatProperties = extern struct {
    max_extent: Extent3D = std.mem.zeroes(Extent3D),
    max_mip_levels: u32 = 0,
    max_array_layers: u32 = 0,
    sample_counts: SampleCountFlags = .{},
    max_resource_size: DeviceSize = 0,
};
pub const DescriptorBufferInfo = extern struct {
    buffer: Buffer = .null_handle,
    offset: DeviceSize,
    range: DeviceSize,
};
pub const DescriptorImageInfo = extern struct {
    sampler: Sampler,
    image_view: ImageView,
    image_layout: ImageLayout,
};
pub const WriteDescriptorSet = extern struct {
    s_type: StructureType = .write_descriptor_set,
    p_next: ?*const anyopaque = null,
    dst_set: DescriptorSet,
    dst_binding: u32,
    dst_array_element: u32,
    descriptor_count: u32,
    descriptor_type: DescriptorType,
    p_image_info: ?[*]const DescriptorImageInfo = null,
    p_buffer_info: ?[*]const DescriptorBufferInfo = null,
    p_texel_buffer_view: ?[*]const BufferView = null,
};
pub const CopyDescriptorSet = extern struct {
    s_type: StructureType = .copy_descriptor_set,
    p_next: ?*const anyopaque = null,
    src_set: DescriptorSet,
    src_binding: u32,
    src_array_element: u32,
    dst_set: DescriptorSet,
    dst_binding: u32,
    dst_array_element: u32,
    descriptor_count: u32,
};
pub const BufferUsageFlags2CreateInfo = extern struct {
    s_type: StructureType = .buffer_usage_flags_2_create_info,
    p_next: ?*const anyopaque = null,
    usage: BufferUsageFlags2,
};
pub const BufferCreateInfo = extern struct {
    s_type: StructureType = .buffer_create_info,
    p_next: ?*const anyopaque = null,
    flags: BufferCreateFlags = .{},
    size: DeviceSize,
    usage: BufferUsageFlags,
    sharing_mode: SharingMode,
    queue_family_index_count: u32 = 0,
    p_queue_family_indices: ?[*]const u32 = null,
};
pub const BufferViewCreateInfo = extern struct {
    s_type: StructureType = .buffer_view_create_info,
    p_next: ?*const anyopaque = null,
    flags: BufferViewCreateFlags = .{},
    buffer: Buffer,
    format: Format,
    offset: DeviceSize,
    range: DeviceSize,
};
pub const ImageSubresource = extern struct {
    aspect_mask: ImageAspectFlags,
    mip_level: u32,
    array_layer: u32,
};
pub const ImageSubresourceLayers = extern struct {
    aspect_mask: ImageAspectFlags,
    mip_level: u32,
    base_array_layer: u32,
    layer_count: u32,
};
pub const ImageSubresourceRange = extern struct {
    aspect_mask: ImageAspectFlags,
    base_mip_level: u32,
    level_count: u32,
    base_array_layer: u32,
    layer_count: u32,
};
pub const MemoryBarrier = extern struct {
    s_type: StructureType = .memory_barrier,
    p_next: ?*const anyopaque = null,
    src_access_mask: AccessFlags = .{},
    dst_access_mask: AccessFlags = .{},
};
pub const BufferMemoryBarrier = extern struct {
    s_type: StructureType = .buffer_memory_barrier,
    p_next: ?*const anyopaque = null,
    src_access_mask: AccessFlags,
    dst_access_mask: AccessFlags,
    src_queue_family_index: u32,
    dst_queue_family_index: u32,
    buffer: Buffer,
    offset: DeviceSize,
    size: DeviceSize,
};
pub const ImageMemoryBarrier = extern struct {
    s_type: StructureType = .image_memory_barrier,
    p_next: ?*const anyopaque = null,
    src_access_mask: AccessFlags,
    dst_access_mask: AccessFlags,
    old_layout: ImageLayout,
    new_layout: ImageLayout,
    src_queue_family_index: u32,
    dst_queue_family_index: u32,
    image: Image,
    subresource_range: ImageSubresourceRange,
};
pub const ImageCreateInfo = extern struct {
    s_type: StructureType = .image_create_info,
    p_next: ?*const anyopaque = null,
    flags: ImageCreateFlags = .{},
    image_type: ImageType,
    format: Format,
    extent: Extent3D,
    mip_levels: u32,
    array_layers: u32,
    samples: SampleCountFlags,
    tiling: ImageTiling,
    usage: ImageUsageFlags,
    sharing_mode: SharingMode,
    queue_family_index_count: u32 = 0,
    p_queue_family_indices: ?[*]const u32 = null,
    initial_layout: ImageLayout,
};
pub const SubresourceLayout = extern struct {
    offset: DeviceSize,
    size: DeviceSize,
    row_pitch: DeviceSize,
    array_pitch: DeviceSize,
    depth_pitch: DeviceSize,
};
pub const ImageViewCreateInfo = extern struct {
    s_type: StructureType = .image_view_create_info,
    p_next: ?*const anyopaque = null,
    flags: ImageViewCreateFlags = .{},
    image: Image,
    view_type: ImageViewType,
    format: Format,
    components: ComponentMapping,
    subresource_range: ImageSubresourceRange,
};
pub const BufferCopy = extern struct {
    src_offset: DeviceSize,
    dst_offset: DeviceSize,
    size: DeviceSize,
};
pub const SparseMemoryBind = extern struct {
    resource_offset: DeviceSize,
    size: DeviceSize,
    memory: DeviceMemory = .null_handle,
    memory_offset: DeviceSize,
    flags: SparseMemoryBindFlags = .{},
};
pub const SparseImageMemoryBind = extern struct {
    subresource: ImageSubresource,
    offset: Offset3D,
    extent: Extent3D,
    memory: DeviceMemory = .null_handle,
    memory_offset: DeviceSize,
    flags: SparseMemoryBindFlags = .{},
};
pub const SparseBufferMemoryBindInfo = extern struct {
    buffer: Buffer,
    bind_count: u32,
    p_binds: ?[*]const SparseMemoryBind = null,
};
pub const SparseImageOpaqueMemoryBindInfo = extern struct {
    image: Image,
    bind_count: u32,
    p_binds: ?[*]const SparseMemoryBind = null,
};
pub const SparseImageMemoryBindInfo = extern struct {
    image: Image,
    bind_count: u32,
    p_binds: ?[*]const SparseImageMemoryBind = null,
};
pub const BindSparseInfo = extern struct {
    s_type: StructureType = .bind_sparse_info,
    p_next: ?*const anyopaque = null,
    wait_semaphore_count: u32 = 0,
    p_wait_semaphores: ?[*]const Semaphore = null,
    buffer_bind_count: u32 = 0,
    p_buffer_binds: ?[*]const SparseBufferMemoryBindInfo = null,
    image_opaque_bind_count: u32 = 0,
    p_image_opaque_binds: ?[*]const SparseImageOpaqueMemoryBindInfo = null,
    image_bind_count: u32 = 0,
    p_image_binds: ?[*]const SparseImageMemoryBindInfo = null,
    signal_semaphore_count: u32 = 0,
    p_signal_semaphores: ?[*]const Semaphore = null,
};
pub const ImageCopy = extern struct {
    src_subresource: ImageSubresourceLayers,
    src_offset: Offset3D,
    dst_subresource: ImageSubresourceLayers,
    dst_offset: Offset3D,
    extent: Extent3D,
};
pub const ImageBlit = extern struct {
    src_subresource: ImageSubresourceLayers,
    src_offsets: [2]Offset3D,
    dst_subresource: ImageSubresourceLayers,
    dst_offsets: [2]Offset3D,
};
pub const BufferImageCopy = extern struct {
    buffer_offset: DeviceSize,
    buffer_row_length: u32,
    buffer_image_height: u32,
    image_subresource: ImageSubresourceLayers,
    image_offset: Offset3D,
    image_extent: Extent3D,
};
pub const ImageResolve = extern struct {
    src_subresource: ImageSubresourceLayers,
    src_offset: Offset3D,
    dst_subresource: ImageSubresourceLayers,
    dst_offset: Offset3D,
    extent: Extent3D,
};
pub const ShaderModuleCreateInfo = extern struct {
    s_type: StructureType = .shader_module_create_info,
    p_next: ?*const anyopaque = null,
    flags: ShaderModuleCreateFlags = .{},
    code_size: usize,
    p_code: ?[*]const u32 = null,
};
pub const DescriptorSetLayoutBinding = extern struct {
    binding: u32,
    descriptor_type: DescriptorType,
    descriptor_count: u32 = 0,
    stage_flags: ShaderStageFlags,
    p_immutable_samplers: ?[*]const Sampler = null,
};
pub const DescriptorSetLayoutCreateInfo = extern struct {
    s_type: StructureType = .descriptor_set_layout_create_info,
    p_next: ?*const anyopaque = null,
    flags: DescriptorSetLayoutCreateFlags = .{},
    binding_count: u32 = 0,
    p_bindings: ?[*]const DescriptorSetLayoutBinding = null,
};
pub const DescriptorPoolSize = extern struct {
    type: DescriptorType,
    descriptor_count: u32,
};
pub const DescriptorPoolCreateInfo = extern struct {
    s_type: StructureType = .descriptor_pool_create_info,
    p_next: ?*const anyopaque = null,
    flags: DescriptorPoolCreateFlags = .{},
    max_sets: u32,
    pool_size_count: u32 = 0,
    p_pool_sizes: ?[*]const DescriptorPoolSize = null,
};
pub const DescriptorSetAllocateInfo = extern struct {
    s_type: StructureType = .descriptor_set_allocate_info,
    p_next: ?*const anyopaque = null,
    descriptor_pool: DescriptorPool,
    descriptor_set_count: u32,
    p_set_layouts: ?[*]const DescriptorSetLayout = null,
};
pub const SpecializationMapEntry = extern struct {
    constant_id: u32,
    offset: u32,
    size: usize,
};
pub const SpecializationInfo = extern struct {
    map_entry_count: u32 = 0,
    p_map_entries: ?[*]const SpecializationMapEntry = null,
    data_size: usize = 0,
    p_data: ?*const anyopaque = null,
};
pub const PipelineShaderStageCreateInfo = extern struct {
    s_type: StructureType = .pipeline_shader_stage_create_info,
    p_next: ?*const anyopaque = null,
    flags: PipelineShaderStageCreateFlags = .{},
    stage: ShaderStageFlags,
    module: ShaderModule = .null_handle,
    p_name: ?[*:0]const u8 = null,
    p_specialization_info: ?*const SpecializationInfo = null,
};
pub const ComputePipelineCreateInfo = extern struct {
    s_type: StructureType = .compute_pipeline_create_info,
    p_next: ?*const anyopaque = null,
    flags: PipelineCreateFlags = .{},
    stage: PipelineShaderStageCreateInfo,
    layout: PipelineLayout = .null_handle,
    base_pipeline_handle: Pipeline = .null_handle,
    base_pipeline_index: i32,
};
pub const PipelineCreateFlags2CreateInfo = extern struct {
    s_type: StructureType = .pipeline_create_flags_2_create_info,
    p_next: ?*const anyopaque = null,
    flags: PipelineCreateFlags2 = .{},
};
pub const VertexInputBindingDescription = extern struct {
    binding: u32,
    stride: u32,
    input_rate: VertexInputRate,
};
pub const VertexInputAttributeDescription = extern struct {
    location: u32,
    binding: u32,
    format: Format,
    offset: u32,
};
pub const PipelineVertexInputStateCreateInfo = extern struct {
    s_type: StructureType = .pipeline_vertex_input_state_create_info,
    p_next: ?*const anyopaque = null,
    flags: PipelineVertexInputStateCreateFlags = .{},
    vertex_binding_description_count: u32 = 0,
    p_vertex_binding_descriptions: ?[*]const VertexInputBindingDescription = null,
    vertex_attribute_description_count: u32 = 0,
    p_vertex_attribute_descriptions: ?[*]const VertexInputAttributeDescription = null,
};
pub const PipelineInputAssemblyStateCreateInfo = extern struct {
    s_type: StructureType = .pipeline_input_assembly_state_create_info,
    p_next: ?*const anyopaque = null,
    flags: PipelineInputAssemblyStateCreateFlags = .{},
    topology: PrimitiveTopology,
    primitive_restart_enable: Bool32 = FALSE,
};
pub const PipelineTessellationStateCreateInfo = extern struct {
    s_type: StructureType = .pipeline_tessellation_state_create_info,
    p_next: ?*const anyopaque = null,
    flags: PipelineTessellationStateCreateFlags = .{},
    patch_control_points: u32,
};
pub const PipelineViewportStateCreateInfo = extern struct {
    s_type: StructureType = .pipeline_viewport_state_create_info,
    p_next: ?*const anyopaque = null,
    flags: PipelineViewportStateCreateFlags = .{},
    viewport_count: u32 = 0,
    p_viewports: ?[*]const Viewport = null,
    scissor_count: u32 = 0,
    p_scissors: ?[*]const Rect2D = null,
};
pub const PipelineRasterizationStateCreateInfo = extern struct {
    s_type: StructureType = .pipeline_rasterization_state_create_info,
    p_next: ?*const anyopaque = null,
    flags: PipelineRasterizationStateCreateFlags = .{},
    depth_clamp_enable: Bool32 = FALSE,
    rasterizer_discard_enable: Bool32 = FALSE,
    polygon_mode: PolygonMode,
    cull_mode: CullModeFlags = .{},
    front_face: FrontFace,
    depth_bias_enable: Bool32 = FALSE,
    depth_bias_constant_factor: f32,
    depth_bias_clamp: f32,
    depth_bias_slope_factor: f32,
    line_width: f32,
};
pub const PipelineMultisampleStateCreateInfo = extern struct {
    s_type: StructureType = .pipeline_multisample_state_create_info,
    p_next: ?*const anyopaque = null,
    flags: PipelineMultisampleStateCreateFlags = .{},
    rasterization_samples: SampleCountFlags,
    sample_shading_enable: Bool32 = FALSE,
    min_sample_shading: f32,
    p_sample_mask: ?[*]const SampleMask = null,
    alpha_to_coverage_enable: Bool32 = FALSE,
    alpha_to_one_enable: Bool32 = FALSE,
};
pub const PipelineColorBlendAttachmentState = extern struct {
    blend_enable: Bool32 = FALSE,
    src_color_blend_factor: BlendFactor,
    dst_color_blend_factor: BlendFactor,
    color_blend_op: BlendOp,
    src_alpha_blend_factor: BlendFactor,
    dst_alpha_blend_factor: BlendFactor,
    alpha_blend_op: BlendOp,
    color_write_mask: ColorComponentFlags = .{},
};
pub const PipelineColorBlendStateCreateInfo = extern struct {
    s_type: StructureType = .pipeline_color_blend_state_create_info,
    p_next: ?*const anyopaque = null,
    flags: PipelineColorBlendStateCreateFlags = .{},
    logic_op_enable: Bool32 = FALSE,
    logic_op: LogicOp,
    attachment_count: u32 = 0,
    p_attachments: ?[*]const PipelineColorBlendAttachmentState = null,
    blend_constants: [4]f32,
};
pub const PipelineDynamicStateCreateInfo = extern struct {
    s_type: StructureType = .pipeline_dynamic_state_create_info,
    p_next: ?*const anyopaque = null,
    flags: PipelineDynamicStateCreateFlags = .{},
    dynamic_state_count: u32 = 0,
    p_dynamic_states: ?[*]const DynamicState = null,
};
pub const StencilOpState = extern struct {
    fail_op: StencilOp,
    pass_op: StencilOp,
    depth_fail_op: StencilOp,
    compare_op: CompareOp,
    compare_mask: u32,
    write_mask: u32,
    reference: u32,
};
pub const PipelineDepthStencilStateCreateInfo = extern struct {
    s_type: StructureType = .pipeline_depth_stencil_state_create_info,
    p_next: ?*const anyopaque = null,
    flags: PipelineDepthStencilStateCreateFlags = .{},
    depth_test_enable: Bool32 = FALSE,
    depth_write_enable: Bool32 = FALSE,
    depth_compare_op: CompareOp,
    depth_bounds_test_enable: Bool32 = FALSE,
    stencil_test_enable: Bool32 = FALSE,
    front: StencilOpState,
    back: StencilOpState,
    min_depth_bounds: f32,
    max_depth_bounds: f32,
};
pub const GraphicsPipelineCreateInfo = extern struct {
    s_type: StructureType = .graphics_pipeline_create_info,
    p_next: ?*const anyopaque = null,
    flags: PipelineCreateFlags = .{},
    stage_count: u32 = 0,
    p_stages: ?[*]const PipelineShaderStageCreateInfo = null,
    p_vertex_input_state: ?*const PipelineVertexInputStateCreateInfo = null,
    p_input_assembly_state: ?*const PipelineInputAssemblyStateCreateInfo = null,
    p_tessellation_state: ?*const PipelineTessellationStateCreateInfo = null,
    p_viewport_state: ?*const PipelineViewportStateCreateInfo = null,
    p_rasterization_state: ?*const PipelineRasterizationStateCreateInfo = null,
    p_multisample_state: ?*const PipelineMultisampleStateCreateInfo = null,
    p_depth_stencil_state: ?*const PipelineDepthStencilStateCreateInfo = null,
    p_color_blend_state: ?*const PipelineColorBlendStateCreateInfo = null,
    p_dynamic_state: ?*const PipelineDynamicStateCreateInfo = null,
    layout: PipelineLayout = .null_handle,
    render_pass: RenderPass = .null_handle,
    subpass: u32,
    base_pipeline_handle: Pipeline = .null_handle,
    base_pipeline_index: i32,
};
pub const PipelineCacheCreateInfo = extern struct {
    s_type: StructureType = .pipeline_cache_create_info,
    p_next: ?*const anyopaque = null,
    flags: PipelineCacheCreateFlags = .{},
    initial_data_size: usize = 0,
    p_initial_data: ?*const anyopaque = null,
};
pub const PipelineCacheHeaderVersionOne = extern struct {
    header_size: u32,
    header_version: PipelineCacheHeaderVersion,
    vendor_id: u32,
    device_id: u32,
    pipeline_cache_uuid: [uuid_size]u8,
};
pub const PushConstantRange = extern struct {
    stage_flags: ShaderStageFlags,
    offset: u32,
    size: u32,
};
pub const PipelineLayoutCreateInfo = extern struct {
    s_type: StructureType = .pipeline_layout_create_info,
    p_next: ?*const anyopaque = null,
    flags: PipelineLayoutCreateFlags = .{},
    set_layout_count: u32 = 0,
    p_set_layouts: ?[*]const DescriptorSetLayout = null,
    push_constant_range_count: u32 = 0,
    p_push_constant_ranges: ?[*]const PushConstantRange = null,
};
pub const SamplerCreateInfo = extern struct {
    s_type: StructureType = .sampler_create_info,
    p_next: ?*const anyopaque = null,
    flags: SamplerCreateFlags = .{},
    mag_filter: Filter,
    min_filter: Filter,
    mipmap_mode: SamplerMipmapMode,
    address_mode_u: SamplerAddressMode,
    address_mode_v: SamplerAddressMode,
    address_mode_w: SamplerAddressMode,
    mip_lod_bias: f32,
    anisotropy_enable: Bool32 = FALSE,
    max_anisotropy: f32,
    compare_enable: Bool32 = FALSE,
    compare_op: CompareOp,
    min_lod: f32,
    max_lod: f32,
    border_color: BorderColor,
    unnormalized_coordinates: Bool32 = FALSE,
};
pub const CommandPoolCreateInfo = extern struct {
    s_type: StructureType = .command_pool_create_info,
    p_next: ?*const anyopaque = null,
    flags: CommandPoolCreateFlags = .{},
    queue_family_index: u32,
};
pub const CommandBufferAllocateInfo = extern struct {
    s_type: StructureType = .command_buffer_allocate_info,
    p_next: ?*const anyopaque = null,
    command_pool: CommandPool,
    level: CommandBufferLevel,
    command_buffer_count: u32,
};
pub const CommandBufferInheritanceInfo = extern struct {
    s_type: StructureType = .command_buffer_inheritance_info,
    p_next: ?*const anyopaque = null,
    render_pass: RenderPass = .null_handle,
    subpass: u32,
    framebuffer: Framebuffer = .null_handle,
    occlusion_query_enable: Bool32 = FALSE,
    query_flags: QueryControlFlags = .{},
    pipeline_statistics: QueryPipelineStatisticFlags = .{},
};
pub const CommandBufferBeginInfo = extern struct {
    s_type: StructureType = .command_buffer_begin_info,
    p_next: ?*const anyopaque = null,
    flags: CommandBufferUsageFlags = .{},
    p_inheritance_info: ?*const CommandBufferInheritanceInfo = null,
};
pub const RenderPassBeginInfo = extern struct {
    s_type: StructureType = .render_pass_begin_info,
    p_next: ?*const anyopaque = null,
    render_pass: RenderPass,
    framebuffer: Framebuffer,
    render_area: Rect2D,
    clear_value_count: u32 = 0,
    p_clear_values: ?[*]const ClearValue = null,
};
pub const ClearColorValue = extern union {
    float32: [4]f32,
    int32: [4]i32,
    uint32: [4]u32,
};
pub const ClearDepthStencilValue = extern struct {
    depth: f32,
    stencil: u32,
};
pub const ClearValue = extern union {
    color: ClearColorValue,
    depth_stencil: ClearDepthStencilValue,
};
pub const ClearAttachment = extern struct {
    aspect_mask: ImageAspectFlags,
    color_attachment: u32,
    clear_value: ClearValue,
};
pub const AttachmentDescription = extern struct {
    flags: AttachmentDescriptionFlags = .{},
    format: Format,
    samples: SampleCountFlags,
    load_op: AttachmentLoadOp,
    store_op: AttachmentStoreOp,
    stencil_load_op: AttachmentLoadOp,
    stencil_store_op: AttachmentStoreOp,
    initial_layout: ImageLayout,
    final_layout: ImageLayout,
};
pub const AttachmentReference = extern struct {
    attachment: u32,
    layout: ImageLayout,
};
pub const SubpassDescription = extern struct {
    flags: SubpassDescriptionFlags = .{},
    pipeline_bind_point: PipelineBindPoint,
    input_attachment_count: u32 = 0,
    p_input_attachments: ?[*]const AttachmentReference = null,
    color_attachment_count: u32 = 0,
    p_color_attachments: ?[*]const AttachmentReference = null,
    p_resolve_attachments: ?[*]const AttachmentReference = null,
    p_depth_stencil_attachment: ?*const AttachmentReference = null,
    preserve_attachment_count: u32 = 0,
    p_preserve_attachments: ?[*]const u32 = null,
};
pub const SubpassDependency = extern struct {
    src_subpass: u32,
    dst_subpass: u32,
    src_stage_mask: PipelineStageFlags = .{},
    dst_stage_mask: PipelineStageFlags = .{},
    src_access_mask: AccessFlags = .{},
    dst_access_mask: AccessFlags = .{},
    dependency_flags: DependencyFlags = .{},
};
pub const RenderPassCreateInfo = extern struct {
    s_type: StructureType = .render_pass_create_info,
    p_next: ?*const anyopaque = null,
    flags: RenderPassCreateFlags = .{},
    attachment_count: u32 = 0,
    p_attachments: ?[*]const AttachmentDescription = null,
    subpass_count: u32,
    p_subpasses: ?[*]const SubpassDescription = null,
    dependency_count: u32 = 0,
    p_dependencies: ?[*]const SubpassDependency = null,
};
pub const EventCreateInfo = extern struct {
    s_type: StructureType = .event_create_info,
    p_next: ?*const anyopaque = null,
    flags: EventCreateFlags = .{},
};
pub const FenceCreateInfo = extern struct {
    s_type: StructureType = .fence_create_info,
    p_next: ?*const anyopaque = null,
    flags: FenceCreateFlags = .{},
};
pub const PhysicalDeviceFeatures = extern struct {
    robust_buffer_access: Bool32 = FALSE,
    full_draw_index_uint32: Bool32 = FALSE,
    image_cube_array: Bool32 = FALSE,
    independent_blend: Bool32 = FALSE,
    geometry_shader: Bool32 = FALSE,
    tessellation_shader: Bool32 = FALSE,
    sample_rate_shading: Bool32 = FALSE,
    dual_src_blend: Bool32 = FALSE,
    logic_op: Bool32 = FALSE,
    multi_draw_indirect: Bool32 = FALSE,
    draw_indirect_first_instance: Bool32 = FALSE,
    depth_clamp: Bool32 = FALSE,
    depth_bias_clamp: Bool32 = FALSE,
    fill_mode_non_solid: Bool32 = FALSE,
    depth_bounds: Bool32 = FALSE,
    wide_lines: Bool32 = FALSE,
    large_points: Bool32 = FALSE,
    alpha_to_one: Bool32 = FALSE,
    multi_viewport: Bool32 = FALSE,
    sampler_anisotropy: Bool32 = FALSE,
    texture_compression_etc2: Bool32 = FALSE,
    texture_compression_astc_ldr: Bool32 = FALSE,
    texture_compression_bc: Bool32 = FALSE,
    occlusion_query_precise: Bool32 = FALSE,
    pipeline_statistics_query: Bool32 = FALSE,
    vertex_pipeline_stores_and_atomics: Bool32 = FALSE,
    fragment_stores_and_atomics: Bool32 = FALSE,
    shader_tessellation_and_geometry_point_size: Bool32 = FALSE,
    shader_image_gather_extended: Bool32 = FALSE,
    shader_storage_image_extended_formats: Bool32 = FALSE,
    shader_storage_image_multisample: Bool32 = FALSE,
    shader_storage_image_read_without_format: Bool32 = FALSE,
    shader_storage_image_write_without_format: Bool32 = FALSE,
    shader_uniform_buffer_array_dynamic_indexing: Bool32 = FALSE,
    shader_sampled_image_array_dynamic_indexing: Bool32 = FALSE,
    shader_storage_buffer_array_dynamic_indexing: Bool32 = FALSE,
    shader_storage_image_array_dynamic_indexing: Bool32 = FALSE,
    shader_clip_distance: Bool32 = FALSE,
    shader_cull_distance: Bool32 = FALSE,
    shader_float64: Bool32 = FALSE,
    shader_int64: Bool32 = FALSE,
    shader_int16: Bool32 = FALSE,
    shader_resource_residency: Bool32 = FALSE,
    shader_resource_min_lod: Bool32 = FALSE,
    sparse_binding: Bool32 = FALSE,
    sparse_residency_buffer: Bool32 = FALSE,
    sparse_residency_image2_d: Bool32 = FALSE,
    sparse_residency_image3_d: Bool32 = FALSE,
    sparse_residency2_samples: Bool32 = FALSE,
    sparse_residency4_samples: Bool32 = FALSE,
    sparse_residency8_samples: Bool32 = FALSE,
    sparse_residency16_samples: Bool32 = FALSE,
    sparse_residency_aliased: Bool32 = FALSE,
    variable_multisample_rate: Bool32 = FALSE,
    inherited_queries: Bool32 = FALSE,
};
pub const PhysicalDeviceSparseProperties = extern struct {
    residency_standard2_d_block_shape: Bool32 = 0,
    residency_standard2_d_multisample_block_shape: Bool32 = 0,
    residency_standard3_d_block_shape: Bool32 = 0,
    residency_aligned_mip_size: Bool32 = 0,
    residency_non_resident_strict: Bool32 = 0,
};
pub const PhysicalDeviceLimits = extern struct {
    max_image_dimension1_d: u32 = 0,
    max_image_dimension2_d: u32 = 0,
    max_image_dimension3_d: u32 = 0,
    max_image_dimension_cube: u32 = 0,
    max_image_array_layers: u32 = 0,
    max_texel_buffer_elements: u32 = 0,
    max_uniform_buffer_range: u32 = 0,
    max_storage_buffer_range: u32 = 0,
    max_push_constants_size: u32 = 0,
    max_memory_allocation_count: u32 = 0,
    max_sampler_allocation_count: u32 = 0,
    buffer_image_granularity: DeviceSize = 0,
    sparse_address_space_size: DeviceSize = 0,
    max_bound_descriptor_sets: u32 = 0,
    max_per_stage_descriptor_samplers: u32 = 0,
    max_per_stage_descriptor_uniform_buffers: u32 = 0,
    max_per_stage_descriptor_storage_buffers: u32 = 0,
    max_per_stage_descriptor_sampled_images: u32 = 0,
    max_per_stage_descriptor_storage_images: u32 = 0,
    max_per_stage_descriptor_input_attachments: u32 = 0,
    max_per_stage_resources: u32 = 0,
    max_descriptor_set_samplers: u32 = 0,
    max_descriptor_set_uniform_buffers: u32 = 0,
    max_descriptor_set_uniform_buffers_dynamic: u32 = 0,
    max_descriptor_set_storage_buffers: u32 = 0,
    max_descriptor_set_storage_buffers_dynamic: u32 = 0,
    max_descriptor_set_sampled_images: u32 = 0,
    max_descriptor_set_storage_images: u32 = 0,
    max_descriptor_set_input_attachments: u32 = 0,
    max_vertex_input_attributes: u32 = 0,
    max_vertex_input_bindings: u32 = 0,
    max_vertex_input_attribute_offset: u32 = 0,
    max_vertex_input_binding_stride: u32 = 0,
    max_vertex_output_components: u32 = 0,
    max_tessellation_generation_level: u32 = 0,
    max_tessellation_patch_size: u32 = 0,
    max_tessellation_control_per_vertex_input_components: u32 = 0,
    max_tessellation_control_per_vertex_output_components: u32 = 0,
    max_tessellation_control_per_patch_output_components: u32 = 0,
    max_tessellation_control_total_output_components: u32 = 0,
    max_tessellation_evaluation_input_components: u32 = 0,
    max_tessellation_evaluation_output_components: u32 = 0,
    max_geometry_shader_invocations: u32 = 0,
    max_geometry_input_components: u32 = 0,
    max_geometry_output_components: u32 = 0,
    max_geometry_output_vertices: u32 = 0,
    max_geometry_total_output_components: u32 = 0,
    max_fragment_input_components: u32 = 0,
    max_fragment_output_attachments: u32 = 0,
    max_fragment_dual_src_attachments: u32 = 0,
    max_fragment_combined_output_resources: u32 = 0,
    max_compute_shared_memory_size: u32 = 0,
    max_compute_work_group_count: [3]u32 = std.mem.zeroes([3]u32),
    max_compute_work_group_invocations: u32 = 0,
    max_compute_work_group_size: [3]u32 = std.mem.zeroes([3]u32),
    sub_pixel_precision_bits: u32 = 0,
    sub_texel_precision_bits: u32 = 0,
    mipmap_precision_bits: u32 = 0,
    max_draw_indexed_index_value: u32 = 0,
    max_draw_indirect_count: u32 = 0,
    max_sampler_lod_bias: f32 = 0,
    max_sampler_anisotropy: f32 = 0,
    max_viewports: u32 = 0,
    max_viewport_dimensions: [2]u32 = std.mem.zeroes([2]u32),
    viewport_bounds_range: [2]f32 = std.mem.zeroes([2]f32),
    viewport_sub_pixel_bits: u32 = 0,
    min_memory_map_alignment: usize = 0,
    min_texel_buffer_offset_alignment: DeviceSize = 0,
    min_uniform_buffer_offset_alignment: DeviceSize = 0,
    min_storage_buffer_offset_alignment: DeviceSize = 0,
    min_texel_offset: i32 = 0,
    max_texel_offset: u32 = 0,
    min_texel_gather_offset: i32 = 0,
    max_texel_gather_offset: u32 = 0,
    min_interpolation_offset: f32 = 0,
    max_interpolation_offset: f32 = 0,
    sub_pixel_interpolation_offset_bits: u32 = 0,
    max_framebuffer_width: u32 = 0,
    max_framebuffer_height: u32 = 0,
    max_framebuffer_layers: u32 = 0,
    framebuffer_color_sample_counts: SampleCountFlags = .{},
    framebuffer_depth_sample_counts: SampleCountFlags = .{},
    framebuffer_stencil_sample_counts: SampleCountFlags = .{},
    framebuffer_no_attachments_sample_counts: SampleCountFlags = .{},
    max_color_attachments: u32 = 0,
    sampled_image_color_sample_counts: SampleCountFlags = .{},
    sampled_image_integer_sample_counts: SampleCountFlags = .{},
    sampled_image_depth_sample_counts: SampleCountFlags = .{},
    sampled_image_stencil_sample_counts: SampleCountFlags = .{},
    storage_image_sample_counts: SampleCountFlags = .{},
    max_sample_mask_words: u32 = 0,
    timestamp_compute_and_graphics: Bool32 = 0,
    timestamp_period: f32 = 0,
    max_clip_distances: u32 = 0,
    max_cull_distances: u32 = 0,
    max_combined_clip_and_cull_distances: u32 = 0,
    discrete_queue_priorities: u32 = 0,
    point_size_range: [2]f32 = std.mem.zeroes([2]f32),
    line_width_range: [2]f32 = std.mem.zeroes([2]f32),
    point_size_granularity: f32 = 0,
    line_width_granularity: f32 = 0,
    strict_lines: Bool32 = 0,
    standard_sample_locations: Bool32 = 0,
    optimal_buffer_copy_offset_alignment: DeviceSize = 0,
    optimal_buffer_copy_row_pitch_alignment: DeviceSize = 0,
    non_coherent_atom_size: DeviceSize = 0,
};
pub const SemaphoreCreateInfo = extern struct {
    s_type: StructureType = .semaphore_create_info,
    p_next: ?*const anyopaque = null,
    flags: SemaphoreCreateFlags = .{},
};
pub const QueryPoolCreateInfo = extern struct {
    s_type: StructureType = .query_pool_create_info,
    p_next: ?*const anyopaque = null,
    flags: QueryPoolCreateFlags = .{},
    query_type: QueryType,
    query_count: u32,
    pipeline_statistics: QueryPipelineStatisticFlags = .{},
};
pub const FramebufferCreateInfo = extern struct {
    s_type: StructureType = .framebuffer_create_info,
    p_next: ?*const anyopaque = null,
    flags: FramebufferCreateFlags = .{},
    render_pass: RenderPass,
    attachment_count: u32 = 0,
    p_attachments: ?[*]const ImageView = null,
    width: u32,
    height: u32,
    layers: u32,
};
pub const DrawIndirectCommand = extern struct {
    vertex_count: u32,
    instance_count: u32,
    first_vertex: u32,
    first_instance: u32,
};
pub const DrawIndexedIndirectCommand = extern struct {
    index_count: u32,
    instance_count: u32,
    first_index: u32,
    vertex_offset: i32,
    first_instance: u32,
};
pub const DispatchIndirectCommand = extern struct {
    x: u32,
    y: u32,
    z: u32,
};
pub const SubmitInfo = extern struct {
    s_type: StructureType = .submit_info,
    p_next: ?*const anyopaque = null,
    wait_semaphore_count: u32 = 0,
    p_wait_semaphores: ?[*]const Semaphore = null,
    p_wait_dst_stage_mask: ?[*]const PipelineStageFlags = null,
    command_buffer_count: u32 = 0,
    p_command_buffers: ?[*]const CommandBuffer = null,
    signal_semaphore_count: u32 = 0,
    p_signal_semaphores: ?[*]const Semaphore = null,
};
pub const SurfaceCapabilitiesKHR = extern struct {
    min_image_count: u32 = 0,
    max_image_count: u32 = 0,
    current_extent: Extent2D = std.mem.zeroes(Extent2D),
    min_image_extent: Extent2D = std.mem.zeroes(Extent2D),
    max_image_extent: Extent2D = std.mem.zeroes(Extent2D),
    max_image_array_layers: u32 = 0,
    supported_transforms: SurfaceTransformFlagsKHR = .{},
    current_transform: SurfaceTransformFlagsKHR = .{},
    supported_composite_alpha: CompositeAlphaFlagsKHR = .{},
    supported_usage_flags: ImageUsageFlags = .{},
};
pub const Win32SurfaceCreateInfoKHR = extern struct {
    s_type: StructureType = .win32_surface_create_info_khr,
    p_next: ?*const anyopaque = null,
    flags: Win32SurfaceCreateFlagsKHR = .{},
    hinstance: *anyopaque,
    hwnd: *anyopaque,
};
pub const SurfaceFormatKHR = extern struct {
    format: Format = std.mem.zeroes(Format),
    color_space: ColorSpaceKHR = std.mem.zeroes(ColorSpaceKHR),
};
pub const SwapchainCreateInfoKHR = extern struct {
    s_type: StructureType = .swapchain_create_info_khr,
    p_next: ?*const anyopaque = null,
    flags: SwapchainCreateFlagsKHR = .{},
    surface: SurfaceKHR,
    min_image_count: u32,
    image_format: Format,
    image_color_space: ColorSpaceKHR,
    image_extent: Extent2D,
    image_array_layers: u32,
    image_usage: ImageUsageFlags,
    image_sharing_mode: SharingMode,
    queue_family_index_count: u32 = 0,
    p_queue_family_indices: ?[*]const u32 = null,
    pre_transform: SurfaceTransformFlagsKHR,
    composite_alpha: CompositeAlphaFlagsKHR,
    present_mode: PresentModeKHR,
    clipped: Bool32 = FALSE,
    old_swapchain: SwapchainKHR = .null_handle,
};
pub const PresentInfoKHR = extern struct {
    s_type: StructureType = .present_info_khr,
    p_next: ?*const anyopaque = null,
    wait_semaphore_count: u32 = 0,
    p_wait_semaphores: ?[*]const Semaphore = null,
    swapchain_count: u32,
    p_swapchains: ?[*]const SwapchainKHR = null,
    p_image_indices: ?[*]const u32 = null,
    p_results: ?[*]Result = null,
};
pub const LayerSettingsCreateInfoEXT = extern struct {
    s_type: StructureType = .layer_settings_create_info_ext,
    p_next: ?*const anyopaque = null,
    setting_count: u32 = 0,
    p_settings: ?[*]const LayerSettingEXT = null,
};
pub const LayerSettingEXT = extern struct {
    p_layer_name: ?[*:0]const u8 = null,
    p_setting_name: ?[*:0]const u8 = null,
    type: LayerSettingTypeEXT,
    value_count: u32 = 0,
    p_values: ?*const anyopaque = null,
};
pub const DevicePrivateDataCreateInfo = extern struct {
    s_type: StructureType = .device_private_data_create_info,
    p_next: ?*const anyopaque = null,
    private_data_slot_request_count: u32,
};
pub const PrivateDataSlotCreateInfo = extern struct {
    s_type: StructureType = .private_data_slot_create_info,
    p_next: ?*const anyopaque = null,
    flags: PrivateDataSlotCreateFlags = .{},
};
pub const PhysicalDevicePrivateDataFeatures = extern struct {
    s_type: StructureType = .physical_device_private_data_features,
    p_next: ?*anyopaque = null,
    private_data: Bool32 = FALSE,
};
pub const PhysicalDeviceFeatures2 = extern struct {
    s_type: StructureType = .physical_device_features_2,
    p_next: ?*anyopaque = null,
    features: PhysicalDeviceFeatures,
};
pub const PhysicalDeviceProperties2 = extern struct {
    s_type: StructureType = .physical_device_properties_2,
    p_next: ?*anyopaque = null,
    properties: PhysicalDeviceProperties = std.mem.zeroes(PhysicalDeviceProperties),
};
pub const FormatProperties2 = extern struct {
    s_type: StructureType = .format_properties_2,
    p_next: ?*anyopaque = null,
    format_properties: FormatProperties = std.mem.zeroes(FormatProperties),
};
pub const ImageFormatProperties2 = extern struct {
    s_type: StructureType = .image_format_properties_2,
    p_next: ?*anyopaque = null,
    image_format_properties: ImageFormatProperties = std.mem.zeroes(ImageFormatProperties),
};
pub const PhysicalDeviceImageFormatInfo2 = extern struct {
    s_type: StructureType = .physical_device_image_format_info_2,
    p_next: ?*const anyopaque = null,
    format: Format,
    type: ImageType,
    tiling: ImageTiling,
    usage: ImageUsageFlags,
    flags: ImageCreateFlags = .{},
};
pub const QueueFamilyProperties2 = extern struct {
    s_type: StructureType = .queue_family_properties_2,
    p_next: ?*anyopaque = null,
    queue_family_properties: QueueFamilyProperties = std.mem.zeroes(QueueFamilyProperties),
};
pub const PhysicalDeviceMemoryProperties2 = extern struct {
    s_type: StructureType = .physical_device_memory_properties_2,
    p_next: ?*anyopaque = null,
    memory_properties: PhysicalDeviceMemoryProperties = std.mem.zeroes(PhysicalDeviceMemoryProperties),
};
pub const SparseImageFormatProperties2 = extern struct {
    s_type: StructureType = .sparse_image_format_properties_2,
    p_next: ?*anyopaque = null,
    properties: SparseImageFormatProperties = std.mem.zeroes(SparseImageFormatProperties),
};
pub const PhysicalDeviceSparseImageFormatInfo2 = extern struct {
    s_type: StructureType = .physical_device_sparse_image_format_info_2,
    p_next: ?*const anyopaque = null,
    format: Format,
    type: ImageType,
    samples: SampleCountFlags,
    usage: ImageUsageFlags,
    tiling: ImageTiling,
};
pub const PhysicalDevicePushDescriptorProperties = extern struct {
    s_type: StructureType = .physical_device_push_descriptor_properties,
    p_next: ?*anyopaque = null,
    max_push_descriptors: u32 = 0,
};
pub const ConformanceVersion = extern struct {
    major: u8,
    minor: u8,
    subminor: u8,
    patch: u8,
};
pub const PhysicalDeviceDriverProperties = extern struct {
    s_type: StructureType = .physical_device_driver_properties,
    p_next: ?*anyopaque = null,
    driver_id: DriverId = std.mem.zeroes(DriverId),
    driver_name: [max_driver_name_size]u8 = std.mem.zeroes([max_driver_name_size]u8),
    driver_info: [max_driver_info_size]u8 = std.mem.zeroes([max_driver_info_size]u8),
    conformance_version: ConformanceVersion = std.mem.zeroes(ConformanceVersion),
};
pub const PhysicalDeviceVariablePointersFeatures = extern struct {
    s_type: StructureType = .physical_device_variable_pointers_features,
    p_next: ?*anyopaque = null,
    variable_pointers_storage_buffer: Bool32 = FALSE,
    variable_pointers: Bool32 = FALSE,
};
pub const PhysicalDeviceVariablePointerFeatures = PhysicalDeviceVariablePointersFeatures;
pub const ExternalMemoryProperties = extern struct {
    external_memory_features: ExternalMemoryFeatureFlags = .{},
    export_from_imported_handle_types: ExternalMemoryHandleTypeFlags = .{},
    compatible_handle_types: ExternalMemoryHandleTypeFlags = .{},
};
pub const PhysicalDeviceExternalImageFormatInfo = extern struct {
    s_type: StructureType = .physical_device_external_image_format_info,
    p_next: ?*const anyopaque = null,
    handle_type: ExternalMemoryHandleTypeFlags = .{},
};
pub const ExternalImageFormatProperties = extern struct {
    s_type: StructureType = .external_image_format_properties,
    p_next: ?*anyopaque = null,
    external_memory_properties: ExternalMemoryProperties = std.mem.zeroes(ExternalMemoryProperties),
};
pub const PhysicalDeviceExternalBufferInfo = extern struct {
    s_type: StructureType = .physical_device_external_buffer_info,
    p_next: ?*const anyopaque = null,
    flags: BufferCreateFlags = .{},
    usage: BufferUsageFlags = .{},
    handle_type: ExternalMemoryHandleTypeFlags,
};
pub const ExternalBufferProperties = extern struct {
    s_type: StructureType = .external_buffer_properties,
    p_next: ?*anyopaque = null,
    external_memory_properties: ExternalMemoryProperties = std.mem.zeroes(ExternalMemoryProperties),
};
pub const PhysicalDeviceIDProperties = extern struct {
    s_type: StructureType = .physical_device_id_properties,
    p_next: ?*anyopaque = null,
    device_uuid: [uuid_size]u8 = std.mem.zeroes([uuid_size]u8),
    driver_uuid: [uuid_size]u8 = std.mem.zeroes([uuid_size]u8),
    device_luid: [luid_size]u8 = std.mem.zeroes([luid_size]u8),
    device_node_mask: u32 = 0,
    device_luid_valid: Bool32 = 0,
};
pub const ExternalMemoryImageCreateInfo = extern struct {
    s_type: StructureType = .external_memory_image_create_info,
    p_next: ?*const anyopaque = null,
    handle_types: ExternalMemoryHandleTypeFlags = .{},
};
pub const ExternalMemoryBufferCreateInfo = extern struct {
    s_type: StructureType = .external_memory_buffer_create_info,
    p_next: ?*const anyopaque = null,
    handle_types: ExternalMemoryHandleTypeFlags = .{},
};
pub const ExportMemoryAllocateInfo = extern struct {
    s_type: StructureType = .export_memory_allocate_info,
    p_next: ?*const anyopaque = null,
    handle_types: ExternalMemoryHandleTypeFlags = .{},
};
pub const PhysicalDeviceExternalSemaphoreInfo = extern struct {
    s_type: StructureType = .physical_device_external_semaphore_info,
    p_next: ?*const anyopaque = null,
    handle_type: ExternalSemaphoreHandleTypeFlags,
};
pub const ExternalSemaphoreProperties = extern struct {
    s_type: StructureType = .external_semaphore_properties,
    p_next: ?*anyopaque = null,
    export_from_imported_handle_types: ExternalSemaphoreHandleTypeFlags = .{},
    compatible_handle_types: ExternalSemaphoreHandleTypeFlags = .{},
    external_semaphore_features: ExternalSemaphoreFeatureFlags = .{},
};
pub const ExportSemaphoreCreateInfo = extern struct {
    s_type: StructureType = .export_semaphore_create_info,
    p_next: ?*const anyopaque = null,
    handle_types: ExternalSemaphoreHandleTypeFlags = .{},
};
pub const PhysicalDeviceExternalFenceInfo = extern struct {
    s_type: StructureType = .physical_device_external_fence_info,
    p_next: ?*const anyopaque = null,
    handle_type: ExternalFenceHandleTypeFlags,
};
pub const ExternalFenceProperties = extern struct {
    s_type: StructureType = .external_fence_properties,
    p_next: ?*anyopaque = null,
    export_from_imported_handle_types: ExternalFenceHandleTypeFlags = .{},
    compatible_handle_types: ExternalFenceHandleTypeFlags = .{},
    external_fence_features: ExternalFenceFeatureFlags = .{},
};
pub const ExportFenceCreateInfo = extern struct {
    s_type: StructureType = .export_fence_create_info,
    p_next: ?*const anyopaque = null,
    handle_types: ExternalFenceHandleTypeFlags = .{},
};
pub const PhysicalDeviceMultiviewFeatures = extern struct {
    s_type: StructureType = .physical_device_multiview_features,
    p_next: ?*anyopaque = null,
    multiview: Bool32 = FALSE,
    multiview_geometry_shader: Bool32 = FALSE,
    multiview_tessellation_shader: Bool32 = FALSE,
};
pub const PhysicalDeviceMultiviewProperties = extern struct {
    s_type: StructureType = .physical_device_multiview_properties,
    p_next: ?*anyopaque = null,
    max_multiview_view_count: u32 = 0,
    max_multiview_instance_index: u32 = 0,
};
pub const RenderPassMultiviewCreateInfo = extern struct {
    s_type: StructureType = .render_pass_multiview_create_info,
    p_next: ?*const anyopaque = null,
    subpass_count: u32 = 0,
    p_view_masks: ?[*]const u32 = null,
    dependency_count: u32 = 0,
    p_view_offsets: ?[*]const i32 = null,
    correlation_mask_count: u32 = 0,
    p_correlation_masks: ?[*]const u32 = null,
};
pub const PhysicalDeviceGroupProperties = extern struct {
    s_type: StructureType = .physical_device_group_properties,
    p_next: ?*anyopaque = null,
    physical_device_count: u32 = 0,
    physical_devices: [max_device_group_size]PhysicalDevice = std.mem.zeroes([max_device_group_size]PhysicalDevice),
    subset_allocation: Bool32 = 0,
};
pub const MemoryAllocateFlagsInfo = extern struct {
    s_type: StructureType = .memory_allocate_flags_info,
    p_next: ?*const anyopaque = null,
    flags: MemoryAllocateFlags = .{},
    device_mask: u32,
};
pub const BindBufferMemoryInfo = extern struct {
    s_type: StructureType = .bind_buffer_memory_info,
    p_next: ?*const anyopaque = null,
    buffer: Buffer,
    memory: DeviceMemory,
    memory_offset: DeviceSize,
};
pub const BindBufferMemoryDeviceGroupInfo = extern struct {
    s_type: StructureType = .bind_buffer_memory_device_group_info,
    p_next: ?*const anyopaque = null,
    device_index_count: u32 = 0,
    p_device_indices: ?[*]const u32 = null,
};
pub const BindImageMemoryInfo = extern struct {
    s_type: StructureType = .bind_image_memory_info,
    p_next: ?*const anyopaque = null,
    image: Image,
    memory: DeviceMemory,
    memory_offset: DeviceSize,
};
pub const BindImageMemoryDeviceGroupInfo = extern struct {
    s_type: StructureType = .bind_image_memory_device_group_info,
    p_next: ?*const anyopaque = null,
    device_index_count: u32 = 0,
    p_device_indices: ?[*]const u32 = null,
    split_instance_bind_region_count: u32 = 0,
    p_split_instance_bind_regions: ?[*]const Rect2D = null,
};
pub const DeviceGroupRenderPassBeginInfo = extern struct {
    s_type: StructureType = .device_group_render_pass_begin_info,
    p_next: ?*const anyopaque = null,
    device_mask: u32,
    device_render_area_count: u32 = 0,
    p_device_render_areas: ?[*]const Rect2D = null,
};
pub const DeviceGroupCommandBufferBeginInfo = extern struct {
    s_type: StructureType = .device_group_command_buffer_begin_info,
    p_next: ?*const anyopaque = null,
    device_mask: u32,
};
pub const DeviceGroupSubmitInfo = extern struct {
    s_type: StructureType = .device_group_submit_info,
    p_next: ?*const anyopaque = null,
    wait_semaphore_count: u32 = 0,
    p_wait_semaphore_device_indices: ?[*]const u32 = null,
    command_buffer_count: u32 = 0,
    p_command_buffer_device_masks: ?[*]const u32 = null,
    signal_semaphore_count: u32 = 0,
    p_signal_semaphore_device_indices: ?[*]const u32 = null,
};
pub const DeviceGroupBindSparseInfo = extern struct {
    s_type: StructureType = .device_group_bind_sparse_info,
    p_next: ?*const anyopaque = null,
    resource_device_index: u32,
    memory_device_index: u32,
};
pub const DeviceGroupPresentCapabilitiesKHR = extern struct {
    s_type: StructureType = .device_group_present_capabilities_khr,
    p_next: ?*anyopaque = null,
    present_mask: [max_device_group_size]u32 = std.mem.zeroes([max_device_group_size]u32),
    modes: DeviceGroupPresentModeFlagsKHR = .{},
};
pub const ImageSwapchainCreateInfoKHR = extern struct {
    s_type: StructureType = .image_swapchain_create_info_khr,
    p_next: ?*const anyopaque = null,
    swapchain: SwapchainKHR = .null_handle,
};
pub const BindImageMemorySwapchainInfoKHR = extern struct {
    s_type: StructureType = .bind_image_memory_swapchain_info_khr,
    p_next: ?*const anyopaque = null,
    swapchain: SwapchainKHR,
    image_index: u32,
};
pub const AcquireNextImageInfoKHR = extern struct {
    s_type: StructureType = .acquire_next_image_info_khr,
    p_next: ?*const anyopaque = null,
    swapchain: SwapchainKHR,
    timeout: u64,
    semaphore: Semaphore = .null_handle,
    fence: Fence = .null_handle,
    device_mask: u32,
};
pub const DeviceGroupPresentInfoKHR = extern struct {
    s_type: StructureType = .device_group_present_info_khr,
    p_next: ?*const anyopaque = null,
    swapchain_count: u32 = 0,
    p_device_masks: ?[*]const u32 = null,
    mode: DeviceGroupPresentModeFlagsKHR,
};
pub const DeviceGroupDeviceCreateInfo = extern struct {
    s_type: StructureType = .device_group_device_create_info,
    p_next: ?*const anyopaque = null,
    physical_device_count: u32 = 0,
    p_physical_devices: ?[*]const PhysicalDevice = null,
};
pub const DeviceGroupSwapchainCreateInfoKHR = extern struct {
    s_type: StructureType = .device_group_swapchain_create_info_khr,
    p_next: ?*const anyopaque = null,
    modes: DeviceGroupPresentModeFlagsKHR,
};
pub const DescriptorUpdateTemplateEntry = extern struct {
    dst_binding: u32,
    dst_array_element: u32,
    descriptor_count: u32,
    descriptor_type: DescriptorType,
    offset: usize,
    stride: usize,
};
pub const DescriptorUpdateTemplateCreateInfo = extern struct {
    s_type: StructureType = .descriptor_update_template_create_info,
    p_next: ?*const anyopaque = null,
    flags: DescriptorUpdateTemplateCreateFlags = .{},
    descriptor_update_entry_count: u32,
    p_descriptor_update_entries: ?[*]const DescriptorUpdateTemplateEntry = null,
    template_type: DescriptorUpdateTemplateType,
    descriptor_set_layout: DescriptorSetLayout,
    pipeline_bind_point: PipelineBindPoint,
    pipeline_layout: PipelineLayout,
    set: u32,
};
pub const PhysicalDevicePresentId2FeaturesKHR = extern struct {
    s_type: StructureType = .physical_device_present_id_2_features_khr,
    p_next: ?*anyopaque = null,
    present_id2: Bool32 = FALSE,
};
pub const PresentId2KHR = extern struct {
    s_type: StructureType = .present_id_2_khr,
    p_next: ?*const anyopaque = null,
    swapchain_count: u32,
    p_present_ids: ?[*]const u64 = null,
};
pub const PresentWait2InfoKHR = extern struct {
    s_type: StructureType = .present_wait_2_info_khr,
    p_next: ?*const anyopaque = null,
    present_id: u64,
    timeout: u64,
};
pub const PhysicalDevicePresentWait2FeaturesKHR = extern struct {
    s_type: StructureType = .physical_device_present_wait_2_features_khr,
    p_next: ?*anyopaque = null,
    present_wait2: Bool32 = FALSE,
};
pub const InputAttachmentAspectReference = extern struct {
    subpass: u32,
    input_attachment_index: u32,
    aspect_mask: ImageAspectFlags,
};
pub const RenderPassInputAttachmentAspectCreateInfo = extern struct {
    s_type: StructureType = .render_pass_input_attachment_aspect_create_info,
    p_next: ?*const anyopaque = null,
    aspect_reference_count: u32,
    p_aspect_references: ?[*]const InputAttachmentAspectReference = null,
};
pub const PhysicalDeviceSurfaceInfo2KHR = extern struct {
    s_type: StructureType = .physical_device_surface_info_2_khr,
    p_next: ?*const anyopaque = null,
    surface: SurfaceKHR = .null_handle,
};
pub const SurfaceCapabilities2KHR = extern struct {
    s_type: StructureType = .surface_capabilities_2_khr,
    p_next: ?*anyopaque = null,
    surface_capabilities: SurfaceCapabilitiesKHR = std.mem.zeroes(SurfaceCapabilitiesKHR),
};
pub const SurfaceFormat2KHR = extern struct {
    s_type: StructureType = .surface_format_2_khr,
    p_next: ?*anyopaque = null,
    surface_format: SurfaceFormatKHR = std.mem.zeroes(SurfaceFormatKHR),
};
pub const PhysicalDevice16BitStorageFeatures = extern struct {
    s_type: StructureType = .physical_device_16bit_storage_features,
    p_next: ?*anyopaque = null,
    storage_buffer16_bit_access: Bool32 = FALSE,
    uniform_and_storage_buffer16_bit_access: Bool32 = FALSE,
    storage_push_constant16: Bool32 = FALSE,
    storage_input_output16: Bool32 = FALSE,
};
pub const PhysicalDeviceSubgroupProperties = extern struct {
    s_type: StructureType = .physical_device_subgroup_properties,
    p_next: ?*anyopaque = null,
    subgroup_size: u32 = 0,
    supported_stages: ShaderStageFlags = .{},
    supported_operations: SubgroupFeatureFlags = .{},
    quad_operations_in_all_stages: Bool32 = 0,
};
pub const PhysicalDeviceShaderSubgroupExtendedTypesFeatures = extern struct {
    s_type: StructureType = .physical_device_shader_subgroup_extended_types_features,
    p_next: ?*anyopaque = null,
    shader_subgroup_extended_types: Bool32 = FALSE,
};
pub const BufferMemoryRequirementsInfo2 = extern struct {
    s_type: StructureType = .buffer_memory_requirements_info_2,
    p_next: ?*const anyopaque = null,
    buffer: Buffer,
};
pub const DeviceBufferMemoryRequirements = extern struct {
    s_type: StructureType = .device_buffer_memory_requirements,
    p_next: ?*const anyopaque = null,
    p_create_info: ?*const BufferCreateInfo = null,
};
pub const ImageMemoryRequirementsInfo2 = extern struct {
    s_type: StructureType = .image_memory_requirements_info_2,
    p_next: ?*const anyopaque = null,
    image: Image,
};
pub const ImageSparseMemoryRequirementsInfo2 = extern struct {
    s_type: StructureType = .image_sparse_memory_requirements_info_2,
    p_next: ?*const anyopaque = null,
    image: Image,
};
pub const DeviceImageMemoryRequirements = extern struct {
    s_type: StructureType = .device_image_memory_requirements,
    p_next: ?*const anyopaque = null,
    p_create_info: ?*const ImageCreateInfo = null,
    plane_aspect: ImageAspectFlags = .{},
};
pub const MemoryRequirements2 = extern struct {
    s_type: StructureType = .memory_requirements_2,
    p_next: ?*anyopaque = null,
    memory_requirements: MemoryRequirements = std.mem.zeroes(MemoryRequirements),
};
pub const SparseImageMemoryRequirements2 = extern struct {
    s_type: StructureType = .sparse_image_memory_requirements_2,
    p_next: ?*anyopaque = null,
    memory_requirements: SparseImageMemoryRequirements = std.mem.zeroes(SparseImageMemoryRequirements),
};
pub const PhysicalDevicePointClippingProperties = extern struct {
    s_type: StructureType = .physical_device_point_clipping_properties,
    p_next: ?*anyopaque = null,
    point_clipping_behavior: PointClippingBehavior = std.mem.zeroes(PointClippingBehavior),
};
pub const MemoryDedicatedRequirements = extern struct {
    s_type: StructureType = .memory_dedicated_requirements,
    p_next: ?*anyopaque = null,
    prefers_dedicated_allocation: Bool32 = 0,
    requires_dedicated_allocation: Bool32 = 0,
};
pub const MemoryDedicatedAllocateInfo = extern struct {
    s_type: StructureType = .memory_dedicated_allocate_info,
    p_next: ?*const anyopaque = null,
    image: Image = .null_handle,
    buffer: Buffer = .null_handle,
};
pub const ImageViewUsageCreateInfo = extern struct {
    s_type: StructureType = .image_view_usage_create_info,
    p_next: ?*const anyopaque = null,
    usage: ImageUsageFlags,
};
pub const PipelineTessellationDomainOriginStateCreateInfo = extern struct {
    s_type: StructureType = .pipeline_tessellation_domain_origin_state_create_info,
    p_next: ?*const anyopaque = null,
    domain_origin: TessellationDomainOrigin,
};
pub const SamplerYcbcrConversionInfo = extern struct {
    s_type: StructureType = .sampler_ycbcr_conversion_info,
    p_next: ?*const anyopaque = null,
    conversion: SamplerYcbcrConversion,
};
pub const SamplerYcbcrConversionCreateInfo = extern struct {
    s_type: StructureType = .sampler_ycbcr_conversion_create_info,
    p_next: ?*const anyopaque = null,
    format: Format,
    ycbcr_model: SamplerYcbcrModelConversion,
    ycbcr_range: SamplerYcbcrRange,
    components: ComponentMapping,
    x_chroma_offset: ChromaLocation,
    y_chroma_offset: ChromaLocation,
    chroma_filter: Filter,
    force_explicit_reconstruction: Bool32 = FALSE,
};
pub const BindImagePlaneMemoryInfo = extern struct {
    s_type: StructureType = .bind_image_plane_memory_info,
    p_next: ?*const anyopaque = null,
    plane_aspect: ImageAspectFlags,
};
pub const ImagePlaneMemoryRequirementsInfo = extern struct {
    s_type: StructureType = .image_plane_memory_requirements_info,
    p_next: ?*const anyopaque = null,
    plane_aspect: ImageAspectFlags,
};
pub const PhysicalDeviceSamplerYcbcrConversionFeatures = extern struct {
    s_type: StructureType = .physical_device_sampler_ycbcr_conversion_features,
    p_next: ?*anyopaque = null,
    sampler_ycbcr_conversion: Bool32 = FALSE,
};
pub const SamplerYcbcrConversionImageFormatProperties = extern struct {
    s_type: StructureType = .sampler_ycbcr_conversion_image_format_properties,
    p_next: ?*anyopaque = null,
    combined_image_sampler_descriptor_count: u32 = 0,
};
pub const ProtectedSubmitInfo = extern struct {
    s_type: StructureType = .protected_submit_info,
    p_next: ?*const anyopaque = null,
    protected_submit: Bool32 = FALSE,
};
pub const PhysicalDeviceProtectedMemoryFeatures = extern struct {
    s_type: StructureType = .physical_device_protected_memory_features,
    p_next: ?*anyopaque = null,
    protected_memory: Bool32 = FALSE,
};
pub const PhysicalDeviceProtectedMemoryProperties = extern struct {
    s_type: StructureType = .physical_device_protected_memory_properties,
    p_next: ?*anyopaque = null,
    protected_no_fault: Bool32 = 0,
};
pub const DeviceQueueInfo2 = extern struct {
    s_type: StructureType = .device_queue_info_2,
    p_next: ?*const anyopaque = null,
    flags: DeviceQueueCreateFlags = .{},
    queue_family_index: u32,
    queue_index: u32,
};
pub const PhysicalDeviceSamplerFilterMinmaxProperties = extern struct {
    s_type: StructureType = .physical_device_sampler_filter_minmax_properties,
    p_next: ?*anyopaque = null,
    filter_minmax_single_component_formats: Bool32 = 0,
    filter_minmax_image_component_mapping: Bool32 = 0,
};
pub const SamplerReductionModeCreateInfo = extern struct {
    s_type: StructureType = .sampler_reduction_mode_create_info,
    p_next: ?*const anyopaque = null,
    reduction_mode: SamplerReductionMode,
};
pub const PhysicalDeviceInlineUniformBlockFeatures = extern struct {
    s_type: StructureType = .physical_device_inline_uniform_block_features,
    p_next: ?*anyopaque = null,
    inline_uniform_block: Bool32 = FALSE,
    descriptor_binding_inline_uniform_block_update_after_bind: Bool32 = FALSE,
};
pub const PhysicalDeviceInlineUniformBlockProperties = extern struct {
    s_type: StructureType = .physical_device_inline_uniform_block_properties,
    p_next: ?*anyopaque = null,
    max_inline_uniform_block_size: u32 = 0,
    max_per_stage_descriptor_inline_uniform_blocks: u32 = 0,
    max_per_stage_descriptor_update_after_bind_inline_uniform_blocks: u32 = 0,
    max_descriptor_set_inline_uniform_blocks: u32 = 0,
    max_descriptor_set_update_after_bind_inline_uniform_blocks: u32 = 0,
};
pub const WriteDescriptorSetInlineUniformBlock = extern struct {
    s_type: StructureType = .write_descriptor_set_inline_uniform_block,
    p_next: ?*const anyopaque = null,
    data_size: u32,
    p_data: ?*const anyopaque = null,
};
pub const DescriptorPoolInlineUniformBlockCreateInfo = extern struct {
    s_type: StructureType = .descriptor_pool_inline_uniform_block_create_info,
    p_next: ?*const anyopaque = null,
    max_inline_uniform_block_bindings: u32,
};
pub const ImageFormatListCreateInfo = extern struct {
    s_type: StructureType = .image_format_list_create_info,
    p_next: ?*const anyopaque = null,
    view_format_count: u32 = 0,
    p_view_formats: ?[*]const Format = null,
};
pub const PhysicalDeviceMaintenance3Properties = extern struct {
    s_type: StructureType = .physical_device_maintenance_3_properties,
    p_next: ?*anyopaque = null,
    max_per_set_descriptors: u32 = 0,
    max_memory_allocation_size: DeviceSize = 0,
};
pub const PhysicalDeviceMaintenance4Features = extern struct {
    s_type: StructureType = .physical_device_maintenance_4_features,
    p_next: ?*anyopaque = null,
    maintenance4: Bool32 = FALSE,
};
pub const PhysicalDeviceMaintenance4Properties = extern struct {
    s_type: StructureType = .physical_device_maintenance_4_properties,
    p_next: ?*anyopaque = null,
    max_buffer_size: DeviceSize = 0,
};
pub const PhysicalDeviceMaintenance5Features = extern struct {
    s_type: StructureType = .physical_device_maintenance_5_features,
    p_next: ?*anyopaque = null,
    maintenance5: Bool32 = FALSE,
};
pub const PhysicalDeviceMaintenance5Properties = extern struct {
    s_type: StructureType = .physical_device_maintenance_5_properties,
    p_next: ?*anyopaque = null,
    early_fragment_multisample_coverage_after_sample_counting: Bool32 = 0,
    early_fragment_sample_mask_test_before_sample_counting: Bool32 = 0,
    depth_stencil_swizzle_one_support: Bool32 = 0,
    polygon_mode_point_size: Bool32 = 0,
    non_strict_single_pixel_wide_lines_use_parallelogram: Bool32 = 0,
    non_strict_wide_lines_use_parallelogram: Bool32 = 0,
};
pub const PhysicalDeviceMaintenance6Features = extern struct {
    s_type: StructureType = .physical_device_maintenance_6_features,
    p_next: ?*anyopaque = null,
    maintenance6: Bool32 = FALSE,
};
pub const PhysicalDeviceMaintenance6Properties = extern struct {
    s_type: StructureType = .physical_device_maintenance_6_properties,
    p_next: ?*anyopaque = null,
    block_texel_view_compatible_multiple_layers: Bool32 = 0,
    max_combined_image_sampler_descriptor_count: u32 = 0,
    fragment_shading_rate_clamp_combiner_inputs: Bool32 = 0,
};
pub const RenderingAreaInfo = extern struct {
    s_type: StructureType = .rendering_area_info,
    p_next: ?*const anyopaque = null,
    view_mask: u32,
    color_attachment_count: u32 = 0,
    p_color_attachment_formats: ?[*]const Format = null,
    depth_attachment_format: Format,
    stencil_attachment_format: Format,
};
pub const DescriptorSetLayoutSupport = extern struct {
    s_type: StructureType = .descriptor_set_layout_support,
    p_next: ?*anyopaque = null,
    supported: Bool32 = 0,
};
pub const PhysicalDeviceShaderDrawParametersFeatures = extern struct {
    s_type: StructureType = .physical_device_shader_draw_parameters_features,
    p_next: ?*anyopaque = null,
    shader_draw_parameters: Bool32 = FALSE,
};
pub const PhysicalDeviceShaderDrawParameterFeatures = PhysicalDeviceShaderDrawParametersFeatures;
pub const PhysicalDeviceShaderFloat16Int8Features = extern struct {
    s_type: StructureType = .physical_device_shader_float16_int8_features,
    p_next: ?*anyopaque = null,
    shader_float16: Bool32 = FALSE,
    shader_int8: Bool32 = FALSE,
};
pub const PhysicalDeviceFloatControlsProperties = extern struct {
    s_type: StructureType = .physical_device_float_controls_properties,
    p_next: ?*anyopaque = null,
    denorm_behavior_independence: ShaderFloatControlsIndependence = std.mem.zeroes(ShaderFloatControlsIndependence),
    rounding_mode_independence: ShaderFloatControlsIndependence = std.mem.zeroes(ShaderFloatControlsIndependence),
    shader_signed_zero_inf_nan_preserve_float16: Bool32 = 0,
    shader_signed_zero_inf_nan_preserve_float32: Bool32 = 0,
    shader_signed_zero_inf_nan_preserve_float64: Bool32 = 0,
    shader_denorm_preserve_float16: Bool32 = 0,
    shader_denorm_preserve_float32: Bool32 = 0,
    shader_denorm_preserve_float64: Bool32 = 0,
    shader_denorm_flush_to_zero_float16: Bool32 = 0,
    shader_denorm_flush_to_zero_float32: Bool32 = 0,
    shader_denorm_flush_to_zero_float64: Bool32 = 0,
    shader_rounding_mode_rte_float16: Bool32 = 0,
    shader_rounding_mode_rte_float32: Bool32 = 0,
    shader_rounding_mode_rte_float64: Bool32 = 0,
    shader_rounding_mode_rtz_float16: Bool32 = 0,
    shader_rounding_mode_rtz_float32: Bool32 = 0,
    shader_rounding_mode_rtz_float64: Bool32 = 0,
};
pub const PhysicalDeviceHostQueryResetFeatures = extern struct {
    s_type: StructureType = .physical_device_host_query_reset_features,
    p_next: ?*anyopaque = null,
    host_query_reset: Bool32 = FALSE,
};
pub const DeviceQueueGlobalPriorityCreateInfo = extern struct {
    s_type: StructureType = .device_queue_global_priority_create_info,
    p_next: ?*const anyopaque = null,
    global_priority: QueueGlobalPriority,
};
pub const PhysicalDeviceGlobalPriorityQueryFeatures = extern struct {
    s_type: StructureType = .physical_device_global_priority_query_features,
    p_next: ?*anyopaque = null,
    global_priority_query: Bool32 = FALSE,
};
pub const QueueFamilyGlobalPriorityProperties = extern struct {
    s_type: StructureType = .queue_family_global_priority_properties,
    p_next: ?*anyopaque = null,
    priority_count: u32 = 0,
    priorities: [max_global_priority_size]QueueGlobalPriority = std.mem.zeroes([max_global_priority_size]QueueGlobalPriority),
};
pub const DebugUtilsObjectNameInfoEXT = extern struct {
    s_type: StructureType = .debug_utils_object_name_info_ext,
    p_next: ?*const anyopaque = null,
    object_type: ObjectType,
    object_handle: u64,
    p_object_name: ?[*:0]const u8 = null,
};
pub const DebugUtilsObjectTagInfoEXT = extern struct {
    s_type: StructureType = .debug_utils_object_tag_info_ext,
    p_next: ?*const anyopaque = null,
    object_type: ObjectType,
    object_handle: u64,
    tag_name: u64,
    tag_size: usize,
    p_tag: ?*const anyopaque = null,
};
pub const DebugUtilsLabelEXT = extern struct {
    s_type: StructureType = .debug_utils_label_ext,
    p_next: ?*const anyopaque = null,
    p_label_name: ?[*:0]const u8 = null,
    color: [4]f32,
};
pub const DebugUtilsMessengerCreateInfoEXT = extern struct {
    s_type: StructureType = .debug_utils_messenger_create_info_ext,
    p_next: ?*const anyopaque = null,
    flags: DebugUtilsMessengerCreateFlagsEXT = .{},
    message_severity: DebugUtilsMessageSeverityFlagsEXT,
    message_type: DebugUtilsMessageTypeFlagsEXT,
    pfn_user_callback: ?PfnDebugUtilsMessengerCallbackEXT = null,
    p_user_data: ?*anyopaque = null,
};
pub const DebugUtilsMessengerCallbackDataEXT = extern struct {
    s_type: StructureType = .debug_utils_messenger_callback_data_ext,
    p_next: ?*const anyopaque = null,
    flags: DebugUtilsMessengerCallbackDataFlagsEXT = .{},
    p_message_id_name: ?[*:0]const u8 = null,
    message_id_number: i32,
    p_message: ?[*:0]const u8 = null,
    queue_label_count: u32 = 0,
    p_queue_labels: ?[*]const DebugUtilsLabelEXT = null,
    cmd_buf_label_count: u32 = 0,
    p_cmd_buf_labels: ?[*]const DebugUtilsLabelEXT = null,
    object_count: u32 = 0,
    p_objects: ?[*]const DebugUtilsObjectNameInfoEXT = null,
};
pub const CalibratedTimestampInfoKHR = extern struct {
    s_type: StructureType = .calibrated_timestamp_info_khr,
    p_next: ?*const anyopaque = null,
    time_domain: TimeDomainKHR,
};
pub const PhysicalDeviceDescriptorIndexingFeatures = extern struct {
    s_type: StructureType = .physical_device_descriptor_indexing_features,
    p_next: ?*anyopaque = null,
    shader_input_attachment_array_dynamic_indexing: Bool32 = FALSE,
    shader_uniform_texel_buffer_array_dynamic_indexing: Bool32 = FALSE,
    shader_storage_texel_buffer_array_dynamic_indexing: Bool32 = FALSE,
    shader_uniform_buffer_array_non_uniform_indexing: Bool32 = FALSE,
    shader_sampled_image_array_non_uniform_indexing: Bool32 = FALSE,
    shader_storage_buffer_array_non_uniform_indexing: Bool32 = FALSE,
    shader_storage_image_array_non_uniform_indexing: Bool32 = FALSE,
    shader_input_attachment_array_non_uniform_indexing: Bool32 = FALSE,
    shader_uniform_texel_buffer_array_non_uniform_indexing: Bool32 = FALSE,
    shader_storage_texel_buffer_array_non_uniform_indexing: Bool32 = FALSE,
    descriptor_binding_uniform_buffer_update_after_bind: Bool32 = FALSE,
    descriptor_binding_sampled_image_update_after_bind: Bool32 = FALSE,
    descriptor_binding_storage_image_update_after_bind: Bool32 = FALSE,
    descriptor_binding_storage_buffer_update_after_bind: Bool32 = FALSE,
    descriptor_binding_uniform_texel_buffer_update_after_bind: Bool32 = FALSE,
    descriptor_binding_storage_texel_buffer_update_after_bind: Bool32 = FALSE,
    descriptor_binding_update_unused_while_pending: Bool32 = FALSE,
    descriptor_binding_partially_bound: Bool32 = FALSE,
    descriptor_binding_variable_descriptor_count: Bool32 = FALSE,
    runtime_descriptor_array: Bool32 = FALSE,
};
pub const PhysicalDeviceDescriptorIndexingProperties = extern struct {
    s_type: StructureType = .physical_device_descriptor_indexing_properties,
    p_next: ?*anyopaque = null,
    max_update_after_bind_descriptors_in_all_pools: u32 = 0,
    shader_uniform_buffer_array_non_uniform_indexing_native: Bool32 = 0,
    shader_sampled_image_array_non_uniform_indexing_native: Bool32 = 0,
    shader_storage_buffer_array_non_uniform_indexing_native: Bool32 = 0,
    shader_storage_image_array_non_uniform_indexing_native: Bool32 = 0,
    shader_input_attachment_array_non_uniform_indexing_native: Bool32 = 0,
    robust_buffer_access_update_after_bind: Bool32 = 0,
    quad_divergent_implicit_lod: Bool32 = 0,
    max_per_stage_descriptor_update_after_bind_samplers: u32 = 0,
    max_per_stage_descriptor_update_after_bind_uniform_buffers: u32 = 0,
    max_per_stage_descriptor_update_after_bind_storage_buffers: u32 = 0,
    max_per_stage_descriptor_update_after_bind_sampled_images: u32 = 0,
    max_per_stage_descriptor_update_after_bind_storage_images: u32 = 0,
    max_per_stage_descriptor_update_after_bind_input_attachments: u32 = 0,
    max_per_stage_update_after_bind_resources: u32 = 0,
    max_descriptor_set_update_after_bind_samplers: u32 = 0,
    max_descriptor_set_update_after_bind_uniform_buffers: u32 = 0,
    max_descriptor_set_update_after_bind_uniform_buffers_dynamic: u32 = 0,
    max_descriptor_set_update_after_bind_storage_buffers: u32 = 0,
    max_descriptor_set_update_after_bind_storage_buffers_dynamic: u32 = 0,
    max_descriptor_set_update_after_bind_sampled_images: u32 = 0,
    max_descriptor_set_update_after_bind_storage_images: u32 = 0,
    max_descriptor_set_update_after_bind_input_attachments: u32 = 0,
};
pub const DescriptorSetLayoutBindingFlagsCreateInfo = extern struct {
    s_type: StructureType = .descriptor_set_layout_binding_flags_create_info,
    p_next: ?*const anyopaque = null,
    binding_count: u32 = 0,
    p_binding_flags: ?[*]const DescriptorBindingFlags = null,
};
pub const DescriptorSetVariableDescriptorCountAllocateInfo = extern struct {
    s_type: StructureType = .descriptor_set_variable_descriptor_count_allocate_info,
    p_next: ?*const anyopaque = null,
    descriptor_set_count: u32 = 0,
    p_descriptor_counts: ?[*]const u32 = null,
};
pub const DescriptorSetVariableDescriptorCountLayoutSupport = extern struct {
    s_type: StructureType = .descriptor_set_variable_descriptor_count_layout_support,
    p_next: ?*anyopaque = null,
    max_variable_descriptor_count: u32 = 0,
};
pub const AttachmentDescription2 = extern struct {
    s_type: StructureType = .attachment_description_2,
    p_next: ?*const anyopaque = null,
    flags: AttachmentDescriptionFlags = .{},
    format: Format,
    samples: SampleCountFlags,
    load_op: AttachmentLoadOp,
    store_op: AttachmentStoreOp,
    stencil_load_op: AttachmentLoadOp,
    stencil_store_op: AttachmentStoreOp,
    initial_layout: ImageLayout,
    final_layout: ImageLayout,
};
pub const AttachmentReference2 = extern struct {
    s_type: StructureType = .attachment_reference_2,
    p_next: ?*const anyopaque = null,
    attachment: u32,
    layout: ImageLayout,
    aspect_mask: ImageAspectFlags,
};
pub const SubpassDescription2 = extern struct {
    s_type: StructureType = .subpass_description_2,
    p_next: ?*const anyopaque = null,
    flags: SubpassDescriptionFlags = .{},
    pipeline_bind_point: PipelineBindPoint,
    view_mask: u32,
    input_attachment_count: u32 = 0,
    p_input_attachments: ?[*]const AttachmentReference2 = null,
    color_attachment_count: u32 = 0,
    p_color_attachments: ?[*]const AttachmentReference2 = null,
    p_resolve_attachments: ?[*]const AttachmentReference2 = null,
    p_depth_stencil_attachment: ?*const AttachmentReference2 = null,
    preserve_attachment_count: u32 = 0,
    p_preserve_attachments: ?[*]const u32 = null,
};
pub const SubpassDependency2 = extern struct {
    s_type: StructureType = .subpass_dependency_2,
    p_next: ?*const anyopaque = null,
    src_subpass: u32,
    dst_subpass: u32,
    src_stage_mask: PipelineStageFlags = .{},
    dst_stage_mask: PipelineStageFlags = .{},
    src_access_mask: AccessFlags = .{},
    dst_access_mask: AccessFlags = .{},
    dependency_flags: DependencyFlags = .{},
    view_offset: i32,
};
pub const RenderPassCreateInfo2 = extern struct {
    s_type: StructureType = .render_pass_create_info_2,
    p_next: ?*const anyopaque = null,
    flags: RenderPassCreateFlags = .{},
    attachment_count: u32 = 0,
    p_attachments: ?[*]const AttachmentDescription2 = null,
    subpass_count: u32,
    p_subpasses: ?[*]const SubpassDescription2 = null,
    dependency_count: u32 = 0,
    p_dependencies: ?[*]const SubpassDependency2 = null,
    correlated_view_mask_count: u32 = 0,
    p_correlated_view_masks: ?[*]const u32 = null,
};
pub const SubpassBeginInfo = extern struct {
    s_type: StructureType = .subpass_begin_info,
    p_next: ?*const anyopaque = null,
    contents: SubpassContents,
};
pub const SubpassEndInfo = extern struct {
    s_type: StructureType = .subpass_end_info,
    p_next: ?*const anyopaque = null,
};
pub const PhysicalDeviceTimelineSemaphoreFeatures = extern struct {
    s_type: StructureType = .physical_device_timeline_semaphore_features,
    p_next: ?*anyopaque = null,
    timeline_semaphore: Bool32 = FALSE,
};
pub const PhysicalDeviceTimelineSemaphoreProperties = extern struct {
    s_type: StructureType = .physical_device_timeline_semaphore_properties,
    p_next: ?*anyopaque = null,
    max_timeline_semaphore_value_difference: u64 = 0,
};
pub const SemaphoreTypeCreateInfo = extern struct {
    s_type: StructureType = .semaphore_type_create_info,
    p_next: ?*const anyopaque = null,
    semaphore_type: SemaphoreType,
    initial_value: u64,
};
pub const TimelineSemaphoreSubmitInfo = extern struct {
    s_type: StructureType = .timeline_semaphore_submit_info,
    p_next: ?*const anyopaque = null,
    wait_semaphore_value_count: u32 = 0,
    p_wait_semaphore_values: ?[*]const u64 = null,
    signal_semaphore_value_count: u32 = 0,
    p_signal_semaphore_values: ?[*]const u64 = null,
};
pub const SemaphoreWaitInfo = extern struct {
    s_type: StructureType = .semaphore_wait_info,
    p_next: ?*const anyopaque = null,
    flags: SemaphoreWaitFlags = .{},
    semaphore_count: u32,
    p_semaphores: ?[*]const Semaphore = null,
    p_values: ?[*]const u64 = null,
};
pub const SemaphoreSignalInfo = extern struct {
    s_type: StructureType = .semaphore_signal_info,
    p_next: ?*const anyopaque = null,
    semaphore: Semaphore,
    value: u64,
};
pub const VertexInputBindingDivisorDescription = extern struct {
    binding: u32,
    divisor: u32,
};
pub const PipelineVertexInputDivisorStateCreateInfo = extern struct {
    s_type: StructureType = .pipeline_vertex_input_divisor_state_create_info,
    p_next: ?*const anyopaque = null,
    vertex_binding_divisor_count: u32,
    p_vertex_binding_divisors: ?[*]const VertexInputBindingDivisorDescription = null,
};
pub const PhysicalDeviceVertexAttributeDivisorProperties = extern struct {
    s_type: StructureType = .physical_device_vertex_attribute_divisor_properties,
    p_next: ?*anyopaque = null,
    max_vertex_attrib_divisor: u32 = 0,
    supports_non_zero_first_instance: Bool32 = 0,
};
pub const PhysicalDevice8BitStorageFeatures = extern struct {
    s_type: StructureType = .physical_device_8bit_storage_features,
    p_next: ?*anyopaque = null,
    storage_buffer8_bit_access: Bool32 = FALSE,
    uniform_and_storage_buffer8_bit_access: Bool32 = FALSE,
    storage_push_constant8: Bool32 = FALSE,
};
pub const PhysicalDeviceVulkanMemoryModelFeatures = extern struct {
    s_type: StructureType = .physical_device_vulkan_memory_model_features,
    p_next: ?*anyopaque = null,
    vulkan_memory_model: Bool32 = FALSE,
    vulkan_memory_model_device_scope: Bool32 = FALSE,
    vulkan_memory_model_availability_visibility_chains: Bool32 = FALSE,
};
pub const PhysicalDeviceShaderAtomicInt64Features = extern struct {
    s_type: StructureType = .physical_device_shader_atomic_int64_features,
    p_next: ?*anyopaque = null,
    shader_buffer_int64_atomics: Bool32 = FALSE,
    shader_shared_int64_atomics: Bool32 = FALSE,
};
pub const PhysicalDeviceVertexAttributeDivisorFeatures = extern struct {
    s_type: StructureType = .physical_device_vertex_attribute_divisor_features,
    p_next: ?*anyopaque = null,
    vertex_attribute_instance_rate_divisor: Bool32 = FALSE,
    vertex_attribute_instance_rate_zero_divisor: Bool32 = FALSE,
};
pub const PhysicalDeviceDepthStencilResolveProperties = extern struct {
    s_type: StructureType = .physical_device_depth_stencil_resolve_properties,
    p_next: ?*anyopaque = null,
    supported_depth_resolve_modes: ResolveModeFlags = .{},
    supported_stencil_resolve_modes: ResolveModeFlags = .{},
    independent_resolve_none: Bool32 = 0,
    independent_resolve: Bool32 = 0,
};
pub const SubpassDescriptionDepthStencilResolve = extern struct {
    s_type: StructureType = .subpass_description_depth_stencil_resolve,
    p_next: ?*const anyopaque = null,
    depth_resolve_mode: ResolveModeFlags,
    stencil_resolve_mode: ResolveModeFlags,
    p_depth_stencil_resolve_attachment: ?*const AttachmentReference2 = null,
};
pub const PhysicalDeviceMeshShaderFeaturesEXT = extern struct {
    s_type: StructureType = .physical_device_mesh_shader_features_ext,
    p_next: ?*anyopaque = null,
    task_shader: Bool32 = FALSE,
    mesh_shader: Bool32 = FALSE,
    multiview_mesh_shader: Bool32 = FALSE,
    primitive_fragment_shading_rate_mesh_shader: Bool32 = FALSE,
    mesh_shader_queries: Bool32 = FALSE,
};
pub const PhysicalDeviceMeshShaderPropertiesEXT = extern struct {
    s_type: StructureType = .physical_device_mesh_shader_properties_ext,
    p_next: ?*anyopaque = null,
    max_task_work_group_total_count: u32 = 0,
    max_task_work_group_count: [3]u32 = std.mem.zeroes([3]u32),
    max_task_work_group_invocations: u32 = 0,
    max_task_work_group_size: [3]u32 = std.mem.zeroes([3]u32),
    max_task_payload_size: u32 = 0,
    max_task_shared_memory_size: u32 = 0,
    max_task_payload_and_shared_memory_size: u32 = 0,
    max_mesh_work_group_total_count: u32 = 0,
    max_mesh_work_group_count: [3]u32 = std.mem.zeroes([3]u32),
    max_mesh_work_group_invocations: u32 = 0,
    max_mesh_work_group_size: [3]u32 = std.mem.zeroes([3]u32),
    max_mesh_shared_memory_size: u32 = 0,
    max_mesh_payload_and_shared_memory_size: u32 = 0,
    max_mesh_output_memory_size: u32 = 0,
    max_mesh_payload_and_output_memory_size: u32 = 0,
    max_mesh_output_components: u32 = 0,
    max_mesh_output_vertices: u32 = 0,
    max_mesh_output_primitives: u32 = 0,
    max_mesh_output_layers: u32 = 0,
    max_mesh_multiview_view_count: u32 = 0,
    mesh_output_per_vertex_granularity: u32 = 0,
    mesh_output_per_primitive_granularity: u32 = 0,
    max_preferred_task_work_group_invocations: u32 = 0,
    max_preferred_mesh_work_group_invocations: u32 = 0,
    prefers_local_invocation_vertex_output: Bool32 = 0,
    prefers_local_invocation_primitive_output: Bool32 = 0,
    prefers_compact_vertex_output: Bool32 = 0,
    prefers_compact_primitive_output: Bool32 = 0,
};
pub const DrawMeshTasksIndirectCommandEXT = extern struct {
    group_count_x: u32,
    group_count_y: u32,
    group_count_z: u32,
};
pub const WriteDescriptorSetAccelerationStructureKHR = extern struct {
    s_type: StructureType = .write_descriptor_set_acceleration_structure_khr,
    p_next: ?*const anyopaque = null,
    acceleration_structure_count: u32,
    p_acceleration_structures: ?[*]const AccelerationStructureKHR = null,
};
pub const PhysicalDeviceAccelerationStructureFeaturesKHR = extern struct {
    s_type: StructureType = .physical_device_acceleration_structure_features_khr,
    p_next: ?*anyopaque = null,
    acceleration_structure: Bool32 = FALSE,
    acceleration_structure_capture_replay: Bool32 = FALSE,
    acceleration_structure_indirect_build: Bool32 = FALSE,
    acceleration_structure_host_commands: Bool32 = FALSE,
    descriptor_binding_acceleration_structure_update_after_bind: Bool32 = FALSE,
};
pub const PhysicalDeviceRayQueryFeaturesKHR = extern struct {
    s_type: StructureType = .physical_device_ray_query_features_khr,
    p_next: ?*anyopaque = null,
    ray_query: Bool32 = FALSE,
};
pub const PhysicalDeviceAccelerationStructurePropertiesKHR = extern struct {
    s_type: StructureType = .physical_device_acceleration_structure_properties_khr,
    p_next: ?*anyopaque = null,
    max_geometry_count: u64 = 0,
    max_instance_count: u64 = 0,
    max_primitive_count: u64 = 0,
    max_per_stage_descriptor_acceleration_structures: u32 = 0,
    max_per_stage_descriptor_update_after_bind_acceleration_structures: u32 = 0,
    max_descriptor_set_acceleration_structures: u32 = 0,
    max_descriptor_set_update_after_bind_acceleration_structures: u32 = 0,
    min_acceleration_structure_scratch_offset_alignment: u32 = 0,
};
pub const ImageStencilUsageCreateInfo = extern struct {
    s_type: StructureType = .image_stencil_usage_create_info,
    p_next: ?*const anyopaque = null,
    stencil_usage: ImageUsageFlags,
};
pub const PhysicalDeviceScalarBlockLayoutFeatures = extern struct {
    s_type: StructureType = .physical_device_scalar_block_layout_features,
    p_next: ?*anyopaque = null,
    scalar_block_layout: Bool32 = FALSE,
};
pub const PhysicalDeviceUniformBufferStandardLayoutFeatures = extern struct {
    s_type: StructureType = .physical_device_uniform_buffer_standard_layout_features,
    p_next: ?*anyopaque = null,
    uniform_buffer_standard_layout: Bool32 = FALSE,
};
pub const PhysicalDeviceMemoryBudgetPropertiesEXT = extern struct {
    s_type: StructureType = .physical_device_memory_budget_properties_ext,
    p_next: ?*anyopaque = null,
    heap_budget: [max_memory_heaps]DeviceSize = std.mem.zeroes([max_memory_heaps]DeviceSize),
    heap_usage: [max_memory_heaps]DeviceSize = std.mem.zeroes([max_memory_heaps]DeviceSize),
};
pub const PhysicalDeviceMemoryPriorityFeaturesEXT = extern struct {
    s_type: StructureType = .physical_device_memory_priority_features_ext,
    p_next: ?*anyopaque = null,
    memory_priority: Bool32 = FALSE,
};
pub const MemoryPriorityAllocateInfoEXT = extern struct {
    s_type: StructureType = .memory_priority_allocate_info_ext,
    p_next: ?*const anyopaque = null,
    priority: f32,
};
pub const PhysicalDevicePageableDeviceLocalMemoryFeaturesEXT = extern struct {
    s_type: StructureType = .physical_device_pageable_device_local_memory_features_ext,
    p_next: ?*anyopaque = null,
    pageable_device_local_memory: Bool32 = FALSE,
};
pub const PhysicalDeviceBufferDeviceAddressFeatures = extern struct {
    s_type: StructureType = .physical_device_buffer_device_address_features,
    p_next: ?*anyopaque = null,
    buffer_device_address: Bool32 = FALSE,
    buffer_device_address_capture_replay: Bool32 = FALSE,
    buffer_device_address_multi_device: Bool32 = FALSE,
};
pub const BufferDeviceAddressInfo = extern struct {
    s_type: StructureType = .buffer_device_address_info,
    p_next: ?*const anyopaque = null,
    buffer: Buffer,
};
pub const BufferOpaqueCaptureAddressCreateInfo = extern struct {
    s_type: StructureType = .buffer_opaque_capture_address_create_info,
    p_next: ?*const anyopaque = null,
    opaque_capture_address: u64,
};
pub const PhysicalDeviceImagelessFramebufferFeatures = extern struct {
    s_type: StructureType = .physical_device_imageless_framebuffer_features,
    p_next: ?*anyopaque = null,
    imageless_framebuffer: Bool32 = FALSE,
};
pub const FramebufferAttachmentsCreateInfo = extern struct {
    s_type: StructureType = .framebuffer_attachments_create_info,
    p_next: ?*const anyopaque = null,
    attachment_image_info_count: u32 = 0,
    p_attachment_image_infos: ?[*]const FramebufferAttachmentImageInfo = null,
};
pub const FramebufferAttachmentImageInfo = extern struct {
    s_type: StructureType = .framebuffer_attachment_image_info,
    p_next: ?*const anyopaque = null,
    flags: ImageCreateFlags = .{},
    usage: ImageUsageFlags,
    width: u32,
    height: u32,
    layer_count: u32,
    view_format_count: u32 = 0,
    p_view_formats: ?[*]const Format = null,
};
pub const RenderPassAttachmentBeginInfo = extern struct {
    s_type: StructureType = .render_pass_attachment_begin_info,
    p_next: ?*const anyopaque = null,
    attachment_count: u32 = 0,
    p_attachments: ?[*]const ImageView = null,
};
pub const PhysicalDeviceTextureCompressionASTCHDRFeatures = extern struct {
    s_type: StructureType = .physical_device_texture_compression_astc_hdr_features,
    p_next: ?*anyopaque = null,
    texture_compression_astc_hdr: Bool32 = FALSE,
};
pub const PipelineCreationFeedback = extern struct {
    flags: PipelineCreationFeedbackFlags = .{},
    duration: u64 = 0,
};
pub const PipelineCreationFeedbackCreateInfo = extern struct {
    s_type: StructureType = .pipeline_creation_feedback_create_info,
    p_next: ?*const anyopaque = null,
    p_pipeline_creation_feedback: ?*PipelineCreationFeedback = null,
    pipeline_stage_creation_feedback_count: u32 = 0,
    p_pipeline_stage_creation_feedbacks: ?[*]PipelineCreationFeedback = null,
};
pub const PhysicalDeviceIndexTypeUint8Features = extern struct {
    s_type: StructureType = .physical_device_index_type_uint8_features,
    p_next: ?*anyopaque = null,
    index_type_uint8: Bool32 = FALSE,
};
pub const PhysicalDeviceSeparateDepthStencilLayoutsFeatures = extern struct {
    s_type: StructureType = .physical_device_separate_depth_stencil_layouts_features,
    p_next: ?*anyopaque = null,
    separate_depth_stencil_layouts: Bool32 = FALSE,
};
pub const AttachmentReferenceStencilLayout = extern struct {
    s_type: StructureType = .attachment_reference_stencil_layout,
    p_next: ?*anyopaque = null,
    stencil_layout: ImageLayout,
};
pub const AttachmentDescriptionStencilLayout = extern struct {
    s_type: StructureType = .attachment_description_stencil_layout,
    p_next: ?*anyopaque = null,
    stencil_initial_layout: ImageLayout,
    stencil_final_layout: ImageLayout,
};
pub const PhysicalDeviceShaderDemoteToHelperInvocationFeatures = extern struct {
    s_type: StructureType = .physical_device_shader_demote_to_helper_invocation_features,
    p_next: ?*anyopaque = null,
    shader_demote_to_helper_invocation: Bool32 = FALSE,
};
pub const PhysicalDeviceTexelBufferAlignmentProperties = extern struct {
    s_type: StructureType = .physical_device_texel_buffer_alignment_properties,
    p_next: ?*anyopaque = null,
    storage_texel_buffer_offset_alignment_bytes: DeviceSize = 0,
    storage_texel_buffer_offset_single_texel_alignment: Bool32 = 0,
    uniform_texel_buffer_offset_alignment_bytes: DeviceSize = 0,
    uniform_texel_buffer_offset_single_texel_alignment: Bool32 = 0,
};
pub const PhysicalDeviceSubgroupSizeControlFeatures = extern struct {
    s_type: StructureType = .physical_device_subgroup_size_control_features,
    p_next: ?*anyopaque = null,
    subgroup_size_control: Bool32 = FALSE,
    compute_full_subgroups: Bool32 = FALSE,
};
pub const PhysicalDeviceSubgroupSizeControlProperties = extern struct {
    s_type: StructureType = .physical_device_subgroup_size_control_properties,
    p_next: ?*anyopaque = null,
    min_subgroup_size: u32 = 0,
    max_subgroup_size: u32 = 0,
    max_compute_workgroup_subgroups: u32 = 0,
    required_subgroup_size_stages: ShaderStageFlags = .{},
};
pub const PipelineShaderStageRequiredSubgroupSizeCreateInfo = extern struct {
    s_type: StructureType = .pipeline_shader_stage_required_subgroup_size_create_info,
    p_next: ?*const anyopaque = null,
    required_subgroup_size: u32,
};
pub const MemoryOpaqueCaptureAddressAllocateInfo = extern struct {
    s_type: StructureType = .memory_opaque_capture_address_allocate_info,
    p_next: ?*const anyopaque = null,
    opaque_capture_address: u64,
};
pub const DeviceMemoryOpaqueCaptureAddressInfo = extern struct {
    s_type: StructureType = .device_memory_opaque_capture_address_info,
    p_next: ?*const anyopaque = null,
    memory: DeviceMemory,
};
pub const PhysicalDeviceLineRasterizationFeatures = extern struct {
    s_type: StructureType = .physical_device_line_rasterization_features,
    p_next: ?*anyopaque = null,
    rectangular_lines: Bool32 = FALSE,
    bresenham_lines: Bool32 = FALSE,
    smooth_lines: Bool32 = FALSE,
    stippled_rectangular_lines: Bool32 = FALSE,
    stippled_bresenham_lines: Bool32 = FALSE,
    stippled_smooth_lines: Bool32 = FALSE,
};
pub const PhysicalDeviceLineRasterizationProperties = extern struct {
    s_type: StructureType = .physical_device_line_rasterization_properties,
    p_next: ?*anyopaque = null,
    line_sub_pixel_precision_bits: u32 = 0,
};
pub const PipelineRasterizationLineStateCreateInfo = extern struct {
    s_type: StructureType = .pipeline_rasterization_line_state_create_info,
    p_next: ?*const anyopaque = null,
    line_rasterization_mode: LineRasterizationMode,
    stippled_line_enable: Bool32 = FALSE,
    line_stipple_factor: u32,
    line_stipple_pattern: u16,
};
pub const PhysicalDevicePipelineCreationCacheControlFeatures = extern struct {
    s_type: StructureType = .physical_device_pipeline_creation_cache_control_features,
    p_next: ?*anyopaque = null,
    pipeline_creation_cache_control: Bool32 = FALSE,
};
pub const PhysicalDeviceVulkan11Features = extern struct {
    s_type: StructureType = .physical_device_vulkan_1_1_features,
    p_next: ?*anyopaque = null,
    storage_buffer16_bit_access: Bool32 = FALSE,
    uniform_and_storage_buffer16_bit_access: Bool32 = FALSE,
    storage_push_constant16: Bool32 = FALSE,
    storage_input_output16: Bool32 = FALSE,
    multiview: Bool32 = FALSE,
    multiview_geometry_shader: Bool32 = FALSE,
    multiview_tessellation_shader: Bool32 = FALSE,
    variable_pointers_storage_buffer: Bool32 = FALSE,
    variable_pointers: Bool32 = FALSE,
    protected_memory: Bool32 = FALSE,
    sampler_ycbcr_conversion: Bool32 = FALSE,
    shader_draw_parameters: Bool32 = FALSE,
};
pub const PhysicalDeviceVulkan11Properties = extern struct {
    s_type: StructureType = .physical_device_vulkan_1_1_properties,
    p_next: ?*anyopaque = null,
    device_uuid: [uuid_size]u8 = std.mem.zeroes([uuid_size]u8),
    driver_uuid: [uuid_size]u8 = std.mem.zeroes([uuid_size]u8),
    device_luid: [luid_size]u8 = std.mem.zeroes([luid_size]u8),
    device_node_mask: u32 = 0,
    device_luid_valid: Bool32 = 0,
    subgroup_size: u32 = 0,
    subgroup_supported_stages: ShaderStageFlags = .{},
    subgroup_supported_operations: SubgroupFeatureFlags = .{},
    subgroup_quad_operations_in_all_stages: Bool32 = 0,
    point_clipping_behavior: PointClippingBehavior = std.mem.zeroes(PointClippingBehavior),
    max_multiview_view_count: u32 = 0,
    max_multiview_instance_index: u32 = 0,
    protected_no_fault: Bool32 = 0,
    max_per_set_descriptors: u32 = 0,
    max_memory_allocation_size: DeviceSize = 0,
};
pub const PhysicalDeviceVulkan12Features = extern struct {
    s_type: StructureType = .physical_device_vulkan_1_2_features,
    p_next: ?*anyopaque = null,
    sampler_mirror_clamp_to_edge: Bool32 = FALSE,
    draw_indirect_count: Bool32 = FALSE,
    storage_buffer8_bit_access: Bool32 = FALSE,
    uniform_and_storage_buffer8_bit_access: Bool32 = FALSE,
    storage_push_constant8: Bool32 = FALSE,
    shader_buffer_int64_atomics: Bool32 = FALSE,
    shader_shared_int64_atomics: Bool32 = FALSE,
    shader_float16: Bool32 = FALSE,
    shader_int8: Bool32 = FALSE,
    descriptor_indexing: Bool32 = FALSE,
    shader_input_attachment_array_dynamic_indexing: Bool32 = FALSE,
    shader_uniform_texel_buffer_array_dynamic_indexing: Bool32 = FALSE,
    shader_storage_texel_buffer_array_dynamic_indexing: Bool32 = FALSE,
    shader_uniform_buffer_array_non_uniform_indexing: Bool32 = FALSE,
    shader_sampled_image_array_non_uniform_indexing: Bool32 = FALSE,
    shader_storage_buffer_array_non_uniform_indexing: Bool32 = FALSE,
    shader_storage_image_array_non_uniform_indexing: Bool32 = FALSE,
    shader_input_attachment_array_non_uniform_indexing: Bool32 = FALSE,
    shader_uniform_texel_buffer_array_non_uniform_indexing: Bool32 = FALSE,
    shader_storage_texel_buffer_array_non_uniform_indexing: Bool32 = FALSE,
    descriptor_binding_uniform_buffer_update_after_bind: Bool32 = FALSE,
    descriptor_binding_sampled_image_update_after_bind: Bool32 = FALSE,
    descriptor_binding_storage_image_update_after_bind: Bool32 = FALSE,
    descriptor_binding_storage_buffer_update_after_bind: Bool32 = FALSE,
    descriptor_binding_uniform_texel_buffer_update_after_bind: Bool32 = FALSE,
    descriptor_binding_storage_texel_buffer_update_after_bind: Bool32 = FALSE,
    descriptor_binding_update_unused_while_pending: Bool32 = FALSE,
    descriptor_binding_partially_bound: Bool32 = FALSE,
    descriptor_binding_variable_descriptor_count: Bool32 = FALSE,
    runtime_descriptor_array: Bool32 = FALSE,
    sampler_filter_minmax: Bool32 = FALSE,
    scalar_block_layout: Bool32 = FALSE,
    imageless_framebuffer: Bool32 = FALSE,
    uniform_buffer_standard_layout: Bool32 = FALSE,
    shader_subgroup_extended_types: Bool32 = FALSE,
    separate_depth_stencil_layouts: Bool32 = FALSE,
    host_query_reset: Bool32 = FALSE,
    timeline_semaphore: Bool32 = FALSE,
    buffer_device_address: Bool32 = FALSE,
    buffer_device_address_capture_replay: Bool32 = FALSE,
    buffer_device_address_multi_device: Bool32 = FALSE,
    vulkan_memory_model: Bool32 = FALSE,
    vulkan_memory_model_device_scope: Bool32 = FALSE,
    vulkan_memory_model_availability_visibility_chains: Bool32 = FALSE,
    shader_output_viewport_index: Bool32 = FALSE,
    shader_output_layer: Bool32 = FALSE,
    subgroup_broadcast_dynamic_id: Bool32 = FALSE,
};
pub const PhysicalDeviceVulkan12Properties = extern struct {
    s_type: StructureType = .physical_device_vulkan_1_2_properties,
    p_next: ?*anyopaque = null,
    driver_id: DriverId = std.mem.zeroes(DriverId),
    driver_name: [max_driver_name_size]u8 = std.mem.zeroes([max_driver_name_size]u8),
    driver_info: [max_driver_info_size]u8 = std.mem.zeroes([max_driver_info_size]u8),
    conformance_version: ConformanceVersion = std.mem.zeroes(ConformanceVersion),
    denorm_behavior_independence: ShaderFloatControlsIndependence = std.mem.zeroes(ShaderFloatControlsIndependence),
    rounding_mode_independence: ShaderFloatControlsIndependence = std.mem.zeroes(ShaderFloatControlsIndependence),
    shader_signed_zero_inf_nan_preserve_float16: Bool32 = 0,
    shader_signed_zero_inf_nan_preserve_float32: Bool32 = 0,
    shader_signed_zero_inf_nan_preserve_float64: Bool32 = 0,
    shader_denorm_preserve_float16: Bool32 = 0,
    shader_denorm_preserve_float32: Bool32 = 0,
    shader_denorm_preserve_float64: Bool32 = 0,
    shader_denorm_flush_to_zero_float16: Bool32 = 0,
    shader_denorm_flush_to_zero_float32: Bool32 = 0,
    shader_denorm_flush_to_zero_float64: Bool32 = 0,
    shader_rounding_mode_rte_float16: Bool32 = 0,
    shader_rounding_mode_rte_float32: Bool32 = 0,
    shader_rounding_mode_rte_float64: Bool32 = 0,
    shader_rounding_mode_rtz_float16: Bool32 = 0,
    shader_rounding_mode_rtz_float32: Bool32 = 0,
    shader_rounding_mode_rtz_float64: Bool32 = 0,
    max_update_after_bind_descriptors_in_all_pools: u32 = 0,
    shader_uniform_buffer_array_non_uniform_indexing_native: Bool32 = 0,
    shader_sampled_image_array_non_uniform_indexing_native: Bool32 = 0,
    shader_storage_buffer_array_non_uniform_indexing_native: Bool32 = 0,
    shader_storage_image_array_non_uniform_indexing_native: Bool32 = 0,
    shader_input_attachment_array_non_uniform_indexing_native: Bool32 = 0,
    robust_buffer_access_update_after_bind: Bool32 = 0,
    quad_divergent_implicit_lod: Bool32 = 0,
    max_per_stage_descriptor_update_after_bind_samplers: u32 = 0,
    max_per_stage_descriptor_update_after_bind_uniform_buffers: u32 = 0,
    max_per_stage_descriptor_update_after_bind_storage_buffers: u32 = 0,
    max_per_stage_descriptor_update_after_bind_sampled_images: u32 = 0,
    max_per_stage_descriptor_update_after_bind_storage_images: u32 = 0,
    max_per_stage_descriptor_update_after_bind_input_attachments: u32 = 0,
    max_per_stage_update_after_bind_resources: u32 = 0,
    max_descriptor_set_update_after_bind_samplers: u32 = 0,
    max_descriptor_set_update_after_bind_uniform_buffers: u32 = 0,
    max_descriptor_set_update_after_bind_uniform_buffers_dynamic: u32 = 0,
    max_descriptor_set_update_after_bind_storage_buffers: u32 = 0,
    max_descriptor_set_update_after_bind_storage_buffers_dynamic: u32 = 0,
    max_descriptor_set_update_after_bind_sampled_images: u32 = 0,
    max_descriptor_set_update_after_bind_storage_images: u32 = 0,
    max_descriptor_set_update_after_bind_input_attachments: u32 = 0,
    supported_depth_resolve_modes: ResolveModeFlags = .{},
    supported_stencil_resolve_modes: ResolveModeFlags = .{},
    independent_resolve_none: Bool32 = 0,
    independent_resolve: Bool32 = 0,
    filter_minmax_single_component_formats: Bool32 = 0,
    filter_minmax_image_component_mapping: Bool32 = 0,
    max_timeline_semaphore_value_difference: u64 = 0,
    framebuffer_integer_color_sample_counts: SampleCountFlags = .{},
};
pub const PhysicalDeviceVulkan13Features = extern struct {
    s_type: StructureType = .physical_device_vulkan_1_3_features,
    p_next: ?*anyopaque = null,
    robust_image_access: Bool32 = FALSE,
    inline_uniform_block: Bool32 = FALSE,
    descriptor_binding_inline_uniform_block_update_after_bind: Bool32 = FALSE,
    pipeline_creation_cache_control: Bool32 = FALSE,
    private_data: Bool32 = FALSE,
    shader_demote_to_helper_invocation: Bool32 = FALSE,
    shader_terminate_invocation: Bool32 = FALSE,
    subgroup_size_control: Bool32 = FALSE,
    compute_full_subgroups: Bool32 = FALSE,
    synchronization2: Bool32 = FALSE,
    texture_compression_astc_hdr: Bool32 = FALSE,
    shader_zero_initialize_workgroup_memory: Bool32 = FALSE,
    dynamic_rendering: Bool32 = FALSE,
    shader_integer_dot_product: Bool32 = FALSE,
    maintenance4: Bool32 = FALSE,
};
pub const PhysicalDeviceVulkan13Properties = extern struct {
    s_type: StructureType = .physical_device_vulkan_1_3_properties,
    p_next: ?*anyopaque = null,
    min_subgroup_size: u32 = 0,
    max_subgroup_size: u32 = 0,
    max_compute_workgroup_subgroups: u32 = 0,
    required_subgroup_size_stages: ShaderStageFlags = .{},
    max_inline_uniform_block_size: u32 = 0,
    max_per_stage_descriptor_inline_uniform_blocks: u32 = 0,
    max_per_stage_descriptor_update_after_bind_inline_uniform_blocks: u32 = 0,
    max_descriptor_set_inline_uniform_blocks: u32 = 0,
    max_descriptor_set_update_after_bind_inline_uniform_blocks: u32 = 0,
    max_inline_uniform_total_size: u32 = 0,
    integer_dot_product8_bit_unsigned_accelerated: Bool32 = 0,
    integer_dot_product8_bit_signed_accelerated: Bool32 = 0,
    integer_dot_product8_bit_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product4x8_bit_packed_unsigned_accelerated: Bool32 = 0,
    integer_dot_product4x8_bit_packed_signed_accelerated: Bool32 = 0,
    integer_dot_product4x8_bit_packed_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product16_bit_unsigned_accelerated: Bool32 = 0,
    integer_dot_product16_bit_signed_accelerated: Bool32 = 0,
    integer_dot_product16_bit_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product32_bit_unsigned_accelerated: Bool32 = 0,
    integer_dot_product32_bit_signed_accelerated: Bool32 = 0,
    integer_dot_product32_bit_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product64_bit_unsigned_accelerated: Bool32 = 0,
    integer_dot_product64_bit_signed_accelerated: Bool32 = 0,
    integer_dot_product64_bit_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating8_bit_unsigned_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating8_bit_signed_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating8_bit_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating4x8_bit_packed_unsigned_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating4x8_bit_packed_signed_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating4x8_bit_packed_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating16_bit_unsigned_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating16_bit_signed_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating16_bit_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating32_bit_unsigned_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating32_bit_signed_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating32_bit_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating64_bit_unsigned_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating64_bit_signed_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating64_bit_mixed_signedness_accelerated: Bool32 = 0,
    storage_texel_buffer_offset_alignment_bytes: DeviceSize = 0,
    storage_texel_buffer_offset_single_texel_alignment: Bool32 = 0,
    uniform_texel_buffer_offset_alignment_bytes: DeviceSize = 0,
    uniform_texel_buffer_offset_single_texel_alignment: Bool32 = 0,
    max_buffer_size: DeviceSize = 0,
};
pub const PhysicalDeviceVulkan14Features = extern struct {
    s_type: StructureType = .physical_device_vulkan_1_4_features,
    p_next: ?*anyopaque = null,
    global_priority_query: Bool32 = FALSE,
    shader_subgroup_rotate: Bool32 = FALSE,
    shader_subgroup_rotate_clustered: Bool32 = FALSE,
    shader_float_controls2: Bool32 = FALSE,
    shader_expect_assume: Bool32 = FALSE,
    rectangular_lines: Bool32 = FALSE,
    bresenham_lines: Bool32 = FALSE,
    smooth_lines: Bool32 = FALSE,
    stippled_rectangular_lines: Bool32 = FALSE,
    stippled_bresenham_lines: Bool32 = FALSE,
    stippled_smooth_lines: Bool32 = FALSE,
    vertex_attribute_instance_rate_divisor: Bool32 = FALSE,
    vertex_attribute_instance_rate_zero_divisor: Bool32 = FALSE,
    index_type_uint8: Bool32 = FALSE,
    dynamic_rendering_local_read: Bool32 = FALSE,
    maintenance5: Bool32 = FALSE,
    maintenance6: Bool32 = FALSE,
    pipeline_protected_access: Bool32 = FALSE,
    pipeline_robustness: Bool32 = FALSE,
    host_image_copy: Bool32 = FALSE,
    push_descriptor: Bool32 = FALSE,
};
pub const PhysicalDeviceVulkan14Properties = extern struct {
    s_type: StructureType = .physical_device_vulkan_1_4_properties,
    p_next: ?*anyopaque = null,
    line_sub_pixel_precision_bits: u32 = 0,
    max_vertex_attrib_divisor: u32 = 0,
    supports_non_zero_first_instance: Bool32 = 0,
    max_push_descriptors: u32 = 0,
    dynamic_rendering_local_read_depth_stencil_attachments: Bool32 = 0,
    dynamic_rendering_local_read_multisampled_attachments: Bool32 = 0,
    early_fragment_multisample_coverage_after_sample_counting: Bool32 = 0,
    early_fragment_sample_mask_test_before_sample_counting: Bool32 = 0,
    depth_stencil_swizzle_one_support: Bool32 = 0,
    polygon_mode_point_size: Bool32 = 0,
    non_strict_single_pixel_wide_lines_use_parallelogram: Bool32 = 0,
    non_strict_wide_lines_use_parallelogram: Bool32 = 0,
    block_texel_view_compatible_multiple_layers: Bool32 = 0,
    max_combined_image_sampler_descriptor_count: u32 = 0,
    fragment_shading_rate_clamp_combiner_inputs: Bool32 = 0,
    default_robustness_storage_buffers: PipelineRobustnessBufferBehavior = std.mem.zeroes(PipelineRobustnessBufferBehavior),
    default_robustness_uniform_buffers: PipelineRobustnessBufferBehavior = std.mem.zeroes(PipelineRobustnessBufferBehavior),
    default_robustness_vertex_inputs: PipelineRobustnessBufferBehavior = std.mem.zeroes(PipelineRobustnessBufferBehavior),
    default_robustness_images: PipelineRobustnessImageBehavior = std.mem.zeroes(PipelineRobustnessImageBehavior),
    copy_src_layout_count: u32 = 0,
    p_copy_src_layouts: ?[*]ImageLayout = null,
    copy_dst_layout_count: u32 = 0,
    p_copy_dst_layouts: ?[*]ImageLayout = null,
    optimal_tiling_layout_uuid: [uuid_size]u8 = std.mem.zeroes([uuid_size]u8),
    identical_memory_type_requirements: Bool32 = 0,
};
pub const PhysicalDeviceToolProperties = extern struct {
    s_type: StructureType = .physical_device_tool_properties,
    p_next: ?*anyopaque = null,
    name: [max_extension_name_size]u8 = std.mem.zeroes([max_extension_name_size]u8),
    version: [max_extension_name_size]u8 = std.mem.zeroes([max_extension_name_size]u8),
    purposes: ToolPurposeFlags = .{},
    description: [max_description_size]u8 = std.mem.zeroes([max_description_size]u8),
    layer: [max_extension_name_size]u8 = std.mem.zeroes([max_extension_name_size]u8),
};
pub const DeviceOrHostAddressKHR = extern union {
    device_address: DeviceAddress,
    host_address: ?*anyopaque,
};
pub const DeviceOrHostAddressConstKHR = extern union {
    device_address: DeviceAddress,
    host_address: ?*const anyopaque,
};
pub const AccelerationStructureGeometryTrianglesDataKHR = extern struct {
    s_type: StructureType = .acceleration_structure_geometry_triangles_data_khr,
    p_next: ?*const anyopaque = null,
    vertex_format: Format,
    vertex_data: DeviceOrHostAddressConstKHR,
    vertex_stride: DeviceSize,
    max_vertex: u32,
    index_type: IndexType,
    index_data: DeviceOrHostAddressConstKHR,
    transform_data: DeviceOrHostAddressConstKHR,
};
pub const AccelerationStructureGeometryAabbsDataKHR = extern struct {
    s_type: StructureType = .acceleration_structure_geometry_aabbs_data_khr,
    p_next: ?*const anyopaque = null,
    data: DeviceOrHostAddressConstKHR,
    stride: DeviceSize,
};
pub const AccelerationStructureGeometryInstancesDataKHR = extern struct {
    s_type: StructureType = .acceleration_structure_geometry_instances_data_khr,
    p_next: ?*const anyopaque = null,
    array_of_pointers: Bool32 = FALSE,
    data: DeviceOrHostAddressConstKHR,
};
pub const AccelerationStructureGeometryDataKHR = extern union {
    triangles: AccelerationStructureGeometryTrianglesDataKHR,
    aabbs: AccelerationStructureGeometryAabbsDataKHR,
    instances: AccelerationStructureGeometryInstancesDataKHR,
};
pub const AccelerationStructureGeometryKHR = extern struct {
    s_type: StructureType = .acceleration_structure_geometry_khr,
    p_next: ?*const anyopaque = null,
    geometry_type: GeometryTypeKHR,
    geometry: AccelerationStructureGeometryDataKHR,
    flags: GeometryFlagsKHR = .{},
};
pub const AccelerationStructureBuildGeometryInfoKHR = extern struct {
    s_type: StructureType = .acceleration_structure_build_geometry_info_khr,
    p_next: ?*const anyopaque = null,
    type: AccelerationStructureTypeKHR,
    flags: BuildAccelerationStructureFlagsKHR = .{},
    mode: BuildAccelerationStructureModeKHR,
    src_acceleration_structure: AccelerationStructureKHR = .null_handle,
    dst_acceleration_structure: AccelerationStructureKHR = .null_handle,
    geometry_count: u32 = 0,
    p_geometries: ?[*]const AccelerationStructureGeometryKHR = null,
    pp_geometries: ?[*]const [*]const AccelerationStructureGeometryKHR = null,
    scratch_data: DeviceOrHostAddressKHR,
};
pub const AccelerationStructureBuildRangeInfoKHR = extern struct {
    primitive_count: u32,
    primitive_offset: u32,
    first_vertex: u32,
    transform_offset: u32,
};
pub const AccelerationStructureCreateInfoKHR = extern struct {
    s_type: StructureType = .acceleration_structure_create_info_khr,
    p_next: ?*const anyopaque = null,
    create_flags: AccelerationStructureCreateFlagsKHR = .{},
    buffer: Buffer,
    offset: DeviceSize,
    size: DeviceSize,
    type: AccelerationStructureTypeKHR,
    device_address: DeviceAddress = 0,
};
pub const AabbPositionsKHR = extern struct {
    min_x: f32,
    min_y: f32,
    min_z: f32,
    max_x: f32,
    max_y: f32,
    max_z: f32,
};
pub const TransformMatrixKHR = extern struct {
    matrix: [3][4]f32,
};
pub const AccelerationStructureInstanceKHR = extern struct {
    transform: TransformMatrixKHR,
    instance_custom_index_and_mask: packed struct(u32) {
        instance_custom_index: u24,
        mask: u8,
    },
    instance_shader_binding_table_record_offset_and_flags: packed struct(u32) {
        instance_shader_binding_table_record_offset: u24,
        flags: u8,
    },
    acceleration_structure_reference: u64,
};
pub const AccelerationStructureDeviceAddressInfoKHR = extern struct {
    s_type: StructureType = .acceleration_structure_device_address_info_khr,
    p_next: ?*const anyopaque = null,
    acceleration_structure: AccelerationStructureKHR,
};
pub const AccelerationStructureVersionInfoKHR = extern struct {
    s_type: StructureType = .acceleration_structure_version_info_khr,
    p_next: ?*const anyopaque = null,
    p_version_data: ?[*]const u8 = null,
};
pub const CopyAccelerationStructureInfoKHR = extern struct {
    s_type: StructureType = .copy_acceleration_structure_info_khr,
    p_next: ?*const anyopaque = null,
    src: AccelerationStructureKHR,
    dst: AccelerationStructureKHR,
    mode: CopyAccelerationStructureModeKHR,
};
pub const CopyAccelerationStructureToMemoryInfoKHR = extern struct {
    s_type: StructureType = .copy_acceleration_structure_to_memory_info_khr,
    p_next: ?*const anyopaque = null,
    src: AccelerationStructureKHR,
    dst: DeviceOrHostAddressKHR,
    mode: CopyAccelerationStructureModeKHR,
};
pub const CopyMemoryToAccelerationStructureInfoKHR = extern struct {
    s_type: StructureType = .copy_memory_to_acceleration_structure_info_khr,
    p_next: ?*const anyopaque = null,
    src: DeviceOrHostAddressConstKHR,
    dst: AccelerationStructureKHR,
    mode: CopyAccelerationStructureModeKHR,
};
pub const PhysicalDeviceZeroInitializeWorkgroupMemoryFeatures = extern struct {
    s_type: StructureType = .physical_device_zero_initialize_workgroup_memory_features,
    p_next: ?*anyopaque = null,
    shader_zero_initialize_workgroup_memory: Bool32 = FALSE,
};
pub const PhysicalDeviceImageRobustnessFeatures = extern struct {
    s_type: StructureType = .physical_device_image_robustness_features,
    p_next: ?*anyopaque = null,
    robust_image_access: Bool32 = FALSE,
};
pub const BufferCopy2 = extern struct {
    s_type: StructureType = .buffer_copy_2,
    p_next: ?*const anyopaque = null,
    src_offset: DeviceSize,
    dst_offset: DeviceSize,
    size: DeviceSize,
};
pub const ImageCopy2 = extern struct {
    s_type: StructureType = .image_copy_2,
    p_next: ?*const anyopaque = null,
    src_subresource: ImageSubresourceLayers,
    src_offset: Offset3D,
    dst_subresource: ImageSubresourceLayers,
    dst_offset: Offset3D,
    extent: Extent3D,
};
pub const ImageBlit2 = extern struct {
    s_type: StructureType = .image_blit_2,
    p_next: ?*const anyopaque = null,
    src_subresource: ImageSubresourceLayers,
    src_offsets: [2]Offset3D,
    dst_subresource: ImageSubresourceLayers,
    dst_offsets: [2]Offset3D,
};
pub const BufferImageCopy2 = extern struct {
    s_type: StructureType = .buffer_image_copy_2,
    p_next: ?*const anyopaque = null,
    buffer_offset: DeviceSize,
    buffer_row_length: u32,
    buffer_image_height: u32,
    image_subresource: ImageSubresourceLayers,
    image_offset: Offset3D,
    image_extent: Extent3D,
};
pub const ImageResolve2 = extern struct {
    s_type: StructureType = .image_resolve_2,
    p_next: ?*const anyopaque = null,
    src_subresource: ImageSubresourceLayers,
    src_offset: Offset3D,
    dst_subresource: ImageSubresourceLayers,
    dst_offset: Offset3D,
    extent: Extent3D,
};
pub const CopyBufferInfo2 = extern struct {
    s_type: StructureType = .copy_buffer_info_2,
    p_next: ?*const anyopaque = null,
    src_buffer: Buffer,
    dst_buffer: Buffer,
    region_count: u32,
    p_regions: ?[*]const BufferCopy2 = null,
};
pub const CopyImageInfo2 = extern struct {
    s_type: StructureType = .copy_image_info_2,
    p_next: ?*const anyopaque = null,
    src_image: Image,
    src_image_layout: ImageLayout,
    dst_image: Image,
    dst_image_layout: ImageLayout,
    region_count: u32,
    p_regions: ?[*]const ImageCopy2 = null,
};
pub const BlitImageInfo2 = extern struct {
    s_type: StructureType = .blit_image_info_2,
    p_next: ?*const anyopaque = null,
    src_image: Image,
    src_image_layout: ImageLayout,
    dst_image: Image,
    dst_image_layout: ImageLayout,
    region_count: u32,
    p_regions: ?[*]const ImageBlit2 = null,
    filter: Filter,
};
pub const CopyBufferToImageInfo2 = extern struct {
    s_type: StructureType = .copy_buffer_to_image_info_2,
    p_next: ?*const anyopaque = null,
    src_buffer: Buffer,
    dst_image: Image,
    dst_image_layout: ImageLayout,
    region_count: u32,
    p_regions: ?[*]const BufferImageCopy2 = null,
};
pub const CopyImageToBufferInfo2 = extern struct {
    s_type: StructureType = .copy_image_to_buffer_info_2,
    p_next: ?*const anyopaque = null,
    src_image: Image,
    src_image_layout: ImageLayout,
    dst_buffer: Buffer,
    region_count: u32,
    p_regions: ?[*]const BufferImageCopy2 = null,
};
pub const ResolveImageInfo2 = extern struct {
    s_type: StructureType = .resolve_image_info_2,
    p_next: ?*const anyopaque = null,
    src_image: Image,
    src_image_layout: ImageLayout,
    dst_image: Image,
    dst_image_layout: ImageLayout,
    region_count: u32,
    p_regions: ?[*]const ImageResolve2 = null,
};
pub const PhysicalDeviceShaderTerminateInvocationFeatures = extern struct {
    s_type: StructureType = .physical_device_shader_terminate_invocation_features,
    p_next: ?*anyopaque = null,
    shader_terminate_invocation: Bool32 = FALSE,
};
pub const AccelerationStructureBuildSizesInfoKHR = extern struct {
    s_type: StructureType = .acceleration_structure_build_sizes_info_khr,
    p_next: ?*anyopaque = null,
    acceleration_structure_size: DeviceSize = 0,
    update_scratch_size: DeviceSize = 0,
    build_scratch_size: DeviceSize = 0,
};
pub const MemoryBarrier2 = extern struct {
    s_type: StructureType = .memory_barrier_2,
    p_next: ?*const anyopaque = null,
    src_stage_mask: PipelineStageFlags2 = .{},
    src_access_mask: AccessFlags2 = .{},
    dst_stage_mask: PipelineStageFlags2 = .{},
    dst_access_mask: AccessFlags2 = .{},
};
pub const ImageMemoryBarrier2 = extern struct {
    s_type: StructureType = .image_memory_barrier_2,
    p_next: ?*const anyopaque = null,
    src_stage_mask: PipelineStageFlags2 = .{},
    src_access_mask: AccessFlags2 = .{},
    dst_stage_mask: PipelineStageFlags2 = .{},
    dst_access_mask: AccessFlags2 = .{},
    old_layout: ImageLayout,
    new_layout: ImageLayout,
    src_queue_family_index: u32,
    dst_queue_family_index: u32,
    image: Image,
    subresource_range: ImageSubresourceRange,
};
pub const BufferMemoryBarrier2 = extern struct {
    s_type: StructureType = .buffer_memory_barrier_2,
    p_next: ?*const anyopaque = null,
    src_stage_mask: PipelineStageFlags2 = .{},
    src_access_mask: AccessFlags2 = .{},
    dst_stage_mask: PipelineStageFlags2 = .{},
    dst_access_mask: AccessFlags2 = .{},
    src_queue_family_index: u32,
    dst_queue_family_index: u32,
    buffer: Buffer,
    offset: DeviceSize,
    size: DeviceSize,
};
pub const DependencyInfo = extern struct {
    s_type: StructureType = .dependency_info,
    p_next: ?*const anyopaque = null,
    dependency_flags: DependencyFlags = .{},
    memory_barrier_count: u32 = 0,
    p_memory_barriers: ?[*]const MemoryBarrier2 = null,
    buffer_memory_barrier_count: u32 = 0,
    p_buffer_memory_barriers: ?[*]const BufferMemoryBarrier2 = null,
    image_memory_barrier_count: u32 = 0,
    p_image_memory_barriers: ?[*]const ImageMemoryBarrier2 = null,
};
pub const SemaphoreSubmitInfo = extern struct {
    s_type: StructureType = .semaphore_submit_info,
    p_next: ?*const anyopaque = null,
    semaphore: Semaphore,
    value: u64,
    stage_mask: PipelineStageFlags2 = .{},
    device_index: u32,
};
pub const CommandBufferSubmitInfo = extern struct {
    s_type: StructureType = .command_buffer_submit_info,
    p_next: ?*const anyopaque = null,
    command_buffer: CommandBuffer,
    device_mask: u32,
};
pub const SubmitInfo2 = extern struct {
    s_type: StructureType = .submit_info_2,
    p_next: ?*const anyopaque = null,
    flags: SubmitFlags = .{},
    wait_semaphore_info_count: u32 = 0,
    p_wait_semaphore_infos: ?[*]const SemaphoreSubmitInfo = null,
    command_buffer_info_count: u32 = 0,
    p_command_buffer_infos: ?[*]const CommandBufferSubmitInfo = null,
    signal_semaphore_info_count: u32 = 0,
    p_signal_semaphore_infos: ?[*]const SemaphoreSubmitInfo = null,
};
pub const PhysicalDeviceSynchronization2Features = extern struct {
    s_type: StructureType = .physical_device_synchronization_2_features,
    p_next: ?*anyopaque = null,
    synchronization2: Bool32 = FALSE,
};
pub const PhysicalDeviceHostImageCopyFeatures = extern struct {
    s_type: StructureType = .physical_device_host_image_copy_features,
    p_next: ?*anyopaque = null,
    host_image_copy: Bool32 = FALSE,
};
pub const PhysicalDeviceHostImageCopyProperties = extern struct {
    s_type: StructureType = .physical_device_host_image_copy_properties,
    p_next: ?*anyopaque = null,
    copy_src_layout_count: u32 = 0,
    p_copy_src_layouts: ?[*]ImageLayout = null,
    copy_dst_layout_count: u32 = 0,
    p_copy_dst_layouts: ?[*]ImageLayout = null,
    optimal_tiling_layout_uuid: [uuid_size]u8,
    identical_memory_type_requirements: Bool32 = FALSE,
};
pub const MemoryToImageCopy = extern struct {
    s_type: StructureType = .memory_to_image_copy,
    p_next: ?*const anyopaque = null,
    p_host_pointer: ?*const anyopaque = null,
    memory_row_length: u32,
    memory_image_height: u32,
    image_subresource: ImageSubresourceLayers,
    image_offset: Offset3D,
    image_extent: Extent3D,
};
pub const ImageToMemoryCopy = extern struct {
    s_type: StructureType = .image_to_memory_copy,
    p_next: ?*const anyopaque = null,
    p_host_pointer: ?*anyopaque = null,
    memory_row_length: u32,
    memory_image_height: u32,
    image_subresource: ImageSubresourceLayers,
    image_offset: Offset3D,
    image_extent: Extent3D,
};
pub const CopyMemoryToImageInfo = extern struct {
    s_type: StructureType = .copy_memory_to_image_info,
    p_next: ?*const anyopaque = null,
    flags: HostImageCopyFlags = .{},
    dst_image: Image,
    dst_image_layout: ImageLayout,
    region_count: u32,
    p_regions: ?[*]const MemoryToImageCopy = null,
};
pub const CopyImageToMemoryInfo = extern struct {
    s_type: StructureType = .copy_image_to_memory_info,
    p_next: ?*const anyopaque = null,
    flags: HostImageCopyFlags = .{},
    src_image: Image,
    src_image_layout: ImageLayout,
    region_count: u32,
    p_regions: ?[*]const ImageToMemoryCopy = null,
};
pub const CopyImageToImageInfo = extern struct {
    s_type: StructureType = .copy_image_to_image_info,
    p_next: ?*const anyopaque = null,
    flags: HostImageCopyFlags = .{},
    src_image: Image,
    src_image_layout: ImageLayout,
    dst_image: Image,
    dst_image_layout: ImageLayout,
    region_count: u32,
    p_regions: ?[*]const ImageCopy2 = null,
};
pub const HostImageLayoutTransitionInfo = extern struct {
    s_type: StructureType = .host_image_layout_transition_info,
    p_next: ?*const anyopaque = null,
    image: Image,
    old_layout: ImageLayout,
    new_layout: ImageLayout,
    subresource_range: ImageSubresourceRange,
};
pub const SubresourceHostMemcpySize = extern struct {
    s_type: StructureType = .subresource_host_memcpy_size,
    p_next: ?*anyopaque = null,
    size: DeviceSize = 0,
};
pub const HostImageCopyDevicePerformanceQuery = extern struct {
    s_type: StructureType = .host_image_copy_device_performance_query,
    p_next: ?*anyopaque = null,
    optimal_device_access: Bool32 = 0,
    identical_memory_layout: Bool32 = 0,
};
pub const SurfaceCapabilitiesPresentId2KHR = extern struct {
    s_type: StructureType = .surface_capabilities_present_id_2_khr,
    p_next: ?*anyopaque = null,
    present_id2_supported: Bool32 = FALSE,
};
pub const SurfaceCapabilitiesPresentWait2KHR = extern struct {
    s_type: StructureType = .surface_capabilities_present_wait_2_khr,
    p_next: ?*anyopaque = null,
    present_wait2_supported: Bool32 = FALSE,
};
pub const PhysicalDevicePipelineProtectedAccessFeatures = extern struct {
    s_type: StructureType = .physical_device_pipeline_protected_access_features,
    p_next: ?*anyopaque = null,
    pipeline_protected_access: Bool32 = FALSE,
};
pub const PhysicalDeviceDescriptorBufferFeaturesEXT = extern struct {
    s_type: StructureType = .physical_device_descriptor_buffer_features_ext,
    p_next: ?*anyopaque = null,
    descriptor_buffer: Bool32 = FALSE,
    descriptor_buffer_capture_replay: Bool32 = FALSE,
    descriptor_buffer_image_layout_ignored: Bool32 = FALSE,
    descriptor_buffer_push_descriptors: Bool32 = FALSE,
};
pub const PhysicalDeviceDescriptorBufferPropertiesEXT = extern struct {
    s_type: StructureType = .physical_device_descriptor_buffer_properties_ext,
    p_next: ?*anyopaque = null,
    combined_image_sampler_descriptor_single_array: Bool32 = 0,
    bufferless_push_descriptors: Bool32 = 0,
    allow_sampler_image_view_post_submit_creation: Bool32 = 0,
    descriptor_buffer_offset_alignment: DeviceSize = 0,
    max_descriptor_buffer_bindings: u32 = 0,
    max_resource_descriptor_buffer_bindings: u32 = 0,
    max_sampler_descriptor_buffer_bindings: u32 = 0,
    max_embedded_immutable_sampler_bindings: u32 = 0,
    max_embedded_immutable_samplers: u32 = 0,
    buffer_capture_replay_descriptor_data_size: usize = 0,
    image_capture_replay_descriptor_data_size: usize = 0,
    image_view_capture_replay_descriptor_data_size: usize = 0,
    sampler_capture_replay_descriptor_data_size: usize = 0,
    acceleration_structure_capture_replay_descriptor_data_size: usize = 0,
    sampler_descriptor_size: usize = 0,
    combined_image_sampler_descriptor_size: usize = 0,
    sampled_image_descriptor_size: usize = 0,
    storage_image_descriptor_size: usize = 0,
    uniform_texel_buffer_descriptor_size: usize = 0,
    robust_uniform_texel_buffer_descriptor_size: usize = 0,
    storage_texel_buffer_descriptor_size: usize = 0,
    robust_storage_texel_buffer_descriptor_size: usize = 0,
    uniform_buffer_descriptor_size: usize = 0,
    robust_uniform_buffer_descriptor_size: usize = 0,
    storage_buffer_descriptor_size: usize = 0,
    robust_storage_buffer_descriptor_size: usize = 0,
    input_attachment_descriptor_size: usize = 0,
    acceleration_structure_descriptor_size: usize = 0,
    max_sampler_descriptor_buffer_range: DeviceSize = 0,
    max_resource_descriptor_buffer_range: DeviceSize = 0,
    sampler_descriptor_buffer_address_space_size: DeviceSize = 0,
    resource_descriptor_buffer_address_space_size: DeviceSize = 0,
    descriptor_buffer_address_space_size: DeviceSize = 0,
};
pub const DescriptorAddressInfoEXT = extern struct {
    s_type: StructureType = .descriptor_address_info_ext,
    p_next: ?*anyopaque = null,
    address: DeviceAddress = 0,
    range: DeviceSize,
    format: Format,
};
pub const DescriptorBufferBindingInfoEXT = extern struct {
    s_type: StructureType = .descriptor_buffer_binding_info_ext,
    p_next: ?*const anyopaque = null,
    address: DeviceAddress,
    usage: BufferUsageFlags = .{},
};
pub const DescriptorBufferBindingPushDescriptorBufferHandleEXT = extern struct {
    s_type: StructureType = .descriptor_buffer_binding_push_descriptor_buffer_handle_ext,
    p_next: ?*const anyopaque = null,
    buffer: Buffer,
};
pub const DescriptorDataEXT = extern union {
    p_sampler: ?*const Sampler,
    p_combined_image_sampler: ?*const DescriptorImageInfo,
    p_input_attachment_image: ?*const DescriptorImageInfo,
    p_sampled_image: ?*const DescriptorImageInfo,
    p_storage_image: ?*const DescriptorImageInfo,
    p_uniform_texel_buffer: ?*const DescriptorAddressInfoEXT,
    p_storage_texel_buffer: ?*const DescriptorAddressInfoEXT,
    p_uniform_buffer: ?*const DescriptorAddressInfoEXT,
    p_storage_buffer: ?*const DescriptorAddressInfoEXT,
    acceleration_structure: DeviceAddress,
};
pub const DescriptorGetInfoEXT = extern struct {
    s_type: StructureType = .descriptor_get_info_ext,
    p_next: ?*const anyopaque = null,
    type: DescriptorType,
    data: DescriptorDataEXT,
};
pub const BufferCaptureDescriptorDataInfoEXT = extern struct {
    s_type: StructureType = .buffer_capture_descriptor_data_info_ext,
    p_next: ?*const anyopaque = null,
    buffer: Buffer,
};
pub const ImageCaptureDescriptorDataInfoEXT = extern struct {
    s_type: StructureType = .image_capture_descriptor_data_info_ext,
    p_next: ?*const anyopaque = null,
    image: Image,
};
pub const ImageViewCaptureDescriptorDataInfoEXT = extern struct {
    s_type: StructureType = .image_view_capture_descriptor_data_info_ext,
    p_next: ?*const anyopaque = null,
    image_view: ImageView,
};
pub const SamplerCaptureDescriptorDataInfoEXT = extern struct {
    s_type: StructureType = .sampler_capture_descriptor_data_info_ext,
    p_next: ?*const anyopaque = null,
    sampler: Sampler,
};
pub const AccelerationStructureCaptureDescriptorDataInfoEXT = extern struct {
    s_type: StructureType = .acceleration_structure_capture_descriptor_data_info_ext,
    p_next: ?*const anyopaque = null,
    acceleration_structure: AccelerationStructureKHR = .null_handle,
    acceleration_structure_nv: AccelerationStructureNV = .null_handle,
};
pub const OpaqueCaptureDescriptorDataCreateInfoEXT = extern struct {
    s_type: StructureType = .opaque_capture_descriptor_data_create_info_ext,
    p_next: ?*const anyopaque = null,
    opaque_capture_descriptor_data: ?*const anyopaque = null,
};
pub const PhysicalDeviceShaderIntegerDotProductFeatures = extern struct {
    s_type: StructureType = .physical_device_shader_integer_dot_product_features,
    p_next: ?*anyopaque = null,
    shader_integer_dot_product: Bool32 = FALSE,
};
pub const PhysicalDeviceShaderIntegerDotProductProperties = extern struct {
    s_type: StructureType = .physical_device_shader_integer_dot_product_properties,
    p_next: ?*anyopaque = null,
    integer_dot_product8_bit_unsigned_accelerated: Bool32 = 0,
    integer_dot_product8_bit_signed_accelerated: Bool32 = 0,
    integer_dot_product8_bit_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product4x8_bit_packed_unsigned_accelerated: Bool32 = 0,
    integer_dot_product4x8_bit_packed_signed_accelerated: Bool32 = 0,
    integer_dot_product4x8_bit_packed_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product16_bit_unsigned_accelerated: Bool32 = 0,
    integer_dot_product16_bit_signed_accelerated: Bool32 = 0,
    integer_dot_product16_bit_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product32_bit_unsigned_accelerated: Bool32 = 0,
    integer_dot_product32_bit_signed_accelerated: Bool32 = 0,
    integer_dot_product32_bit_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product64_bit_unsigned_accelerated: Bool32 = 0,
    integer_dot_product64_bit_signed_accelerated: Bool32 = 0,
    integer_dot_product64_bit_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating8_bit_unsigned_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating8_bit_signed_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating8_bit_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating4x8_bit_packed_unsigned_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating4x8_bit_packed_signed_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating4x8_bit_packed_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating16_bit_unsigned_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating16_bit_signed_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating16_bit_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating32_bit_unsigned_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating32_bit_signed_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating32_bit_mixed_signedness_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating64_bit_unsigned_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating64_bit_signed_accelerated: Bool32 = 0,
    integer_dot_product_accumulating_saturating64_bit_mixed_signedness_accelerated: Bool32 = 0,
};
pub const FormatProperties3 = extern struct {
    s_type: StructureType = .format_properties_3,
    p_next: ?*anyopaque = null,
    linear_tiling_features: FormatFeatureFlags2 = .{},
    optimal_tiling_features: FormatFeatureFlags2 = .{},
    buffer_features: FormatFeatureFlags2 = .{},
};
pub const PipelineRenderingCreateInfo = extern struct {
    s_type: StructureType = .pipeline_rendering_create_info,
    p_next: ?*const anyopaque = null,
    view_mask: u32,
    color_attachment_count: u32 = 0,
    p_color_attachment_formats: ?[*]const Format = null,
    depth_attachment_format: Format,
    stencil_attachment_format: Format,
};
pub const RenderingInfo = extern struct {
    s_type: StructureType = .rendering_info,
    p_next: ?*const anyopaque = null,
    flags: RenderingFlags = .{},
    render_area: Rect2D,
    layer_count: u32,
    view_mask: u32,
    color_attachment_count: u32 = 0,
    p_color_attachments: ?[*]const RenderingAttachmentInfo = null,
    p_depth_attachment: ?*const RenderingAttachmentInfo = null,
    p_stencil_attachment: ?*const RenderingAttachmentInfo = null,
};
pub const RenderingAttachmentInfo = extern struct {
    s_type: StructureType = .rendering_attachment_info,
    p_next: ?*const anyopaque = null,
    image_view: ImageView = .null_handle,
    image_layout: ImageLayout,
    resolve_mode: ResolveModeFlags = .{},
    resolve_image_view: ImageView = .null_handle,
    resolve_image_layout: ImageLayout,
    load_op: AttachmentLoadOp,
    store_op: AttachmentStoreOp,
    clear_value: ClearValue,
};
pub const PhysicalDeviceDynamicRenderingFeatures = extern struct {
    s_type: StructureType = .physical_device_dynamic_rendering_features,
    p_next: ?*anyopaque = null,
    dynamic_rendering: Bool32 = FALSE,
};
pub const CommandBufferInheritanceRenderingInfo = extern struct {
    s_type: StructureType = .command_buffer_inheritance_rendering_info,
    p_next: ?*const anyopaque = null,
    flags: RenderingFlags = .{},
    view_mask: u32,
    color_attachment_count: u32 = 0,
    p_color_attachment_formats: ?[*]const Format = null,
    depth_attachment_format: Format,
    stencil_attachment_format: Format,
    rasterization_samples: SampleCountFlags = .{},
};
pub const ImageSubresource2 = extern struct {
    s_type: StructureType = .image_subresource_2,
    p_next: ?*anyopaque = null,
    image_subresource: ImageSubresource,
};
pub const SubresourceLayout2 = extern struct {
    s_type: StructureType = .subresource_layout_2,
    p_next: ?*anyopaque = null,
    subresource_layout: SubresourceLayout = std.mem.zeroes(SubresourceLayout),
};
pub const PhysicalDevicePipelineRobustnessFeatures = extern struct {
    s_type: StructureType = .physical_device_pipeline_robustness_features,
    p_next: ?*anyopaque = null,
    pipeline_robustness: Bool32 = FALSE,
};
pub const PipelineRobustnessCreateInfo = extern struct {
    s_type: StructureType = .pipeline_robustness_create_info,
    p_next: ?*const anyopaque = null,
    storage_buffers: PipelineRobustnessBufferBehavior,
    uniform_buffers: PipelineRobustnessBufferBehavior,
    vertex_inputs: PipelineRobustnessBufferBehavior,
    images: PipelineRobustnessImageBehavior,
};
pub const PhysicalDevicePipelineRobustnessProperties = extern struct {
    s_type: StructureType = .physical_device_pipeline_robustness_properties,
    p_next: ?*anyopaque = null,
    default_robustness_storage_buffers: PipelineRobustnessBufferBehavior = std.mem.zeroes(PipelineRobustnessBufferBehavior),
    default_robustness_uniform_buffers: PipelineRobustnessBufferBehavior = std.mem.zeroes(PipelineRobustnessBufferBehavior),
    default_robustness_vertex_inputs: PipelineRobustnessBufferBehavior = std.mem.zeroes(PipelineRobustnessBufferBehavior),
    default_robustness_images: PipelineRobustnessImageBehavior = std.mem.zeroes(PipelineRobustnessImageBehavior),
};
pub const SurfacePresentModeKHR = extern struct {
    s_type: StructureType = .surface_present_mode_khr,
    p_next: ?*anyopaque = null,
    present_mode: PresentModeKHR,
};
pub const SurfacePresentScalingCapabilitiesKHR = extern struct {
    s_type: StructureType = .surface_present_scaling_capabilities_khr,
    p_next: ?*anyopaque = null,
    supported_present_scaling: PresentScalingFlagsKHR = .{},
    supported_present_gravity_x: PresentGravityFlagsKHR = .{},
    supported_present_gravity_y: PresentGravityFlagsKHR = .{},
    min_scaled_image_extent: Extent2D,
    max_scaled_image_extent: Extent2D,
};
pub const SurfacePresentModeCompatibilityKHR = extern struct {
    s_type: StructureType = .surface_present_mode_compatibility_khr,
    p_next: ?*anyopaque = null,
    present_mode_count: u32 = 0,
    p_present_modes: ?[*]PresentModeKHR = null,
};
pub const PhysicalDeviceSwapchainMaintenance1FeaturesKHR = extern struct {
    s_type: StructureType = .physical_device_swapchain_maintenance_1_features_khr,
    p_next: ?*anyopaque = null,
    swapchain_maintenance1: Bool32 = FALSE,
};
pub const SwapchainPresentFenceInfoKHR = extern struct {
    s_type: StructureType = .swapchain_present_fence_info_khr,
    p_next: ?*const anyopaque = null,
    swapchain_count: u32,
    p_fences: ?[*]const Fence = null,
};
pub const SwapchainPresentModesCreateInfoKHR = extern struct {
    s_type: StructureType = .swapchain_present_modes_create_info_khr,
    p_next: ?*const anyopaque = null,
    present_mode_count: u32,
    p_present_modes: ?[*]const PresentModeKHR = null,
};
pub const SwapchainPresentModeInfoKHR = extern struct {
    s_type: StructureType = .swapchain_present_mode_info_khr,
    p_next: ?*const anyopaque = null,
    swapchain_count: u32,
    p_present_modes: ?[*]const PresentModeKHR = null,
};
pub const SwapchainPresentScalingCreateInfoKHR = extern struct {
    s_type: StructureType = .swapchain_present_scaling_create_info_khr,
    p_next: ?*const anyopaque = null,
    scaling_behavior: PresentScalingFlagsKHR = .{},
    present_gravity_x: PresentGravityFlagsKHR = .{},
    present_gravity_y: PresentGravityFlagsKHR = .{},
};
pub const ReleaseSwapchainImagesInfoKHR = extern struct {
    s_type: StructureType = .release_swapchain_images_info_khr,
    p_next: ?*const anyopaque = null,
    swapchain: SwapchainKHR,
    image_index_count: u32,
    p_image_indices: ?[*]const u32 = null,
};
pub const DeviceImageSubresourceInfo = extern struct {
    s_type: StructureType = .device_image_subresource_info,
    p_next: ?*const anyopaque = null,
    p_create_info: ?*const ImageCreateInfo = null,
    p_subresource: ?*const ImageSubresource2 = null,
};
pub const MemoryMapInfo = extern struct {
    s_type: StructureType = .memory_map_info,
    p_next: ?*const anyopaque = null,
    flags: MemoryMapFlags = .{},
    memory: DeviceMemory,
    offset: DeviceSize,
    size: DeviceSize,
};
pub const MemoryUnmapInfo = extern struct {
    s_type: StructureType = .memory_unmap_info,
    p_next: ?*const anyopaque = null,
    flags: MemoryUnmapFlags = .{},
    memory: DeviceMemory,
};
pub const BindMemoryStatus = extern struct {
    s_type: StructureType = .bind_memory_status,
    p_next: ?*const anyopaque = null,
    p_result: ?*Result = null,
};
pub const BindDescriptorSetsInfo = extern struct {
    s_type: StructureType = .bind_descriptor_sets_info,
    p_next: ?*const anyopaque = null,
    stage_flags: ShaderStageFlags,
    layout: PipelineLayout = .null_handle,
    first_set: u32 = 0,
    descriptor_set_count: u32,
    p_descriptor_sets: ?[*]const DescriptorSet = null,
    dynamic_offset_count: u32 = 0,
    p_dynamic_offsets: ?[*]const u32 = null,
};
pub const PushConstantsInfo = extern struct {
    s_type: StructureType = .push_constants_info,
    p_next: ?*const anyopaque = null,
    layout: PipelineLayout = .null_handle,
    stage_flags: ShaderStageFlags,
    offset: u32 = 0,
    size: u32,
    p_values: ?*const anyopaque = null,
};
pub const PushDescriptorSetInfo = extern struct {
    s_type: StructureType = .push_descriptor_set_info,
    p_next: ?*const anyopaque = null,
    stage_flags: ShaderStageFlags,
    layout: PipelineLayout = .null_handle,
    set: u32 = 0,
    descriptor_write_count: u32,
    p_descriptor_writes: ?[*]const WriteDescriptorSet = null,
};
pub const PushDescriptorSetWithTemplateInfo = extern struct {
    s_type: StructureType = .push_descriptor_set_with_template_info,
    p_next: ?*const anyopaque = null,
    descriptor_update_template: DescriptorUpdateTemplate,
    layout: PipelineLayout = .null_handle,
    set: u32 = 0,
    p_data: ?*const anyopaque = null,
};
pub const PhysicalDeviceShaderSubgroupRotateFeatures = extern struct {
    s_type: StructureType = .physical_device_shader_subgroup_rotate_features,
    p_next: ?*anyopaque = null,
    shader_subgroup_rotate: Bool32 = FALSE,
    shader_subgroup_rotate_clustered: Bool32 = FALSE,
};
pub const PhysicalDeviceShaderExpectAssumeFeatures = extern struct {
    s_type: StructureType = .physical_device_shader_expect_assume_features,
    p_next: ?*anyopaque = null,
    shader_expect_assume: Bool32 = FALSE,
};
pub const PhysicalDeviceShaderFloatControls2Features = extern struct {
    s_type: StructureType = .physical_device_shader_float_controls_2_features,
    p_next: ?*anyopaque = null,
    shader_float_controls2: Bool32 = FALSE,
};
pub const PhysicalDeviceDynamicRenderingLocalReadFeatures = extern struct {
    s_type: StructureType = .physical_device_dynamic_rendering_local_read_features,
    p_next: ?*anyopaque = null,
    dynamic_rendering_local_read: Bool32 = FALSE,
};
pub const RenderingAttachmentLocationInfo = extern struct {
    s_type: StructureType = .rendering_attachment_location_info,
    p_next: ?*const anyopaque = null,
    color_attachment_count: u32 = 0,
    p_color_attachment_locations: ?[*]const u32 = null,
};
pub const RenderingInputAttachmentIndexInfo = extern struct {
    s_type: StructureType = .rendering_input_attachment_index_info,
    p_next: ?*const anyopaque = null,
    color_attachment_count: u32 = 0,
    p_color_attachment_input_indices: ?[*]const u32 = null,
    p_depth_input_attachment_index: ?*const u32 = null,
    p_stencil_input_attachment_index: ?*const u32 = null,
};
pub const PhysicalDevicePresentModeFifoLatestReadyFeaturesKHR = extern struct {
    s_type: StructureType = .physical_device_present_mode_fifo_latest_ready_features_khr,
    p_next: ?*anyopaque = null,
    present_mode_fifo_latest_ready: Bool32 = FALSE,
};
pub const TensorViewCreateInfoARM = extern struct {
    s_type: StructureType = .tensor_view_create_info_arm,
    p_next: ?*const anyopaque = null,
    flags: TensorViewCreateFlagsARM = .{},
    tensor: TensorARM,
    format: Format,
};
pub const HostAddressRangeEXT = extern struct {
    address: ?*anyopaque = null,
    size: usize,
};
pub const HostAddressRangeConstEXT = extern struct {
    address: ?*const anyopaque = null,
    size: usize,
};
pub const TexelBufferDescriptorInfoEXT = extern struct {
    s_type: StructureType = .texel_buffer_descriptor_info_ext,
    p_next: ?*const anyopaque = null,
    format: Format,
    address_range: DeviceAddressRangeEXT,
};
pub const ImageDescriptorInfoEXT = extern struct {
    s_type: StructureType = .image_descriptor_info_ext,
    p_next: ?*const anyopaque = null,
    p_view: ?*const ImageViewCreateInfo = null,
    layout: ImageLayout,
};
pub const ResourceDescriptorDataEXT = extern union {
    p_image: ?*const ImageDescriptorInfoEXT,
    p_texel_buffer: ?*const TexelBufferDescriptorInfoEXT,
    p_address_range: ?*const DeviceAddressRangeEXT,
    p_tensor_arm: ?*const TensorViewCreateInfoARM,
};
pub const ResourceDescriptorInfoEXT = extern struct {
    s_type: StructureType = .resource_descriptor_info_ext,
    p_next: ?*const anyopaque = null,
    type: DescriptorType,
    data: ResourceDescriptorDataEXT,
};
pub const BindHeapInfoEXT = extern struct {
    s_type: StructureType = .bind_heap_info_ext,
    p_next: ?*const anyopaque = null,
    heap_range: DeviceAddressRangeEXT,
    reserved_range_offset: DeviceSize,
    reserved_range_size: DeviceSize,
};
pub const PushDataInfoEXT = extern struct {
    s_type: StructureType = .push_data_info_ext,
    p_next: ?*const anyopaque = null,
    offset: u32,
    data: HostAddressRangeConstEXT,
};
pub const DescriptorMappingSourceConstantOffsetEXT = extern struct {
    heap_offset: u32,
    heap_array_stride: u32,
    p_embedded_sampler: ?*const SamplerCreateInfo = null,
    sampler_heap_offset: u32,
    sampler_heap_array_stride: u32,
};
pub const DescriptorMappingSourcePushIndexEXT = extern struct {
    heap_offset: u32,
    push_offset: u32,
    heap_index_stride: u32,
    heap_array_stride: u32,
    p_embedded_sampler: ?*const SamplerCreateInfo = null,
    use_combined_image_sampler_index: Bool32 = FALSE,
    sampler_heap_offset: u32,
    sampler_push_offset: u32,
    sampler_heap_index_stride: u32,
    sampler_heap_array_stride: u32,
};
pub const DescriptorMappingSourceIndirectIndexEXT = extern struct {
    heap_offset: u32,
    push_offset: u32,
    address_offset: u32,
    heap_index_stride: u32,
    heap_array_stride: u32,
    p_embedded_sampler: ?*const SamplerCreateInfo = null,
    use_combined_image_sampler_index: Bool32 = FALSE,
    sampler_heap_offset: u32,
    sampler_push_offset: u32,
    sampler_address_offset: u32,
    sampler_heap_index_stride: u32,
    sampler_heap_array_stride: u32,
};
pub const DescriptorMappingSourceIndirectIndexArrayEXT = extern struct {
    heap_offset: u32,
    push_offset: u32,
    address_offset: u32,
    heap_index_stride: u32,
    p_embedded_sampler: ?*const SamplerCreateInfo = null,
    use_combined_image_sampler_index: Bool32 = FALSE,
    sampler_heap_offset: u32,
    sampler_push_offset: u32,
    sampler_address_offset: u32,
    sampler_heap_index_stride: u32,
};
pub const DescriptorMappingSourceHeapDataEXT = extern struct {
    heap_offset: u32,
    push_offset: u32,
};
pub const DescriptorMappingSourceShaderRecordIndexEXT = extern struct {
    heap_offset: u32,
    shader_record_offset: u32,
    heap_index_stride: u32,
    heap_array_stride: u32,
    p_embedded_sampler: ?*const SamplerCreateInfo = null,
    use_combined_image_sampler_index: Bool32 = FALSE,
    sampler_heap_offset: u32,
    sampler_shader_record_offset: u32,
    sampler_heap_index_stride: u32,
    sampler_heap_array_stride: u32,
};
pub const DescriptorMappingSourceIndirectAddressEXT = extern struct {
    push_offset: u32,
    address_offset: u32,
};
pub const DescriptorMappingSourceDataEXT = extern union {
    constant_offset: DescriptorMappingSourceConstantOffsetEXT,
    push_index: DescriptorMappingSourcePushIndexEXT,
    indirect_index: DescriptorMappingSourceIndirectIndexEXT,
    indirect_index_array: DescriptorMappingSourceIndirectIndexArrayEXT,
    heap_data: DescriptorMappingSourceHeapDataEXT,
    push_data_offset: u32,
    push_address_offset: u32,
    indirect_address: DescriptorMappingSourceIndirectAddressEXT,
    shader_record_index: DescriptorMappingSourceShaderRecordIndexEXT,
    shader_record_data_offset: u32,
    shader_record_address_offset: u32,
};
pub const DescriptorSetAndBindingMappingEXT = extern struct {
    s_type: StructureType = .descriptor_set_and_binding_mapping_ext,
    p_next: ?*const anyopaque = null,
    descriptor_set: u32,
    first_binding: u32,
    binding_count: u32,
    resource_mask: SpirvResourceTypeFlagsEXT,
    source: DescriptorMappingSourceEXT,
    source_data: DescriptorMappingSourceDataEXT,
};
pub const ShaderDescriptorSetAndBindingMappingInfoEXT = extern struct {
    s_type: StructureType = .shader_descriptor_set_and_binding_mapping_info_ext,
    p_next: ?*const anyopaque = null,
    mapping_count: u32 = 0,
    p_mappings: ?[*]const DescriptorSetAndBindingMappingEXT = null,
};
pub const OpaqueCaptureDataCreateInfoEXT = extern struct {
    s_type: StructureType = .opaque_capture_data_create_info_ext,
    p_next: ?*const anyopaque = null,
    p_data: ?*const HostAddressRangeConstEXT = null,
};
pub const PhysicalDeviceDescriptorHeapFeaturesEXT = extern struct {
    s_type: StructureType = .physical_device_descriptor_heap_features_ext,
    p_next: ?*anyopaque = null,
    descriptor_heap: Bool32 = FALSE,
    descriptor_heap_capture_replay: Bool32 = FALSE,
};
pub const PhysicalDeviceDescriptorHeapPropertiesEXT = extern struct {
    s_type: StructureType = .physical_device_descriptor_heap_properties_ext,
    p_next: ?*anyopaque = null,
    sampler_heap_alignment: DeviceSize = 0,
    resource_heap_alignment: DeviceSize = 0,
    max_sampler_heap_size: DeviceSize = 0,
    max_resource_heap_size: DeviceSize = 0,
    min_sampler_heap_reserved_range: DeviceSize = 0,
    min_sampler_heap_reserved_range_with_embedded: DeviceSize = 0,
    min_resource_heap_reserved_range: DeviceSize = 0,
    sampler_descriptor_size: DeviceSize = 0,
    image_descriptor_size: DeviceSize = 0,
    buffer_descriptor_size: DeviceSize = 0,
    sampler_descriptor_alignment: DeviceSize = 0,
    image_descriptor_alignment: DeviceSize = 0,
    buffer_descriptor_alignment: DeviceSize = 0,
    max_push_data_size: DeviceSize = 0,
    image_capture_replay_opaque_data_size: usize = 0,
    max_descriptor_heap_embedded_samplers: u32 = 0,
    sampler_ycbcr_conversion_count: u32 = 0,
    sparse_descriptor_heaps: Bool32 = 0,
    protected_descriptor_heaps: Bool32 = 0,
};
pub const CommandBufferInheritanceDescriptorHeapInfoEXT = extern struct {
    s_type: StructureType = .command_buffer_inheritance_descriptor_heap_info_ext,
    p_next: ?*const anyopaque = null,
    p_sampler_heap_bind_info: ?*const BindHeapInfoEXT = null,
    p_resource_heap_bind_info: ?*const BindHeapInfoEXT = null,
};
pub const DeviceAddressRangeKHR = extern struct {
    address: DeviceAddress = 0,
    size: DeviceSize,
};
pub const DeviceAddressRangeEXT = DeviceAddressRangeKHR;
pub const PfnCreateInstance = *const fn (p_create_info: *const InstanceCreateInfo, p_allocator: ?*const AllocationCallbacks, p_instance: *Instance) callconv(.c) Result;
pub const PfnDestroyInstance = *const fn (instance: Instance, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnEnumeratePhysicalDevices = *const fn (instance: Instance, p_physical_device_count: *u32, p_physical_devices: ?[*]PhysicalDevice) callconv(.c) Result;
pub const PfnGetDeviceProcAddr = *const fn (device: Device, p_name: [*:0]const u8) callconv(.c) ?PfnVoidFunction;
pub const PfnGetInstanceProcAddr = *const fn (instance: Instance, p_name: [*:0]const u8) callconv(.c) ?PfnVoidFunction;
pub const PfnGetPhysicalDeviceProperties = *const fn (physical_device: PhysicalDevice, p_properties: *PhysicalDeviceProperties) callconv(.c) void;
pub const PfnGetPhysicalDeviceQueueFamilyProperties = *const fn (physical_device: PhysicalDevice, p_queue_family_property_count: *u32, p_queue_family_properties: ?[*]QueueFamilyProperties) callconv(.c) void;
pub const PfnGetPhysicalDeviceMemoryProperties = *const fn (physical_device: PhysicalDevice, p_memory_properties: *PhysicalDeviceMemoryProperties) callconv(.c) void;
pub const PfnGetPhysicalDeviceFeatures = *const fn (physical_device: PhysicalDevice, p_features: *PhysicalDeviceFeatures) callconv(.c) void;
pub const PfnGetPhysicalDeviceFormatProperties = *const fn (physical_device: PhysicalDevice, format: Format, p_format_properties: *FormatProperties) callconv(.c) void;
pub const PfnGetPhysicalDeviceImageFormatProperties = *const fn (physical_device: PhysicalDevice, format: Format, @"type": ImageType, tiling: ImageTiling, usage: ImageUsageFlags, flags: ImageCreateFlags, p_image_format_properties: *ImageFormatProperties) callconv(.c) Result;
pub const PfnCreateDevice = *const fn (physical_device: PhysicalDevice, p_create_info: *const DeviceCreateInfo, p_allocator: ?*const AllocationCallbacks, p_device: *Device) callconv(.c) Result;
pub const PfnDestroyDevice = *const fn (device: Device, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnEnumerateInstanceVersion = *const fn (p_api_version: *u32) callconv(.c) Result;
pub const PfnEnumerateInstanceLayerProperties = *const fn (p_property_count: *u32, p_properties: ?[*]LayerProperties) callconv(.c) Result;
pub const PfnEnumerateInstanceExtensionProperties = *const fn (p_layer_name: ?[*:0]const u8, p_property_count: *u32, p_properties: ?[*]ExtensionProperties) callconv(.c) Result;
pub const PfnEnumerateDeviceLayerProperties = *const fn (physical_device: PhysicalDevice, p_property_count: *u32, p_properties: ?[*]LayerProperties) callconv(.c) Result;
pub const PfnEnumerateDeviceExtensionProperties = *const fn (physical_device: PhysicalDevice, p_layer_name: ?[*:0]const u8, p_property_count: *u32, p_properties: ?[*]ExtensionProperties) callconv(.c) Result;
pub const PfnGetDeviceQueue = *const fn (device: Device, queue_family_index: u32, queue_index: u32, p_queue: *Queue) callconv(.c) void;
pub const PfnQueueSubmit = *const fn (queue: Queue, submit_count: u32, p_submits: ?[*]const SubmitInfo, fence: Fence) callconv(.c) Result;
pub const PfnQueueWaitIdle = *const fn (queue: Queue) callconv(.c) Result;
pub const PfnDeviceWaitIdle = *const fn (device: Device) callconv(.c) Result;
pub const PfnAllocateMemory = *const fn (device: Device, p_allocate_info: *const MemoryAllocateInfo, p_allocator: ?*const AllocationCallbacks, p_memory: *DeviceMemory) callconv(.c) Result;
pub const PfnFreeMemory = *const fn (device: Device, memory: DeviceMemory, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnMapMemory = *const fn (device: Device, memory: DeviceMemory, offset: DeviceSize, size: DeviceSize, flags: MemoryMapFlags, pp_data: *?*anyopaque) callconv(.c) Result;
pub const PfnUnmapMemory = *const fn (device: Device, memory: DeviceMemory) callconv(.c) void;
pub const PfnFlushMappedMemoryRanges = *const fn (device: Device, memory_range_count: u32, p_memory_ranges: ?[*]const MappedMemoryRange) callconv(.c) Result;
pub const PfnInvalidateMappedMemoryRanges = *const fn (device: Device, memory_range_count: u32, p_memory_ranges: ?[*]const MappedMemoryRange) callconv(.c) Result;
pub const PfnGetDeviceMemoryCommitment = *const fn (device: Device, memory: DeviceMemory, p_committed_memory_in_bytes: *DeviceSize) callconv(.c) void;
pub const PfnGetBufferMemoryRequirements = *const fn (device: Device, buffer: Buffer, p_memory_requirements: *MemoryRequirements) callconv(.c) void;
pub const PfnBindBufferMemory = *const fn (device: Device, buffer: Buffer, memory: DeviceMemory, memory_offset: DeviceSize) callconv(.c) Result;
pub const PfnGetImageMemoryRequirements = *const fn (device: Device, image: Image, p_memory_requirements: *MemoryRequirements) callconv(.c) void;
pub const PfnBindImageMemory = *const fn (device: Device, image: Image, memory: DeviceMemory, memory_offset: DeviceSize) callconv(.c) Result;
pub const PfnGetImageSparseMemoryRequirements = *const fn (device: Device, image: Image, p_sparse_memory_requirement_count: *u32, p_sparse_memory_requirements: ?[*]SparseImageMemoryRequirements) callconv(.c) void;
pub const PfnGetPhysicalDeviceSparseImageFormatProperties = *const fn (physical_device: PhysicalDevice, format: Format, @"type": ImageType, samples: SampleCountFlags, usage: ImageUsageFlags, tiling: ImageTiling, p_property_count: *u32, p_properties: ?[*]SparseImageFormatProperties) callconv(.c) void;
pub const PfnQueueBindSparse = *const fn (queue: Queue, bind_info_count: u32, p_bind_info: ?[*]const BindSparseInfo, fence: Fence) callconv(.c) Result;
pub const PfnCreateFence = *const fn (device: Device, p_create_info: *const FenceCreateInfo, p_allocator: ?*const AllocationCallbacks, p_fence: *Fence) callconv(.c) Result;
pub const PfnDestroyFence = *const fn (device: Device, fence: Fence, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnResetFences = *const fn (device: Device, fence_count: u32, p_fences: ?[*]const Fence) callconv(.c) Result;
pub const PfnGetFenceStatus = *const fn (device: Device, fence: Fence) callconv(.c) Result;
pub const PfnWaitForFences = *const fn (device: Device, fence_count: u32, p_fences: ?[*]const Fence, wait_all: Bool32, timeout: u64) callconv(.c) Result;
pub const PfnCreateSemaphore = *const fn (device: Device, p_create_info: *const SemaphoreCreateInfo, p_allocator: ?*const AllocationCallbacks, p_semaphore: *Semaphore) callconv(.c) Result;
pub const PfnDestroySemaphore = *const fn (device: Device, semaphore: Semaphore, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnCreateEvent = *const fn (device: Device, p_create_info: *const EventCreateInfo, p_allocator: ?*const AllocationCallbacks, p_event: *Event) callconv(.c) Result;
pub const PfnDestroyEvent = *const fn (device: Device, event: Event, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnGetEventStatus = *const fn (device: Device, event: Event) callconv(.c) Result;
pub const PfnSetEvent = *const fn (device: Device, event: Event) callconv(.c) Result;
pub const PfnResetEvent = *const fn (device: Device, event: Event) callconv(.c) Result;
pub const PfnCreateQueryPool = *const fn (device: Device, p_create_info: *const QueryPoolCreateInfo, p_allocator: ?*const AllocationCallbacks, p_query_pool: *QueryPool) callconv(.c) Result;
pub const PfnDestroyQueryPool = *const fn (device: Device, query_pool: QueryPool, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnGetQueryPoolResults = *const fn (device: Device, query_pool: QueryPool, first_query: u32, query_count: u32, data_size: usize, p_data: ?*anyopaque, stride: DeviceSize, flags: QueryResultFlags) callconv(.c) Result;
pub const PfnResetQueryPool = *const fn (device: Device, query_pool: QueryPool, first_query: u32, query_count: u32) callconv(.c) void;
pub const PfnCreateBuffer = *const fn (device: Device, p_create_info: *const BufferCreateInfo, p_allocator: ?*const AllocationCallbacks, p_buffer: *Buffer) callconv(.c) Result;
pub const PfnDestroyBuffer = *const fn (device: Device, buffer: Buffer, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnCreateBufferView = *const fn (device: Device, p_create_info: *const BufferViewCreateInfo, p_allocator: ?*const AllocationCallbacks, p_view: *BufferView) callconv(.c) Result;
pub const PfnDestroyBufferView = *const fn (device: Device, buffer_view: BufferView, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnCreateImage = *const fn (device: Device, p_create_info: *const ImageCreateInfo, p_allocator: ?*const AllocationCallbacks, p_image: *Image) callconv(.c) Result;
pub const PfnDestroyImage = *const fn (device: Device, image: Image, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnGetImageSubresourceLayout = *const fn (device: Device, image: Image, p_subresource: *const ImageSubresource, p_layout: *SubresourceLayout) callconv(.c) void;
pub const PfnCreateImageView = *const fn (device: Device, p_create_info: *const ImageViewCreateInfo, p_allocator: ?*const AllocationCallbacks, p_view: *ImageView) callconv(.c) Result;
pub const PfnDestroyImageView = *const fn (device: Device, image_view: ImageView, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnCreateShaderModule = *const fn (device: Device, p_create_info: *const ShaderModuleCreateInfo, p_allocator: ?*const AllocationCallbacks, p_shader_module: *ShaderModule) callconv(.c) Result;
pub const PfnDestroyShaderModule = *const fn (device: Device, shader_module: ShaderModule, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnCreatePipelineCache = *const fn (device: Device, p_create_info: *const PipelineCacheCreateInfo, p_allocator: ?*const AllocationCallbacks, p_pipeline_cache: *PipelineCache) callconv(.c) Result;
pub const PfnDestroyPipelineCache = *const fn (device: Device, pipeline_cache: PipelineCache, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnGetPipelineCacheData = *const fn (device: Device, pipeline_cache: PipelineCache, p_data_size: *usize, p_data: ?*anyopaque) callconv(.c) Result;
pub const PfnMergePipelineCaches = *const fn (device: Device, dst_cache: PipelineCache, src_cache_count: u32, p_src_caches: ?[*]const PipelineCache) callconv(.c) Result;
pub const PfnCreateGraphicsPipelines = *const fn (device: Device, pipeline_cache: PipelineCache, create_info_count: u32, p_create_infos: ?[*]const GraphicsPipelineCreateInfo, p_allocator: ?*const AllocationCallbacks, p_pipelines: ?[*]Pipeline) callconv(.c) Result;
pub const PfnCreateComputePipelines = *const fn (device: Device, pipeline_cache: PipelineCache, create_info_count: u32, p_create_infos: ?[*]const ComputePipelineCreateInfo, p_allocator: ?*const AllocationCallbacks, p_pipelines: ?[*]Pipeline) callconv(.c) Result;
pub const PfnDestroyPipeline = *const fn (device: Device, pipeline: Pipeline, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnCreatePipelineLayout = *const fn (device: Device, p_create_info: *const PipelineLayoutCreateInfo, p_allocator: ?*const AllocationCallbacks, p_pipeline_layout: *PipelineLayout) callconv(.c) Result;
pub const PfnDestroyPipelineLayout = *const fn (device: Device, pipeline_layout: PipelineLayout, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnCreateSampler = *const fn (device: Device, p_create_info: *const SamplerCreateInfo, p_allocator: ?*const AllocationCallbacks, p_sampler: *Sampler) callconv(.c) Result;
pub const PfnDestroySampler = *const fn (device: Device, sampler: Sampler, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnCreateDescriptorSetLayout = *const fn (device: Device, p_create_info: *const DescriptorSetLayoutCreateInfo, p_allocator: ?*const AllocationCallbacks, p_set_layout: *DescriptorSetLayout) callconv(.c) Result;
pub const PfnDestroyDescriptorSetLayout = *const fn (device: Device, descriptor_set_layout: DescriptorSetLayout, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnCreateDescriptorPool = *const fn (device: Device, p_create_info: *const DescriptorPoolCreateInfo, p_allocator: ?*const AllocationCallbacks, p_descriptor_pool: *DescriptorPool) callconv(.c) Result;
pub const PfnDestroyDescriptorPool = *const fn (device: Device, descriptor_pool: DescriptorPool, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnResetDescriptorPool = *const fn (device: Device, descriptor_pool: DescriptorPool, flags: DescriptorPoolResetFlags) callconv(.c) Result;
pub const PfnAllocateDescriptorSets = *const fn (device: Device, p_allocate_info: *const DescriptorSetAllocateInfo, p_descriptor_sets: ?[*]DescriptorSet) callconv(.c) Result;
pub const PfnFreeDescriptorSets = *const fn (device: Device, descriptor_pool: DescriptorPool, descriptor_set_count: u32, p_descriptor_sets: ?[*]const DescriptorSet) callconv(.c) Result;
pub const PfnUpdateDescriptorSets = *const fn (device: Device, descriptor_write_count: u32, p_descriptor_writes: ?[*]const WriteDescriptorSet, descriptor_copy_count: u32, p_descriptor_copies: ?[*]const CopyDescriptorSet) callconv(.c) void;
pub const PfnCreateFramebuffer = *const fn (device: Device, p_create_info: *const FramebufferCreateInfo, p_allocator: ?*const AllocationCallbacks, p_framebuffer: *Framebuffer) callconv(.c) Result;
pub const PfnDestroyFramebuffer = *const fn (device: Device, framebuffer: Framebuffer, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnCreateRenderPass = *const fn (device: Device, p_create_info: *const RenderPassCreateInfo, p_allocator: ?*const AllocationCallbacks, p_render_pass: *RenderPass) callconv(.c) Result;
pub const PfnDestroyRenderPass = *const fn (device: Device, render_pass: RenderPass, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnGetRenderAreaGranularity = *const fn (device: Device, render_pass: RenderPass, p_granularity: *Extent2D) callconv(.c) void;
pub const PfnGetRenderingAreaGranularity = *const fn (device: Device, p_rendering_area_info: *const RenderingAreaInfo, p_granularity: *Extent2D) callconv(.c) void;
pub const PfnCreateCommandPool = *const fn (device: Device, p_create_info: *const CommandPoolCreateInfo, p_allocator: ?*const AllocationCallbacks, p_command_pool: *CommandPool) callconv(.c) Result;
pub const PfnDestroyCommandPool = *const fn (device: Device, command_pool: CommandPool, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnResetCommandPool = *const fn (device: Device, command_pool: CommandPool, flags: CommandPoolResetFlags) callconv(.c) Result;
pub const PfnAllocateCommandBuffers = *const fn (device: Device, p_allocate_info: *const CommandBufferAllocateInfo, p_command_buffers: ?[*]CommandBuffer) callconv(.c) Result;
pub const PfnFreeCommandBuffers = *const fn (device: Device, command_pool: CommandPool, command_buffer_count: u32, p_command_buffers: ?[*]const CommandBuffer) callconv(.c) void;
pub const PfnBeginCommandBuffer = *const fn (command_buffer: CommandBuffer, p_begin_info: *const CommandBufferBeginInfo) callconv(.c) Result;
pub const PfnEndCommandBuffer = *const fn (command_buffer: CommandBuffer) callconv(.c) Result;
pub const PfnResetCommandBuffer = *const fn (command_buffer: CommandBuffer, flags: CommandBufferResetFlags) callconv(.c) Result;
pub const PfnCmdBindPipeline = *const fn (command_buffer: CommandBuffer, pipeline_bind_point: PipelineBindPoint, pipeline: Pipeline) callconv(.c) void;
pub const PfnCmdSetViewport = *const fn (command_buffer: CommandBuffer, first_viewport: u32, viewport_count: u32, p_viewports: ?[*]const Viewport) callconv(.c) void;
pub const PfnCmdSetScissor = *const fn (command_buffer: CommandBuffer, first_scissor: u32, scissor_count: u32, p_scissors: ?[*]const Rect2D) callconv(.c) void;
pub const PfnCmdSetLineWidth = *const fn (command_buffer: CommandBuffer, line_width: f32) callconv(.c) void;
pub const PfnCmdSetDepthBias = *const fn (command_buffer: CommandBuffer, depth_bias_constant_factor: f32, depth_bias_clamp: f32, depth_bias_slope_factor: f32) callconv(.c) void;
pub const PfnCmdSetBlendConstants = *const fn (command_buffer: CommandBuffer, blend_constants: [4]f32) callconv(.c) void;
pub const PfnCmdSetDepthBounds = *const fn (command_buffer: CommandBuffer, min_depth_bounds: f32, max_depth_bounds: f32) callconv(.c) void;
pub const PfnCmdSetStencilCompareMask = *const fn (command_buffer: CommandBuffer, face_mask: StencilFaceFlags, compare_mask: u32) callconv(.c) void;
pub const PfnCmdSetStencilWriteMask = *const fn (command_buffer: CommandBuffer, face_mask: StencilFaceFlags, write_mask: u32) callconv(.c) void;
pub const PfnCmdSetStencilReference = *const fn (command_buffer: CommandBuffer, face_mask: StencilFaceFlags, reference: u32) callconv(.c) void;
pub const PfnCmdBindDescriptorSets = *const fn (command_buffer: CommandBuffer, pipeline_bind_point: PipelineBindPoint, layout: PipelineLayout, first_set: u32, descriptor_set_count: u32, p_descriptor_sets: ?[*]const DescriptorSet, dynamic_offset_count: u32, p_dynamic_offsets: ?[*]const u32) callconv(.c) void;
pub const PfnCmdBindIndexBuffer = *const fn (command_buffer: CommandBuffer, buffer: Buffer, offset: DeviceSize, index_type: IndexType) callconv(.c) void;
pub const PfnCmdBindVertexBuffers = *const fn (command_buffer: CommandBuffer, first_binding: u32, binding_count: u32, p_buffers: ?[*]const Buffer, p_offsets: ?[*]const DeviceSize) callconv(.c) void;
pub const PfnCmdDraw = *const fn (command_buffer: CommandBuffer, vertex_count: u32, instance_count: u32, first_vertex: u32, first_instance: u32) callconv(.c) void;
pub const PfnCmdDrawIndexed = *const fn (command_buffer: CommandBuffer, index_count: u32, instance_count: u32, first_index: u32, vertex_offset: i32, first_instance: u32) callconv(.c) void;
pub const PfnCmdDrawIndirect = *const fn (command_buffer: CommandBuffer, buffer: Buffer, offset: DeviceSize, draw_count: u32, stride: u32) callconv(.c) void;
pub const PfnCmdDrawIndexedIndirect = *const fn (command_buffer: CommandBuffer, buffer: Buffer, offset: DeviceSize, draw_count: u32, stride: u32) callconv(.c) void;
pub const PfnCmdDispatch = *const fn (command_buffer: CommandBuffer, group_count_x: u32, group_count_y: u32, group_count_z: u32) callconv(.c) void;
pub const PfnCmdDispatchIndirect = *const fn (command_buffer: CommandBuffer, buffer: Buffer, offset: DeviceSize) callconv(.c) void;
pub const PfnCmdCopyBuffer = *const fn (command_buffer: CommandBuffer, src_buffer: Buffer, dst_buffer: Buffer, region_count: u32, p_regions: ?[*]const BufferCopy) callconv(.c) void;
pub const PfnCmdCopyImage = *const fn (command_buffer: CommandBuffer, src_image: Image, src_image_layout: ImageLayout, dst_image: Image, dst_image_layout: ImageLayout, region_count: u32, p_regions: ?[*]const ImageCopy) callconv(.c) void;
pub const PfnCmdBlitImage = *const fn (command_buffer: CommandBuffer, src_image: Image, src_image_layout: ImageLayout, dst_image: Image, dst_image_layout: ImageLayout, region_count: u32, p_regions: ?[*]const ImageBlit, filter: Filter) callconv(.c) void;
pub const PfnCmdCopyBufferToImage = *const fn (command_buffer: CommandBuffer, src_buffer: Buffer, dst_image: Image, dst_image_layout: ImageLayout, region_count: u32, p_regions: ?[*]const BufferImageCopy) callconv(.c) void;
pub const PfnCmdCopyImageToBuffer = *const fn (command_buffer: CommandBuffer, src_image: Image, src_image_layout: ImageLayout, dst_buffer: Buffer, region_count: u32, p_regions: ?[*]const BufferImageCopy) callconv(.c) void;
pub const PfnCmdUpdateBuffer = *const fn (command_buffer: CommandBuffer, dst_buffer: Buffer, dst_offset: DeviceSize, data_size: DeviceSize, p_data: ?*const anyopaque) callconv(.c) void;
pub const PfnCmdFillBuffer = *const fn (command_buffer: CommandBuffer, dst_buffer: Buffer, dst_offset: DeviceSize, size: DeviceSize, data: u32) callconv(.c) void;
pub const PfnCmdClearColorImage = *const fn (command_buffer: CommandBuffer, image: Image, image_layout: ImageLayout, p_color: *const ClearColorValue, range_count: u32, p_ranges: ?[*]const ImageSubresourceRange) callconv(.c) void;
pub const PfnCmdClearDepthStencilImage = *const fn (command_buffer: CommandBuffer, image: Image, image_layout: ImageLayout, p_depth_stencil: *const ClearDepthStencilValue, range_count: u32, p_ranges: ?[*]const ImageSubresourceRange) callconv(.c) void;
pub const PfnCmdClearAttachments = *const fn (command_buffer: CommandBuffer, attachment_count: u32, p_attachments: ?[*]const ClearAttachment, rect_count: u32, p_rects: ?[*]const ClearRect) callconv(.c) void;
pub const PfnCmdResolveImage = *const fn (command_buffer: CommandBuffer, src_image: Image, src_image_layout: ImageLayout, dst_image: Image, dst_image_layout: ImageLayout, region_count: u32, p_regions: ?[*]const ImageResolve) callconv(.c) void;
pub const PfnCmdSetEvent = *const fn (command_buffer: CommandBuffer, event: Event, stage_mask: PipelineStageFlags) callconv(.c) void;
pub const PfnCmdResetEvent = *const fn (command_buffer: CommandBuffer, event: Event, stage_mask: PipelineStageFlags) callconv(.c) void;
pub const PfnCmdWaitEvents = *const fn (command_buffer: CommandBuffer, event_count: u32, p_events: ?[*]const Event, src_stage_mask: PipelineStageFlags, dst_stage_mask: PipelineStageFlags, memory_barrier_count: u32, p_memory_barriers: ?[*]const MemoryBarrier, buffer_memory_barrier_count: u32, p_buffer_memory_barriers: ?[*]const BufferMemoryBarrier, image_memory_barrier_count: u32, p_image_memory_barriers: ?[*]const ImageMemoryBarrier) callconv(.c) void;
pub const PfnCmdPipelineBarrier = *const fn (command_buffer: CommandBuffer, src_stage_mask: PipelineStageFlags, dst_stage_mask: PipelineStageFlags, dependency_flags: DependencyFlags, memory_barrier_count: u32, p_memory_barriers: ?[*]const MemoryBarrier, buffer_memory_barrier_count: u32, p_buffer_memory_barriers: ?[*]const BufferMemoryBarrier, image_memory_barrier_count: u32, p_image_memory_barriers: ?[*]const ImageMemoryBarrier) callconv(.c) void;
pub const PfnCmdBeginQuery = *const fn (command_buffer: CommandBuffer, query_pool: QueryPool, query: u32, flags: QueryControlFlags) callconv(.c) void;
pub const PfnCmdEndQuery = *const fn (command_buffer: CommandBuffer, query_pool: QueryPool, query: u32) callconv(.c) void;
pub const PfnCmdResetQueryPool = *const fn (command_buffer: CommandBuffer, query_pool: QueryPool, first_query: u32, query_count: u32) callconv(.c) void;
pub const PfnCmdWriteTimestamp = *const fn (command_buffer: CommandBuffer, pipeline_stage: PipelineStageFlags, query_pool: QueryPool, query: u32) callconv(.c) void;
pub const PfnCmdCopyQueryPoolResults = *const fn (command_buffer: CommandBuffer, query_pool: QueryPool, first_query: u32, query_count: u32, dst_buffer: Buffer, dst_offset: DeviceSize, stride: DeviceSize, flags: QueryResultFlags) callconv(.c) void;
pub const PfnCmdPushConstants = *const fn (command_buffer: CommandBuffer, layout: PipelineLayout, stage_flags: ShaderStageFlags, offset: u32, size: u32, p_values: ?*const anyopaque) callconv(.c) void;
pub const PfnCmdBeginRenderPass = *const fn (command_buffer: CommandBuffer, p_render_pass_begin: *const RenderPassBeginInfo, contents: SubpassContents) callconv(.c) void;
pub const PfnCmdNextSubpass = *const fn (command_buffer: CommandBuffer, contents: SubpassContents) callconv(.c) void;
pub const PfnCmdEndRenderPass = *const fn (command_buffer: CommandBuffer) callconv(.c) void;
pub const PfnCmdExecuteCommands = *const fn (command_buffer: CommandBuffer, command_buffer_count: u32, p_command_buffers: ?[*]const CommandBuffer) callconv(.c) void;
pub const PfnDestroySurfaceKHR = *const fn (instance: Instance, surface: SurfaceKHR, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnGetPhysicalDeviceSurfaceSupportKHR = *const fn (physical_device: PhysicalDevice, queue_family_index: u32, surface: SurfaceKHR, p_supported: *Bool32) callconv(.c) Result;
pub const PfnGetPhysicalDeviceSurfaceCapabilitiesKHR = *const fn (physical_device: PhysicalDevice, surface: SurfaceKHR, p_surface_capabilities: *SurfaceCapabilitiesKHR) callconv(.c) Result;
pub const PfnGetPhysicalDeviceSurfaceFormatsKHR = *const fn (physical_device: PhysicalDevice, surface: SurfaceKHR, p_surface_format_count: *u32, p_surface_formats: ?[*]SurfaceFormatKHR) callconv(.c) Result;
pub const PfnGetPhysicalDeviceSurfacePresentModesKHR = *const fn (physical_device: PhysicalDevice, surface: SurfaceKHR, p_present_mode_count: *u32, p_present_modes: ?[*]PresentModeKHR) callconv(.c) Result;
pub const PfnCreateSwapchainKHR = *const fn (device: Device, p_create_info: *const SwapchainCreateInfoKHR, p_allocator: ?*const AllocationCallbacks, p_swapchain: *SwapchainKHR) callconv(.c) Result;
pub const PfnDestroySwapchainKHR = *const fn (device: Device, swapchain: SwapchainKHR, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnGetSwapchainImagesKHR = *const fn (device: Device, swapchain: SwapchainKHR, p_swapchain_image_count: *u32, p_swapchain_images: ?[*]Image) callconv(.c) Result;
pub const PfnAcquireNextImageKHR = *const fn (device: Device, swapchain: SwapchainKHR, timeout: u64, semaphore: Semaphore, fence: Fence, p_image_index: *u32) callconv(.c) Result;
pub const PfnQueuePresentKHR = *const fn (queue: Queue, p_present_info: *const PresentInfoKHR) callconv(.c) Result;
pub const PfnCreateWin32SurfaceKHR = *const fn (instance: Instance, p_create_info: *const Win32SurfaceCreateInfoKHR, p_allocator: ?*const AllocationCallbacks, p_surface: *SurfaceKHR) callconv(.c) Result;
pub const PfnGetPhysicalDeviceWin32PresentationSupportKHR = *const fn (physical_device: PhysicalDevice, queue_family_index: u32) callconv(.c) Bool32;
pub const PfnGetPhysicalDeviceFeatures2 = *const fn (physical_device: PhysicalDevice, p_features: *PhysicalDeviceFeatures2) callconv(.c) void;
pub const PfnGetPhysicalDeviceProperties2 = *const fn (physical_device: PhysicalDevice, p_properties: *PhysicalDeviceProperties2) callconv(.c) void;
pub const PfnGetPhysicalDeviceFormatProperties2 = *const fn (physical_device: PhysicalDevice, format: Format, p_format_properties: *FormatProperties2) callconv(.c) void;
pub const PfnGetPhysicalDeviceImageFormatProperties2 = *const fn (physical_device: PhysicalDevice, p_image_format_info: *const PhysicalDeviceImageFormatInfo2, p_image_format_properties: *ImageFormatProperties2) callconv(.c) Result;
pub const PfnGetPhysicalDeviceQueueFamilyProperties2 = *const fn (physical_device: PhysicalDevice, p_queue_family_property_count: *u32, p_queue_family_properties: ?[*]QueueFamilyProperties2) callconv(.c) void;
pub const PfnGetPhysicalDeviceMemoryProperties2 = *const fn (physical_device: PhysicalDevice, p_memory_properties: *PhysicalDeviceMemoryProperties2) callconv(.c) void;
pub const PfnGetPhysicalDeviceSparseImageFormatProperties2 = *const fn (physical_device: PhysicalDevice, p_format_info: *const PhysicalDeviceSparseImageFormatInfo2, p_property_count: *u32, p_properties: ?[*]SparseImageFormatProperties2) callconv(.c) void;
pub const PfnCmdPushDescriptorSet = *const fn (command_buffer: CommandBuffer, pipeline_bind_point: PipelineBindPoint, layout: PipelineLayout, set: u32, descriptor_write_count: u32, p_descriptor_writes: ?[*]const WriteDescriptorSet) callconv(.c) void;
pub const PfnTrimCommandPool = *const fn (device: Device, command_pool: CommandPool, flags: CommandPoolTrimFlags) callconv(.c) void;
pub const PfnGetPhysicalDeviceExternalBufferProperties = *const fn (physical_device: PhysicalDevice, p_external_buffer_info: *const PhysicalDeviceExternalBufferInfo, p_external_buffer_properties: *ExternalBufferProperties) callconv(.c) void;
pub const PfnGetPhysicalDeviceExternalSemaphoreProperties = *const fn (physical_device: PhysicalDevice, p_external_semaphore_info: *const PhysicalDeviceExternalSemaphoreInfo, p_external_semaphore_properties: *ExternalSemaphoreProperties) callconv(.c) void;
pub const PfnGetPhysicalDeviceExternalFenceProperties = *const fn (physical_device: PhysicalDevice, p_external_fence_info: *const PhysicalDeviceExternalFenceInfo, p_external_fence_properties: *ExternalFenceProperties) callconv(.c) void;
pub const PfnEnumeratePhysicalDeviceGroups = *const fn (instance: Instance, p_physical_device_group_count: *u32, p_physical_device_group_properties: ?[*]PhysicalDeviceGroupProperties) callconv(.c) Result;
pub const PfnGetDeviceGroupPeerMemoryFeatures = *const fn (device: Device, heap_index: u32, local_device_index: u32, remote_device_index: u32, p_peer_memory_features: *PeerMemoryFeatureFlags) callconv(.c) void;
pub const PfnBindBufferMemory2 = *const fn (device: Device, bind_info_count: u32, p_bind_infos: ?[*]const BindBufferMemoryInfo) callconv(.c) Result;
pub const PfnBindImageMemory2 = *const fn (device: Device, bind_info_count: u32, p_bind_infos: ?[*]const BindImageMemoryInfo) callconv(.c) Result;
pub const PfnCmdSetDeviceMask = *const fn (command_buffer: CommandBuffer, device_mask: u32) callconv(.c) void;
pub const PfnGetDeviceGroupPresentCapabilitiesKHR = *const fn (device: Device, p_device_group_present_capabilities: *DeviceGroupPresentCapabilitiesKHR) callconv(.c) Result;
pub const PfnGetDeviceGroupSurfacePresentModesKHR = *const fn (device: Device, surface: SurfaceKHR, p_modes: *DeviceGroupPresentModeFlagsKHR) callconv(.c) Result;
pub const PfnAcquireNextImage2KHR = *const fn (device: Device, p_acquire_info: *const AcquireNextImageInfoKHR, p_image_index: *u32) callconv(.c) Result;
pub const PfnCmdDispatchBase = *const fn (command_buffer: CommandBuffer, base_group_x: u32, base_group_y: u32, base_group_z: u32, group_count_x: u32, group_count_y: u32, group_count_z: u32) callconv(.c) void;
pub const PfnGetPhysicalDevicePresentRectanglesKHR = *const fn (physical_device: PhysicalDevice, surface: SurfaceKHR, p_rect_count: *u32, p_rects: ?[*]Rect2D) callconv(.c) Result;
pub const PfnCreateDescriptorUpdateTemplate = *const fn (device: Device, p_create_info: *const DescriptorUpdateTemplateCreateInfo, p_allocator: ?*const AllocationCallbacks, p_descriptor_update_template: *DescriptorUpdateTemplate) callconv(.c) Result;
pub const PfnDestroyDescriptorUpdateTemplate = *const fn (device: Device, descriptor_update_template: DescriptorUpdateTemplate, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnUpdateDescriptorSetWithTemplate = *const fn (device: Device, descriptor_set: DescriptorSet, descriptor_update_template: DescriptorUpdateTemplate, p_data: *const anyopaque) callconv(.c) void;
pub const PfnCmdPushDescriptorSetWithTemplate = *const fn (command_buffer: CommandBuffer, descriptor_update_template: DescriptorUpdateTemplate, layout: PipelineLayout, set: u32, p_data: *const anyopaque) callconv(.c) void;
pub const PfnGetPhysicalDeviceSurfaceCapabilities2KHR = *const fn (physical_device: PhysicalDevice, p_surface_info: *const PhysicalDeviceSurfaceInfo2KHR, p_surface_capabilities: *SurfaceCapabilities2KHR) callconv(.c) Result;
pub const PfnGetPhysicalDeviceSurfaceFormats2KHR = *const fn (physical_device: PhysicalDevice, p_surface_info: *const PhysicalDeviceSurfaceInfo2KHR, p_surface_format_count: *u32, p_surface_formats: ?[*]SurfaceFormat2KHR) callconv(.c) Result;
pub const PfnGetBufferMemoryRequirements2 = *const fn (device: Device, p_info: *const BufferMemoryRequirementsInfo2, p_memory_requirements: *MemoryRequirements2) callconv(.c) void;
pub const PfnGetImageMemoryRequirements2 = *const fn (device: Device, p_info: *const ImageMemoryRequirementsInfo2, p_memory_requirements: *MemoryRequirements2) callconv(.c) void;
pub const PfnGetImageSparseMemoryRequirements2 = *const fn (device: Device, p_info: *const ImageSparseMemoryRequirementsInfo2, p_sparse_memory_requirement_count: *u32, p_sparse_memory_requirements: ?[*]SparseImageMemoryRequirements2) callconv(.c) void;
pub const PfnGetDeviceBufferMemoryRequirements = *const fn (device: Device, p_info: *const DeviceBufferMemoryRequirements, p_memory_requirements: *MemoryRequirements2) callconv(.c) void;
pub const PfnGetDeviceImageMemoryRequirements = *const fn (device: Device, p_info: *const DeviceImageMemoryRequirements, p_memory_requirements: *MemoryRequirements2) callconv(.c) void;
pub const PfnGetDeviceImageSparseMemoryRequirements = *const fn (device: Device, p_info: *const DeviceImageMemoryRequirements, p_sparse_memory_requirement_count: *u32, p_sparse_memory_requirements: ?[*]SparseImageMemoryRequirements2) callconv(.c) void;
pub const PfnCreateSamplerYcbcrConversion = *const fn (device: Device, p_create_info: *const SamplerYcbcrConversionCreateInfo, p_allocator: ?*const AllocationCallbacks, p_ycbcr_conversion: *SamplerYcbcrConversion) callconv(.c) Result;
pub const PfnDestroySamplerYcbcrConversion = *const fn (device: Device, ycbcr_conversion: SamplerYcbcrConversion, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnGetDeviceQueue2 = *const fn (device: Device, p_queue_info: *const DeviceQueueInfo2, p_queue: *Queue) callconv(.c) void;
pub const PfnGetDescriptorSetLayoutSupport = *const fn (device: Device, p_create_info: *const DescriptorSetLayoutCreateInfo, p_support: *DescriptorSetLayoutSupport) callconv(.c) void;
pub const PfnGetPhysicalDeviceCalibrateableTimeDomainsKHR = *const fn (physical_device: PhysicalDevice, p_time_domain_count: *u32, p_time_domains: ?[*]TimeDomainKHR) callconv(.c) Result;
pub const PfnGetCalibratedTimestampsKHR = *const fn (device: Device, timestamp_count: u32, p_timestamp_infos: ?[*]const CalibratedTimestampInfoKHR, p_timestamps: ?[*]u64, p_max_deviation: *u64) callconv(.c) Result;
pub const PfnSetDebugUtilsObjectNameEXT = *const fn (device: Device, p_name_info: *const DebugUtilsObjectNameInfoEXT) callconv(.c) Result;
pub const PfnSetDebugUtilsObjectTagEXT = *const fn (device: Device, p_tag_info: *const DebugUtilsObjectTagInfoEXT) callconv(.c) Result;
pub const PfnQueueBeginDebugUtilsLabelEXT = *const fn (queue: Queue, p_label_info: *const DebugUtilsLabelEXT) callconv(.c) void;
pub const PfnQueueEndDebugUtilsLabelEXT = *const fn (queue: Queue) callconv(.c) void;
pub const PfnQueueInsertDebugUtilsLabelEXT = *const fn (queue: Queue, p_label_info: *const DebugUtilsLabelEXT) callconv(.c) void;
pub const PfnCmdBeginDebugUtilsLabelEXT = *const fn (command_buffer: CommandBuffer, p_label_info: *const DebugUtilsLabelEXT) callconv(.c) void;
pub const PfnCmdEndDebugUtilsLabelEXT = *const fn (command_buffer: CommandBuffer) callconv(.c) void;
pub const PfnCmdInsertDebugUtilsLabelEXT = *const fn (command_buffer: CommandBuffer, p_label_info: *const DebugUtilsLabelEXT) callconv(.c) void;
pub const PfnCreateDebugUtilsMessengerEXT = *const fn (instance: Instance, p_create_info: *const DebugUtilsMessengerCreateInfoEXT, p_allocator: ?*const AllocationCallbacks, p_messenger: *DebugUtilsMessengerEXT) callconv(.c) Result;
pub const PfnDestroyDebugUtilsMessengerEXT = *const fn (instance: Instance, messenger: DebugUtilsMessengerEXT, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnSubmitDebugUtilsMessageEXT = *const fn (instance: Instance, message_severity: DebugUtilsMessageSeverityFlagsEXT, message_types: DebugUtilsMessageTypeFlagsEXT, p_callback_data: *const DebugUtilsMessengerCallbackDataEXT) callconv(.c) void;
pub const PfnCreateRenderPass2 = *const fn (device: Device, p_create_info: *const RenderPassCreateInfo2, p_allocator: ?*const AllocationCallbacks, p_render_pass: *RenderPass) callconv(.c) Result;
pub const PfnCmdBeginRenderPass2 = *const fn (command_buffer: CommandBuffer, p_render_pass_begin: *const RenderPassBeginInfo, p_subpass_begin_info: *const SubpassBeginInfo) callconv(.c) void;
pub const PfnCmdNextSubpass2 = *const fn (command_buffer: CommandBuffer, p_subpass_begin_info: *const SubpassBeginInfo, p_subpass_end_info: *const SubpassEndInfo) callconv(.c) void;
pub const PfnCmdEndRenderPass2 = *const fn (command_buffer: CommandBuffer, p_subpass_end_info: *const SubpassEndInfo) callconv(.c) void;
pub const PfnGetSemaphoreCounterValue = *const fn (device: Device, semaphore: Semaphore, p_value: *u64) callconv(.c) Result;
pub const PfnWaitSemaphores = *const fn (device: Device, p_wait_info: *const SemaphoreWaitInfo, timeout: u64) callconv(.c) Result;
pub const PfnSignalSemaphore = *const fn (device: Device, p_signal_info: *const SemaphoreSignalInfo) callconv(.c) Result;
pub const PfnCmdDrawIndirectCount = *const fn (command_buffer: CommandBuffer, buffer: Buffer, offset: DeviceSize, count_buffer: Buffer, count_buffer_offset: DeviceSize, max_draw_count: u32, stride: u32) callconv(.c) void;
pub const PfnCmdDrawIndexedIndirectCount = *const fn (command_buffer: CommandBuffer, buffer: Buffer, offset: DeviceSize, count_buffer: Buffer, count_buffer_offset: DeviceSize, max_draw_count: u32, stride: u32) callconv(.c) void;
pub const PfnCmdDrawMeshTasksEXT = *const fn (command_buffer: CommandBuffer, group_count_x: u32, group_count_y: u32, group_count_z: u32) callconv(.c) void;
pub const PfnCmdDrawMeshTasksIndirectEXT = *const fn (command_buffer: CommandBuffer, buffer: Buffer, offset: DeviceSize, draw_count: u32, stride: u32) callconv(.c) void;
pub const PfnCmdDrawMeshTasksIndirectCountEXT = *const fn (command_buffer: CommandBuffer, buffer: Buffer, offset: DeviceSize, count_buffer: Buffer, count_buffer_offset: DeviceSize, max_draw_count: u32, stride: u32) callconv(.c) void;
pub const PfnDestroyAccelerationStructureKHR = *const fn (device: Device, acceleration_structure: AccelerationStructureKHR, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnCmdCopyAccelerationStructureKHR = *const fn (command_buffer: CommandBuffer, p_info: *const CopyAccelerationStructureInfoKHR) callconv(.c) void;
pub const PfnCopyAccelerationStructureKHR = *const fn (device: Device, deferred_operation: DeferredOperationKHR, p_info: *const CopyAccelerationStructureInfoKHR) callconv(.c) Result;
pub const PfnCmdCopyAccelerationStructureToMemoryKHR = *const fn (command_buffer: CommandBuffer, p_info: *const CopyAccelerationStructureToMemoryInfoKHR) callconv(.c) void;
pub const PfnCopyAccelerationStructureToMemoryKHR = *const fn (device: Device, deferred_operation: DeferredOperationKHR, p_info: *const CopyAccelerationStructureToMemoryInfoKHR) callconv(.c) Result;
pub const PfnCmdCopyMemoryToAccelerationStructureKHR = *const fn (command_buffer: CommandBuffer, p_info: *const CopyMemoryToAccelerationStructureInfoKHR) callconv(.c) void;
pub const PfnCopyMemoryToAccelerationStructureKHR = *const fn (device: Device, deferred_operation: DeferredOperationKHR, p_info: *const CopyMemoryToAccelerationStructureInfoKHR) callconv(.c) Result;
pub const PfnCmdWriteAccelerationStructuresPropertiesKHR = *const fn (command_buffer: CommandBuffer, acceleration_structure_count: u32, p_acceleration_structures: ?[*]const AccelerationStructureKHR, query_type: QueryType, query_pool: QueryPool, first_query: u32) callconv(.c) void;
pub const PfnWriteAccelerationStructuresPropertiesKHR = *const fn (device: Device, acceleration_structure_count: u32, p_acceleration_structures: ?[*]const AccelerationStructureKHR, query_type: QueryType, data_size: usize, p_data: ?*anyopaque, stride: usize) callconv(.c) Result;
pub const PfnGetDeviceAccelerationStructureCompatibilityKHR = *const fn (device: Device, p_version_info: *const AccelerationStructureVersionInfoKHR, p_compatibility: *AccelerationStructureCompatibilityKHR) callconv(.c) void;
pub const PfnGetBufferOpaqueCaptureAddress = *const fn (device: Device, p_info: *const BufferDeviceAddressInfo) callconv(.c) u64;
pub const PfnGetBufferDeviceAddress = *const fn (device: Device, p_info: *const BufferDeviceAddressInfo) callconv(.c) DeviceAddress;
pub const PfnGetDeviceMemoryOpaqueCaptureAddress = *const fn (device: Device, p_info: *const DeviceMemoryOpaqueCaptureAddressInfo) callconv(.c) u64;
pub const PfnCmdSetLineStipple = *const fn (command_buffer: CommandBuffer, line_stipple_factor: u32, line_stipple_pattern: u16) callconv(.c) void;
pub const PfnGetPhysicalDeviceToolProperties = *const fn (physical_device: PhysicalDevice, p_tool_count: *u32, p_tool_properties: ?[*]PhysicalDeviceToolProperties) callconv(.c) Result;
pub const PfnCreateAccelerationStructureKHR = *const fn (device: Device, p_create_info: *const AccelerationStructureCreateInfoKHR, p_allocator: ?*const AllocationCallbacks, p_acceleration_structure: *AccelerationStructureKHR) callconv(.c) Result;
pub const PfnCmdBuildAccelerationStructuresKHR = *const fn (command_buffer: CommandBuffer, info_count: u32, p_infos: ?[*]const AccelerationStructureBuildGeometryInfoKHR, pp_build_range_infos: ?[*]const *const AccelerationStructureBuildRangeInfoKHR) callconv(.c) void;
pub const PfnCmdBuildAccelerationStructuresIndirectKHR = *const fn (command_buffer: CommandBuffer, info_count: u32, p_infos: ?[*]const AccelerationStructureBuildGeometryInfoKHR, p_indirect_device_addresses: ?[*]const DeviceAddress, p_indirect_strides: ?[*]const u32, pp_max_primitive_counts: ?[*]const *const u32) callconv(.c) void;
pub const PfnBuildAccelerationStructuresKHR = *const fn (device: Device, deferred_operation: DeferredOperationKHR, info_count: u32, p_infos: ?[*]const AccelerationStructureBuildGeometryInfoKHR, pp_build_range_infos: ?[*]const *const AccelerationStructureBuildRangeInfoKHR) callconv(.c) Result;
pub const PfnGetAccelerationStructureDeviceAddressKHR = *const fn (device: Device, p_info: *const AccelerationStructureDeviceAddressInfoKHR) callconv(.c) DeviceAddress;
pub const PfnCreateDeferredOperationKHR = *const fn (device: Device, p_allocator: ?*const AllocationCallbacks, p_deferred_operation: *DeferredOperationKHR) callconv(.c) Result;
pub const PfnDestroyDeferredOperationKHR = *const fn (device: Device, operation: DeferredOperationKHR, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnGetDeferredOperationMaxConcurrencyKHR = *const fn (device: Device, operation: DeferredOperationKHR) callconv(.c) u32;
pub const PfnGetDeferredOperationResultKHR = *const fn (device: Device, operation: DeferredOperationKHR) callconv(.c) Result;
pub const PfnDeferredOperationJoinKHR = *const fn (device: Device, operation: DeferredOperationKHR) callconv(.c) Result;
pub const PfnCmdSetCullMode = *const fn (command_buffer: CommandBuffer, cull_mode: CullModeFlags) callconv(.c) void;
pub const PfnCmdSetFrontFace = *const fn (command_buffer: CommandBuffer, front_face: FrontFace) callconv(.c) void;
pub const PfnCmdSetPrimitiveTopology = *const fn (command_buffer: CommandBuffer, primitive_topology: PrimitiveTopology) callconv(.c) void;
pub const PfnCmdSetViewportWithCount = *const fn (command_buffer: CommandBuffer, viewport_count: u32, p_viewports: ?[*]const Viewport) callconv(.c) void;
pub const PfnCmdSetScissorWithCount = *const fn (command_buffer: CommandBuffer, scissor_count: u32, p_scissors: ?[*]const Rect2D) callconv(.c) void;
pub const PfnCmdBindIndexBuffer2 = *const fn (command_buffer: CommandBuffer, buffer: Buffer, offset: DeviceSize, size: DeviceSize, index_type: IndexType) callconv(.c) void;
pub const PfnCmdBindVertexBuffers2 = *const fn (command_buffer: CommandBuffer, first_binding: u32, binding_count: u32, p_buffers: ?[*]const Buffer, p_offsets: ?[*]const DeviceSize, p_sizes: ?[*]const DeviceSize, p_strides: ?[*]const DeviceSize) callconv(.c) void;
pub const PfnCmdSetDepthTestEnable = *const fn (command_buffer: CommandBuffer, depth_test_enable: Bool32) callconv(.c) void;
pub const PfnCmdSetDepthWriteEnable = *const fn (command_buffer: CommandBuffer, depth_write_enable: Bool32) callconv(.c) void;
pub const PfnCmdSetDepthCompareOp = *const fn (command_buffer: CommandBuffer, depth_compare_op: CompareOp) callconv(.c) void;
pub const PfnCmdSetDepthBoundsTestEnable = *const fn (command_buffer: CommandBuffer, depth_bounds_test_enable: Bool32) callconv(.c) void;
pub const PfnCmdSetStencilTestEnable = *const fn (command_buffer: CommandBuffer, stencil_test_enable: Bool32) callconv(.c) void;
pub const PfnCmdSetStencilOp = *const fn (command_buffer: CommandBuffer, face_mask: StencilFaceFlags, fail_op: StencilOp, pass_op: StencilOp, depth_fail_op: StencilOp, compare_op: CompareOp) callconv(.c) void;
pub const PfnCmdSetRasterizerDiscardEnable = *const fn (command_buffer: CommandBuffer, rasterizer_discard_enable: Bool32) callconv(.c) void;
pub const PfnCmdSetDepthBiasEnable = *const fn (command_buffer: CommandBuffer, depth_bias_enable: Bool32) callconv(.c) void;
pub const PfnCmdSetPrimitiveRestartEnable = *const fn (command_buffer: CommandBuffer, primitive_restart_enable: Bool32) callconv(.c) void;
pub const PfnCreatePrivateDataSlot = *const fn (device: Device, p_create_info: *const PrivateDataSlotCreateInfo, p_allocator: ?*const AllocationCallbacks, p_private_data_slot: *PrivateDataSlot) callconv(.c) Result;
pub const PfnDestroyPrivateDataSlot = *const fn (device: Device, private_data_slot: PrivateDataSlot, p_allocator: ?*const AllocationCallbacks) callconv(.c) void;
pub const PfnSetPrivateData = *const fn (device: Device, object_type: ObjectType, object_handle: u64, private_data_slot: PrivateDataSlot, data: u64) callconv(.c) Result;
pub const PfnGetPrivateData = *const fn (device: Device, object_type: ObjectType, object_handle: u64, private_data_slot: PrivateDataSlot, p_data: *u64) callconv(.c) void;
pub const PfnCmdCopyBuffer2 = *const fn (command_buffer: CommandBuffer, p_copy_buffer_info: *const CopyBufferInfo2) callconv(.c) void;
pub const PfnCmdCopyImage2 = *const fn (command_buffer: CommandBuffer, p_copy_image_info: *const CopyImageInfo2) callconv(.c) void;
pub const PfnCmdBlitImage2 = *const fn (command_buffer: CommandBuffer, p_blit_image_info: *const BlitImageInfo2) callconv(.c) void;
pub const PfnCmdCopyBufferToImage2 = *const fn (command_buffer: CommandBuffer, p_copy_buffer_to_image_info: *const CopyBufferToImageInfo2) callconv(.c) void;
pub const PfnCmdCopyImageToBuffer2 = *const fn (command_buffer: CommandBuffer, p_copy_image_to_buffer_info: *const CopyImageToBufferInfo2) callconv(.c) void;
pub const PfnCmdResolveImage2 = *const fn (command_buffer: CommandBuffer, p_resolve_image_info: *const ResolveImageInfo2) callconv(.c) void;
pub const PfnGetAccelerationStructureBuildSizesKHR = *const fn (device: Device, build_type: AccelerationStructureBuildTypeKHR, p_build_info: *const AccelerationStructureBuildGeometryInfoKHR, p_max_primitive_counts: ?[*]const u32, p_size_info: *AccelerationStructureBuildSizesInfoKHR) callconv(.c) void;
pub const PfnCmdSetEvent2 = *const fn (command_buffer: CommandBuffer, event: Event, p_dependency_info: *const DependencyInfo) callconv(.c) void;
pub const PfnCmdResetEvent2 = *const fn (command_buffer: CommandBuffer, event: Event, stage_mask: PipelineStageFlags2) callconv(.c) void;
pub const PfnCmdWaitEvents2 = *const fn (command_buffer: CommandBuffer, event_count: u32, p_events: ?[*]const Event, p_dependency_infos: ?[*]const DependencyInfo) callconv(.c) void;
pub const PfnCmdPipelineBarrier2 = *const fn (command_buffer: CommandBuffer, p_dependency_info: *const DependencyInfo) callconv(.c) void;
pub const PfnQueueSubmit2 = *const fn (queue: Queue, submit_count: u32, p_submits: ?[*]const SubmitInfo2, fence: Fence) callconv(.c) Result;
pub const PfnCmdWriteTimestamp2 = *const fn (command_buffer: CommandBuffer, stage: PipelineStageFlags2, query_pool: QueryPool, query: u32) callconv(.c) void;
pub const PfnCopyMemoryToImage = *const fn (device: Device, p_copy_memory_to_image_info: *const CopyMemoryToImageInfo) callconv(.c) Result;
pub const PfnCopyImageToMemory = *const fn (device: Device, p_copy_image_to_memory_info: *const CopyImageToMemoryInfo) callconv(.c) Result;
pub const PfnCopyImageToImage = *const fn (device: Device, p_copy_image_to_image_info: *const CopyImageToImageInfo) callconv(.c) Result;
pub const PfnTransitionImageLayout = *const fn (device: Device, transition_count: u32, p_transitions: ?[*]const HostImageLayoutTransitionInfo) callconv(.c) Result;
pub const PfnGetDescriptorSetLayoutSizeEXT = *const fn (device: Device, layout: DescriptorSetLayout, p_layout_size_in_bytes: *DeviceSize) callconv(.c) void;
pub const PfnGetDescriptorSetLayoutBindingOffsetEXT = *const fn (device: Device, layout: DescriptorSetLayout, binding: u32, p_offset: *DeviceSize) callconv(.c) void;
pub const PfnGetDescriptorEXT = *const fn (device: Device, p_descriptor_info: *const DescriptorGetInfoEXT, data_size: usize, p_descriptor: ?*anyopaque) callconv(.c) void;
pub const PfnCmdBindDescriptorBuffersEXT = *const fn (command_buffer: CommandBuffer, buffer_count: u32, p_binding_infos: ?[*]const DescriptorBufferBindingInfoEXT) callconv(.c) void;
pub const PfnCmdSetDescriptorBufferOffsetsEXT = *const fn (command_buffer: CommandBuffer, pipeline_bind_point: PipelineBindPoint, layout: PipelineLayout, first_set: u32, set_count: u32, p_buffer_indices: ?[*]const u32, p_offsets: ?[*]const DeviceSize) callconv(.c) void;
pub const PfnCmdBindDescriptorBufferEmbeddedSamplersEXT = *const fn (command_buffer: CommandBuffer, pipeline_bind_point: PipelineBindPoint, layout: PipelineLayout, set: u32) callconv(.c) void;
pub const PfnGetBufferOpaqueCaptureDescriptorDataEXT = *const fn (device: Device, p_info: *const BufferCaptureDescriptorDataInfoEXT, p_data: *anyopaque) callconv(.c) Result;
pub const PfnGetImageOpaqueCaptureDescriptorDataEXT = *const fn (device: Device, p_info: *const ImageCaptureDescriptorDataInfoEXT, p_data: *anyopaque) callconv(.c) Result;
pub const PfnGetImageViewOpaqueCaptureDescriptorDataEXT = *const fn (device: Device, p_info: *const ImageViewCaptureDescriptorDataInfoEXT, p_data: *anyopaque) callconv(.c) Result;
pub const PfnGetSamplerOpaqueCaptureDescriptorDataEXT = *const fn (device: Device, p_info: *const SamplerCaptureDescriptorDataInfoEXT, p_data: *anyopaque) callconv(.c) Result;
pub const PfnGetAccelerationStructureOpaqueCaptureDescriptorDataEXT = *const fn (device: Device, p_info: *const AccelerationStructureCaptureDescriptorDataInfoEXT, p_data: *anyopaque) callconv(.c) Result;
pub const PfnSetDeviceMemoryPriorityEXT = *const fn (device: Device, memory: DeviceMemory, priority: f32) callconv(.c) void;
pub const PfnWaitForPresent2KHR = *const fn (device: Device, swapchain: SwapchainKHR, p_present_wait2_info: *const PresentWait2InfoKHR) callconv(.c) Result;
pub const PfnCmdBeginRendering = *const fn (command_buffer: CommandBuffer, p_rendering_info: *const RenderingInfo) callconv(.c) void;
pub const PfnCmdEndRendering = *const fn (command_buffer: CommandBuffer) callconv(.c) void;
pub const PfnGetImageSubresourceLayout2 = *const fn (device: Device, image: Image, p_subresource: *const ImageSubresource2, p_layout: *SubresourceLayout2) callconv(.c) void;
pub const PfnReleaseSwapchainImagesKHR = *const fn (device: Device, p_release_info: *const ReleaseSwapchainImagesInfoKHR) callconv(.c) Result;
pub const PfnGetDeviceImageSubresourceLayout = *const fn (device: Device, p_info: *const DeviceImageSubresourceInfo, p_layout: *SubresourceLayout2) callconv(.c) void;
pub const PfnMapMemory2 = *const fn (device: Device, p_memory_map_info: *const MemoryMapInfo, pp_data: *?*anyopaque) callconv(.c) Result;
pub const PfnUnmapMemory2 = *const fn (device: Device, p_memory_unmap_info: *const MemoryUnmapInfo) callconv(.c) Result;
pub const PfnCmdBindDescriptorSets2 = *const fn (command_buffer: CommandBuffer, p_bind_descriptor_sets_info: *const BindDescriptorSetsInfo) callconv(.c) void;
pub const PfnCmdPushConstants2 = *const fn (command_buffer: CommandBuffer, p_push_constants_info: *const PushConstantsInfo) callconv(.c) void;
pub const PfnCmdPushDescriptorSet2 = *const fn (command_buffer: CommandBuffer, p_push_descriptor_set_info: *const PushDescriptorSetInfo) callconv(.c) void;
pub const PfnCmdPushDescriptorSetWithTemplate2 = *const fn (command_buffer: CommandBuffer, p_push_descriptor_set_with_template_info: *const PushDescriptorSetWithTemplateInfo) callconv(.c) void;
pub const PfnCmdSetRenderingAttachmentLocations = *const fn (command_buffer: CommandBuffer, p_location_info: *const RenderingAttachmentLocationInfo) callconv(.c) void;
pub const PfnCmdSetRenderingInputAttachmentIndices = *const fn (command_buffer: CommandBuffer, p_input_attachment_index_info: *const RenderingInputAttachmentIndexInfo) callconv(.c) void;
pub const PfnWriteSamplerDescriptorsEXT = *const fn (device: Device, sampler_count: u32, p_samplers: ?[*]const SamplerCreateInfo, p_descriptors: ?[*]const HostAddressRangeEXT) callconv(.c) Result;
pub const PfnWriteResourceDescriptorsEXT = *const fn (device: Device, resource_count: u32, p_resources: ?[*]const ResourceDescriptorInfoEXT, p_descriptors: ?[*]const HostAddressRangeEXT) callconv(.c) Result;
pub const PfnCmdBindSamplerHeapEXT = *const fn (command_buffer: CommandBuffer, p_bind_info: *const BindHeapInfoEXT) callconv(.c) void;
pub const PfnCmdBindResourceHeapEXT = *const fn (command_buffer: CommandBuffer, p_bind_info: *const BindHeapInfoEXT) callconv(.c) void;
pub const PfnCmdPushDataEXT = *const fn (command_buffer: CommandBuffer, p_push_data_info: *const PushDataInfoEXT) callconv(.c) void;
pub const PfnGetImageOpaqueCaptureDataEXT = *const fn (device: Device, image_count: u32, p_images: ?[*]const Image, p_datas: ?[*]HostAddressRangeEXT) callconv(.c) Result;
pub const PfnGetPhysicalDeviceDescriptorSizeEXT = *const fn (physical_device: PhysicalDevice, descriptor_type: DescriptorType) callconv(.c) DeviceSize;

/// 不需要实例的命令（建实例、查实例扩展和层）；扩展的命令是可空的（没开那个扩展时为 null）
pub const BaseDispatch = struct {
    createInstance: PfnCreateInstance,
    enumerateInstanceVersion: PfnEnumerateInstanceVersion,
    enumerateInstanceLayerProperties: PfnEnumerateInstanceLayerProperties,
    enumerateInstanceExtensionProperties: PfnEnumerateInstanceExtensionProperties,
};

/// 实例和物理设备的命令；扩展的命令是可空的（没开那个扩展时为 null）
pub const InstanceDispatch = struct {
    destroyInstance: PfnDestroyInstance,
    enumeratePhysicalDevices: PfnEnumeratePhysicalDevices,
    getDeviceProcAddr: PfnGetDeviceProcAddr,
    getPhysicalDeviceProperties: PfnGetPhysicalDeviceProperties,
    getPhysicalDeviceQueueFamilyProperties: PfnGetPhysicalDeviceQueueFamilyProperties,
    getPhysicalDeviceMemoryProperties: PfnGetPhysicalDeviceMemoryProperties,
    getPhysicalDeviceFeatures: PfnGetPhysicalDeviceFeatures,
    getPhysicalDeviceFormatProperties: PfnGetPhysicalDeviceFormatProperties,
    getPhysicalDeviceImageFormatProperties: PfnGetPhysicalDeviceImageFormatProperties,
    createDevice: PfnCreateDevice,
    enumerateDeviceLayerProperties: PfnEnumerateDeviceLayerProperties,
    enumerateDeviceExtensionProperties: PfnEnumerateDeviceExtensionProperties,
    getPhysicalDeviceSparseImageFormatProperties: PfnGetPhysicalDeviceSparseImageFormatProperties,
    destroySurfaceKHR: ?PfnDestroySurfaceKHR = null,
    getPhysicalDeviceSurfaceSupportKHR: ?PfnGetPhysicalDeviceSurfaceSupportKHR = null,
    getPhysicalDeviceSurfaceCapabilitiesKHR: ?PfnGetPhysicalDeviceSurfaceCapabilitiesKHR = null,
    getPhysicalDeviceSurfaceFormatsKHR: ?PfnGetPhysicalDeviceSurfaceFormatsKHR = null,
    getPhysicalDeviceSurfacePresentModesKHR: ?PfnGetPhysicalDeviceSurfacePresentModesKHR = null,
    createWin32SurfaceKHR: ?PfnCreateWin32SurfaceKHR = null,
    getPhysicalDeviceWin32PresentationSupportKHR: ?PfnGetPhysicalDeviceWin32PresentationSupportKHR = null,
    getPhysicalDeviceFeatures2: PfnGetPhysicalDeviceFeatures2,
    getPhysicalDeviceProperties2: PfnGetPhysicalDeviceProperties2,
    getPhysicalDeviceFormatProperties2: PfnGetPhysicalDeviceFormatProperties2,
    getPhysicalDeviceImageFormatProperties2: PfnGetPhysicalDeviceImageFormatProperties2,
    getPhysicalDeviceQueueFamilyProperties2: PfnGetPhysicalDeviceQueueFamilyProperties2,
    getPhysicalDeviceMemoryProperties2: PfnGetPhysicalDeviceMemoryProperties2,
    getPhysicalDeviceSparseImageFormatProperties2: PfnGetPhysicalDeviceSparseImageFormatProperties2,
    getPhysicalDeviceExternalBufferProperties: PfnGetPhysicalDeviceExternalBufferProperties,
    getPhysicalDeviceExternalSemaphoreProperties: PfnGetPhysicalDeviceExternalSemaphoreProperties,
    getPhysicalDeviceExternalFenceProperties: PfnGetPhysicalDeviceExternalFenceProperties,
    enumeratePhysicalDeviceGroups: PfnEnumeratePhysicalDeviceGroups,
    getPhysicalDevicePresentRectanglesKHR: ?PfnGetPhysicalDevicePresentRectanglesKHR = null,
    getPhysicalDeviceSurfaceCapabilities2KHR: ?PfnGetPhysicalDeviceSurfaceCapabilities2KHR = null,
    getPhysicalDeviceSurfaceFormats2KHR: ?PfnGetPhysicalDeviceSurfaceFormats2KHR = null,
    getPhysicalDeviceCalibrateableTimeDomainsKHR: ?PfnGetPhysicalDeviceCalibrateableTimeDomainsKHR = null,
    createDebugUtilsMessengerEXT: ?PfnCreateDebugUtilsMessengerEXT = null,
    destroyDebugUtilsMessengerEXT: ?PfnDestroyDebugUtilsMessengerEXT = null,
    submitDebugUtilsMessageEXT: ?PfnSubmitDebugUtilsMessageEXT = null,
    getPhysicalDeviceToolProperties: PfnGetPhysicalDeviceToolProperties,
    getPhysicalDeviceDescriptorSizeEXT: ?PfnGetPhysicalDeviceDescriptorSizeEXT = null,
};

/// 设备、队列、命令缓冲的命令；扩展的命令是可空的（没开那个扩展时为 null）
pub const DeviceDispatch = struct {
    destroyDevice: PfnDestroyDevice,
    getDeviceQueue: PfnGetDeviceQueue,
    queueSubmit: PfnQueueSubmit,
    queueWaitIdle: PfnQueueWaitIdle,
    deviceWaitIdle: PfnDeviceWaitIdle,
    allocateMemory: PfnAllocateMemory,
    freeMemory: PfnFreeMemory,
    mapMemory: PfnMapMemory,
    unmapMemory: PfnUnmapMemory,
    flushMappedMemoryRanges: PfnFlushMappedMemoryRanges,
    invalidateMappedMemoryRanges: PfnInvalidateMappedMemoryRanges,
    getDeviceMemoryCommitment: PfnGetDeviceMemoryCommitment,
    getBufferMemoryRequirements: PfnGetBufferMemoryRequirements,
    bindBufferMemory: PfnBindBufferMemory,
    getImageMemoryRequirements: PfnGetImageMemoryRequirements,
    bindImageMemory: PfnBindImageMemory,
    getImageSparseMemoryRequirements: PfnGetImageSparseMemoryRequirements,
    queueBindSparse: PfnQueueBindSparse,
    createFence: PfnCreateFence,
    destroyFence: PfnDestroyFence,
    resetFences: PfnResetFences,
    getFenceStatus: PfnGetFenceStatus,
    waitForFences: PfnWaitForFences,
    createSemaphore: PfnCreateSemaphore,
    destroySemaphore: PfnDestroySemaphore,
    createEvent: PfnCreateEvent,
    destroyEvent: PfnDestroyEvent,
    getEventStatus: PfnGetEventStatus,
    setEvent: PfnSetEvent,
    resetEvent: PfnResetEvent,
    createQueryPool: PfnCreateQueryPool,
    destroyQueryPool: PfnDestroyQueryPool,
    getQueryPoolResults: PfnGetQueryPoolResults,
    resetQueryPool: PfnResetQueryPool,
    createBuffer: PfnCreateBuffer,
    destroyBuffer: PfnDestroyBuffer,
    createBufferView: PfnCreateBufferView,
    destroyBufferView: PfnDestroyBufferView,
    createImage: PfnCreateImage,
    destroyImage: PfnDestroyImage,
    getImageSubresourceLayout: PfnGetImageSubresourceLayout,
    createImageView: PfnCreateImageView,
    destroyImageView: PfnDestroyImageView,
    createShaderModule: PfnCreateShaderModule,
    destroyShaderModule: PfnDestroyShaderModule,
    createPipelineCache: PfnCreatePipelineCache,
    destroyPipelineCache: PfnDestroyPipelineCache,
    getPipelineCacheData: PfnGetPipelineCacheData,
    mergePipelineCaches: PfnMergePipelineCaches,
    createGraphicsPipelines: PfnCreateGraphicsPipelines,
    createComputePipelines: PfnCreateComputePipelines,
    destroyPipeline: PfnDestroyPipeline,
    createPipelineLayout: PfnCreatePipelineLayout,
    destroyPipelineLayout: PfnDestroyPipelineLayout,
    createSampler: PfnCreateSampler,
    destroySampler: PfnDestroySampler,
    createDescriptorSetLayout: PfnCreateDescriptorSetLayout,
    destroyDescriptorSetLayout: PfnDestroyDescriptorSetLayout,
    createDescriptorPool: PfnCreateDescriptorPool,
    destroyDescriptorPool: PfnDestroyDescriptorPool,
    resetDescriptorPool: PfnResetDescriptorPool,
    allocateDescriptorSets: PfnAllocateDescriptorSets,
    freeDescriptorSets: PfnFreeDescriptorSets,
    updateDescriptorSets: PfnUpdateDescriptorSets,
    createFramebuffer: PfnCreateFramebuffer,
    destroyFramebuffer: PfnDestroyFramebuffer,
    createRenderPass: PfnCreateRenderPass,
    destroyRenderPass: PfnDestroyRenderPass,
    getRenderAreaGranularity: PfnGetRenderAreaGranularity,
    getRenderingAreaGranularity: PfnGetRenderingAreaGranularity,
    createCommandPool: PfnCreateCommandPool,
    destroyCommandPool: PfnDestroyCommandPool,
    resetCommandPool: PfnResetCommandPool,
    allocateCommandBuffers: PfnAllocateCommandBuffers,
    freeCommandBuffers: PfnFreeCommandBuffers,
    beginCommandBuffer: PfnBeginCommandBuffer,
    endCommandBuffer: PfnEndCommandBuffer,
    resetCommandBuffer: PfnResetCommandBuffer,
    cmdBindPipeline: PfnCmdBindPipeline,
    cmdSetViewport: PfnCmdSetViewport,
    cmdSetScissor: PfnCmdSetScissor,
    cmdSetLineWidth: PfnCmdSetLineWidth,
    cmdSetDepthBias: PfnCmdSetDepthBias,
    cmdSetBlendConstants: PfnCmdSetBlendConstants,
    cmdSetDepthBounds: PfnCmdSetDepthBounds,
    cmdSetStencilCompareMask: PfnCmdSetStencilCompareMask,
    cmdSetStencilWriteMask: PfnCmdSetStencilWriteMask,
    cmdSetStencilReference: PfnCmdSetStencilReference,
    cmdBindDescriptorSets: PfnCmdBindDescriptorSets,
    cmdBindIndexBuffer: PfnCmdBindIndexBuffer,
    cmdBindVertexBuffers: PfnCmdBindVertexBuffers,
    cmdDraw: PfnCmdDraw,
    cmdDrawIndexed: PfnCmdDrawIndexed,
    cmdDrawIndirect: PfnCmdDrawIndirect,
    cmdDrawIndexedIndirect: PfnCmdDrawIndexedIndirect,
    cmdDispatch: PfnCmdDispatch,
    cmdDispatchIndirect: PfnCmdDispatchIndirect,
    cmdCopyBuffer: PfnCmdCopyBuffer,
    cmdCopyImage: PfnCmdCopyImage,
    cmdBlitImage: PfnCmdBlitImage,
    cmdCopyBufferToImage: PfnCmdCopyBufferToImage,
    cmdCopyImageToBuffer: PfnCmdCopyImageToBuffer,
    cmdUpdateBuffer: PfnCmdUpdateBuffer,
    cmdFillBuffer: PfnCmdFillBuffer,
    cmdClearColorImage: PfnCmdClearColorImage,
    cmdClearDepthStencilImage: PfnCmdClearDepthStencilImage,
    cmdClearAttachments: PfnCmdClearAttachments,
    cmdResolveImage: PfnCmdResolveImage,
    cmdSetEvent: PfnCmdSetEvent,
    cmdResetEvent: PfnCmdResetEvent,
    cmdWaitEvents: PfnCmdWaitEvents,
    cmdPipelineBarrier: PfnCmdPipelineBarrier,
    cmdBeginQuery: PfnCmdBeginQuery,
    cmdEndQuery: PfnCmdEndQuery,
    cmdResetQueryPool: PfnCmdResetQueryPool,
    cmdWriteTimestamp: PfnCmdWriteTimestamp,
    cmdCopyQueryPoolResults: PfnCmdCopyQueryPoolResults,
    cmdPushConstants: PfnCmdPushConstants,
    cmdBeginRenderPass: PfnCmdBeginRenderPass,
    cmdNextSubpass: PfnCmdNextSubpass,
    cmdEndRenderPass: PfnCmdEndRenderPass,
    cmdExecuteCommands: PfnCmdExecuteCommands,
    createSwapchainKHR: ?PfnCreateSwapchainKHR = null,
    destroySwapchainKHR: ?PfnDestroySwapchainKHR = null,
    getSwapchainImagesKHR: ?PfnGetSwapchainImagesKHR = null,
    acquireNextImageKHR: ?PfnAcquireNextImageKHR = null,
    queuePresentKHR: ?PfnQueuePresentKHR = null,
    cmdPushDescriptorSet: PfnCmdPushDescriptorSet,
    trimCommandPool: PfnTrimCommandPool,
    getDeviceGroupPeerMemoryFeatures: PfnGetDeviceGroupPeerMemoryFeatures,
    bindBufferMemory2: PfnBindBufferMemory2,
    bindImageMemory2: PfnBindImageMemory2,
    cmdSetDeviceMask: PfnCmdSetDeviceMask,
    getDeviceGroupPresentCapabilitiesKHR: ?PfnGetDeviceGroupPresentCapabilitiesKHR = null,
    getDeviceGroupSurfacePresentModesKHR: ?PfnGetDeviceGroupSurfacePresentModesKHR = null,
    acquireNextImage2KHR: ?PfnAcquireNextImage2KHR = null,
    cmdDispatchBase: PfnCmdDispatchBase,
    createDescriptorUpdateTemplate: PfnCreateDescriptorUpdateTemplate,
    destroyDescriptorUpdateTemplate: PfnDestroyDescriptorUpdateTemplate,
    updateDescriptorSetWithTemplate: PfnUpdateDescriptorSetWithTemplate,
    cmdPushDescriptorSetWithTemplate: PfnCmdPushDescriptorSetWithTemplate,
    getBufferMemoryRequirements2: PfnGetBufferMemoryRequirements2,
    getImageMemoryRequirements2: PfnGetImageMemoryRequirements2,
    getImageSparseMemoryRequirements2: PfnGetImageSparseMemoryRequirements2,
    getDeviceBufferMemoryRequirements: PfnGetDeviceBufferMemoryRequirements,
    getDeviceImageMemoryRequirements: PfnGetDeviceImageMemoryRequirements,
    getDeviceImageSparseMemoryRequirements: PfnGetDeviceImageSparseMemoryRequirements,
    createSamplerYcbcrConversion: PfnCreateSamplerYcbcrConversion,
    destroySamplerYcbcrConversion: PfnDestroySamplerYcbcrConversion,
    getDeviceQueue2: PfnGetDeviceQueue2,
    getDescriptorSetLayoutSupport: PfnGetDescriptorSetLayoutSupport,
    getCalibratedTimestampsKHR: ?PfnGetCalibratedTimestampsKHR = null,
    setDebugUtilsObjectNameEXT: ?PfnSetDebugUtilsObjectNameEXT = null,
    setDebugUtilsObjectTagEXT: ?PfnSetDebugUtilsObjectTagEXT = null,
    queueBeginDebugUtilsLabelEXT: ?PfnQueueBeginDebugUtilsLabelEXT = null,
    queueEndDebugUtilsLabelEXT: ?PfnQueueEndDebugUtilsLabelEXT = null,
    queueInsertDebugUtilsLabelEXT: ?PfnQueueInsertDebugUtilsLabelEXT = null,
    cmdBeginDebugUtilsLabelEXT: ?PfnCmdBeginDebugUtilsLabelEXT = null,
    cmdEndDebugUtilsLabelEXT: ?PfnCmdEndDebugUtilsLabelEXT = null,
    cmdInsertDebugUtilsLabelEXT: ?PfnCmdInsertDebugUtilsLabelEXT = null,
    createRenderPass2: PfnCreateRenderPass2,
    cmdBeginRenderPass2: PfnCmdBeginRenderPass2,
    cmdNextSubpass2: PfnCmdNextSubpass2,
    cmdEndRenderPass2: PfnCmdEndRenderPass2,
    getSemaphoreCounterValue: PfnGetSemaphoreCounterValue,
    waitSemaphores: PfnWaitSemaphores,
    signalSemaphore: PfnSignalSemaphore,
    cmdDrawIndirectCount: PfnCmdDrawIndirectCount,
    cmdDrawIndexedIndirectCount: PfnCmdDrawIndexedIndirectCount,
    cmdDrawMeshTasksEXT: ?PfnCmdDrawMeshTasksEXT = null,
    cmdDrawMeshTasksIndirectEXT: ?PfnCmdDrawMeshTasksIndirectEXT = null,
    cmdDrawMeshTasksIndirectCountEXT: ?PfnCmdDrawMeshTasksIndirectCountEXT = null,
    destroyAccelerationStructureKHR: ?PfnDestroyAccelerationStructureKHR = null,
    cmdCopyAccelerationStructureKHR: ?PfnCmdCopyAccelerationStructureKHR = null,
    copyAccelerationStructureKHR: ?PfnCopyAccelerationStructureKHR = null,
    cmdCopyAccelerationStructureToMemoryKHR: ?PfnCmdCopyAccelerationStructureToMemoryKHR = null,
    copyAccelerationStructureToMemoryKHR: ?PfnCopyAccelerationStructureToMemoryKHR = null,
    cmdCopyMemoryToAccelerationStructureKHR: ?PfnCmdCopyMemoryToAccelerationStructureKHR = null,
    copyMemoryToAccelerationStructureKHR: ?PfnCopyMemoryToAccelerationStructureKHR = null,
    cmdWriteAccelerationStructuresPropertiesKHR: ?PfnCmdWriteAccelerationStructuresPropertiesKHR = null,
    writeAccelerationStructuresPropertiesKHR: ?PfnWriteAccelerationStructuresPropertiesKHR = null,
    getDeviceAccelerationStructureCompatibilityKHR: ?PfnGetDeviceAccelerationStructureCompatibilityKHR = null,
    getBufferOpaqueCaptureAddress: PfnGetBufferOpaqueCaptureAddress,
    getBufferDeviceAddress: PfnGetBufferDeviceAddress,
    getDeviceMemoryOpaqueCaptureAddress: PfnGetDeviceMemoryOpaqueCaptureAddress,
    cmdSetLineStipple: PfnCmdSetLineStipple,
    createAccelerationStructureKHR: ?PfnCreateAccelerationStructureKHR = null,
    cmdBuildAccelerationStructuresKHR: ?PfnCmdBuildAccelerationStructuresKHR = null,
    cmdBuildAccelerationStructuresIndirectKHR: ?PfnCmdBuildAccelerationStructuresIndirectKHR = null,
    buildAccelerationStructuresKHR: ?PfnBuildAccelerationStructuresKHR = null,
    getAccelerationStructureDeviceAddressKHR: ?PfnGetAccelerationStructureDeviceAddressKHR = null,
    createDeferredOperationKHR: ?PfnCreateDeferredOperationKHR = null,
    destroyDeferredOperationKHR: ?PfnDestroyDeferredOperationKHR = null,
    getDeferredOperationMaxConcurrencyKHR: ?PfnGetDeferredOperationMaxConcurrencyKHR = null,
    getDeferredOperationResultKHR: ?PfnGetDeferredOperationResultKHR = null,
    deferredOperationJoinKHR: ?PfnDeferredOperationJoinKHR = null,
    cmdSetCullMode: PfnCmdSetCullMode,
    cmdSetFrontFace: PfnCmdSetFrontFace,
    cmdSetPrimitiveTopology: PfnCmdSetPrimitiveTopology,
    cmdSetViewportWithCount: PfnCmdSetViewportWithCount,
    cmdSetScissorWithCount: PfnCmdSetScissorWithCount,
    cmdBindIndexBuffer2: PfnCmdBindIndexBuffer2,
    cmdBindVertexBuffers2: PfnCmdBindVertexBuffers2,
    cmdSetDepthTestEnable: PfnCmdSetDepthTestEnable,
    cmdSetDepthWriteEnable: PfnCmdSetDepthWriteEnable,
    cmdSetDepthCompareOp: PfnCmdSetDepthCompareOp,
    cmdSetDepthBoundsTestEnable: PfnCmdSetDepthBoundsTestEnable,
    cmdSetStencilTestEnable: PfnCmdSetStencilTestEnable,
    cmdSetStencilOp: PfnCmdSetStencilOp,
    cmdSetRasterizerDiscardEnable: PfnCmdSetRasterizerDiscardEnable,
    cmdSetDepthBiasEnable: PfnCmdSetDepthBiasEnable,
    cmdSetPrimitiveRestartEnable: PfnCmdSetPrimitiveRestartEnable,
    createPrivateDataSlot: PfnCreatePrivateDataSlot,
    destroyPrivateDataSlot: PfnDestroyPrivateDataSlot,
    setPrivateData: PfnSetPrivateData,
    getPrivateData: PfnGetPrivateData,
    cmdCopyBuffer2: PfnCmdCopyBuffer2,
    cmdCopyImage2: PfnCmdCopyImage2,
    cmdBlitImage2: PfnCmdBlitImage2,
    cmdCopyBufferToImage2: PfnCmdCopyBufferToImage2,
    cmdCopyImageToBuffer2: PfnCmdCopyImageToBuffer2,
    cmdResolveImage2: PfnCmdResolveImage2,
    getAccelerationStructureBuildSizesKHR: ?PfnGetAccelerationStructureBuildSizesKHR = null,
    cmdSetEvent2: PfnCmdSetEvent2,
    cmdResetEvent2: PfnCmdResetEvent2,
    cmdWaitEvents2: PfnCmdWaitEvents2,
    cmdPipelineBarrier2: PfnCmdPipelineBarrier2,
    queueSubmit2: PfnQueueSubmit2,
    cmdWriteTimestamp2: PfnCmdWriteTimestamp2,
    copyMemoryToImage: PfnCopyMemoryToImage,
    copyImageToMemory: PfnCopyImageToMemory,
    copyImageToImage: PfnCopyImageToImage,
    transitionImageLayout: PfnTransitionImageLayout,
    getDescriptorSetLayoutSizeEXT: ?PfnGetDescriptorSetLayoutSizeEXT = null,
    getDescriptorSetLayoutBindingOffsetEXT: ?PfnGetDescriptorSetLayoutBindingOffsetEXT = null,
    getDescriptorEXT: ?PfnGetDescriptorEXT = null,
    cmdBindDescriptorBuffersEXT: ?PfnCmdBindDescriptorBuffersEXT = null,
    cmdSetDescriptorBufferOffsetsEXT: ?PfnCmdSetDescriptorBufferOffsetsEXT = null,
    cmdBindDescriptorBufferEmbeddedSamplersEXT: ?PfnCmdBindDescriptorBufferEmbeddedSamplersEXT = null,
    getBufferOpaqueCaptureDescriptorDataEXT: ?PfnGetBufferOpaqueCaptureDescriptorDataEXT = null,
    getImageOpaqueCaptureDescriptorDataEXT: ?PfnGetImageOpaqueCaptureDescriptorDataEXT = null,
    getImageViewOpaqueCaptureDescriptorDataEXT: ?PfnGetImageViewOpaqueCaptureDescriptorDataEXT = null,
    getSamplerOpaqueCaptureDescriptorDataEXT: ?PfnGetSamplerOpaqueCaptureDescriptorDataEXT = null,
    getAccelerationStructureOpaqueCaptureDescriptorDataEXT: ?PfnGetAccelerationStructureOpaqueCaptureDescriptorDataEXT = null,
    setDeviceMemoryPriorityEXT: ?PfnSetDeviceMemoryPriorityEXT = null,
    waitForPresent2KHR: ?PfnWaitForPresent2KHR = null,
    cmdBeginRendering: PfnCmdBeginRendering,
    cmdEndRendering: PfnCmdEndRendering,
    getImageSubresourceLayout2: PfnGetImageSubresourceLayout2,
    releaseSwapchainImagesKHR: ?PfnReleaseSwapchainImagesKHR = null,
    getDeviceImageSubresourceLayout: PfnGetDeviceImageSubresourceLayout,
    mapMemory2: PfnMapMemory2,
    unmapMemory2: PfnUnmapMemory2,
    cmdBindDescriptorSets2: PfnCmdBindDescriptorSets2,
    cmdPushConstants2: PfnCmdPushConstants2,
    cmdPushDescriptorSet2: PfnCmdPushDescriptorSet2,
    cmdPushDescriptorSetWithTemplate2: PfnCmdPushDescriptorSetWithTemplate2,
    cmdSetRenderingAttachmentLocations: PfnCmdSetRenderingAttachmentLocations,
    cmdSetRenderingInputAttachmentIndices: PfnCmdSetRenderingInputAttachmentIndices,
    writeSamplerDescriptorsEXT: ?PfnWriteSamplerDescriptorsEXT = null,
    writeResourceDescriptorsEXT: ?PfnWriteResourceDescriptorsEXT = null,
    cmdBindSamplerHeapEXT: ?PfnCmdBindSamplerHeapEXT = null,
    cmdBindResourceHeapEXT: ?PfnCmdBindResourceHeapEXT = null,
    cmdPushDataEXT: ?PfnCmdPushDataEXT = null,
    getImageOpaqueCaptureDataEXT: ?PfnGetImageOpaqueCaptureDataEXT = null,
};

pub const LoadError = error{CommandLoadFailure};

/// 取全局命令（`get` 是 vkGetInstanceProcAddr）
pub fn loadBase(get: PfnGetInstanceProcAddr) LoadError!BaseDispatch {
    return load(BaseDispatch, Instance.null_handle, get);
}
pub fn loadInstance(instance: Instance, get: PfnGetInstanceProcAddr) LoadError!InstanceDispatch {
    return load(InstanceDispatch, instance, get);
}
/// `get` 是 vkGetDeviceProcAddr（直接取设备的函数，不经过实例那层分发）
pub fn loadDevice(device: Device, get: PfnGetDeviceProcAddr) LoadError!DeviceDispatch {
    return load(DeviceDispatch, device, get);
}

/// 按字段名拼 C 名字（`createBuffer` → `vkCreateBuffer`）去取；必需的取不到就报错
fn load(comptime T: type, handle: anytype, get: anytype) LoadError!T {
    var t: T = undefined;
    const info = @typeInfo(T).@"struct";
    inline for (info.field_names, info.field_types) |name, F| {
        const c_name = comptime "vk" ++ [_]u8{std.ascii.toUpper(name[0])} ++ name[1..] ++ "\x00";
        const p = get(handle, c_name[0 .. c_name.len - 1 :0]);
        if (@typeInfo(F) == .optional) {
            @field(t, name) = if (p) |q| @ptrCast(q) else null;
        } else {
            @field(t, name) = @ptrCast(p orelse {
                std.log.err("Vulkan command missing: {s}", .{c_name});
                return error.CommandLoadFailure;
            });
        }
    }
    return t;
}
