// 粗细跟字号档位缩放；不写 value 是不确定进度；上传进度用 value_text 改读屏念的话
const kit = @import("kit");
pub const source = @embedFile("shapes.zig");

const State = struct { uploaded: u32 = 3 };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .lg } });
    defer col.end();
    inline for (.{ .xs, .sm, .md, .lg }) |size| {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .md } });
        defer row.end();
        _ = g.small(@tagName(size), .{ .tone = .muted });
        _ = g.progress(.{ .value = 62, .size = size, .radius = if (size == .lg) .sm else .full, .a11y = .{ .label = "粗细 " ++ @tagName(size) } });
    }
    {
        const c = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
        defer c.end();
        {
            const row = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm } });
            defer row.end();
            g.spinner(.{ .size = .sm });
            _ = g.text("正在连接服务器…（不确定进度：不写 value）", .{ .size = .sm });
        }
        _ = g.progress(.{ .a11y = .{ .label = "正在连接服务器" } });
    }
    const c = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs } });
    defer c.end();
    {
        const row = g.flex(.{ .layout = .{ .align_items = .center, .justify = .between } });
        defer row.end();
        _ = g.text(g.core.fmt("已上传 {d} / 8 个文件", .{s.uploaded}), .{ .size = .sm });
        if (g.button("再传一个", .{ .size = .sm, .variant = .soft, .disabled = s.uploaded >= 8 }).clicked) s.uploaded += 1;
    }
    _ = g.progress(.{
        .value = @floatFromInt(s.uploaded),
        .max = 8,
        .tone = if (s.uploaded >= 8) .success else .accent,
        .a11y = .{ .label = "上传进度" },
        .value_text = g.core.fmt("已上传 {d} 个文件，共 8 个", .{s.uploaded}),
    });
}
