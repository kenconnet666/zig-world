//! 插件的二进制接口和宿主这边的装载。
//!
//! 插件（DLL）在根文件里写一行 `comptime { hot.exportPlugin(State, Ctx, update, deinit); }`，导出入口 `zw_plugin`，
//! 返回一张描述表：状态类型的大小、对齐、运行时类型描述，初始化 / 每帧更新 / 释放三个函数。宿主每帧把自己的上下文
//! （如 `kit.Context`）的指针传进去；插件里编进去的组件库代码直接操作宿主的对象，所以两边的上下文类型布局必须一样
//! （形状散列不一样就拒绝装，要重启）。组件库的代码改了而布局没变，新代码也随插件生效。
//!
//! 换库（`Host.load`）。Zig 0.17.1 自带链接器出的 DLL 没有重定位、只能装在固定地址（0x180000000），新旧两版不能同时在，
//! 所以旧库要先卸掉（自己定的，docs/design/hot.md）：
//! 1. 旧状态连同类型结构抄成副本（`core.Snapshot`）：指到旧库里的字符串常量复制出来，其它指到旧库里的指针搬不了；
//! 2. 宿主清掉指向插件的东西（`Ctx.pluginUnloading`，如配方缓存、带 deinit 的组件状态）；
//! 3. 卸掉旧库、释放旧状态的那块内存（里面的堆内存已经由副本带给新状态）；
//! 4. 装新库，初始化一份默认状态，从副本按字段名搬过来。新库装不上就把旧库装回来、把状态搬回去。
//! DLL 先复制一份再装（装载中的文件会被系统锁住，增量编译要原地改写它），换成功后删掉旧的副本。
//! 旧状态里被丢掉、搬不了的字段持有的堆内存会漏掉（记在 `report` 里）。
const std = @import("std");
const core = @import("core");
const platform = @import("platform");

pub const abi_version: u32 = 1;
pub const entry_name = "zw_plugin";

pub const Descriptor = extern struct {
    abi: u32,
    /// 上下文类型（宿主传进来的）的形状：和宿主的不一样就不能用
    ctx_shape: u64,
    /// `core.TypeDesc` 自己的形状：两边的 core 不一样时描述读不了
    desc_shape: u64,
    state_size: usize,
    state_align: usize,
    state_desc: *const anyopaque,
    /// 往 state 写默认值
    init: *const fn (state: *anyopaque) callconv(.c) void,
    update: *const fn (state: *anyopaque, ctx: *anyopaque) callconv(.c) void,
    /// 释放 state 持有的资源（退出时调；换库时不调，资源搬给新状态）
    deinit: *const fn (state: *anyopaque, ctx: *anyopaque) callconv(.c) void,

    fn typeDesc(d: *const Descriptor) *const core.TypeDesc {
        return @ptrCast(@alignCast(d.state_desc)); // 安全：插件导出描述时存的就是 *const TypeDesc（跨 DLL 边界用 *const anyopaque 传）
    }
};

/// 插件这边：导出入口。State 的每个字段都要有默认值
pub fn exportPlugin(comptime State: type, comptime Ctx: type, comptime update: fn (*State, *Ctx) void, comptime deinit: fn (*State, *Ctx) void) void {
    const S = struct {
        const descriptor: Descriptor = .{
            .abi = abi_version,
            .ctx_shape = core.shapeHash(Ctx),
            .desc_shape = core.shapeHash(core.TypeDesc),
            .state_size = @sizeOf(State),
            .state_align = @alignOf(State),
            .state_desc = core.TypeDesc.of(State),
            .init = initFn,
            .update = updateFn,
            .deinit = deinitFn,
        };
        fn get() callconv(.c) *const Descriptor {
            return &descriptor;
        }
        // 安全：宿主只拿这个插件自己分配的状态（*State）和宿主的上下文（*Ctx）来调
        fn initFn(s: *anyopaque) callconv(.c) void {
            @as(*State, @ptrCast(@alignCast(s))).* = .{};
        }
        fn updateFn(s: *anyopaque, c: *anyopaque) callconv(.c) void {
            update(@ptrCast(@alignCast(s)), @ptrCast(@alignCast(c)));
        }
        fn deinitFn(s: *anyopaque, c: *anyopaque) callconv(.c) void {
            deinit(@ptrCast(@alignCast(s)), @ptrCast(@alignCast(c)));
        }
    };
    @export(&S.get, .{ .name = entry_name });
}

pub const LoadError = error{
    OutOfMemory,
    /// 读不了 DLL、写不了副本
    FileAccess,
    LoadFailed,
    NoEntry,
    /// 插件和宿主的接口版本、core 或上下文类型的布局不一样：要重启宿主
    Incompatible,
};

