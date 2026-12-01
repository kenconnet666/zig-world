//! zw theme：主题文件和 token 取值
const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");
const core = @import("core");
const Ctx = @import("main.zig").Ctx;

pub const name = "theme";
pub const summary = "主题：检查主题文件、打印 token 的取值（颜色、字号、间距、控件高度……）";
pub const commands = .{ Check, Tokens };

const Check = struct {
    pub const name = "check";
    pub const summary = "读一个主题文件（jsonc），报出错的行列号和路径；没错就说一声定制了哪些组件";
    pub const Args = struct { file: []const u8 = "" };
    pub const positional = .{"file"};
    pub const required = .{"file"};
    pub const docs = .{ .file = "主题文件" };
    pub fn run(c: *Ctx, a: Args) !void {
        const t = try load(c, a.file);
        defer t.destroy();
        try c.out.print("{s}：没有错误，主题「{s}」\n", .{ a.file, t.name });
        inline for (kit.components) |C| {
            if (!ui.isEmpty(@field(t.components, C.Part.component))) try c.out.print("  定制了 {s}\n", .{C.Part.component});
        }
    }
};

const Tokens = struct {
    pub const name = "tokens";
    pub const summary = "打印 token 的取值（默认亮色主题，或 --theme 给的主题文件叠上去之后）";
    pub const Args = struct { theme: ?[]const u8 = null, only: ?[]const u8 = null };
    pub const docs = .{ .theme = "主题文件（jsonc）", .only = "只看名字里有这段的（如 accent、font）" };
    pub fn run(c: *Ctx, a: Args) !void {
        var palette = ui.light_palette;
        var metrics: ui.Metrics = .{};
        var loaded: ?*kit.LoadedTheme = null;
        defer if (loaded) |l| l.destroy();
        if (a.theme) |p| {
            loaded = try load(c, p);
            palette = loaded.?.palette;
            metrics = loaded.?.metrics;
        }
        const show = struct {
            fn f(only: ?[]const u8, n: []const u8) bool {
                return if (only) |o| std.mem.indexOf(u8, n, o) != null else true;
            }
        }.f;
        inline for (@typeInfo(ui.Color).@"enum".field_names[1..]) |n| if (show(a.only, n)) {
            const v = palette.get(@field(ui.Color, n));
            try c.out.print("color.{s:<22} #{x:0>8}\n", .{ n, v });
        };
        inline for (.{ .{ "font_size", ui.TextSize }, .{ "control", ui.TextSize } }) |t| {
            inline for (@typeInfo(t[1]).@"enum".field_names[1..]) |n| if (show(a.only, t[0] ++ "." ++ n)) {
                const v = if (comptime std.mem.eql(u8, t[0], "control")) metrics.control(@field(ui.TextSize, n)) else metrics.font_size.get(@field(ui.TextSize, n));
                try c.out.print("{s}.{s:<16} {d}px\n", .{ t[0], n, v });
            };
        }
        inline for (.{ .{ "space_em", "em" }, .{ "radius_em", "em" }, .{ "size_em", "em" }, .{ "size_rem", "rem" }, .{ "border_px", "px" }, .{ "opacity", "" }, .{ "stroke", "" } }) |t| {
            const table = @field(metrics, t[0]);
            const E = @TypeOf(table).Key;
            inline for (@typeInfo(E).@"enum".field_names[1..]) |n| if (show(a.only, t[0] ++ "." ++ n)) {
                try c.out.print("{s}.{s:<14} {d}{s}\n", .{ t[0], n, table.get(@field(E, n)), t[1] });
            };
        }
        if (show(a.only, "focus_ring")) try c.out.print("focus_ring           宽 {d}px，离边框 {d}px\n", .{ metrics.focus_ring_width, metrics.focus_ring_offset });
    }
};

fn load(c: *Ctx, path: []const u8) !*kit.LoadedTheme {
    const src = try std.Io.Dir.cwd().readFileAlloc(c.io, path, c.arena, .limited(4 << 20));
    var diag: core.jsonc.Diagnostic = .{};
    return kit.LoadedTheme.parse(c.gpa, src, null, &diag) catch |e| {
        try c.err.print("{s}: {s}\n", .{ path, diag.message() });
        return e;
    };
}
