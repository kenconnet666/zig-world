//! 图形接口层。实现编译期选定（plan.md §3.1）：现在只有 Vulkan 1.4（`vulkan/`），WebGPU 只留位置。
const std = @import("std");

pub const Backend = enum { vulkan, webgpu };
pub const backend: Backend = .vulkan;

const impl = switch (backend) {
    .vulkan => @import("vulkan/root.zig"),
    .webgpu => @compileError("WebGPU 后端还没实现"),
};

pub const vulkan = impl;

test {
    _ = impl;
}
