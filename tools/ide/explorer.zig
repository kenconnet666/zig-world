//! 内置插件：资源管理器（左侧视图）——列出工作目录的文件夹和文件（文件夹在前、按名字排，隐藏的和构建产物不列），
//! 点文件夹展开 / 收起，点文件请求打开（Registry.requestOpen，宿主读文件）。
//! 自己定的：每次构建重读展开的目录（界面只在有输入时构建）；换成文件监视、虚拟化的树是插件讨论时的事。
const std = @import("std");
const kit = @import("kit");
const kernel = @import("core").kernel;
const ide = @import("ide");

pub const name = "ide.explorer";
pub const inject = .{ide.Registry};

pub const State = struct {
    gpa: std.mem.Allocator,
    reg: *ide.Registry,
    /// 展开的文件夹（相对工作目录的路径，键归它）
    expanded: std.StringHashMapUnmanaged(void) = .empty,
};

pub fn init(self: *State, ctx: kernel.Ctx(@This()), _: struct {}) !void {
    self.* = .{ .gpa = ctx.gpa(), .reg = ctx.get(ide.Registry) };
    try self.reg.addView(ctx.scope, .{ .id = "explorer", .title = "项目", .icon = &kit.lucide.folder, .hotkey = .parse("Alt+1"), .draw = .of(self, draw) });
}

pub fn deinit(self: *State, _: kernel.Ctx(@This())) void {
    var it = self.expanded.keyIterator();
    while (it.next()) |k| self.gpa.free(k.*);
    self.expanded.deinit(self.gpa);
}

fn io() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

const Entry = struct { name: []const u8, dir: bool };

fn skipped(n: []const u8) bool {
    return n.len == 0 or n[0] == '.' or std.mem.eql(u8, n, "zig-out") or std.mem.eql(u8, n, "node_modules");
}

fn draw(self: *State, g: *kit.Gui) void {
    const area = g.scrollArea(.{ .layout = .{ .grow = .on, .min_height = .none } });
    defer area.end();
    const col = g.flex(.{ .layout = .{ .direction = .column, .padding = .{ .x = .xs } } });
    defer col.end();
    list(self, g, ".", 0);
}

/// 一层目录：文件夹在前、按名字排；展开的文件夹接着列它的内容
fn list(self: *State, g: *kit.Gui, dir_path: []const u8, depth: u32) void {
    const a = g.core.arena();
    var dir = std.Io.Dir.cwd().openDir(io(), dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io());
    var entries: std.ArrayList(Entry) = .empty;
    var it = dir.iterate();
    while (it.next(io()) catch null) |e| {
        if (skipped(e.name)) continue;
        entries.append(a, .{ .name = a.dupe(u8, e.name) catch return, .dir = e.kind == .directory }) catch return;
    }
    std.mem.sort(Entry, entries.items, {}, struct {
        fn f(_: void, x: Entry, y: Entry) bool {
            if (x.dir != y.dir) return x.dir;
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.f);
    for (entries.items) |e| {
        const full = if (std.mem.eql(u8, dir_path, ".")) e.name else std.Io.Dir.path.join(a, &.{ dir_path, e.name }) catch return;
        _ = g.core.key(std.hash.Wyhash.hash(0, full));
        const open = e.dir and self.expanded.contains(full);
        // 一行：按层级缩进 + 图标和名字；展开的文件夹在这一行后面接着列它的内容
        const row = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center } });
        if (depth > 0) g.flex(.{ .raw = .{ .width_px = @as(f32, @floatFromInt(depth)) * 12 } }).end();
        const icon = if (e.dir) ide.file_icon.folder(e.name, open) else ide.file_icon.of(e.name);
        const r = g.button(e.name, .{ .variant = .ghost, .size = .sm, .icon = icon.vector, .tone = .neutral, .layout = .{ .grow = .on, .justify = .start }, .parts = &.{ .icon = .{ .look = .{ .foreground = icon.color } } } });
        row.end();
        if (!r.clicked) {
            if (open) list(self, g, full, depth + 1);
            continue;
        }
        if (!e.dir) {
            self.reg.requestOpen(full);
        } else if (open) {
            if (self.expanded.fetchRemove(full)) |kv| self.gpa.free(kv.key);
        } else {
            const key = self.gpa.dupe(u8, full) catch continue;
            self.expanded.put(self.gpa, key, {}) catch self.gpa.free(key);
        }
    }
}
