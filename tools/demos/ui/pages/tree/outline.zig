// 培训手册的目录：搜索过滤（匹配的加粗、上级展开，清空后回到原来的展开状态）
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("outline.zig");

const Section = struct { id: []const u8, title: []const u8, children: ?[]const Section = null };

const outline = [_]Section{
    .{ .id = "intro", .title = "第一章 入职须知", .children = &.{ .{ .id = "intro-culture", .title = "公司文化" }, .{ .id = "intro-it", .title = "账号与设备" } } },
    .{ .id = "process", .title = "第二章 采购流程", .children = &.{ .{ .id = "process-request", .title = "请购单" }, .{ .id = "process-quote", .title = "询价与比价" }, .{ .id = "process-contract", .title = "合同审批" } } },
    .{ .id = "quality", .title = "第三章 来料检验", .children = &.{ .{ .id = "quality-sampling", .title = "抽样方案" }, .{ .id = "quality-report", .title = "检验报告" } } },
    .{ .id = "appendix", .title = "附录 表单模板" },
};

const Sections = struct {
    pub fn key(s: *const Section) []const u8 {
        return s.id;
    }
    pub fn label(s: *const Section) []const u8 {
        return s.title;
    }
    pub fn children(s: *const Section) ?[]const Section {
        return s.children;
    }
};

const State = struct {
    tree: kit.TreeState = .{},
    query: std.ArrayList(u8) = .empty,
    ready: bool = false,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.tree.deinit(gpa);
        s.query.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (!s.ready) {
        s.ready = true;
        for ([_][]const u8{ "intro", "process", "quality" }) |k| s.tree.expanded.put(g.core.gpa, k);
    }
    var c = g.card(.{ .padding = .sm });
    defer c.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    _ = g.searchField(&s.query, .{ .placeholder = "搜索章节（试试“检验”）" });
    {
        var t = g.tree(Section, Sections, "手册目录", &outline, &s.tree, .{ .filter = s.query.items, .raw = .{ .max_height_px = 18 * 16 } });
        t.end();
    }
    _ = g.small("搜索时只留下匹配的章节和它们的上级；拖动调整层级与顺序还没做", .{ .tone = .muted });
}
