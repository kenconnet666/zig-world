//! 会话：重开 IDE 时恢复打开的文档（含没保存的内容）、当前标签、光标、工具窗口和尺寸（同 IDEA 重开项目）。
//! 热重载换库也走它（docs/design/ide.md 的“开发循环”）：换库前存会话、停插件内核，换库后照常启动、读回会话，
//! 状态只经过这份不带指针的数据，类型怎么改都不怕。
//! 文件是 `%LOCALAPPDATA%\zig-world\ide\sessions\<工作目录的散列>.json`（每个项目一份）。
const std = @import("std");
const ide = @import("ide");
const platform = @import("platform");

pub const Session = struct {
    docs: []const Doc = &.{},
    active: usize = 0,
    left: ?[]const u8 = null,
    bottom: ?[]const u8 = null,
    side_width: f32 = 280,
    bottom_height: f32 = 300,

    /// 没保存的文档记下编辑器里的内容（按磁盘上的换行，重开时和读文件一样处理）
    pub const Doc = struct { path: []const u8, line: u32 = 1, column: u32 = 1, unsaved: ?[]const u8 = null };
};

/// 这个项目（工作目录）的会话文件路径
pub fn pathFor(a: std.mem.Allocator, local_app_data: []const u8, cwd: []const u8) ![]u8 {
    var h = std.hash.Wyhash.init(0);
    for (cwd) |c| h.update(&.{std.ascii.toLower(if (c == '/') '\\' else c)});
    return a.print("{s}\\zig-world\\ide\\sessions\\{x:0>16}.json", .{ local_app_data, h.final() });
}

/// 从外壳抄出会话（字串借着外壳和编辑器，没保存的内容放在 a 里）
pub fn capture(a: std.mem.Allocator, shell: *const ide.Shell, reg: *ide.Registry) !Session {
    const docs = try a.alloc(Session.Doc, shell.docs.items.len);
    for (shell.docs.items, docs) |*d, *o| {
        o.* = .{ .path = d.path, .line = d.line, .column = d.column };
        if (!d.dirty) continue;
        const e = reg.editor(d.editor) orelse continue;
        const contents = e.contents orelse continue;
        o.unsaved = try d.toDisk(a, contents(e.ctx, d.state));
    }
    return .{ .docs = docs, .active = shell.active, .left = shell.left, .bottom = shell.bottom, .side_width = shell.side_width, .bottom_height = shell.bottom_height };
}

pub fn save(gpa: std.mem.Allocator, io: std.Io, path: []const u8, s: Session) void {
    var last: u64 = 0;
    saveIfChanged(gpa, io, path, s, &last);
}

/// 内容和上次写的（last 是它的散列）不一样才写（运行中定期存会话用）
pub fn saveIfChanged(gpa: std.mem.Allocator, io: std.Io, path: []const u8, s: Session, last: *u64) void {
    const text = std.json.Stringify.valueAlloc(gpa, s, .{ .whitespace = .indent_2 }) catch return;
    defer gpa.free(text);
    const h = std.hash.Wyhash.hash(0, text);
    if (h == last.*) return;
    last.* = h;
    if (std.Io.Dir.path.dirname(path)) |dir| std.Io.Dir.cwd().createDirPath(io, dir) catch {};
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text }) catch |err| std.log.warn("session {s}: {t}", .{ path, err });
}

/// 读会话（没有或读不了是 null）；结果和字串都在 a 里
pub fn load(a: std.mem.Allocator, io: std.Io, path: []const u8) ?Session {
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(64 << 20)) catch return null;
    return std.json.parseFromSliceLeaky(Session, a, text, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch null;
}

/// 按会话打开文档、恢复工具窗口（外壳和插件刚启动时调）。没保存的文档打开的是记下的内容，标成有改动；
/// 文件已经不在了（且没有没保存的内容）就跳过。工具窗口的 id 要是登记过的视图（外壳存的是登记表里的字串）
pub fn restore(gpa: std.mem.Allocator, io: std.Io, s: Session, shell: *ide.Shell, reg: *ide.Registry) void {
    var long_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    for (s.docs) |d| {
        // 短名展开（同 app.zig 打开文件）；旧会话里同一个文件存了短名、长名两份的只开一个
        const path = if (std.Io.Dir.path.isAbsolute(d.path)) platform.longPath(&long_buf, d.path) orelse d.path else d.path;
        if (shell.focus(path, null)) continue;
        const bytes = if (d.unsaved) |u| gpa.dupe(u8, u) catch continue else std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(16 << 20)) catch continue;
        defer gpa.free(bytes);
        shell.open(reg, path, bytes) catch |err| {
            std.log.warn("session: open {s}: {t}", .{ d.path, err });
            continue;
        };
        const doc = &shell.docs.items[shell.docs.items.len - 1];
        doc.goto = .{ d.line, d.column };
        // 记下的「没保存」内容和磁盘上一样就不算改过（不然一直挂着圆点，哪天顺手一存就是旧版本）
        if (d.unsaved) |u| {
            const disk = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(16 << 20)) catch null;
            defer if (disk) |x| gpa.free(x);
            doc.dirty = if (disk) |x| !std.mem.eql(u8, x, u) else true;
        }
    }
    if (shell.docs.items.len > 0) shell.active = @min(s.active, shell.docs.items.len - 1);
    shell.left = if (s.left) |id| (if (reg.view(id)) |v| v.id else null) else null;
    shell.bottom = if (s.bottom) |id| (if (reg.view(id)) |v| v.id else null) else null;
    shell.side_width = s.side_width;
    shell.bottom_height = s.bottom_height;
}

test "会话：按工作目录分文件（大小写、斜杠不算不同）、存了再读回来一样" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(try pathFor(a, "L", "C:\\code\\w"), try pathFor(a, "L", "c:/code/w"));
    try t.expect(!std.mem.eql(u8, try pathFor(a, "L", "C:\\code\\w"), try pathFor(a, "L", "C:\\code\\v")));
    const s: Session = .{ .docs = &.{ .{ .path = "src/a.zig", .line = 3, .column = 7 }, .{ .path = "b.txt", .unsaved = "x\r\ny" } }, .active = 1, .left = "explorer", .side_width = 333 };
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(t.io, ".", a);
    const file = try std.Io.Dir.path.join(a, &.{ dir, "s.json" });
    save(t.allocator, t.io, file, s);
    const back = load(a, t.io, file).?;
    try t.expectEqual(@as(usize, 2), back.docs.len);
    try t.expectEqualStrings("src/a.zig", back.docs[0].path);
    try t.expectEqual(@as(u32, 7), back.docs[0].column);
    try t.expectEqualStrings("x\r\ny", back.docs[1].unsaved.?);
    try t.expectEqualStrings("explorer", back.left.?);
    try t.expectEqual(@as(f32, 333), back.side_width);
    try t.expectEqual(@as(?[]const u8, null), back.bottom);
}
