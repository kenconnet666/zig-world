//! 内置插件：资源管理器（左侧视图“项目”）——工作目录的文件夹和文件（文件夹在前、按名字排，隐藏的和构建产物不列）。
//! 用组件库的树（kit.tree）：展开箭头、缩进参考线、文件类型图标（带颜色）、键盘导航、只建看得见的行。
//! 点一下选中，双击或 Enter 打开文件（Registry.requestOpen，宿主读文件）、展开 / 收起文件夹（同 IDEA 的项目树）。
//! 自己定的：每次构建重读展开的目录（界面只在有输入时构建），收着的文件夹不读（展开时树报告要加载，下一帧读）；
//! 换成文件监视是以后的事。
const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");
const kernel = @import("core").kernel;
const ide = @import("ide");

pub const name = "ide.explorer";
pub const inject = .{ide.Registry};

pub const State = struct {
    gpa: std.mem.Allocator,
    reg: *ide.Registry,
    /// 展开、选中的节点（key 是相对工作目录的路径）
    tree: kit.TreeState = .{},
};

pub fn init(self: *State, ctx: kernel.Ctx(@This()), _: struct {}) !void {
    self.* = .{ .gpa = ctx.gpa(), .reg = ctx.get(ide.Registry) };
    try self.reg.addView(ctx.scope, .{ .id = "explorer", .title = "项目", .icon = &kit.lucide.folder, .hotkey = .parse("Alt+1"), .draw = .of(self, draw) });
    try self.reg.addCommand(ctx.scope, .{ .command = .{ .id = "explorer.goto_file", .label = "转到文件…", .icon = &kit.lucide.file_search, .hotkey = .parse("Ctrl+Shift+N"), .group = "导航", .in_inputs = true }, .run = .of(self, gotoFile) });
}

/// 转到文件（同 IDEA 的 Ctrl+Shift+N）：列出工作目录里的文件（和项目树一样不列隐藏的和构建产物），
/// 在跳转框里按文件名搜、下面一行是目录。自己定的：每次打开都重新走一遍（这个仓库几千个文件，几十毫秒），最多 20000 个
fn gotoFile(self: *State, _: void) void {
    var arena: std.heap.ArenaAllocator = .init(self.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var places: std.ArrayList(ide.Place) = .empty;
    walk(a, ".", &places);
    std.mem.sort(ide.Place, places.items, {}, struct {
        fn f(_: void, x: ide.Place, y: ide.Place) bool {
            return std.ascii.lessThanIgnoreCase(x.path, y.path);
        }
    }.f);
    self.reg.pickPlace("转到文件", places.items);
}

fn walk(a: std.mem.Allocator, dir_path: []const u8, out: *std.ArrayList(ide.Place)) void {
    var dir = std.Io.Dir.cwd().openDir(io(), dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io());
    var it = dir.iterate();
    while (it.next(io()) catch null) |e| {
        if (out.items.len >= 20000) return;
        if (skipped(e.name)) continue;
        const full = if (std.mem.eql(u8, dir_path, ".")) a.dupe(u8, e.name) catch return else std.Io.Dir.path.join(a, &.{ dir_path, e.name }) catch return;
        if (e.kind == .directory) {
            walk(a, full, out);
            continue;
        }
        out.append(a, .{ .label = std.Io.Dir.path.basename(full), .detail = std.Io.Dir.path.dirname(full) orelse "", .path = full }) catch return;
    }
}

pub fn deinit(self: *State, _: kernel.Ctx(@This())) void {
    self.tree.deinit(self.gpa);
}

fn io() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

/// 一个文件或文件夹：children 只有展开的文件夹才读（收着的是 null，树按 hasChildren 画展开箭头）
const Entry = struct {
    path: []const u8,
    name: []const u8,
    dir: bool,
    children: ?[]const Entry = null,
    kind: Kind = .file,

    /// file：项目里的文件和文件夹（也包括外部库里的）；libraries：“外部库”这一项；library：一个外部库的根
    const Kind = enum { file, libraries, library };
};

/// “外部库”那一项的 key（不会是文件路径）
const libraries_key = "<external-libraries>";

/// 树取数据的方式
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
    pub fn hasChildren(e: *const Entry) bool {
        return e.dir;
    }
    pub fn icon(e: *const Entry, expanded: bool) ?*const ui.Vector {
        return switch (e.kind) {
            .libraries => &kit.lucide.library_big,
            .library => &kit.lucide.package,
            .file => (if (e.dir) ide.file_icon.folder(e.name, expanded) else ide.file_icon.of(e.name)).vector,
        };
    }
    pub fn iconColor(e: *const Entry) ?ui.Color {
        return switch (e.kind) {
            .libraries, .library => .text_muted,
            .file => (if (e.dir) ide.file_icon.folder(e.name, false) else ide.file_icon.of(e.name)).color,
        };
    }
};

