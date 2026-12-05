//! 工作区：根目录与路径解析（做法同 Rust 版 mat 的 workspace.rs）。
//!
//! 根目录取 Claude Code 给的 `CLAUDE_PROJECT_DIR`，没有就是启动时的当前目录。工具里的相对路径相对根目录，
//! 绝对路径原样用（Claude 本来就能读写本机文件，这里不另设沙箱）。输出里的路径在根目录下时写成相对路径（用 /），省 token。
//!
//! 会话中途换目录（桌面版切到别的文件夹、进出工作树）时 `CLAUDE_PROJECT_DIR` 不变，而 mat 是用户级的服务、不重启：
//! my-workbench 插件把会话的当前目录告诉 mat（`tasks` 的 `root`），按它换根目录，并记进文件：热升级起的新工作进程接着用。
//! 文件在启动器给的 `MAT_HOLD_FILE`（`run/hold-<启动器进程号>-<代>`）同目录的 `root-<启动器进程号>`。
const std = @import("std");
const Allocator = std.mem.Allocator;
const path = std.Io.Dir.path;

pub const Workspace = struct {
    /// 绝对路径（Windows 的反斜杠）
    root: []const u8,

    /// 工具参数里的路径换成绝对路径
    pub fn resolve(w: Workspace, a: Allocator, p: []const u8) Allocator.Error![]const u8 {
        const t = std.mem.trim(u8, p, " \t\r\n");
        if (path.isAbsolute(t)) return dunce(t);
        const joined = try path.join(a, &.{ w.root, t });
        for (joined) |*c| if (c.* == '/') {
            c.* = '\\';
        };
        return joined;
    }

    /// 给人看的路径：在根目录下的写相对路径（正斜杠），否则绝对路径（也换成正斜杠）
    pub fn show(w: Workspace, a: Allocator, p: []const u8) []const u8 {
        const rel = if (under(w.root, p)) |r| r else p;
        const out = a.dupe(u8, if (rel.len == 0) p else rel) catch return p;
        for (out) |*c| if (c.* == '\\') {
            c.* = '/';
        };
        return out;
    }
};

fn sameChar(x: u8, y: u8) bool {
    const nx = if (x == '/') '\\' else std.ascii.toLower(x);
    const ny = if (y == '/') '\\' else std.ascii.toLower(y);
    return nx == ny;
}

/// 同一个路径（Windows 的路径不分大小写、/ 和 \ 一样）
pub fn samePath(x: []const u8, y: []const u8) bool {
    return x.len == y.len and under(x, y) != null;
}

/// p 在 root 下时返回相对的部分（Windows 的路径不分大小写、/ 和 \ 一样）
pub fn under(root: []const u8, p: []const u8) ?[]const u8 {
    const r = std.mem.trimEnd(u8, root, "\\/");
    if (p.len < r.len) return null;
    for (r, p[0..r.len]) |x, y| if (!sameChar(x, y)) return null;
    if (p.len == r.len) return "";
    if (p[r.len] != '\\' and p[r.len] != '/') return null;
    return p[r.len + 1 ..];
}

/// 去掉 Windows 的 `\\?\` 前缀（realpath 会加上它）
fn dunce(p: []const u8) []const u8 {
    if (std.mem.startsWith(u8, p, "\\\\?\\") and !std.mem.startsWith(u8, p[4..], "UNC")) return p[4..];
    return p;
}

/// 会话目录记在哪：`MAT_HOLD_FILE` 是 run/hold-<启动器进程号>-<代>，记在同目录的 root-<启动器进程号>。
/// 返回文件和这是不是第一代（启动器刚起、还没有人告诉过目录）
fn rootFileFor(a: Allocator, hold: []const u8) ?struct { []const u8, bool } {
    const name = path.basename(hold);
    if (!std.mem.startsWith(u8, name, "hold-")) return null;
    const rest = name["hold-".len..];
    const dash = std.mem.findScalar(u8, rest, '-') orelse return null;
    const dir = path.dirname(hold) orelse return null;
    const file = path.join(a, &.{ dir, a.print("root-{s}", .{rest[0..dash]}) catch return null }) catch return null;
    return .{ file, std.mem.eql(u8, rest[dash + 1 ..], "1") };
}

/// 启动时的根目录：同一个启动器记下的会话目录 → CLAUDE_PROJECT_DIR → 当前目录
pub fn fromEnv(a: Allocator, io: std.Io, env: *const std.process.Environ.Map) ![]const u8 {
    if (env.get("MAT_HOLD_FILE")) |hold| if (rootFileFor(a, hold)) |rf| {
        const file, const first = rf;
        if (first) {
            // 新启动器：同一个进程号以前的会话留下的不算
            std.Io.Dir.cwd().deleteFile(io, file) catch {};
        } else if (std.Io.Dir.cwd().readFileAlloc(io, file, a, .limited(4096))) |saved| {
            const dir = std.mem.trim(u8, saved, " \r\n");
            if (isDir(io, dir)) return dir;
        } else |_| {}
    };
    if (env.get("CLAUDE_PROJECT_DIR")) |d| if (isDir(io, d)) return dunce(d);
    return dunce(try std.Io.Dir.cwd().realPathFileAlloc(io, ".", a));
}

/// 会话的目录换了：记下来，热升级后的工作进程接着用
pub fn saveRoot(a: Allocator, io: std.Io, env: *const std.process.Environ.Map, root: []const u8) void {
    const hold = env.get("MAT_HOLD_FILE") orelse return;
    const file, _ = rootFileFor(a, hold) orelse return;
    if (path.dirname(file)) |dir| std.Io.Dir.cwd().createDirPath(io, dir) catch {};
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = file, .data = root }) catch {};
}

pub fn isDir(io: std.Io, p: []const u8) bool {
    var d = std.Io.Dir.cwd().openDir(io, p, .{}) catch return false;
    d.close(io);
    return true;
}

test "工作区：相对路径接在根目录下、显示时写成相对的（不分大小写、正反斜杠一样）、会话目录文件按启动器共用" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w: Workspace = .{ .root = "C:\\code\\w" };
    try std.testing.expectEqualStrings("C:\\code\\w\\src\\a.zig", try w.resolve(a, "src/a.zig"));
    try std.testing.expectEqualStrings("D:\\x.txt", try w.resolve(a, " D:\\x.txt "));
    try std.testing.expectEqualStrings("src/a.zig", w.show(a, "c:/Code/W/src\\a.zig"));
    try std.testing.expectEqualStrings("C:/code/wx/a.zig", w.show(a, "C:\\code\\wx\\a.zig"));
    try std.testing.expectEqualStrings("C:/code/w", w.show(a, "C:\\code\\w"));
    const file, const first = rootFileFor(a, "C:\\x\\run\\hold-1234-1").?;
    try std.testing.expectEqualStrings("C:\\x\\run\\root-1234", file);
    try std.testing.expect(first);
    const again, const later = rootFileFor(a, "C:\\x\\run\\hold-1234-7").?;
    try std.testing.expectEqualStrings(file, again);
    try std.testing.expect(!later);
    try std.testing.expect(rootFileFor(a, "C:\\x\\run\\other") == null);
}
