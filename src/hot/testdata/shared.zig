//! 热重载测试：宿主和两版测试插件共用的上下文类型（单独的模块，两边的类型名一样）
const std = @import("std");

pub const Ctx = struct {
    gpa: std.mem.Allocator,
    /// 插件每次 update 把自己状态里的东西抄出来，测试据此检查状态有没有搬过去
    count: u64 = 0,
    list_len: usize = 0,
    name: [16]u8 = @splat(0),
    name_len: usize = 0,
    /// 哪一版在跑（'A' / 'B'）
    version: u8 = 0,

    pub fn setName(c: *Ctx, s: []const u8) void {
        const n = @min(s.len, c.name.len);
        @memcpy(c.name[0..n], s[0..n]);
        c.name_len = n;
    }
};
