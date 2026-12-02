// 前置图标、个数上限、外观与状态；Field 的 required、readonly、disabled 交给里面的输入框。
// accept_on_blur 关掉后，失焦时没确认的文字留在框里，不自动变成标签（收件人这类要确认的输入）
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("states.zig");

const State = struct {
    topics: kit.TagList = .{},
    keywords: kit.TagList = .{},
    recipients: kit.TagList = .{},
    fixed: kit.TagList = .{},
    ready: bool = false,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        inline for (.{ "topics", "keywords", "recipients", "fixed" }) |n| @field(s, n).deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (!s.ready) {
        s.ready = true;
        for ([_][]const u8{ "vue", "tsx" }) |t| s.topics.append(g.gpa(), t) catch {};
        s.recipients.append(g.gpa(), "lin@company.cn") catch {};
        for ([_][]const u8{ "设计", "前端" }) |t| s.fixed.append(g.gpa(), t) catch {};
    }
    const none = &[_][]const u8{};
    const grid = g.grid(.{ .layout = .{ .gap = .lg }, .raw = .{ .min_item_em = 16.0 * 16.0 / 15.0 } });
    defer grid.end();
    {
        const f = g.field("话题", .{ .description = g.core.fmt("最多 3 个，已有 {d} 个", .{s.topics.len()}) });
        defer f.end();
        _ = g.tagsInput("话题", &s.topics, none, .{ .max = 3, .icon = &kit.lucide.hash, .clearable = true, .placeholder = "输入后回车" });
    }
    {
        const f = g.field("关键词", .{ .required = true, .err = if (s.keywords.len() == 0) "至少填一个关键词" else null });
        defer f.end();
        _ = g.tagsInput("关键词", &s.keywords, none, .{ .variant = .soft, .placeholder = "逗号或分号分隔" });
    }
    {
        const f = g.field("收件人", .{ .description = "回车才算一个；失焦时没确认的文字留在框里" });
        defer f.end();
        _ = g.tagsInput("收件人", &s.recipients, none, .{ .accept_on_blur = false, .radius = .full, .placeholder = "邮箱，回车确认" });
    }
    {
        const f = g.field("只读", .{ .readonly = true });
        defer f.end();
        _ = g.tagsInput("只读", &s.fixed, none, .{});
    }
    const f = g.field("不可用", .{ .disabled = true });
    defer f.end();
    _ = g.tagsInput("不可用", &s.fixed, none, .{ .size = .sm });
}