/// 宿主这边：装插件、每帧调它、换库时搬状态。Ctx 是传给插件的上下文类型；
/// Ctx 可以声明 `pub fn pluginUnloading(ctx: *Ctx) void`，卸旧库之前调，清掉宿主里指向插件代码和常量的东西
pub fn Host(comptime Ctx: type) type {
    return struct {
        gpa: std.mem.Allocator,
        io: std.Io,
        /// DLL 副本放在这里
        copy_dir: []const u8,
        current: ?Loaded = null,
        state: ?[*]u8 = null,
        /// 换过几次库
        reloads: u32 = 0,
        /// 复制过几份（副本文件名用它编号）
        copies: u32 = 0,
        /// 最近一次换库搬状态的结果
        report: core.MigrateReport = .{},
        /// 换库时从旧库里抄出来的字符串常量（新状态指着它们；会话结束才释放）
        strings: std.heap.ArenaAllocator,

        const Self = @This();
        const Loaded = struct { lib: platform.DynLib, desc: *const Descriptor, hash: u64, path: []u8 };

        pub fn init(gpa: std.mem.Allocator, io: std.Io, copy_dir: []const u8) Self {
            return .{ .gpa = gpa, .io = io, .copy_dir = copy_dir, .strings = .init(gpa) };
        }

        /// 释放状态（调插件的 deinit）。库不卸：宿主里可能还有组件状态的 deinit 指着它，进程退出时系统收回
        pub fn deinit(h: *Self, ctx: *Ctx) void {
            if (h.current) |c| {
                if (h.state) |s| {
                    c.desc.deinit(s, ctx);
                    h.gpa.rawFree(s[0..c.desc.state_size], alignment(c.desc), @returnAddress());
                }
                h.gpa.free(c.path);
            }
            h.strings.deinit();
        }

        fn alignment(d: *const Descriptor) std.mem.Alignment {
            return .fromByteUnits(@max(d.state_align, 16));
        }

        /// 装（或换成）`path` 这个 DLL，换了返回 true。文件和现在装着的是同一版（大小和修改时间都一样，如增量编译
        /// 发现没变、没重写输出）就什么也不做；失败时还用原来的
        pub fn load(h: *Self, path: []const u8, ctx: *Ctx) LoadError!bool {
            const cwd = std.Io.Dir.cwd();
            // 不读整个文件（增量编译的 DLL 有几十 MB）：按大小和修改时间认版本，复制交给文件系统
            const st = cwd.statFile(h.io, path, .{}) catch return error.FileAccess;
            const version = std.hash.Wyhash.hash(st.size, std.mem.asBytes(&st.mtime.nanoseconds));
            if (h.current) |c| if (c.hash == version) return false;
            const copy = std.fmt.allocPrint(h.gpa, "{s}/{s}-{d}.dll", .{ h.copy_dir, std.fs.path.stem(path), h.copies }) catch return error.OutOfMemory;
            defer h.gpa.free(copy);
            h.copies += 1;
            cwd.createDirPath(h.io, h.copy_dir) catch return error.FileAccess;
            platform.copyFile(h.gpa, path, copy) catch return error.FileAccess;
            const hash = version;

            const old = h.current orelse {
                try h.adopt(try h.open(copy, hash), null);
                return true;
            };
            // 1. 旧状态抄成副本（旧库还在：读可空、联合要调它的函数；指到它里面的字符串复制出来）
            const img = old.lib.image();
            var snap = core.Snapshot.take(h.gpa, old.desc.typeDesc(), h.state.?, .{ .lo = img.lo, .hi = img.hi }, h.strings.allocator()) catch return error.OutOfMemory;
            defer snap.deinit();
            // 2. 宿主清掉指向插件的东西
            if (@hasDecl(Ctx, "pluginUnloading")) Ctx.pluginUnloading(ctx);
            // 3. 卸旧库（固定地址，不卸新库装不上）
            h.gpa.rawFree(h.state.?[0..old.desc.state_size], alignment(old.desc), @returnAddress());
            h.state = null;
            h.current = null;
            old.lib.close();
            // 4. 装新库、从副本搬状态；装不上就把旧库装回来
            const new = h.open(copy, hash) catch |err| {
                const back = h.open(old.path, old.hash) catch {
                    h.gpa.free(old.path);
                    return err;
                };
                h.gpa.free(back.path);
                var restored = back;
                restored.path = old.path;
                h.adopt(restored, &snap) catch {};
                return err;
            };
            try h.adopt(new, &snap);
            cwd.deleteFile(h.io, old.path) catch {};
            h.gpa.free(old.path);
            h.reloads += 1;
            return true;
        }

        /// 装载副本、查入口、检查兼容（不兼容就卸掉）。返回的 path 是自己的一份
        fn open(h: *Self, copy: []const u8, hash: u64) LoadError!Loaded {
            const lib = platform.DynLib.open(h.gpa, copy) catch |e| return switch (e) {
                error.OutOfMemory => error.OutOfMemory,
                else => error.LoadFailed,
            };
            errdefer lib.close();
            const entry = lib.lookup(*const fn () callconv(.c) *const Descriptor, entry_name) orelse return error.NoEntry;
            const desc = entry();
            if (desc.abi != abi_version or desc.desc_shape != core.shapeHash(core.TypeDesc) or desc.ctx_shape != core.shapeHash(Ctx)) {
                std.log.warn("hot reload: plugin abi {d} / {d}, TypeDesc shape {x} / {x}, context shape {x} / {x} (plugin / host)", .{ desc.abi, abi_version, desc.desc_shape, core.shapeHash(core.TypeDesc), desc.ctx_shape, core.shapeHash(Ctx) });
                return error.Incompatible;
            }
            return .{ .lib = lib, .desc = desc, .hash = hash, .path = h.gpa.dupe(u8, copy) catch return error.OutOfMemory };
        }

        /// 用上这个库：初始化一份默认状态，有副本就从副本搬过来
        fn adopt(h: *Self, l: Loaded, snap: ?*const core.Snapshot) LoadError!void {
            const s = h.gpa.rawAlloc(l.desc.state_size, alignment(l.desc), @returnAddress()) orelse return error.OutOfMemory;
            l.desc.init(s);
            h.report = .{};
            if (snap) |sn| _ = core.migrateFrom(h.gpa, l.desc.typeDesc(), s, sn.root, &h.report);
            h.current = l;
            h.state = s;
        }

        /// 每帧调插件（还没装上就什么也不做）
        pub fn update(h: *Self, ctx: *Ctx) void {
            if (h.current) |c| c.desc.update(h.state.?, ctx);
        }
    };
}
