//! 编译期插件表和生命周期（docs/design/plugins.md、lifecycle.md）。
//!
//! 插件是一个类型（一般就是一个文件），约定：
//! ```zig
//! pub const name = "renderer";
//! pub const inject = .{ Logger, kernel.Optional(Audio) };  // 依赖的服务（类型）
//! pub const Config = struct { vsync: bool = true };        // 字段都要有默认值；jsonc 配置和 Schema 由它来
//! pub const Service = Renderer;  // 或 `pub const State = ...`（不对外提供）；都不写就没有状态
//! pub fn init(self: *Renderer, ctx: kernel.Ctx(@This()), config: Config) !void { ... }
//! pub fn deinit(self: *Renderer, ctx: kernel.Ctx(@This())) void { ... }                       // 可选
//! pub fn reconfigure(self: *Renderer, ctx: kernel.Ctx(@This()), config: Config) bool { ... }  // 可选：就地更新了返回 true
//! pub const activation = .on_demand;   // 可选：按需激活（默认 .eager）
//! ```
//! 按需激活的插件（自己定的，同 performance.md“服务没人依赖不初始化”）：`start` 不启动它；另一个插件启动时必需的依赖是它，
//! 先把它拉起来；代码里要用时 `app.require(P)`。可选依赖不拉它（可选的意思就是“有就用”）。
//! 状态存在 App 里，`init` 拿到的是最终地址，挂事件时可以直接用 `self`。
//!
//! 编译期：每个必需的依赖都要有提供者、服务不能有两个提供者、不能有环，否则编译错误；激活顺序编译期排好。
//! 运行时（借 Cordis）：依赖都激活了才激活；`init` 失败就把已经做的注册撤掉、进入"失败"（改配置后再试）；
//! 卸载一个插件前先卸载依赖它的；重启提供者时依赖它的一起重启；配置变了先试 `reconfigure`，不行再重启。
const std = @import("std");
const Allocator = std.mem.Allocator;
const core = @import("../root.zig");
const jsonc = core.jsonc;
const typed = core.typed;
const Scope = @import("scope.zig").Scope;
const event = @import("event.zig");

const log = std.log.scoped(.kernel);

/// 可选依赖：没有提供者或提供者没激活时也能激活，`ctx.get(T)` 返回 `?*T`。
pub fn Optional(comptime T: type) type {
    return struct {
        pub const optional_of = T;
    };
}

/// 所有插件共享的内核状态：事件总线和服务表。
pub const Kernel = struct {
    gpa: Allocator,
    bus: event.Bus,
    /// 服务类型名的哈希 → 提供者的状态
    services: std.AutoHashMapUnmanaged(u64, *anyopaque) = .empty,

    pub fn serviceKey(comptime T: type) u64 {
        return comptime std.hash.Wyhash.hash(0, @typeName(T));
    }

    pub fn service(k: *const Kernel, comptime T: type) ?*T {
        const p = k.services.get(serviceKey(T)) orelse return null;
        return @ptrCast(@alignCast(p)); // 安全：键是 T 的类型名，存的就是 *T
    }

    fn removeService(k: *Kernel, arg: [2]u64) void {
        _ = k.services.remove(arg[0]);
    }

    fn offListener(bus: *event.Bus, arg: [2]u64) void {
        bus.off(.{ .key = arg[0], .id = @intCast(arg[1]) });
    }
};

