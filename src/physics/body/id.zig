//! 物体编号：32 位里放下标（23 位）和序号（8 位），最高位留给宽相（四叉树用它区分"物体"和"节点"）。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Body/BodyID.h（MIT）。
//! 自己定的：物体编号用 32 位（不用 core 的 64 位句柄）：宽相的树、物体对、接触缓存里都按 32 位存，
//! 和上游一致方便对拍；800 多万个物体够用。序号 8 位，复用槽位时加一（回绕，和上游一样），旧编号查不到新物体；无效编号的下标是最大值，所以序号 0xff 也不会撞上。
const std = @import("std");

pub const BodyId = packed struct(u32) {
    index: u23 = max_index,
    sequence: u8 = 0xff,
    /// 宽相内部用，物体编号这一位总是 0
    broad_phase_bit: u1 = 0,

    pub const max_index: u23 = std.math.maxInt(u23);
    pub const max_sequence: u8 = 0xff;
    pub const invalid: BodyId = .{};

    pub fn init(index: u32, sequence: u8) BodyId {
        std.debug.assert(index < max_index);
        return .{ .index = @intCast(index), .sequence = sequence };
    }

    pub fn fromRaw(v: u32) BodyId {
        return @bitCast(v);
    }

    pub fn raw(id: BodyId) u32 {
        return @bitCast(id);
    }

    pub fn isInvalid(id: BodyId) bool {
        return id.raw() == invalid.raw();
    }

    pub fn eql(a: BodyId, b: BodyId) bool {
        return a.raw() == b.raw();
    }

    /// 排序 / 比大小（物体对按编号定序）
    pub fn lessThan(a: BodyId, b: BodyId) bool {
        return a.raw() < b.raw();
    }
};

test "物体编号：下标、序号、无效值" {
    const id = BodyId.init(1234, 7);
    try std.testing.expectEqual(1234, id.index);
    try std.testing.expectEqual(7, id.sequence);
    try std.testing.expectEqual(0, id.broad_phase_bit);
    try std.testing.expectEqual(@as(u32, (7 << 23) | 1234), id.raw());
    try std.testing.expect(BodyId.invalid.isInvalid());
    try std.testing.expectEqual(@as(u32, 0x7fffffff), BodyId.invalid.raw());
    try std.testing.expect(BodyId.init(1, 0).lessThan(BodyId.init(2, 0)));
}
