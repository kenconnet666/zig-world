//! zw：zig-world 的调试命令行（`zig build zw -- <组> <命令> [参数]`，开发构建不走安装）。
//! 命令按包分组：ui（无头跑界面：节点树、属性、读屏树、和 vue-tsx-pro 对照、离屏截图）、theme、text、gpu、phys、nav、mesh。
//! `zw` 列出组，`zw <组>` 列出命令，`zw <组> <命令> --help` 看参数。设计见 docs/design/cli.md。
//!
//! 加命令：在组的文件里加一个结构体（name、summary、Args、docs、run），放进那个组的 `commands`；
//! 加组：加一个文件（name、summary、commands），放进下面的 `groups`。
const std = @import("std");
const args = @import("args.zig");

const groups = .{
    @import("ui.zig"),
    @import("theme.zig"),
    @import("text.zig"),
    @import("gpu.zig"),
    @import("phys.zig"),
    @import("nav.zig"),
    @import("mesh.zig"),
};

/// 命令运行时拿到的东西
pub const Ctx = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    /// 命令内的临时分配（命令结束一起释放）
    arena: std.mem.Allocator,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
};

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const argv = try init.minimal.args.toSlice(arena);
    var out_buf: [16 * 1024]u8 = undefined;
    var err_buf: [4 * 1024]u8 = undefined;
    var out_file = std.Io.File.stdout().writer(init.io, &out_buf);
    var err_file = std.Io.File.stderr().writer(init.io, &err_buf);
    const out = &out_file.interface;
    const err = &err_file.interface;
    defer out.flush() catch {};
    defer err.flush() catch {};
    var ctx: Ctx = .{ .gpa = init.gpa, .io = init.io, .arena = arena, .out = out, .err = err };
    return run(&ctx, argv[1..]);
}

fn run(ctx: *Ctx, argv: []const []const u8) !u8 {
    if (argv.len == 0 or isHelp(argv[0])) {
        try ctx.out.writeAll("zw <组> <命令> [参数]（zw <组> 列出命令，zw <组> <命令> --help 看参数）\n\n");
        inline for (groups) |G| try ctx.out.print("  {s:<8} {s}\n", .{ G.name, G.summary });
        return 0;
    }
    inline for (groups) |G| if (std.mem.eql(u8, argv[0], G.name)) {
        if (argv.len == 1 or isHelp(argv[1])) {
            try ctx.out.print("zw {s}：{s}\n\n", .{ G.name, G.summary });
            inline for (G.commands) |C| try ctx.out.print("  {s:<10} {s}\n", .{ C.name, C.summary });
            return 0;
        }
        inline for (G.commands) |C| if (std.mem.eql(u8, argv[1], C.name)) {
            const a = args.parse(C, ctx.arena, argv[2..], ctx.err) catch |e| switch (e) {
                error.Help => {
                    try args.help(C, G.name, ctx.out);
                    return 0;
                },
                error.BadArgs => {
                    try args.help(C, G.name, ctx.err);
                    return 2;
                },
            };
            C.run(ctx, a) catch |e| {
                try ctx.err.print("zw {s} {s}: {t}\n", .{ G.name, C.name, e });
                return 1;
            };
            return 0;
        };
        try ctx.err.print("zw {s} 没有命令 {s}（zw {s} 列出命令）\n", .{ G.name, argv[1], G.name });
        return 2;
    };
    try ctx.err.print("没有这个组：{s}（zw 列出所有组）\n", .{argv[0]});
    return 2;
}

fn isHelp(a: []const u8) bool {
    return std.mem.eql(u8, a, "--help") or std.mem.eql(u8, a, "-h") or std.mem.eql(u8, a, "help");
}

test {
    _ = args;
    _ = @import("image_diff.zig");
    inline for (groups) |G| _ = G;
}