/// 插件 P 拿到的上下文。通过它做的注册都登记在 P 的作用域里，卸载时自动撤销。
pub fn Ctx(comptime P: type) type {
    return struct {
        kernel: *Kernel,
        scope: *Scope,

        const Self = @This();

        pub fn gpa(c: Self) Allocator {
            return c.kernel.gpa;
        }

        /// 取依赖的服务。`T` 必须写在 `P.inject` 里（否则编译错误）；可选依赖返回 `?*T`。
        /// 服务指针在 `init` 里取一次存起来用：提供者变了会把依赖者重启，存着的指针不会悬空。
        pub fn get(c: Self, comptime T: type) if (injectKind(P, T) == .optional) ?*T else *T {
            return switch (comptime injectKind(P, T)) {
                .optional => c.kernel.service(T),
                .required => c.kernel.service(T).?, // App 只在必需的依赖都激活时才调 init
                .missing => @compileError("plugin \"" ++ P.name ++ "\" uses " ++ @typeName(T) ++ " without listing it in `inject`"),
            };
        }

        /// 挂事件监听者（参数同 `Bus.on`），卸载时自动取消。
        pub fn on(c: Self, comptime E: type, ctx: anytype, comptime f: anytype, options: event.OnOptions) Allocator.Error!void {
            const id = try c.kernel.bus.on(E, ctx, f, options);
            errdefer c.kernel.bus.off(id);
            try c.scope.effectArg("on " ++ E.event_name, &c.kernel.bus, .{ id.key, id.id }, Kernel.offListener);
        }

        pub fn fire(c: Self, comptime E: type, payload: E.Payload) @TypeOf(c.kernel.bus.fire(E, payload)) {
            return c.kernel.bus.fire(E, payload);
        }

        /// 登记一个卸载时要撤销的副作用（参数同 `Scope.effect`）。
        pub fn effect(c: Self, label: []const u8, ctx: anytype, comptime func: anytype) Allocator.Error!void {
            return c.scope.effect(label, ctx, func);
        }

        /// 开一个子作用域（每个文档、视口……），插件卸载时一起关闭。
        pub fn child(c: Self, name: []const u8) Allocator.Error!*Scope {
            return c.scope.child(name);
        }
    };
}

const InjectKind = enum { required, optional, missing };

fn injectKind(comptime P: type, comptime T: type) InjectKind {
    for (injectList(P)) |I| {
        if (I == T) return .required;
        if (@hasDecl(I, "optional_of") and I.optional_of == T) return .optional;
    }
    return .missing;
}

fn injectList(comptime P: type) []const type {
    if (!@hasDecl(P, "inject")) return &.{};
    const tuple = P.inject;
    var out: [tuple.len]type = undefined;
    for (0..tuple.len) |i| out[i] = tuple[i];
    const final = out;
    return &final;
}

fn StateOf(comptime P: type) type {
    if (@hasDecl(P, "Service")) return P.Service;
    if (@hasDecl(P, "State")) return P.State;
    return void;
}

/// 插件的配置类型：`init` 的第三个参数（一般就是 `Config`；没有配置的插件写 `_: struct {}`）。
fn ConfigOf(comptime P: type) type {
    const params = @typeInfo(@TypeOf(P.init)).@"fn".param_types;
    if (params.len != 3) @compileError("plugin \"" ++ P.name ++ "\": init must be `fn (self: *State, ctx: Ctx(@This()), config: Config) !void`");
    return params[2] orelse @compileError("plugin \"" ++ P.name ++ "\": the config parameter of init needs a concrete type");
}

pub const Status = enum {
    /// 还没启动，或被 `stop` 停了
    stopped,
    /// 等必需的依赖激活
    waiting,
    active,
    /// `init` 出错（已回滚），改配置后再试
    failed,
    /// 配置里关掉了
    disabled,
};

const Dep = struct { index: usize, optional: bool };

const Graph = struct {
    /// 激活顺序（提供者在前）
    order: []const usize,
    deps: []const []const Dep,
    /// 传递依赖每个插件的插件，按激活顺序
    dependents: []const []const usize,
};

