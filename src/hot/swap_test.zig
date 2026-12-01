//! 热重载的验收测试（plan Z7："换 1000 次不泄漏不崩溃"）：两版状态布局不同的测试插件来回换 1000 次，
//! 每次换完调一次 update，计数和列表一直累加（状态每次都搬过去了），名字一直是第一版的字符串常量（从旧库里复制出来的），
//! 测试分配器查泄漏。两个插件 DLL 由构建脚本编好，路径从构建选项传进来。
const std = @import("std");
const hot = @import("hot");
const shared = @import("hot_test_shared");
const paths = @import("hot_test_paths");

test "热重载：两版插件来回换 1000 次，状态一直搬过去，不泄漏不崩溃" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(dir);

    var ctx: shared.Ctx = .{ .gpa = gpa };
    var host = hot.Host(shared.Ctx).init(gpa, io, dir);
    defer host.deinit(&ctx);

    const swaps = 1000;
    const t0 = std.Io.Clock.awake.now(io);
    for (0..swaps) |i| {
        try std.testing.expect(try host.load(if (i % 2 == 0) paths.plugin_a else paths.plugin_b, &ctx));
        host.update(&ctx);
        try std.testing.expectEqual(@as(u64, i + 1), ctx.count);
        try std.testing.expectEqual(i + 1, ctx.list_len);
        try std.testing.expectEqualStrings("alpha", ctx.name[0..ctx.name_len]);
        try std.testing.expectEqual(@as(u8, if (i % 2 == 0) 'A' else 'B'), ctx.version);
    }
    try std.testing.expectEqual(@as(u32, swaps - 1), host.reloads);
    // 同一版再装一次：不换
    try std.testing.expect(!try host.load(paths.plugin_b, &ctx));
    const ms = @as(f64, @floatFromInt(t0.untilNow(io, .awake).nanoseconds)) / 1e6;
    std.debug.print("hot swap test: {d} swaps in {d:.0} ms ({d:.2} ms per swap)\n", .{ swaps, ms, ms / swaps });
}
