// 异步建议：input_text 拿到输入框的文字，按它请求；filter = false 不再本地过滤，loading 时建议列表显示加载中。
// 输入的话题不在建议里也能加（默认允许自定义值）
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("remote.zig");

const topics = [_][]const u8{ "前端工程化", "前端性能", "组件设计", "设计系统", "无障碍", "国际化", "可视化", "测试", "构建工具", "状态管理" };

const State = struct {
    tags: kit.TagList = .{},
    query: std.ArrayList(u8) = .empty,
    ready: bool = false,
    /// 模拟接口：输入停下 0.5 秒后按关键词返回
    due: ?f64 = null,
    results: [topics.len][]const u8 = undefined,
    count: usize = 0,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.tags.deinit(gpa);
        s.query.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (!s.ready) {
        s.ready = true;
        s.tags.append(g.gpa(), "组件设计") catch {};
    }
    const now = g.core.input.time;
    if (s.due) |due| if (now >= due) {
        s.due = null;
        s.count = 0;
        const q = std.mem.trim(u8, s.query.items, " ");
        for (topics) |t| if (std.mem.find(u8, t, q) != null) {
            s.results[s.count] = t;
            s.count += 1;
        };
    } else g.core.wakeAt(due);
    const f = g.field("话题", .{ .description = "输入“前端”“设计”试试" });
    defer f.end();
    const r = g.tagsInput("话题", &s.tags, s.results[0..s.count], .{ .input_text = &s.query, .filter = false, .loading = s.due != null, .max = 5 });
    if (r.text_changed) {
        if (std.mem.trim(u8, s.query.items, " ").len == 0) {
            s.due = null;
            s.count = 0;
        } else s.due = now + 0.5;
    }
}