fn analyze(comptime plugins: []const type) Graph {
    comptime {
        const n = plugins.len;
        var deps: [n][]const Dep = undefined;
        for (plugins, 0..) |P, i| {
            if (!@hasDecl(P, "name")) @compileError(@typeName(P) ++ " is not a plugin: missing `pub const name`");
            if (!@hasDecl(P, "init")) @compileError("plugin \"" ++ P.name ++ "\" has no `pub fn init`");
            for (plugins[0..i]) |Q| if (std.mem.eql(u8, Q.name, P.name)) @compileError("two plugins named \"" ++ P.name ++ "\"");
            var list: []const Dep = &.{};
            for (injectList(P)) |I| {
                const optional = @hasDecl(I, "optional_of");
                const T = if (optional) I.optional_of else I;
                var provider: ?usize = null;
                for (plugins, 0..) |Q, k| if (@hasDecl(Q, "Service") and Q.Service == T) {
                    if (provider != null) @compileError("two plugins provide " ++ @typeName(T));
                    provider = k;
                };
                if (provider) |k| {
                    if (k == i) @compileError("plugin \"" ++ P.name ++ "\" injects its own service");
                    list = list ++ &[_]Dep{.{ .index = k, .optional = optional }};
                } else if (!optional) {
                    @compileError("plugin \"" ++ P.name ++ "\" injects " ++ @typeName(T) ++ " but no plugin in the app provides it");
                }
            }
            deps[i] = list;
        }
        // Kahn 拓扑排序；同一轮里按声明顺序，结果稳定
        var placed: [n]bool = @splat(false);
        var order: [n]usize = undefined;
        var count: usize = 0;
        while (count < n) {
            var progressed = false;
            for (0..n) |i| {
                if (placed[i]) continue;
                const ready = for (deps[i]) |d| {
                    if (!placed[d.index]) break false;
                } else true;
                if (ready) {
                    placed[i] = true;
                    order[count] = i;
                    count += 1;
                    progressed = true;
                }
            }
            if (!progressed) {
                var names: []const u8 = "";
                for (0..n) |i| if (!placed[i]) {
                    names = names ++ " " ++ plugins[i].name;
                };
                @compileError("plugin dependency cycle among:" ++ names);
            }
        }
        // 传递依赖者：按激活顺序扫一遍，依赖了 i 或 i 的依赖者的就是 i 的依赖者
        var dependents: [n][]const usize = undefined;
        for (0..n) |i| {
            var mark: [n]bool = @splat(false);
            mark[i] = true;
            var list: []const usize = &.{};
            for (order) |j| {
                if (j == i) continue;
                for (deps[j]) |d| if (mark[d.index]) {
                    mark[j] = true;
                    list = list ++ &[_]usize{j};
                    break;
                };
            }
            dependents[i] = list;
        }
        const order_final = order;
        const deps_final = deps;
        const dependents_final = dependents;
        return .{ .order = &order_final, .deps = &deps_final, .dependents = &dependents_final };
    }
}

/// 一组编译期插件组成的程序。`App` 的值在 `start` 之后不能移动（服务指针指向里面的状态）。
/// 插件是不是按需激活（`pub const activation = .on_demand`）
fn onDemand(comptime P: type) bool {
    if (!@hasDecl(P, "activation")) return false;
    return switch (P.activation) {
        .on_demand => true,
        .eager => false,
        else => @compileError("plugin \"" ++ P.name ++ "\": activation must be .eager or .on_demand"),
    };
}

