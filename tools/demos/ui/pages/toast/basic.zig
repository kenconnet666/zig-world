// 控制器建一次、放一个显示区域，在任意位置 show；可撤销的删除；上传：先 loading，完成后用同一个 key 换成结果
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("basic.zig");

const L = kit.lucide;
const messages = [_]struct { kit.toast.Tone, []const u8, []const u8 }{
    .{ .success, "已保存", "改动已同步到所有设备。" },
    .{ .info, "有新版本", "刷新页面即可使用 2.4.0。" },
    .{ .warning, "存储空间不足", "还剩 2 GB，请清理回收站。" },
    .{ .danger, "发送失败", "对方的邮箱地址无效。" },
};

const State = struct {
    toaster: kit.Toaster,
    undo: ?kit.Toaster.Id = null,
    /// 模拟的上传：开始的时刻，1.8 秒后完成（七成成功）
    upload_at: ?f64 = null,
    pub fn deinit(s: *State, _: std.mem.Allocator) void {
        s.toaster.deinit();
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{ .toaster = .init(g.gpa(), .{}) });
    const now = g.input().time;
    if (s.upload_at) |t0| {
        if (now - t0 >= 1.8) {
            s.upload_at = null;
            var prng: std.Random.DefaultPrng = .init(@bitCast(now));
            if (prng.random().float(f32) > 0.3)
                _ = s.toaster.success("report.pdf 上传完成", .{ .key = "upload" })
            else
                _ = s.toaster.@"error"("上传失败", .{ .key = "upload", .description = "Error: 网络中断" });
        } else g.core.wakeAt(t0 + 1.8);
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on } });
        defer row.end();
        for (messages, 0..) |msg, i| {
            _ = g.key(i);
            const tone: kit.button.Tone = switch (msg[0]) {
                inline else => |x| @field(kit.button.Tone, @tagName(x)),
            };
            if (g.button(msg[1], .{ .variant = .soft, .tone = tone, .size = .sm }).clicked)
                _ = s.toaster.show(.{ .tone = msg[0], .title = msg[1], .description = msg[2] });
        }
    }
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on } });
        defer row.end();
        if (g.button("删除（可撤销）", .{ .size = .sm, .variant = .surface, .tone = .neutral, .icon = &L.trash_2 }).clicked)
            s.undo = s.toaster.show(.{ .title = "已删除 3 个文件", .action = "撤销" });
        if (g.button("上传（loading → 结果）", .{ .size = .sm, .variant = .surface, .tone = .neutral, .icon = &L.upload }).clicked and s.upload_at == null) {
            _ = s.toaster.loading("正在上传 report.pdf", .{ .key = "upload" });
            s.upload_at = now;
        }
    }
    // 点了“撤销”：关掉那条、告诉结果
    if (g.toaster(&s.toaster, .{ .placement = .bottom_end }).action) |id| if (s.undo == id) {
        s.toaster.dismiss(id);
        _ = s.toaster.success("已恢复", .{});
        s.undo = null;
    };
}
