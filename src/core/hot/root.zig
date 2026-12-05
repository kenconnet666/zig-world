//! 热重载（L4）：界面等代码编成 DLL，改了源码后台增量编译、换库，状态按字段名搬（docs/design/hot.md）。
//! - `exportPlugin`：插件这边导出入口；
//! - `Host`：宿主这边装插件、每帧调它、换库搬状态；
//! - `BuildWatch`：后台跑 `zig build <步骤> --watch -fincremental`，认出"编好了"和编译错误；
//! - `Reloader`：把两者接起来，给界面一个状态（正常 / 编译失败 / 要重启）出横幅。
const std = @import("std");
const plugin = @import("plugin.zig");
const watch = @import("watch.zig");

pub const exportPlugin = plugin.exportPlugin;
pub const exportPluginWith = plugin.exportPluginWith;
pub const Descriptor = plugin.Descriptor;
pub const Host = plugin.Host;
pub const LoadError = plugin.LoadError;
pub const BuildWatch = watch.BuildWatch;
pub const watch_cache_dir = watch.cache_dir;

/// 宿主的热重载会话：后台构建 + 装插件。每帧先 `poll` 再 `update`
pub fn Reloader(comptime Ctx: type) type {
    return struct {
        host: Host(Ctx),
        build: *BuildWatch,
        /// 给界面出横幅的文字（编译失败、要重启）；正常时为空
        banner: std.ArrayList(u8) = .empty,
        /// 最近一次换库：从发现编好到换完的耗时（纳秒）
        last_swap_ns: u64 = 0,

        const Self = @This();

        pub fn start(gpa: std.mem.Allocator, io: std.Io, argv: []const []const u8, copy_dir: []const u8) !Self {
            return .{ .host = .init(gpa, io, copy_dir), .build = try BuildWatch.start(gpa, io, argv) };
        }

        pub fn stop(r: *Self, ctx: *Ctx) void {
            r.build.stop();
            r.host.deinit(ctx);
            r.banner.deinit(r.host.gpa);
        }

        /// 看后台构建有没有新结果：编好了就换库，编译失败就出横幅（旧代码继续跑）。换了库返回 true。
        /// 要在插件这一帧还没建节点时调（换库会清掉指着旧插件的节点和缓存）
        pub fn poll(r: *Self, ctx: *Ctx) bool {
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
