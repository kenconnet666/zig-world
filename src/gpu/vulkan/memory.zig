//! 显存分配（用户 2026-11-24 定不用 VMA，C# 版时定的，沿用）：每种内存类型和资源种类独立分块，缓冲池从 2 MiB、图像池从 256 KiB 起步，按负载翻倍到常规块上限，块里用
//! `core.OffsetAllocator` 切；超过半块的资源单独分配。CPU 可见的块建好就一直映射着。块空了还给驱动，但同一种总留一个空块，
//! 免得反复申请释放。缓冲的块带设备地址标志（所有缓冲都按地址用）。线程安全（分配释放不在每帧热路径上，一把锁）。
//! 移植自 WorldEngine（C#）`Graphics/Resources/GpuMemoryAllocator.cs`（world_engine Rust 版是首次适配空闲表，换成这个 O(1) 的）。
//!
//! 本机：可调整大小的 BAR 开着，CPU 能直接写的显存有将近 12 GiB，所以"上传"类内存直接放显存，不经中转缓冲。
//! 这种内存是写合并的：CPU 顺序写和写内存一样快，但读极慢（本机实测约 30 MB/s），只写不读；回读用带缓存的系统内存。
const std = @import("std");
const vk = @import("vk.zig");
const core = @import("core");
const dev_mod = @import("device.zig");
const Error = dev_mod.Error;
const check = dev_mod.check;

const log = std.log.scoped(.gpu);

pub const MemoryUsage = enum {
    /// 只给 GPU 用（贴图、渲染目标、几何、GPU 场景）
    device_local,
    /// CPU 写、GPU 读（每帧上传的数据）；优先 CPU 能直接写的显存，只写不读
    upload,
    /// GPU 写、CPU 读（截图、查询结果）；优先带缓存的系统内存
    readback,
};

/// 缓冲和图像放在不同的块里，免得碰到 bufferImageGranularity 的对齐要求
pub const ResourceKind = enum { buffer, image };

const dedicated_block = std.math.maxInt(u32);

pub const Allocation = struct {
    memory: vk.DeviceMemory = .null_handle,
    offset: u64 = 0,
    size: u64 = 0,
    /// CPU 可写的地址（已经加上 offset）；只给 GPU 用的内存为 null
    mapped: ?[*]u8 = null,
    /// CPU 和 GPU 看到的内容自动一致；不一致的要 flush / invalidate
    coherent: bool = true,
    /// 所在 VkDeviceMemory 的总大小（对齐刷新范围时不能越过它）
    memory_size: u64 = 0,
    block: u32 = dedicated_block,
    inner: core.OffsetAllocator.Allocation = .{ .offset = 0, .node = 0 },
};

const Block = struct {
    memory: vk.DeviceMemory,
    offsets: core.OffsetAllocator,
    type_index: u32,
    kind: ResourceKind,
    mapped: ?[*]u8,
    allocations: u32 = 0,
};