pub fn App(comptime plugins: []const type) type {
    const n = plugins.len;
    const graph = comptime analyze(plugins);
    const state_types, const config_types = comptime blk: {
        var s: [n]type = undefined;
        var c: [n]type = undefined;
        for (plugins, 0..) |P, i| {
            s[i] = StateOf(P);
            c[i] = ConfigOf(P);
        }
        break :blk .{ s, c };
    };

    return struct {
        const Self = @This();
        pub const activation_order = graph.order;

        kernel: Kernel,
        root: Scope,
        status: [n]Status = @splat(.stopped),
        disabled: [n]bool = @splat(false),
        scopes: [n]?*Scope = @splat(null),
        /// 每个插件最近一次启动失败的错误（插件面板显示）；成功启动后清掉
        last_error: [n]?anyerror = @splat(null),
        states: @Tuple(&state_types) = undefined,
        configs: @Tuple(&config_types),

        pub fn init(gpa: Allocator) Self {
            var self: Self = .{ .kernel = .{ .gpa = gpa, .bus = .init(gpa) }, .root = .init(gpa, "app"), .configs = undefined };
            inline for (0..n) |i| self.configs[i] = .{};
            return self;
        }

        pub fn deinit(self: *Self) void {
            self.stop();
            self.root.deinit();
            self.kernel.bus.deinit();
            self.kernel.services.deinit(self.kernel.gpa);
            self.* = undefined;
        }

        fn indexOf(comptime P: type) usize {
            inline for (plugins, 0..) |Q, i| if (Q == P) return i;
            @compileError(@typeName(P) ++ " is not a plugin of this app");
        }

        pub fn statusOf(self: *const Self, comptime P: type) Status {
            return self.status[comptime indexOf(P)];
        }

        /// 最近一次启动失败的错误（状态是 `.failed` 时有）。
        pub fn errorOf(self: *const Self, comptime P: type) ?anyerror {
            return self.last_error[comptime indexOf(P)];
        }

        /// 激活着的插件的状态。
        pub fn state(self: *Self, comptime P: type) ?*StateOf(P) {
            const i = comptime indexOf(P);
            return if (self.status[i] == .active) &self.states[i] else null;
        }

        /// 按激活顺序启动插件（按需激活的等有人要时再启动）。单个插件失败不影响别的（依赖它的会等着），用 `statusOf` 查。
        pub fn start(self: *Self) void {
            inline for (graph.order) |i| if (!onDemand(plugins[i])) self.startOne(i);
        }

        /// 要用这个插件：还没启动就启动它（连同它必需的依赖）；返回启动了没有
        pub fn require(self: *Self, comptime P: type) bool {
            const i = comptime indexOf(P);
            self.startOne(i);
            return self.status[i] == .active;
        }

        /// 按激活的相反顺序停止所有插件。
        pub fn stop(self: *Self) void {
            comptime var k = n;
            inline while (k > 0) {
                k -= 1;
                const i = graph.order[k];
                self.stopSingle(i);
                if (self.status[i] == .waiting or self.status[i] == .failed) self.status[i] = .stopped;
            }
        }

        /// 重启一个插件：依赖它的先停、它重启后再按顺序启动（提供者换了、热重载时用）。
        pub fn restart(self: *Self, comptime P: type) void {
            const i = comptime indexOf(P);
            var was_active: [n]bool = undefined;
            for (&was_active, self.status) |*w, s| w.* = s == .active;
            self.stopTree(i);
            if (self.status[i] == .failed) self.status[i] = .stopped;
            self.startOne(i);
            inline for (graph.dependents[i]) |j| if (was_active[j] or self.status[j] == .waiting) self.startOne(j);
        }

        /// 换配置：激活着且有 `reconfigure`、它返回 true 时就地更新，否则重启；失败过的插件借这个机会再试。
        pub fn reconfigure(self: *Self, comptime P: type, config: ConfigOf(P)) void {
            const i = comptime indexOf(P);
            self.configs[i] = config;
            switch (self.status[i]) {
                .active => {
                    if (@hasDecl(P, "reconfigure") and P.reconfigure(&self.states[i], self.ctxOf(i), config)) return;
                    self.restart(P);
                },
                .failed => {
                    self.status[i] = .stopped;
                    self.startOne(i);
                    self.startWaiting();
                },
                else => {},
            }
        }

        /// 按顺序再试一遍在等依赖的插件。
        pub fn startWaiting(self: *Self) void {
            inline for (graph.order) |i| if (self.status[i] == .waiting) self.startOne(i);
        }

        fn ctxOf(self: *Self, comptime i: usize) Ctx(plugins[i]) {
            return .{ .kernel = &self.kernel, .scope = self.scopes[i].? };
        }

        fn startOne(self: *Self, comptime i: usize) void {
            const P = plugins[i];
            if (self.disabled[i]) {
                self.status[i] = .disabled;
                return;
            }
            if (self.status[i] == .active or self.status[i] == .failed) return;
            // 必需的依赖里有按需激活、还没启动的：先拉起来（依赖在激活顺序里总在前面，没有环）
            inline for (graph.deps[i]) |d| if (!d.optional and onDemand(plugins[d.index]) and self.status[d.index] == .stopped) self.startOne(d.index);
            inline for (graph.deps[i]) |d| if (!d.optional and self.status[d.index] != .active) {
                if (self.status[i] != .waiting) log.warn("plugin \"{s}\" waits for \"{s}\" ({t})", .{ P.name, plugins[d.index].name, self.status[d.index] });
                self.status[i] = .waiting;
                return;
            };
            const scope = self.root.child(P.name) catch return self.fail(i, error.OutOfMemory);
            self.scopes[i] = scope;
            P.init(&self.states[i], self.ctxOf(i), self.configs[i]) catch |err| {
                scope.dispose(); // 回滚 init 里已经做的注册
                self.scopes[i] = null;
                return self.fail(i, err);
            };
            if (@hasDecl(P, "Service")) {
                const key = Kernel.serviceKey(P.Service);
                self.kernel.services.put(self.kernel.gpa, key, @ptrCast(&self.states[i])) catch return self.rollback(i, error.OutOfMemory);
                scope.effectArg("provide " ++ @typeName(P.Service), &self.kernel, .{ key, 0 }, Kernel.removeService) catch {
                    _ = self.kernel.services.remove(key);
                    return self.rollback(i, error.OutOfMemory);
                };
            }
            self.status[i] = .active;
            self.last_error[i] = null;
        }

        /// 插件失败是程序能继续跑的情况（只是少了这个插件），记下错误给插件面板，日志用 warn。
        fn fail(self: *Self, comptime i: usize, err: anyerror) void {
            log.warn("plugin \"{s}\" failed to start: {t}", .{ plugins[i].name, err });
            self.status[i] = .failed;
            self.last_error[i] = err;
        }

        /// init 成功之后的登记失败：按正常卸载的顺序撤掉。
        fn rollback(self: *Self, comptime i: usize, err: anyerror) void {
            if (@hasDecl(plugins[i], "deinit")) plugins[i].deinit(&self.states[i], self.ctxOf(i));
            self.scopes[i].?.dispose();
            self.scopes[i] = null;
            self.fail(i, err);
        }

        /// 停一个插件和所有依赖它的（依赖者先停，按激活的相反顺序）。
        fn stopTree(self: *Self, comptime i: usize) void {
            const deps = graph.dependents[i];
            comptime var k = deps.len;
            inline while (k > 0) {
                k -= 1;
                self.stopSingle(deps[k]);
            }
            self.stopSingle(i);
        }

        fn stopSingle(self: *Self, comptime i: usize) void {
            if (self.status[i] != .active) return;
            if (@hasDecl(plugins[i], "deinit")) plugins[i].deinit(&self.states[i], self.ctxOf(i));
            self.scopes[i].?.dispose(); // 按注册的相反顺序撤销：先撇掉服务，再撤 init 里的注册
            self.scopes[i] = null;
            self.status[i] = .stopped;
        }

        /// 插件 P 的配置（start 前在代码里改：宿主按环境变量填的路径这类）；运行中改要走 applyConfig
        pub fn pluginConfig(self: *Self, comptime P: type) *ConfigOf(P) {
            return &self.configs[comptime indexOf(P)];
        }

        /// 叠一层 jsonc 配置（`engine.jsonc` → `editor.jsonc` → 项目 → 用户……按顺序调）。格式是行的数组：
        /// `[{ "id": "插件名", "config": {...}, "disabled": false }]`，后面的层按 id 替换这一行写了的部分。
        /// 运行中调用时，配置变了的插件走 `reconfigure`，开关变了的启动或停止。
        /// 配置里的字符串引用 `text` 和 `arena`，它们要和配置活得一样久。
        pub fn applyConfig(self: *Self, arena: Allocator, text: []const u8, diag: *jsonc.Diagnostic) (jsonc.ParseError || typed.DecodeError)!void {
            const root = try jsonc.parse(arena, text, diag);
            if (root.data != .array) return failAt(text, root, diag, "expected an array of plugin rows", .{});
            for (root.data.array) |row| {
                if (row.data != .object) return failAt(text, row, diag, "expected a plugin row object", .{});
                const id = row.get("id") orelse return failAt(text, row, diag, "missing key \"id\"", .{});
                if (id.data != .string) return failAt(text, id.*, diag, "\"id\" must be a string", .{});
                for (row.data.object) |m| {
                    if (!std.mem.eql(u8, m.key, "id") and !std.mem.eql(u8, m.key, "config") and !std.mem.eql(u8, m.key, "disabled"))
                        return failAt(text, .{ .at = m.key_at, .data = .null }, diag, "unknown key \"{s}\" in plugin row; expected id, config, disabled", .{m.key});
                }
                const matched = inline for (plugins, 0..) |P, i| {
                    if (std.mem.eql(u8, id.data.string, P.name)) {
                        try self.applyRow(i, arena, text, row, diag);
                        break true;
                    }
                } else false;
                if (!matched) return failAt(text, id.*, diag, "unknown plugin \"{s}\"; plugins: {s}", .{ id.data.string, comptime pluginNames() });
            }
        }

        fn applyRow(self: *Self, comptime i: usize, arena: Allocator, text: []const u8, row: jsonc.Value, diag: *jsonc.Diagnostic) typed.DecodeError!void {
            const P = plugins[i];
            if (row.get("disabled")) |v| {
                const off = try typed.decode(bool, arena, text, v.*, diag);
                if (off != self.disabled[i]) {
                    self.disabled[i] = off;
                    if (off) {
                        self.stopTree(i);
                        self.status[i] = .disabled;
                    } else if (self.status[i] == .disabled) {
                        self.status[i] = .stopped;
                        if (self.running()) {
                            self.startOne(i);
                            self.startWaiting();
                        }
                    }
                }
            }
            if (row.get("config")) |v| {
                const config = try typed.decode(ConfigOf(P), arena, text, v.*, diag);
                if (!typed.deepEql(config, self.configs[i])) self.reconfigure(P, config);
            }
        }

        fn running(self: *const Self) bool {
            for (self.status) |s| if (s != .stopped and s != .disabled) return true;
            return false;
        }

        fn failAt(text: []const u8, v: jsonc.Value, diag: *jsonc.Diagnostic, comptime fmt: []const u8, args: anytype) typed.DecodeError {
            diag.set(text, v.at, fmt, args);
            return error.InvalidValue;
        }

        fn pluginNames() []const u8 {
            comptime {
                var out: []const u8 = "";
                for (plugins, 0..) |P, i| out = out ++ (if (i > 0) ", " else "") ++ P.name;
                return out;
            }
        }

        /// 打印每个插件的状态和副作用树（编辑器里的插件面板、`--dump-effects` 用）。
        pub fn dump(self: *const Self, w: *std.Io.Writer) std.Io.Writer.Error!void {
            inline for (graph.order) |i| try w.print("{s}: {t}\n", .{ plugins[i].name, self.status[i] });
            try self.root.dump(w, 0);
        }

        /// 整个插件表配置的 JSON Schema（行的数组，每种 id 对应自己的 Config）。
        pub fn writeConfigSchema(w: *std.Io.Writer) typed.SchemaWriter.Error!void {
            const Row = comptime blk: {
                var names: [n][]const u8 = undefined;
                var types: [n]type = undefined;
                var attrs: [n]std.lang.Type.Union.FieldAttributes = undefined;
                for (plugins, 0..) |P, i| {
                    names[i] = P.name;
                    types[i] = struct { config: ConfigOf(P) = .{}, disabled: bool = false };
                    attrs[i] = .{};
                }
                const Tag = @Enum(u16, .exhaustive, &names, &std.simd.iota(u16, n));
                break :blk @Union(.auto, Tag, &names, &types, &attrs);
            };
            try typed.writeSchema([]const Row, w, .{ .title = "plugins" });
        }
    };
}

