//! 记账的分配器：包住另一个分配器，统计分配次数、实时占用和峰值（字节按成功的分配、改长和释放计算）。
//! 界面基准（`bench-ui --memory`、稳定帧零分配）和 `zw ui soak`（反复切页看堆会不会涨）共用。
//!
//!   var counting: core.Counting = .{ .child = gpa };
//!   const a = counting.allocator();
//!   ... 用 a ...
//!   std.debug.print("{d} 次，现存 {d} 字节，峰值 {d}\n", .{ counting.count, counting.live, counting.peak });
const std = @import("std");

pub const Counting = struct {
    child: std.mem.Allocator,
    /// 分配和换地方改长的次数
    count: usize = 0,
    /// 现在占着的字节
    live: usize = 0,
    /// 占用的最高点（`resetPeak` 后重新算）
    peak: usize = 0,

    pub fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    pub fn resetPeak(self: *Counting) void {
        self.peak = self.live;
    }

    fn resized(self: *Counting, old: usize, new: usize) void {
        self.live = self.live - old + new;
        self.peak = @max(self.peak, self.live);
    }

    fn alloc(ctx: *anyopaque, len: usize, a: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        self.count += 1;
        const mem = self.child.rawAlloc(len, a, ra) orelse return null;
        self.resized(0, len);
        return mem;
    }

    fn resize(ctx: *anyopaque, m: []u8, a: std.mem.Alignment, n: usize, ra: usize) bool {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        if (!self.child.rawResize(m, a, n, ra)) return false;
        self.resized(m.len, n);
        return true;
    }

    fn remap(ctx: *anyopaque, m: []u8, a: std.mem.Alignment, n: usize, ra: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        self.count += 1;
        const mem = self.child.rawRemap(m, a, n, ra) orelse return null;
        self.resized(m.len, n);
        return mem;
    }

    fn free(ctx: *anyopaque, m: []u8, a: std.mem.Alignment, ra: usize) void {
        const self: *Counting = @ptrCast(@alignCast(ctx));
        self.child.rawFree(m, a, ra);
        self.live -= m.len;
    }
};

test "记账的分配器：次数、现存、峰值，全部释放后归零" {
    var c: Counting = .{ .child = std.testing.allocator };
    const a = c.allocator();
    const x = try a.alloc(u8, 100);
    var y = try a.alloc(u8, 50);
    y = try a.realloc(y, 200);
    try std.testing.expectEqual(@as(usize, 300), c.live);
    a.free(x);
    a.free(y);
    try std.testing.expectEqual(@as(usize, 0), c.live);
    try std.testing.expectEqual(@as(usize, 300), c.peak);
    try std.testing.expect(c.count >= 2);
}
