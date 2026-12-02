// 文件树：取数据的函数读自己的结构，图标按展开状态换；单选，高度超过 17rem 时在树里滚动
const kit = @import("kit");
const ui = @import("ui");
pub const source = @embedFile("files.zig");

const Entry = struct { path: []const u8, name: []const u8, children: ?[]const Entry = null };

const files = [_]Entry{
    .{ .path = "/src", .name = "src", .children = &.{
        .{ .path = "/src/components", .name = "components", .children = &.{
            .{ .path = "/src/components/Button.tsx", .name = "Button.tsx" },
            .{ .path = "/src/components/Card.tsx", .name = "Card.tsx" },
            .{ .path = "/src/components/Dialog.tsx", .name = "Dialog.tsx" },
        } },
        .{ .path = "/src/pages", .name = "pages", .children = &.{
            .{ .path = "/src/pages/Home.tsx", .name = "Home.tsx" },
            .{ .path = "/src/pages/Orders.tsx", .name = "Orders.tsx" },
        } },
        .{ .path = "/src/main.ts", .name = "main.ts" },
        .{ .path = "/src/router.ts", .name = "router.ts" },
    } },
    .{ .path = "/public", .name = "public", .children = &.{.{ .path = "/public/favicon.svg", .name = "favicon.svg" }} },
    .{ .path = "/package.json", .name = "package.json" },
    .{ .path = "/README.md", .name = "README.md" },
};

const Files = struct {
    pub fn key(e: *const Entry) []const u8 {
        return e.path;
    }
    pub fn label(e: *const Entry) []const u8 {
        return e.name;
    }
    pub fn children(e: *const Entry) ?[]const Entry {
        return e.children;
    }
    pub fn icon(e: *const Entry, expanded: bool) ?*const ui.Vector {
        if (e.children != null) return if (expanded) &kit.lucide.folder_open else &kit.lucide.folder;
        if (std.mem.endsWith(u8, e.name, ".json")) return &kit.lucide.file_json;
        if (std.mem.endsWith(u8, e.name, ".md")) return &kit.lucide.file_text;
        return &kit.lucide.file_code;
    }
};
const std = @import("std");

const State = struct {
    tree: kit.TreeState = .{},
    ready: bool = false,
    opened: ?[]const u8 = null,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.tree.deinit(gpa);
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (!s.ready) {
        s.ready = true;
        s.tree.expanded.put(g.core.gpa, "/src");
        s.tree.expanded.put(g.core.gpa, "/src/components");
        s.tree.selected.put(g.core.gpa, "/src/components/Button.tsx");
    }
    var c = g.card(.{ .padding = .sm });
    defer c.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        var t = g.tree(Entry, Files, "项目文件", &files, &s.tree, .{ .selection = .single, .raw = .{ .max_height_px = 17 * 16 } });
        t.end();
        if (t.activated) |entry| s.opened = entry.path;
    }
    const sel = if (s.tree.selected.count() > 0) s.tree.selected.keys()[0] else "无";
    _ = g.small(g.core.fmt("选中：{s}", .{sel}), .{ .tone = .muted });
    if (s.opened) |path| _ = g.small(g.core.fmt("已打开：{s}", .{path}), .{ .tone = .muted });
}
