//! 热重载（L4）：界面等代码编成 DLL，改了源码后台增量编译、换库，状态按字段名搬（docs/design/hot.md）。
//! - `exportPlugin`：插件这边导出入口；
//! - `Host`：宿主这边装插件、每帧调它、换库搬状态；
//! - `BuildWatch`：后台跑 `zig build <步骤> --watch -fincremental`，认出"编好了"和编译错误（在 devtools.toolchain.build_watch，mat 的 check 也用）；
//! - `Reloader`：把两者接起来，给界面一个状态（正常 / 编译失败 / 要重启）出横幅。
const std = @import("std");
const plugin = @import("plugin.zig");
const watch = @import("devtools").toolchain.build_watch;
const platform = @import("platform");

pub const exportPlugin = plugin.exportPlugin;
pub const exportPluginWith = plugin.exportPluginWith;
pub const Descriptor = plugin.Descriptor;
pub const Host = plugin.Host;
pub const LoadError = plugin.LoadError;
pub const BuildWatch = watch.BuildWatch;

/// 宿主的热重载会话：后台构建 + 装插件。每帧先 `poll` 再 `update`
pub fn Reloader(comptime Ctx: type) type {
    return struct {
        host: Host(Ctx),
        build: *BuildWatch,
        /// 给界面出横幅的文字（编译失败、要重启）；正常时为空
        banner: std.ArrayList(u8) = .empty,
        /// 最近一次换库：从发现编好到换完的耗时（纳秒）
        last_swap_ns: u64 = 0,
        /// 记下上次编好的插件路径的文件（`<copy_dir>/last.txt`）；启动后第一次 poll 先装它（见 `warmStart`）
        last_file: []u8,
        warm_tried: bool = false,

        const Self = @This();

        /// argv 是后台构建的命令（见 devtools/toolchain/build_watch.zig）；dir 是这个程序的状态目录（后台构建的缓存和日志、DLL 的副本、last.txt）
        pub fn start(gpa: std.mem.Allocator, io: std.Io, argv: []const []const u8, dir: []const u8) !Self {
            const last_file = try std.Io.Dir.path.join(gpa, &.{ dir, "last.txt" });
            errdefer gpa.free(last_file);
            return .{ .host = .init(gpa, io, dir), .build = try BuildWatch.start(gpa, io, argv, dir, .{ .notify = platform.wake }), .last_file = last_file };
        }

        pub fn stop(r: *Self, ctx: *Ctx) void {
            r.build.stop();
            r.host.deinit(ctx);
            r.banner.deinit(r.host.gpa);
            r.host.gpa.free(r.last_file);
        }

        /// 启动时先装上次编好的插件：Zig 0.17 的增量编译结果只在常驻编译器的内存里，新起的 `--watch -fincremental`
        /// 源码没改也要从头编一遍（IDE 的插件 100～150 秒）。上次的 DLL 就是没改的代码的结果，先用它，
        /// 后台那遍只是把编译器的增量状态建起来，编完按平常换一次库（保证用的是最新代码）。
        /// 文件没了、和宿主的接口对不上（上下文的形状变了）就照旧等后台编完
        fn warmStart(r: *Self, ctx: *Ctx) bool {
            var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
            const text = std.Io.Dir.cwd().readFile(r.host.io, r.last_file, &buf) catch return false;
            const path = std.mem.trim(u8, text, " \r\n");
            if (path.len == 0) return false;
            const t0 = std.Io.Clock.awake.now(r.host.io);
            const loaded = r.host.load(path, ctx) catch |err| {
                std.log.info("hot reload: last plugin {s} not usable ({t}), waiting for the build", .{ path, err });
                return false;
            };
            r.last_swap_ns = @intCast(t0.untilNow(r.host.io, .awake).nanoseconds);
            if (loaded) std.log.info("hot reload: loaded the last plugin {s} while the build warms up", .{path});
            return loaded;
        }

        /// 看后台构建有没有新结果：编好了就换库，编译失败就出横幅（旧代码继续跑）。换了库返回 true。
        /// 要在插件这一帧还没建节点时调（换库会清掉指着旧插件的节点和缓存）
        pub fn poll(r: *Self, ctx: *Ctx) bool {
            if (!r.warm_tried) {
                r.warm_tried = true;
                if (r.warmStart(ctx)) return true;
            }
            const e = r.build.poll() orelse return false;
            switch (e) {
                .ready => |path| {
                    const t0 = std.Io.Clock.awake.now(r.host.io);
                    const swapped = r.host.load(path, ctx) catch |err| {
                        r.setBanner(switch (err) {
                            error.Incompatible => "插件和宿主的上下文类型布局不一样了（改了组件库的数据结构？），要重启",
                            else => "插件装不上",
                        }, @errorName(err));
                        return false;
                    };
                    r.banner.clearRetainingCapacity();
                    std.Io.Dir.cwd().writeFile(r.host.io, .{ .sub_path = r.last_file, .data = path }) catch {};
                    if (!swapped) return false;
                    r.last_swap_ns = @intCast(t0.untilNow(r.host.io, .awake).nanoseconds);
                    return true;
                },
                .failed => |msg| {
                    r.setBanner("编译失败，还在用上一版：", msg);
                    return false;
                },
            }
        }

        fn setBanner(r: *Self, title: []const u8, detail: []const u8) void {
            std.log.warn("hot reload: {s} {s}", .{ title, detail });
            r.banner.clearRetainingCapacity();
            r.banner.appendSlice(r.host.gpa, title) catch return;
            r.banner.append(r.host.gpa, '\n') catch return;
            r.banner.appendSlice(r.host.gpa, detail) catch return;
        }

        pub fn update(r: *Self, ctx: *Ctx) void {
            r.host.update(ctx);
        }
    };
}

test {
    _ = plugin;
    _ = watch;
}