// ─── 测试 ───

const testing = std.testing;

/// 测试用：记录生命周期事件的顺序
var trace_buf: [512]u8 = undefined;
var trace_len: usize = 0;
fn trace(s: []const u8) void {
    @memcpy(trace_buf[trace_len..][0..s.len], s);
    trace_len += s.len;
}
fn traced() []const u8 {
    defer trace_len = 0;
    return trace_buf[0..trace_len];
}

const Frame = event.Event("test/frame", .{ .mode = .emit, .Payload = u32 });

const Audio = struct { volume: f32 };

const LoggerPlugin = struct {
    pub const name = "logger";
    pub const Service = Logger;
    pub const Logger = struct { lines: u32 = 0, starts: u32 = 0 };
    var starts: u32 = 0;
    pub fn init(self: *Logger, ctx: Ctx(@This()), _: struct {}) !void {
        _ = ctx;
        starts += 1;
        self.* = .{ .starts = starts };
        trace("L+");
    }
    pub fn deinit(_: *Logger, _: Ctx(@This())) void {
        trace("L-");
    }
};

const RendererPlugin = struct {
    pub const name = "renderer";
    pub const inject = .{LoggerPlugin.Logger};
    pub const Config = struct { vsync: bool = true, msaa: u8 = 4 };
    pub const Service = Renderer;
    pub const Renderer = struct { logger: *LoggerPlugin.Logger, frames: u32 = 0, config: Config };
    pub fn init(self: *Renderer, ctx: Ctx(@This()), config: Config) !void {
        self.* = .{ .logger = ctx.get(LoggerPlugin.Logger), .config = config };
        try ctx.on(Frame, self, onFrame, .{});
        trace("R+");
    }
    fn onFrame(self: *Renderer, _: u32) void {
        self.frames += 1;
        self.logger.lines += 1;
    }
    pub fn deinit(_: *Renderer, _: Ctx(@This())) void {
        trace("R-");
    }
    /// 只改 vsync 时就地更新，改 msaa 要重建
    pub fn reconfigure(self: *Renderer, _: Ctx(@This()), config: Config) bool {
        if (config.msaa != self.config.msaa) return false;
        self.config = config;
        trace("R~");
        return true;
    }
};

