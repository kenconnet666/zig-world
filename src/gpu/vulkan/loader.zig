//! 加载 Vulkan 加载器（vulkan-1.dll），取 vkGetInstanceProcAddr；其余命令经它填进生成的函数表（volk 的做法，
//! 移植自 volk `volkInitialize` 的 Windows 分支，C:\code\refs\volk）。只有 Windows。
const std = @import("std");
const vk = @import("vk.zig");

extern "kernel32" fn LoadLibraryW(name: [*:0]const u16) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn GetProcAddress(module: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn FreeLibrary(module: *anyopaque) callconv(.winapi) i32;

pub const Library = struct {
    module: *anyopaque,
    getInstanceProcAddr: vk.PfnGetInstanceProcAddr,

    pub fn open() error{VulkanNotFound}!Library {
        const module = LoadLibraryW(std.unicode.utf8ToUtf16LeStringLiteral("vulkan-1.dll")) orelse return error.VulkanNotFound;
        const p = GetProcAddress(module, "vkGetInstanceProcAddr") orelse {
            _ = FreeLibrary(module);
            return error.VulkanNotFound;
        };
        // 安全：vkGetInstanceProcAddr 的签名由 Vulkan 规范定死
        return .{ .module = module, .getInstanceProcAddr = @ptrCast(p) };
    }

    pub fn close(l: Library) void {
        _ = FreeLibrary(l.module);
    }
};
