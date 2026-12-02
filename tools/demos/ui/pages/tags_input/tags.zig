// 输入与建议：自由输入的关键词（最多 6 个、可清空）；只能从团队成员里选的抄送
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("tags.zig");

const team = [_]kit.ListOption([]const u8){
    .{ .value = "yihang@example.com", .label = "周一航", .description = "yihang@example.com" },
    .{ .value = "xiaoman@example.com", .label = "林小满", .description = "xiaoman@example.com" },
    .{ .value = "chenmo@example.com", .label = "陈默", .description = "chenmo@example.com" },
    .{ .value = "xuyou@example.com", .label = "许悠", .description = "xuyou@example.com" },
};

const State = struct {
    keywords: kit.TagList = .{},
    recipients: kit.TagList = .{},
    ready: bool = false,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.keywords.deinit(gpa);
        s.recipients.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (!s.ready) {
        s.ready = true;
        for ([_][]const u8{ "组件库", "Vue", "TSX" }) |t| s.keywords.append(g.gpa(), t) catch {};
        s.recipients.append(g.gpa(), "xiaoman@example.com") catch {};
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const f = g.field("关键词", .{ .description = "回车或输入逗号加一个；粘贴时按逗号与换行拆开；最多 6 个" });
        defer f.end();
        _ = g.tagsInput("关键词", &s.keywords, &[_][]const u8{}, .{ .max = 6, .clearable = true });
    }
    const f = g.field("抄送", .{ .description = "只能从团队成员里选" });
    defer f.end();
    _ = g.tagsInput("抄送", &s.recipients, &team, .{ .allow_custom_value = false });
}
