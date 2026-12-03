//! 帧 arena：帧内的东西（界面节点、帧内字符串、命令列表……）从这里分，下一帧开始 `reset` 整体释放
//!（docs/design/lifecycle.md 的"帧"级）。
//!
//! 和标准库 `ArenaAllocator` 的区别（自己定的）：
//! - `reset` 保留内存并合并成一块：界面稳定后每帧 0 次堆分配、分配只是移动指针。
//! - 调试和 ReleaseSafe 构建里 `reset` 用 0xAA 填满用过的内存：越帧使用帧内的切片会读到垃圾值，尽早暴露。
//! - 记录最高水位，剖析面板看每帧用了多少。
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

pub const FrameArena = struct {
    backing: Allocator,
    /// 当前在用的块（一帧内不够时另开新块，旧块放进 `retired`，`reset` 时合并）
    block: []u8 = &.{},
    used: usize = 0,
    retired: std.ArrayList([]u8) = .empty,
    /// 本帧分配了多少字节（含对齐浪费），和历史最高
    frame_bytes: usize = 0,
    peak_bytes: usize = 0,

    const poison = builtin.mode == .debug or builtin.mode == .safe;
    const min_block = 64 * 1024;

    pub fn init(backing: Allocator) FrameArena {
        return .{ .backing = backing };
    }

    pub fn deinit(self: *FrameArena) void {
        for (self.retired.items) |b| self.backing.free(b);
        self.retired.deinit(self.backing);
        self.backing.free(self.block);
        self.* = undefined;
    }

    pub fn allocator(self: *FrameArena) Allocator {
        return .{ .ptr = self, .vtable = &vtable };
    }

    /// 下一帧开始时调：本帧分配的全部作废。这一帧开过新块时合并成一块够一整帧用的。
    pub fn reset(self: *FrameArena) void {
        self.peak_bytes = @max(self.peak_bytes, self.frame_bytes);
        if (self.retired.items.len > 0) {
            for (self.retired.items) |b| self.backing.free(b);
            self.retired.clearRetainingCapacity();
            self.backing.free(self.block);
            // 合并失败就先空着，下次分配再试
            self.block = self.backing.alloc(u8, std.math.ceilPowerOfTwoAssert(usize, @max(self.peak_bytes, min_block))) catch &.{};
        } else if (poison) {
            @memset(self.block[0..self.used], 0xaa);
        }
        self.used = 0;
        self.frame_bytes = 0;
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, _: usize) ?[*]u8 {
        const self: *FrameArena = @ptrCast(@alignCast(ctx)); // 安全：ctx 就是 allocator() 放进去的 self
        const a = alignment.toByteUnits();
        if (self.bump(len, a)) |p| return p;
        // 当前块不够：开一块至少翻倍的新块，旧块留到 reset（已经发出去的切片还指着它）
        const size = @max(std.math.ceilPowerOfTwoAssert(usize, len + a), self.block.len * 2, min_block);
        const fresh = self.backing.alloc(u8, size) catch return null;
        if (self.block.len > 0) self.retired.append(self.backing, self.block) catch {
            self.backing.free(fresh);
            return null;
        };
        self.block = fresh;
        self.used = 0;
        return self.bump(len, a);
    }

    fn bump(self: *FrameArena, len: usize, a: usize) ?[*]u8 {
        const base = @intFromPtr(self.block.ptr);
        const start = std.mem.alignForward(usize, base + self.used, a) - base;
        if (start + len > self.block.len) return null;
        self.frame_bytes += start + len - self.used;
        self.used = start + len;
        return self.block.ptr + start;
    }

    /// 只有最后一次分配能就地变大变小（帧内数组边建边长的常见情况）。
    fn resize(ctx: *anyopaque, memory: []u8, _: Alignment, new_len: usize, _: usize) bool {
        const self: *FrameArena = @ptrCast(@alignCast(ctx)); // 安全：同 alloc
        if (!self.isLast(memory)) return new_len <= memory.len;
        const start = self.used - memory.len;
        if (start + new_len > self.block.len) return false;
        if (new_len > memory.len) self.frame_bytes += new_len - memory.len;
        self.used = start + new_len;
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        return if (resize(ctx, memory, alignment, new_len, ret_addr)) memory.ptr else null;
    }

    /// 释放最后一次分配时退回指针，其余的等 reset。
    fn free(ctx: *anyopaque, memory: []u8, _: Alignment, _: usize) void {
        const self: *FrameArena = @ptrCast(@alignCast(ctx)); // 安全：同 alloc
        if (self.isLast(memory)) self.used -= memory.len;
    }

    fn isLast(self: *const FrameArena, memory: []u8) bool {
        return self.block.len > 0 and memory.ptr + memory.len == self.block.ptr + self.used;
    }

    const vtable: Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };
};

const testing = std.testing;

test "帧 arena：分配、对齐、reset 后复用同一块内存" {
    var arena: FrameArena = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const x = try a.alloc(u8, 3);
    const y = try a.alignedAlloc(u64, .@"64", 4);
    try testing.expect(std.mem.isAligned(@intFromPtr(y.ptr), 64));
    try testing.expect(@intFromPtr(y.ptr) >= @intFromPtr(x.ptr) + 3);
    const first = arena.block.ptr;
    arena.reset();
    _ = try a.alloc(u8, 10);
    try testing.expectEqual(first, arena.block.ptr);
}

test "帧 arena：一帧超过一块时开新块，reset 后合并成一块，稳定后不再分配" {
    var arena: FrameArena = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (0..3) |frame| {
        for (0..100) |_| _ = try a.alloc(u8, 4096);
        if (frame >= 1) try testing.expectEqual(0, arena.retired.items.len);
        arena.reset();
    }
    try testing.expect(arena.block.len >= 100 * 4096);
}

test "帧 arena：最后一次分配可以就地长，数组边建边长不搬家" {
    var arena: FrameArena = .init(testing.allocator);
    defer arena.deinit();
    var list: std.ArrayList(u32) = .empty;
    for (0..1000) |i| try list.append(arena.allocator(), @intCast(i));
    try testing.expectEqual(999, list.items[999]);
    try testing.expect(arena.frame_bytes < 1000 * 4 * 2);
}

test "帧 arena：调试构建里 reset 用垃圾值填满用过的内存" {
    if (!FrameArena.poison) return error.SkipZigTest;
    var arena: FrameArena = .init(testing.allocator);
    defer arena.deinit();
    const s = try arena.allocator().dupe(u8, "hello");
    arena.reset();
    try testing.expectEqualSlices(u8, "\xaa\xaa\xaa\xaa\xaa", s);
}