const UiPlugin = struct {
    pub const name = "ui";
    pub const inject = .{ RendererPlugin.Renderer, Optional(Audio) };
    pub const State = struct { has_audio: bool };
    pub fn init(self: *State, ctx: Ctx(@This()), _: struct {}) !void {
        _ = ctx.get(RendererPlugin.Renderer);
        self.* = .{ .has_audio = ctx.get(Audio) != null };
        trace("U+");
    }
    pub fn deinit(_: *State, _: Ctx(@This())) void {
        trace("U-");
    }
};

const FlakyPlugin = struct {
    pub const name = "flaky";
    pub const Config = struct { fail: bool = true };
    pub const Service = Flaky;
    pub const Flaky = struct { ok: bool };
    pub fn init(self: *Flaky, ctx: Ctx(@This()), config: Config) !void {
        try ctx.on(Frame, self, onFrame, .{}); // 失败时这个监听要被撤掉
        if (config.fail) return error.Boom;
        self.* = .{ .ok = true };
    }
    fn onFrame(_: *Flaky, _: u32) void {}
};

const NeedsFlakyPlugin = struct {
    pub const name = "needs_flaky";
    pub const inject = .{FlakyPlugin.Flaky};
    pub fn init(_: *void, _: Ctx(@This()), _: struct {}) !void {}
};

