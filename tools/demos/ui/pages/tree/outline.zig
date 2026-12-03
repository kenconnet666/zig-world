// 培训手册的目录：搜索过滤（匹配的加粗、上级展开，清空后回到原来的展开状态），拖动调整层级与顺序（或 Alt + 方向键），附录不能再往下放
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("outline.zig");

const Section = struct { id: []const u8, title: []const u8, appendix: bool = false, children: ?[]const Section = null };

const outline = [_]Section{
    .{ .id = "intro", .title = "第一章 入职须知", .children = &.{ .{ .id = "intro-culture", .title = "公司文化" }, .{ .id = "intro-it", .title = "账号与设备" } } },
    .{ .id = "process", .title = "第二章 采购流程", .children = &.{ .{ .id = "process-request", .title = "请购单" }, .{ .id = "process-quote", .title = "询价与比价" }, .{ .id = "process-contract", .title = "合同审批" } } },
    .{ .id = "quality", .title = "第三章 来料检验", .children = &.{ .{ .id = "quality-sampling", .title = "抽样方案" }, .{ .id = "quality-report", .title = "检验报告" } } },
    .{ .id = "appendix", .title = "附录 表单模板", .appendix = true },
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
    /// 移动后生成新数据用（kit.tree.moveNode）
    pub fn withChildren(s: *const Section, kids: []const Section) Section {
        var out = s.*;
        out.children = kids;
        return out;
    }
    /// 附录放在第一层，不放进别的章节里，也不接收子节点
    pub fn canDrop(s: *const Section, to: kit.TreeMoveTarget) bool {
        if (s.appendix) return to.parent == null;
        return if (to.parent) |p| !std.mem.eql(u8, p, "appendix") else true;
    }
};

const State = struct {
    tree: kit.TreeState = .{},
    query: std.ArrayList(u8) = .empty,
    /// 当前的目录（移动后换成新生成的，切片分配在 arena 里）
    sections: []const Section = &outline,
    arena: ?std.heap.ArenaAllocator = null,
    moves: u32 = 0,
    ready: bool = false,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.tree.deinit(gpa);
        s.query.deinit(gpa);
        if (s.arena) |*a| a.deinit();
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (!s.ready) {
        s.ready = true;
        s.arena = .init(g.core.gpa);
        for ([_][]const u8{ "intro", "process", "quality" }) |k| s.tree.expanded.put(g.core.gpa, k);
    }
    var c = g.card(.{ .padding = .sm });
    defer c.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    _ = g.searchField(&s.query, .{ .placeholder = "搜索章节（试试“检验”）" });
    {
        var t = g.tree(Section, Sections, "手册目录", s.sections, &s.tree, .{ .filter = s.query.items, .reorderable = true, .raw = .{ .max_height_px = 18 * 16 } });
        t.end();
        // 移动：生成新数据换上（没动的子树共用）
        if (t.moved) |mv| if (kit.tree.moveNode(Section, Sections, s.arena.?.allocator(), s.sections, mv.key, mv.target) catch null) |next| {
            s.sections = next;
            s.moves += 1;
        };
    }
    _ = g.small(g.fmt("拖动标题调整层级与顺序，或选中后按 Alt + 方向键；已移动 {d} 次", .{s.moves}), .{ .tone = .muted });
}