fn skipped(n: []const u8) bool {
    return n.len == 0 or n[0] == '.' or std.mem.eql(u8, n, "zig-out") or std.mem.eql(u8, n, "node_modules");
}

fn draw(self: *State, g: *kit.Gui) void {
    const a = g.core.arena();
    const items = withLibraries(self, a, list(self, a, "."));
    var t = g.tree(Entry, Files, "项目文件", items, &self.tree, .{ .selection = .single, .guides = true, .layout = .{ .grow = .on, .min_height = .none } });
    t.end();
    // 刚展开、还没读的文件夹：下一帧按展开的状态读它
    if (t.load != null) g.core.wakeAt(g.input().time);
    // 双击或 Enter：文件打开，文件夹展开 / 收起
    const e = t.activated orelse return;
    if (!e.dir) return self.reg.requestOpen(e.path);
    if (self.tree.expanded.has(e.path)) self.tree.expanded.remove(self.gpa, e.path) else self.tree.expanded.put(self.gpa, e.path);
    g.core.wakeAt(g.input().time);
}

/// 项目的文件后面接“外部库”（语言插件登记的 Registry.library_roots，同 IDEA 的 External Libraries）：
/// 展开它列出各个库，展开一个库按绝对路径读它的目录（里面的文件双击照样打开）
fn withLibraries(self: *State, a: std.mem.Allocator, project: []const Entry) []const Entry {
    const roots = self.reg.library_roots.items;
    if (roots.len == 0) return project;
    var libs: ?[]const Entry = null;
    if (self.tree.expanded.has(libraries_key)) {
        const out = a.alloc(Entry, roots.len) catch return project;
        for (roots, out) |r, *e| e.* = .{
            .path = r.path,
            .name = r.title,
            .dir = true,
            .kind = .library,
            .children = if (self.tree.expanded.has(r.path)) list(self, a, r.path) else null,
        };
        libs = out;
    }
    const all = a.alloc(Entry, project.len + 1) catch return project;
    @memcpy(all[0..project.len], project);
    all[project.len] = .{ .path = libraries_key, .name = "外部库", .dir = true, .kind = .libraries, .children = libs };
    return all;
}

/// 一层目录：文件夹在前、按名字排；展开的文件夹接着读它的内容（都在帧 arena 里）
fn list(self: *State, a: std.mem.Allocator, dir_path: []const u8) []const Entry {
    var dir = std.Io.Dir.cwd().openDir(io(), dir_path, .{ .iterate = true }) catch return &.{};
    defer dir.close(io());
    var out: std.ArrayList(Entry) = .empty;
    var it = dir.iterate();
    while (it.next(io()) catch null) |e| {
        if (skipped(e.name)) continue;
        const n = a.dupe(u8, e.name) catch break;
        const full = if (std.mem.eql(u8, dir_path, ".")) n else std.Io.Dir.path.join(a, &.{ dir_path, n }) catch break;
        out.append(a, .{ .path = full, .name = n, .dir = e.kind == .directory }) catch break;
    }
    std.mem.sort(Entry, out.items, {}, struct {
        fn f(_: void, x: Entry, y: Entry) bool {
            if (x.dir != y.dir) return x.dir;
            return std.ascii.lessThanIgnoreCase(x.name, y.name);
        }
    }.f);
    for (out.items) |*e| if (e.dir and self.tree.expanded.has(e.path)) {
        e.children = list(self, a, e.path);
    };
    return out.items;
}