// 声明顺序故意打乱：激活顺序由依赖决定
const TestApp = App(&.{ UiPlugin, NeedsFlakyPlugin, RendererPlugin, FlakyPlugin, LoggerPlugin });

/// 启动测试应用：flaky 故意启动失败，它和等它的插件打的警告是预期的，不往测试输出里写
fn startQuiet(app: *TestApp) void {
    const saved = testing.log_level;
    testing.log_level = .err;
    defer testing.log_level = saved;
    app.start();
}

test "内核：按依赖排激活顺序，反向停止，可选依赖缺席也能激活" {
    var app: TestApp = .init(testing.allocator);
    defer app.deinit();
    startQuiet(&app);
    try testing.expectEqualStrings("L+R+U+", traced());
    try testing.expectEqual(.active, app.statusOf(UiPlugin));
    try testing.expect(!app.state(UiPlugin).?.has_audio);

    app.kernel.bus.fire(Frame, 0);
    try testing.expectEqual(1, app.state(LoggerPlugin).?.lines);
    app.stop();
    try testing.expectEqualStrings("U-R-L-", traced());
    try testing.expectEqual(0, app.kernel.bus.listenerCount(Frame)); // 停止时监听者都撤掉了
    try testing.expectEqual(0, app.kernel.services.count());
}

test "内核：init 失败回滚已做的注册，依赖它的等着；改配置后再试并拉起等着的" {
    var app: TestApp = .init(testing.allocator);
    defer app.deinit();
    startQuiet(&app);
    _ = traced();
    try testing.expectEqual(.failed, app.statusOf(FlakyPlugin));
    try testing.expectEqual(error.Boom, app.errorOf(FlakyPlugin).?);
    try testing.expectEqual(.waiting, app.statusOf(NeedsFlakyPlugin));
    try testing.expectEqual(1, app.kernel.bus.listenerCount(Frame)); // 只剩 renderer 的

    app.reconfigure(FlakyPlugin, .{ .fail = false });
    try testing.expectEqual(.active, app.statusOf(FlakyPlugin));
    try testing.expectEqual(.active, app.statusOf(NeedsFlakyPlugin));
}

test "内核：重启提供者时依赖者先停后起；reconfigure 能就地更新就不重启" {
    var app: TestApp = .init(testing.allocator);
    defer app.deinit();
    startQuiet(&app);
    _ = traced();
    app.restart(LoggerPlugin);
    try testing.expectEqualStrings("U-R-L-L+R+U+", traced());
    try testing.expect(app.state(RendererPlugin).?.logger == app.state(LoggerPlugin).?); // 拿到的是新的提供者

    app.reconfigure(RendererPlugin, .{ .vsync = false });
    try testing.expectEqualStrings("R~", traced());
    app.reconfigure(RendererPlugin, .{ .vsync = false, .msaa = 8 });
    try testing.expectEqualStrings("U-R-R+U+", traced());
    try testing.expectEqual(8, app.state(RendererPlugin).?.config.msaa);
}