pub const MemoryAllocator = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    device: vk.Device,
    dvk: *const vk.DeviceDispatch,
    props: vk.PhysicalDeviceMemoryProperties,
    non_coherent_atom: u64,
    block_size: u64,
    lock: std.Io.Mutex = .init,
    /// 释放掉的块留空位（null），别的块的下标不变：分配里记着块的下标
    blocks: std.ArrayList(?Block) = .empty,
    dedicated_bytes: u64 = 0,
    /// 还没归还的分配数（设备销毁时不为 0 说明有资源没释放）
    live: std.atomic.Value(u32) = .init(0),

    pub const default_block_size: u64 = 256 << 20;
    /// 每块最多同时存在的分配数（节点表大小；用满了就开下一块）
    const allocations_per_block = 16 * 1024;

    pub fn init(gpa: std.mem.Allocator, io: std.Io, device: vk.Device, dvk: *const vk.DeviceDispatch, props: vk.PhysicalDeviceMemoryProperties, non_coherent_atom: u64, block_size: u64) MemoryAllocator {
        return .{ .gpa = gpa, .io = io, .device = device, .dvk = dvk, .props = props, .non_coherent_atom = @max(non_coherent_atom, 1), .block_size = block_size };
    }

    pub fn deinit(self: *MemoryAllocator) void {
        const live = self.live.load(.monotonic);
        if (live != 0) log.warn("gpu memory allocator destroyed with {d} live allocations (resources not freed)", .{live});
        for (self.blocks.items) |*b| if (b.*) |*blk| {
            self.dvk.freeMemory(self.device, blk.memory, null);
            blk.offsets.deinit(self.gpa);
        };
        self.blocks.deinit(self.gpa);
    }

    /// 向驱动要了多少显存（块的总大小加单独分配的）
    pub fn reservedBytes(self: *MemoryAllocator) u64 {
        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);
        var n: u64 = 0;
        for (self.blocks.items) |slot| if (slot) |*b| {
            n += b.offsets.size;
        };
        return n + self.dedicated_bytes;
    }

    pub fn alloc(self: *MemoryAllocator, req: vk.MemoryRequirements, usage: MemoryUsage, kind: ResourceKind) Error!Allocation {
        const type_index = self.findType(req.memory_type_bits, usage) orelse {
            log.err("no memory type for {t} in mask 0x{x}", .{ usage, req.memory_type_bits });
            return error.OutOfDeviceMemory;
        };
        const a = if (req.size > self.block_size / 2 or req.alignment - 1 > self.block_size - req.size) try self.allocDedicated(req.size, type_index, kind) else try self.allocFromBlock(req, type_index, kind);
        _ = self.live.fetchAdd(1, .monotonic);
        return a;
    }

    /// 归还。GPU 可能还在用的资源不要直接调，交给帧循环的延迟销毁
    pub fn free(self: *MemoryAllocator, a: Allocation) void {
        if (a.memory == .null_handle) return;
        _ = self.live.fetchSub(1, .monotonic);
        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);
        if (a.block == dedicated_block) {
            self.dvk.freeMemory(self.device, a.memory, null);
            self.dedicated_bytes -= a.size;
            return;
        }
        const b = &(self.blocks.items[a.block].?);
        b.offsets.free(a.inner);
        b.allocations -= 1;
        if (b.allocations == 0) {
            for (self.blocks.items, 0..) |*slot, i| if (slot.*) |*other| {
                if (i == a.block or other.allocations != 0 or other.type_index != b.type_index or other.kind != b.kind) continue;
                // 同类只留一个空块，负载退去后保留较小的块。
                const drop = if (b.offsets.size >= other.offsets.size) a.block else i;
                const empty = &self.blocks.items[drop].?;
                self.dvk.freeMemory(self.device, empty.memory, null);
                empty.offsets.deinit(self.gpa);
                self.blocks.items[drop] = null;
                break;
            };
        }
    }

    /// CPU 写完不一致的内存后调，让 GPU 看到（一致内存什么都不做）。范围相对分配的开头，size 为 null 是整个分配
    pub fn flush(self: *MemoryAllocator, a: Allocation, offset: u64, size: ?u64) Error!void {
        if (a.coherent or a.mapped == null) return;
        const range = self.alignedRange(a, offset, size);
        try check(self.dvk.flushMappedMemoryRanges(self.device, 1, @ptrCast(&range)), "vkFlushMappedMemoryRanges");
    }

    /// GPU 写完、CPU 读不一致的内存之前调
    pub fn invalidate(self: *MemoryAllocator, a: Allocation, offset: u64, size: ?u64) Error!void {
        if (a.coherent or a.mapped == null) return;
        const range = self.alignedRange(a, offset, size);
        try check(self.dvk.invalidateMappedMemoryRanges(self.device, 1, @ptrCast(&range)), "vkInvalidateMappedMemoryRanges");
    }

    fn allocFromBlock(self: *MemoryAllocator, req: vk.MemoryRequirements, type_index: u32, kind: ResourceKind) Error!Allocation {
        const requested: u32 = @intCast(req.size);
        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);
        var largest: u64 = 0;
        for (self.blocks.items, 0..) |*slot, i| if (slot.*) |*b| {
            if (b.type_index != type_index or b.kind != kind) continue;
            largest = @max(largest, b.offsets.size);
            const exact = b.offsets.alloc(requested) orelse continue;
            if (std.mem.isAligned(@as(u64, exact.offset), req.alignment)) return self.place(b, @intCast(i), exact, req);
            // 空闲段的起点未对齐才需要留前缀。先把试取的段合回去，再一次申请能容下前缀和资源的范围。
            b.offsets.free(exact);
            const padded: u32 = @intCast(req.size + req.alignment - 1);
            if (b.offsets.alloc(padded)) |inner| return self.place(b, @intCast(i), inner, req);
        };
        // 每个池独立按现有负载扩容。一次较大的请求直接跨档，轻载窗口只承担自己用到的容量。
        const first: u64 = if (kind == .image) 256 << 10 else 2 << 20;
        var size = @min(self.block_size, @max(largest * 2, first));
        while (size < requested) size = @min(self.block_size, size * 2);
        const created = try self.createBlock(type_index, kind, size);
        const index: u32 = for (self.blocks.items, 0..) |slot, i| {
            if (slot == null) break @intCast(i);
        } else blk: {
            self.blocks.append(self.gpa, null) catch {
                var c = created;
                self.dvk.freeMemory(self.device, c.memory, null);
                c.offsets.deinit(self.gpa);
                return error.OutOfHostMemory;
            };
            break :blk @intCast(self.blocks.items.len - 1);
        };
        self.blocks.items[index] = created;
        const b = &(self.blocks.items[index].?);
        const inner = b.offsets.alloc(requested) orelse unreachable; // 新块的零偏移满足所有对齐要求
        return self.place(b, index, inner, req);
    }

    fn place(self: *MemoryAllocator, b: *Block, index: u32, inner: core.OffsetAllocator.Allocation, req: vk.MemoryRequirements) Allocation {
        b.allocations += 1;
        const offset = std.mem.alignForward(u64, inner.offset, req.alignment);
        return .{
            .memory = b.memory,
            .offset = offset,
            .size = req.size,
            .mapped = if (b.mapped) |m| m + offset else null,
            .coherent = self.isCoherent(b.type_index),
            .memory_size = b.offsets.size,
            .block = index,
            .inner = inner,
        };
    }

    fn createBlock(self: *MemoryAllocator, type_index: u32, kind: ResourceKind, size: u64) Error!Block {
        const memory = try self.allocateMemory(size, type_index, kind);
        errdefer self.dvk.freeMemory(self.device, memory, null);
        const slots = @max(1, @as(u32, @intCast(allocations_per_block * size / self.block_size)));
        var offsets = core.OffsetAllocator.init(self.gpa, @intCast(size), slots) catch return error.OutOfHostMemory;
        errdefer offsets.deinit(self.gpa);
        return .{ .memory = memory, .offsets = offsets, .type_index = type_index, .kind = kind, .mapped = try self.mapIfHostVisible(memory, type_index, size) };
    }

    fn allocDedicated(self: *MemoryAllocator, size: u64, type_index: u32, kind: ResourceKind) Error!Allocation {
        const memory = try self.allocateMemory(size, type_index, kind);
        errdefer self.dvk.freeMemory(self.device, memory, null);
        const mapped = try self.mapIfHostVisible(memory, type_index, size);
        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);
        self.dedicated_bytes += size;
        return .{ .memory = memory, .size = size, .mapped = mapped, .coherent = self.isCoherent(type_index), .memory_size = size };
    }

    fn allocateMemory(self: *MemoryAllocator, size: u64, type_index: u32, kind: ResourceKind) Error!vk.DeviceMemory {
        const flags: vk.MemoryAllocateFlagsInfo = .{ .flags = .{ .device_address = true }, .device_mask = 0 };
        var memory: vk.DeviceMemory = .null_handle;
        try check(self.dvk.allocateMemory(self.device, &.{ .p_next = if (kind == .buffer) &flags else null, .allocation_size = size, .memory_type_index = type_index }, null, &memory), "vkAllocateMemory");
        return memory;
    }

    fn mapIfHostVisible(self: *MemoryAllocator, memory: vk.DeviceMemory, type_index: u32, size: u64) Error!?[*]u8 {
        if (!self.props.memory_types[type_index].property_flags.host_visible) return null;
        var p: ?*anyopaque = null;
        try check(self.dvk.mapMemory(self.device, memory, 0, size, .{}, &p), "vkMapMemory");
        return @ptrCast(p);
    }

    fn isCoherent(self: *const MemoryAllocator, type_index: u32) bool {
        return self.props.memory_types[type_index].property_flags.host_coherent;
    }

    /// 不一致内存的刷新范围：起点向下、终点向上对齐到 nonCoherentAtomSize，终点到了内存末尾时用 VK_WHOLE_SIZE
    fn alignedRange(self: *const MemoryAllocator, a: Allocation, offset: u64, size: ?u64) vk.MappedMemoryRange {
        const end = if (size) |s| @min(offset + s, a.size) else a.size;
        const atom = self.non_coherent_atom;
        const start = (a.offset + offset) / atom * atom;
        const aligned_end = std.mem.alignForward(u64, a.offset + end, atom);
        return .{ .memory = a.memory, .offset = start, .size = if (aligned_end >= a.memory_size) vk.whole_size else aligned_end - start };
    }

    /// 按用途挑内存类型：先找同时满足"必须"和"最好有"、又没有"最好别有"的，没有再只看"必须"
    fn findType(self: *const MemoryAllocator, allowed: u32, usage: MemoryUsage) ?u32 {
        const F = vk.MemoryPropertyFlags;
        const required: F, const preferred: F, const avoided: F = switch (usage) {
            .device_local => .{ .{ .device_local = true }, .{}, .{ .host_visible = true } },
            .upload => .{ .{ .host_visible = true }, .{ .device_local = true, .host_coherent = true }, .{ .host_cached = true } },
            .readback => .{ .{ .host_visible = true }, .{ .host_cached = true, .host_coherent = true }, .{} },
        };
        // VK_AMD_device_coherent_memory 的两个标志（DEVICE_COHERENT、DEVICE_UNCACHED，位 6、7）：不缓存的特殊内存，
        // 不开那个扩展时用它是非法的，平时用也很慢；AMD 驱动把它们排在普通类型后面，明确排除
        const amd_special: u32 = 0xC0;
        var fallback: ?u32 = null;
        for (self.props.memory_types[0..self.props.memory_type_count], 0..) |t, i| {
            if (allowed & (@as(u32, 1) << @intCast(i)) == 0) continue;
            const flags = t.property_flags;
            if (!flags.contains(required) or flags.toInt() & amd_special != 0) continue;
            if (flags.contains(preferred) and flags.intersect(avoided).isEmpty()) return @intCast(i);
            if (fallback == null) fallback = @intCast(i);
        }
        return fallback;
    }
};
