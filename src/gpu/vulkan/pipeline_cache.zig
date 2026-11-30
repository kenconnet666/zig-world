//! 管线缓存：驱动把着色器编成机器码的结果存到磁盘，下次启动建同样的管线时直接用。移植自 world_engine `pipeline_cache.rs`。
//!
//! 文件开头是 Vulkan 规定的 32 字节头（厂商号、设备号、驱动的缓存 UUID）。读进来先自己核对：换了显卡或驱动更新后 UUID 会变，
//! 旧文件直接丢掉（有的驱动遇到不匹配的数据会出错，规范也建议应用自己检查）。写盘先写临时文件再改名，进程中途被杀不会留下半个文件。
const std = @import("std");
const vk = @import("vk.zig");
const dev_mod = @import("device.zig");
const Error = dev_mod.Error;
const check = dev_mod.check;

const log = std.log.scoped(.gpu);

/// 头的长度（VK_PIPELINE_CACHE_HEADER_VERSION_ONE）
const header_len = 32;

pub const PipelineCache = struct {
    handle: vk.PipelineCache = .null_handle,
    /// 存盘的位置（调用方的内存，要活得比缓存久）；null 只在内存里用
    path: ?[]const u8 = null,
    /// 上次读 / 写盘时的数据长度，没变就不重写
    saved_len: usize = 0,

    /// 建缓存；`path` 的文件存在且和这块显卡、这版驱动匹配就当初始数据
    pub fn init(gpa: std.mem.Allocator, io: std.Io, device: vk.Device, dvk: *const vk.DeviceDispatch, props: *const vk.PhysicalDeviceProperties, path: ?[]const u8) Error!PipelineCache {
        var data: []u8 = &.{};
        defer gpa.free(data);
        if (path) |p| {
            if (std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(256 << 20))) |d| {
                if (headerMatches(d, props)) data = d else {
                    log.info("pipeline cache {s} is for another device or driver, ignored", .{p});
                    gpa.free(d);
                }
            } else |_| {}
        }
        var self: PipelineCache = .{ .path = path, .saved_len = data.len };
        try check(dvk.createPipelineCache(device, &.{ .initial_data_size = data.len, .p_initial_data = if (data.len > 0) data.ptr else null }, null, &self.handle), "vkCreatePipelineCache");
        if (data.len > 0) log.info("pipeline cache: loaded {d} KiB", .{data.len >> 10});
        return self;
    }

    pub fn deinit(self: *PipelineCache, device: vk.Device, dvk: *const vk.DeviceDispatch) void {
        if (self.handle != .null_handle) dvk.destroyPipelineCache(device, self.handle, null);
        self.handle = .null_handle;
    }

    /// 有新内容就写盘（失败只记警告：缓存丢了只是下次启动慢一点）
    pub fn save(self: *PipelineCache, gpa: std.mem.Allocator, io: std.Io, device: vk.Device, dvk: *const vk.DeviceDispatch) void {
        const path = self.path orelse return;
        var len: usize = 0;
        if (dvk.getPipelineCacheData(device, self.handle, &len, null) != .success or len == self.saved_len) return;
        const data = gpa.alloc(u8, len) catch return;
        defer gpa.free(data);
        if (dvk.getPipelineCacheData(device, self.handle, &len, data.ptr) != .success) return;
        writeAtomic(gpa, io, path, data[0..len]) catch |e| {
            log.warn("pipeline cache: cannot write {s}: {t}", .{ path, e });
            return;
        };
        log.info("pipeline cache: saved {d} KiB to {s}", .{ len >> 10, path });
        self.saved_len = len;
    }
};

fn headerMatches(data: []const u8, props: *const vk.PhysicalDeviceProperties) bool {
    if (data.len < header_len) return false;
    const r = struct {
        fn u32At(d: []const u8, i: usize) u32 {
            return std.mem.readInt(u32, d[i..][0..4], .little);
        }
    }.u32At;
    return r(data, 0) == header_len and r(data, 4) == @intFromEnum(vk.PipelineCacheHeaderVersion.one) and r(data, 8) == props.vendor_id and r(data, 12) == props.device_id and std.mem.eql(u8, data[16..32], &props.pipeline_cache_uuid);
}

/// 先写 `<path>.tmp` 再改名；目录不在就建
fn writeAtomic(gpa: std.mem.Allocator, io: std.Io, path: []const u8, data: []const u8) !void {
    if (std.fs.path.dirname(path)) |dir| try std.Io.Dir.cwd().createDirPath(io, dir);
    const tmp = try std.fmt.allocPrint(gpa, "{s}.tmp", .{path});
    defer gpa.free(tmp);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp, .data = data });
    try std.Io.Dir.rename(.cwd(), tmp, .cwd(), path, io);
}

test "管线缓存：头匹配才用（换驱动、换厂商、截断都丢掉）" {
    var props = std.mem.zeroes(vk.PhysicalDeviceProperties);
    props.vendor_id = 0x1002;
    props.device_id = 0x7550;
    props.pipeline_cache_uuid = @splat(7);
    const make = struct {
        fn f(vendor: u32, device: u32, uuid: u8) [header_len + 16]u8 {
            var h: [header_len + 16]u8 = @splat(0);
            std.mem.writeInt(u32, h[0..4], header_len, .little);
            std.mem.writeInt(u32, h[4..8], 1, .little);
            std.mem.writeInt(u32, h[8..12], vendor, .little);
            std.mem.writeInt(u32, h[12..16], device, .little);
            @memset(h[16..32], uuid);
            return h;
        }
    }.f;
    try std.testing.expect(headerMatches(&make(0x1002, 0x7550, 7), &props));
    try std.testing.expect(!headerMatches(&make(0x1002, 0x7550, 8), &props));
    try std.testing.expect(!headerMatches(&make(0x10de, 0x7550, 7), &props));
    try std.testing.expect(!headerMatches(&[_]u8{ 1, 2, 3 }, &props));
}