test "内核：jsonc 分层配置：后面的层按 id 覆盖，关掉的插件连同依赖它的一起停" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var app: TestApp = .init(testing.allocator);
    defer app.deinit();
    var diag: jsonc.Diagnostic = .{};
    try app.applyConfig(arena.allocator(),
        \\[
        \\  { "id": "renderer", "config": { "msaa": 2 } },
        \\  { "id": "flaky", "config": { "fail": false } }, // 注释和尾逗号
        \\]
    , &diag);
    startQuiet(&app);
    _ = traced();
    try testing.expectEqual(2, app.state(RendererPlugin).?.config.msaa);
    try testing.expectEqual(.active, app.statusOf(NeedsFlakyPlugin));

    // 用户这一层：关掉 renderer（ui 依赖它，一起停）
    try app.applyConfig(arena.allocator(), "[{ \"id\": \"renderer\", \"disabled\": true }]", &diag);
    try testing.expectEqualStrings("U-R-", traced());
    try testing.expectEqual(.disabled, app.statusOf(RendererPlugin));
    try testing.expectEqual(.stopped, app.statusOf(UiPlugin));
    try app.applyConfig(arena.allocator(), "[{ \"id\": \"renderer\", \"disabled\": false }]", &diag);
    try testing.expectEqualStrings("R+", traced());
    try testing.expectEqual(.active, app.statusOf(RendererPlugin));

    try testing.expectError(error.InvalidValue, app.applyConfig(arena.allocator(), "[{ \"id\": \"rendr\" }]", &diag));
    try testing.expect(std.mem.find(u8, diag.message(), "unknown plugin \"rendr\"; plugins: ui, needs_flaky, renderer") != null);
    try testing.expectError(error.InvalidValue, app.applyConfig(arena.allocator(), "[{ \"id\": \"renderer\", \"config\": { \"msaa\": 999 } }]", &diag));
    try testing.expectEqual(1, diag.line);
    try testing.expect(std.mem.find(u8, diag.message(), "msaa: 999 is out of range for u8") != null);
}

test "内核：按需激活的插件没人要就不启动，依赖它的启动时先把它拉起来，require 也能拉" {
    const Thumbs = struct {
        pub const name = "thumbs";
        pub const activation = .on_demand;
        pub const Service = Cache;
        pub const Cache = struct { ready: bool };
        pub fn init(self: *Cache, _: Ctx(@This()), _: struct {}) !void {
            self.* = .{ .ready = true };
            trace("T+");
        }
    };
    const Browser = struct {
        pub const name = "browser";
        pub const activation = .on_demand;
        pub const inject = .{Thumbs.Cache};
        pub fn init(_: *void, ctx: Ctx(@This()), _: struct {}) !void {
            _ = ctx.get(Thumbs.Cache);
            trace("B+");
        }
    };
    const Lazy = App(&.{ LoggerPlugin, Thumbs, Browser });
    var app: Lazy = .init(testing.allocator);
    defer app.deinit();
    _ = traced();
    app.start();
    try testing.expectEqualStrings("L+", traced());
    try testing.expectEqual(.stopped, app.statusOf(Thumbs));
    // 要用资源浏览器：它依赖的缩略图服务先启动
    try testing.expect(app.require(Browser));
    try testing.expectEqualStrings("T+B+", traced());
    try testing.expect(app.state(Thumbs).?.ready);
    app.stop();
    _ = traced();
}

test "内核：副作用树和配置 Schema" {
    var app: TestApp = .init(testing.allocator);
    defer app.deinit();
    startQuiet(&app);
    _ = traced();
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try app.dump(&out.writer);
    const text = out.written();
    try testing.expect(std.mem.find(u8, text, "flaky: failed") != null);
    try testing.expect(std.mem.find(u8, text, "  renderer (2)\n    - on test/frame\n    - provide ") != null);

    out.clearRetainingCapacity();
    try TestApp.writeConfigSchema(&out.writer);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var diag: jsonc.Diagnostic = .{};
    const schema = try jsonc.parse(arena.allocator(), out.written(), &diag);
    try testing.expectEqualStrings("array", schema.get("type").?.data.string);
    try testing.expect(std.mem.find(u8, out.written(), "\"msaa\"") != null);
}
