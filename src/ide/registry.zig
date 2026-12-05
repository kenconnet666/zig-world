//! 贡献点的登记表（IDE 核心，docs/design/ide.md）：插件在 `init` 里登记命令、视图、编辑器、状态栏项，
//! 登记挂在插件的作用域上（`core.kernel.Scope`），插件卸载、热重载换库时自动撤掉。
//!
//!   pub const inject = .{ide.Registry};
//!   pub fn init(self: *State, ctx: kernel.Ctx(@This()), _: struct {}) !void {
//!       const reg = ctx.get(ide.Registry);
//!       try reg.addCommand(ctx.scope, .{ .command = .{ .id = "outline.refresh", .label = "刷新大纲", .group = "视图" }, .run = .of(self, refresh) });
//!       try reg.addView(ctx.scope, .{ .id = "outline", .title = "大纲", .icon = &kit.lucide.list_tree, .draw = .of(self, drawOutline) });
//!   }
//!
//! 画界面就是组件库的立即模式函数（`fn (self: *State, g: *kit.Gui) void`），状态在插件自己的 State 里。
//! 登记的字符串、图标要活得比登记久（一般是常量或插件状态里的）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");
const Scope = @import("core").kernel.Scope;

/// 一个带上下文的函数：插件状态的指针 + 按它的类型写的函数（`.of(self, f)` 绑上）
pub fn Bound(comptime Args: type) type {
    return struct {
        ptr: *anyopaque,
        f: *const fn (*anyopaque, Args) void,

        const Self = @This();
        pub fn of(ptr: anytype, comptime f: fn (@TypeOf(ptr), Args) void) Self {
            const P = @TypeOf(ptr);
            return .{ .ptr = @ptrCast(ptr), .f = struct {
                fn call(p: *anyopaque, a: Args) void {
                    f(@as(P, @ptrCast(@alignCast(p))), a);
                }
            }.call };
        }
        pub fn call(b: Self, a: Args) void {
            b.f(b.ptr, a);
        }
    };
}

/// 画一块界面
pub const Draw = Bound(*kit.Gui);
/// 执行一个命令
pub const Action = Bound(void);

pub const Command = struct {
    /// 名字、文字、图标、快捷键；`group` 是菜单栏里的菜单（“文件”“编辑”），不写的只在命令面板和快捷键里
    command: kit.Command,
    run: Action,
};

pub const Location = enum { left, bottom };

/// 跳转框里的一项（同 IDEA 的 Go to File / File Structure / Recent Files 里的一行）：选了打开 path、
/// 跳到 line:column（都从 1 起；0 是不跳）。label 是按它搜的名字，detail 是下面一行小字（目录、类型）
pub const Place = struct {
    label: []const u8,
    detail: []const u8 = "",
    path: []const u8,
    line: u32 = 0,
    column: u32 = 0,
    icon: ?*const ui.Vector = null,
};
pub const PlacePick = struct { title: []const u8, places: []const Place };

pub const View = struct {
    id: []const u8,
    title: []const u8,
    icon: *const ui.Vector = &kit.lucide.square,
    location: Location = .left,
    /// 打开 / 收起它的快捷键（同 IDEA 的 Alt+数字：Alt+1 项目、Alt+5 调试、Alt+6 问题、Alt+7 结构）
    hotkey: ?ui.Hotkey = null,
    draw: Draw,
};

/// 打开的文档：编辑器的 open 交出来的状态；外壳管标签、dirty 的圆点和关闭
pub const Document = struct {
    path: []const u8,
    title: []const u8,
    editor: []const u8,
    state: *anyopaque,
    dirty: bool = false,
    /// 外面换了内容并已经存盘（agent 的修改）：编辑器画完这一帧（它会因为文字变了设 dirty）外壳再把 dirty 清掉
    saved_externally: bool = false,
    /// 打开时要跳到的位置（行、列，都从 1 起；跳到定义、点问题列表）：编辑器画的时候 takeGoto 取走
    goto: ?[2]u32 = null,
    /// 光标所在的行、列（从 1 起）：编辑器每帧写，外壳记导航历史（后退 / 前进）用
    line: u32 = 1,
    column: u32 = 1,
    /// 外部库里的文件（Registry.inLibrary，跳到定义进了标准库 / 依赖）：编辑器只读，能选、复制、继续跳
    readonly: bool = false,
    /// 固定的标签（同 IDEA）：排在前面、没有关闭按钮，「关闭其他 / 所有」不关它
    pinned: bool = false,
    /// 文件是 CRLF 换行的：编辑器里一律是 LF（同 IDEA：打开时换掉，存盘、交给 agent 时换回去），
    /// 编辑器只管 \n，不用处处提防行尾的 \r
    crlf: bool = false,

    pub fn takeGoto(d: *Document) ?[2]u32 {
        defer d.goto = null;
        return d.goto;
    }

    /// 编辑器里的文字 → 磁盘上的样子（CRLF 的文件把 LF 换回 CRLF）；不用换时原样返回，否则在 a 上新分配
    pub fn toDisk(d: *const Document, a: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
        if (!d.crlf) return text;
        var out: std.ArrayList(u8) = .empty;
        try out.ensureTotalCapacity(a, text.len + std.mem.countScalar(u8, text, '\n'));
        for (text, 0..) |c, i| {
            if (c == '\n' and (i == 0 or text[i - 1] != '\r')) out.appendAssumeCapacity('\r');
            out.appendAssumeCapacity(c);
        }
        return out.items;
    }
};

/// 磁盘上的内容 → 编辑器里的：CRLF 换成 LF；没有 CRLF 时是 null（原样用），否则在 a 上新分配
pub fn lfOnly(a: std.mem.Allocator, bytes: []const u8) std.mem.Allocator.Error!?[]u8 {
    if (std.mem.find(u8, bytes, "\r\n") == null) return null;
    return try std.mem.replaceOwned(u8, a, bytes, "\r\n", "\n");
}

test "文档的换行：CRLF 的文件编辑器里是 LF，存盘换回去；LF 的原样" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("a\nb\n", (try lfOnly(a, "a\r\nb\r\n")).?);
    try t.expect(try lfOnly(a, "a\nb") == null);
    var d: Document = .{ .path = "x", .title = "x", .editor = "e", .state = undefined, .crlf = true };
    try t.expectEqualStrings("a\r\nb\r\n", try d.toDisk(a, "a\nb\n"));
    try t.expectEqualStrings("a\r\nb", try d.toDisk(a, "a\r\nb")); // 已经是 CRLF 的不重复加
    d.crlf = false;
    try t.expectEqualStrings("a\nb", try d.toDisk(a, "a\nb"));
}

/// 要打开的文件和打开后跳到的位置；create 不是 null 时是新建：应用把它写进一个还不存在的文件
///（path 已经有了就在文件名后加 -2、-3……）再打开。export 时是导出：按 path 写（覆盖）、不打开（二进制的模型、动画）
pub const OpenRequest = struct { path: []u8, at: ?[2]u32 = null, create: ?[]u8 = null, export_only: bool = false };

pub const DocDraw = Bound(struct { g: *kit.Gui, doc: *Document });

pub const Editor = struct {
    id: []const u8,
    /// 认的扩展名（不带点）；空是什么都认（内置的纯文本编辑器），先认扩展名对得上的
    extensions: []const []const u8 = &.{},
    ctx: *anyopaque,
    /// 打开：拿到路径和文件内容（宿主读的），交出文档状态
    open: *const fn (ctx: *anyopaque, gpa: std.mem.Allocator, path: []const u8, bytes: []const u8) anyerror!*anyopaque,
    /// 画（改了内容就设 doc.dirty）
    draw: *const fn (ctx: *anyopaque, g: *kit.Gui, doc: *Document) void,
    /// 关掉、释放文档状态
    close: *const fn (ctx: *anyopaque, gpa: std.mem.Allocator, state: *anyopaque) void,
    /// 保存时要写回的内容（不写就是不能保存）
    contents: ?*const fn (ctx: *anyopaque, state: *anyopaque) []const u8 = null,
    /// 外面把整篇换成 bytes（agent 的修改）：下一次画的时候当作一步用户修改换掉（能撤销）；不写就是不认（只能写磁盘）
    replace: ?*const fn (ctx: *anyopaque, gpa: std.mem.Allocator, state: *anyopaque, bytes: []const u8) void = null,

    fn accepts(e: Editor, path: []const u8) bool {
        const ext = std.Io.Dir.path.extension(path);
        const bare = if (ext.len > 0) ext[1..] else ext;
        for (e.extensions) |x| if (std.ascii.eqlIgnoreCase(x, bare)) return true;
        return false;
    }
};

/// 每帧在外壳画之前跑一次（协议插件在这里取子进程的消息、语言插件同步文档）
pub const Tick = struct {
    id: []const u8,
    run: Action,
};

/// 一条问题（诊断）：path 是绝对路径，行列从 1 起
pub const Problem = struct {
    path: []const u8,
    line: u32,
    column: u32,
    severity: enum { err, warning, info },
    message: []const u8,
    /// 哪个来源（“zls”）
    source: []const u8,
};

/// 问题的来源（语言插件登记）：把现在知道的问题追加到 out（用 a 分配；字符串可以借插件的，这一帧里有效）。
/// agent 的 ide_diagnostics 按它收集
pub const ProblemSource = struct {
    id: []const u8,
    collect: Bound(ProblemQuery),
};

pub const ProblemQuery = struct { a: std.mem.Allocator, out: *std.ArrayList(Problem) };

/// 项目树里“外部库”下的一项（语言插件登记，同 IDEA 的 External Libraries）：path 是绝对路径的目录，
/// 字串要活到插件的 deinit（之后内核撤登记只看登记时记下的散列，不再读它们）
pub const LibraryRoot = struct {
    id: []const u8,
    /// 树里显示的名字（“Zig 标准库”、依赖包的名字）
    title: []const u8,
    path: []const u8,
};

/// path 在 dir 下面（Windows：不分大小写、/ 和 \ 算一样）
fn underDir(path: []const u8, dir: []const u8) bool {
    const d = std.mem.trimEnd(u8, dir, "/\\");
    if (path.len <= d.len or (path[d.len] != '/' and path[d.len] != '\\')) return false;
    for (path[0..d.len], d) |x, y| {
        const sep = (x == '/' or x == '\\') and (y == '/' or y == '\\');
        if (!sep and std.ascii.toLower(x) != std.ascii.toLower(y)) return false;
    }
    return true;
}

test "外部库里的文件：不分大小写、分隔符两种都认；前缀相同的兄弟目录不算" {
    const t = std.testing;
    try t.expect(underDir("C:/Users/x/AppData/Local/zig/0.17.1/lib/std/mem.zig", "C:\\Users\\X\\AppData\\Local\\zig\\0.17.1\\lib\\std\\"));
    try t.expect(!underDir("C:/lib/stdx/a.zig", "C:/lib/std"));
    try t.expect(!underDir("C:/lib/std", "C:/lib/std"));
}

pub const Side = enum { left, right };

pub const StatusItem = struct {
    id: []const u8,
    side: Side = .left,
    /// 同一边里大的靠外
    priority: i32 = 0,
    draw: Draw,
};

/// 主工具栏（标题栏右边、窗口按钮左边）的一项：同 IDEA 新界面的运行小部件（运行配置、运行、调试、停止）
pub const ToolbarItem = struct {
    id: []const u8,
    /// 大的靠右
    priority: i32 = 0,
    draw: Draw,
};

pub const Registry = struct {
    gpa: std.mem.Allocator,
    commands: std.ArrayList(Command) = .empty,
    views: std.ArrayList(View) = .empty,
    editors: std.ArrayList(Editor) = .empty,
    status: std.ArrayList(StatusItem) = .empty,
    toolbar: std.ArrayList(ToolbarItem) = .empty,
    ticks: std.ArrayList(Tick) = .empty,
    problem_sources: std.ArrayList(ProblemSource) = .empty,
    library_roots: std.ArrayList(LibraryRoot) = .empty,
    /// 每类登记里各项 id 的散列（和上面的列表一一对应）。作用域关闭时按它撤，不再读各项的 id：
    /// 内核先调插件的 deinit、再撤它的登记，id 是插件自己分配的字串时（zig 插件的库根目录）那时已经释放了
    keys: [@typeInfo(Kind).@"enum".field_names.len]std.ArrayList(u64) = @splat(.empty),
    /// 登记变了就加一（外壳缓存的东西按它失效）
    revision: u64 = 0,
    /// 插件要打开的文件（资源管理器点了一个文件）：宿主每帧取走、读文件、交给 Shell.open（插件和外壳都不碰文件系统）
    open_requests: std.ArrayList(OpenRequest) = .empty,
    /// 当前的文档（外壳每帧画之前设，这一帧里有效）：大纲、改名这些按它做
    active: ?*Document = null,
    /// 插件要显示的视图（开始构建时把构建面板切出来）：外壳下一帧切过去
    reveal: ?[]const u8 = null,
    /// 版本控制（Git 插件 init 时设、deinit 时清）：编辑器向它要行号栏的改动标记
    vcs: ?Vcs = null,
    /// 插件要弹的跳转框（pickPlace）：外壳取走、画成命令面板；内容在 pick_arena 里，下一次 pickPlace 前有效
    pick: ?PlacePick = null,
    pick_arena: ?std.heap.ArenaAllocator = null,

    pub const Vcs = struct {
        ctx: *anyopaque,
        /// 文档 path（和标签一致的路径）现在的文字 text 比版本库里的改了哪些行；结果归插件，下一次调用前有效；
        /// 还不知道（版本库的内容还在取）、不在版本库里时是 null
        line_changes: *const fn (ctx: *anyopaque, path: []const u8, text: []const u8) ?[]const kit.code_editor.LineChange,
    };

    /// 编辑器用：文档的改动行（没有版本控制插件时是 null）
    pub fn lineChanges(r: *const Registry, path: []const u8, text: []const u8) ?[]const kit.code_editor.LineChange {
        const v = r.vcs orelse return null;
        return v.line_changes(v.ctx, path, text);
    }

    pub fn init(gpa: std.mem.Allocator) Registry {
        return .{ .gpa = gpa };
    }

    pub fn deinit(r: *Registry) void {
        if (r.pick_arena) |*a| a.deinit();
        for (r.open_requests.items) |p| r.gpa.free(p.path);
        r.open_requests.deinit(r.gpa);
        r.commands.deinit(r.gpa);
        r.views.deinit(r.gpa);
        r.editors.deinit(r.gpa);
        r.status.deinit(r.gpa);
        r.toolbar.deinit(r.gpa);
        r.ticks.deinit(r.gpa);
        r.problem_sources.deinit(r.gpa);
        r.library_roots.deinit(r.gpa);
        for (&r.keys) |*k| k.deinit(r.gpa);
    }

    /// 各来源现在知道的问题（用 a 分配，这一帧里有效）
    pub fn problems(r: *const Registry, a: std.mem.Allocator) []Problem {
        var out: std.ArrayList(Problem) = .empty;
        for (r.problem_sources.items) |s| s.collect.call(.{ .a = a, .out = &out });
        return out.items;
    }

    const Kind = enum(u64) { command, view, editor, status, toolbar, tick, problems, library };

    fn hashId(id: []const u8) u64 {
        return std.hash.Wyhash.hash(0x1DE, id);
    }

    fn listOf(r: *Registry, comptime k: Kind) switch (k) {
        .command => *std.ArrayList(Command),
        .view => *std.ArrayList(View),
        .editor => *std.ArrayList(Editor),
        .status => *std.ArrayList(StatusItem),
        .toolbar => *std.ArrayList(ToolbarItem),
        .tick => *std.ArrayList(Tick),
        .problems => *std.ArrayList(ProblemSource),
        .library => *std.ArrayList(LibraryRoot),
    } {
        return switch (k) {
            .command => &r.commands,
            .view => &r.views,
            .editor => &r.editors,
            .status => &r.status,
            .toolbar => &r.toolbar,
            .tick => &r.ticks,
            .problems => &r.problem_sources,
            .library => &r.library_roots,
        };
    }

    fn idOf(item: anytype) []const u8 {
        return if (@TypeOf(item) == Command) item.command.id else item.id;
    }

    /// 登记一项；同名的报错。作用域关闭时撤掉
    fn add(r: *Registry, comptime k: Kind, scope: *Scope, item: anytype) !void {
        const list = r.listOf(k);
        for (list.items) |x| if (std.mem.eql(u8, idOf(x), idOf(item))) return error.DuplicateContribution;
        const key = hashId(idOf(item));
        const keys = &r.keys[@intFromEnum(k)];
        try keys.ensureUnusedCapacity(r.gpa, 1);
        try list.append(r.gpa, item);
        errdefer _ = list.pop();
        keys.appendAssumeCapacity(key);
        errdefer _ = keys.pop();
        try scope.effectArg("ide contribution", r, .{ @intFromEnum(k), key }, removeArg);
        r.revision +%= 1;
    }

    fn removeArg(r: *Registry, arg: [2]u64) void {
        switch (@as(Kind, @enumFromInt(arg[0]))) {
            inline else => |k| {
                const keys = &r.keys[@intFromEnum(k)];
                if (std.mem.findScalar(u64, keys.items, arg[1])) |i| {
                    _ = r.listOf(k).orderedRemove(i);
                    _ = keys.orderedRemove(i);
                }
            },
        }
        r.revision +%= 1;
    }

    pub fn addCommand(r: *Registry, scope: *Scope, c: Command) !void {
        return r.add(.command, scope, c);
    }
    pub fn addView(r: *Registry, scope: *Scope, v: View) !void {
        return r.add(.view, scope, v);
    }
    pub fn addEditor(r: *Registry, scope: *Scope, e: Editor) !void {
        return r.add(.editor, scope, e);
    }
    pub fn addStatus(r: *Registry, scope: *Scope, s: StatusItem) !void {
        return r.add(.status, scope, s);
    }
    pub fn addToolbar(r: *Registry, scope: *Scope, t: ToolbarItem) !void {
        return r.add(.toolbar, scope, t);
    }
    pub fn addTick(r: *Registry, scope: *Scope, t: Tick) !void {
        return r.add(.tick, scope, t);
    }
    pub fn addProblems(r: *Registry, scope: *Scope, s: ProblemSource) !void {
        return r.add(.problems, scope, s);
    }
    pub fn addLibraryRoot(r: *Registry, scope: *Scope, l: LibraryRoot) !void {
        return r.add(.library, scope, l);
    }

    /// path 在登记的外部库里（标准库、依赖包）：打开时只读（同 IDEA 的库源码）。工作区里的相对路径不算
    pub fn inLibrary(r: *const Registry, path: []const u8) bool {
        if (!std.Io.Dir.path.isAbsolute(path)) return false;
        for (r.library_roots.items) |l| if (underDir(path, l.path)) return true;
        return false;
    }

    /// 外部库里的文件写成给人看的“库名/库里的路径”（“Zig 标准库/mem.zig”）；不在库里是 null
    pub fn libraryPath(r: *const Registry, a: std.mem.Allocator, path: []const u8) ?[]const u8 {
        if (!std.Io.Dir.path.isAbsolute(path)) return null;
        for (r.library_roots.items) |l| if (underDir(path, l.path)) {
            const rel = a.dupe(u8, path[std.mem.trimEnd(u8, l.path, "/\\").len + 1 ..]) catch return null;
            std.mem.replaceScalar(u8, rel, '\\', '/');
            return a.print("{s}/{s}", .{ l.title, rel }) catch null;
        };
        return null;
    }

    /// 弹一个“选一个位置跳过去”的框（转到文件、文件结构、最近的文件）：外壳下一帧画，选了就 requestOpenAt。
    /// 内容拷一份（调用方的字串不用活得比这次调用久）
    pub fn pickPlace(r: *Registry, title: []const u8, places: []const Place) void {
        if (r.pick_arena == null) r.pick_arena = .init(r.gpa);
        _ = r.pick_arena.?.reset(.retain_capacity);
        const a = r.pick_arena.?.allocator();
        const copy = a.alloc(Place, places.len) catch return;
        for (places, copy) |p, *c| c.* = .{
            .label = a.dupe(u8, p.label) catch return,
            .detail = a.dupe(u8, p.detail) catch return,
            .path = a.dupe(u8, p.path) catch return,
            .line = p.line,
            .column = p.column,
            .icon = p.icon,
        };
        r.pick = .{ .title = a.dupe(u8, title) catch return, .places = copy };
    }

    /// 要打开一个文件（路径拷一份）
    pub fn requestOpen(r: *Registry, path: []const u8) void {
        r.requestOpenAt(path, null);
    }

    /// 要打开一个文件并跳到第 line 行第 column 列（都从 1 起）
    pub fn requestOpenAt(r: *Registry, path: []const u8, at: ?[2]u32) void {
        const owned = r.gpa.dupe(u8, path) catch return;
        r.open_requests.append(r.gpa, .{ .path = owned, .at = at }) catch r.gpa.free(owned);
    }

    /// 新建一个文件（内容是 bytes）并打开：path 已经有了就换个带序号的名字（应用写盘，插件不碰文件系统）
    pub fn requestCreate(r: *Registry, path: []const u8, bytes: []const u8) void {
        const owned = r.gpa.dupe(u8, path) catch return;
        const content = r.gpa.dupe(u8, bytes) catch {
            r.gpa.free(owned);
            return;
        };
        r.open_requests.append(r.gpa, .{ .path = owned, .create = content }) catch {
            r.gpa.free(owned);
            r.gpa.free(content);
        };
    }

    /// 导出一个文件（内容是 bytes）：应用按 path 写、覆盖，不打开（应用写盘，插件不碰文件系统）
    pub fn requestExport(r: *Registry, path: []const u8, bytes: []const u8) void {
        const owned = r.gpa.dupe(u8, path) catch return;
        const content = r.gpa.dupe(u8, bytes) catch {
            r.gpa.free(owned);
            return;
        };
        r.open_requests.append(r.gpa, .{ .path = owned, .create = content, .export_only = true }) catch {
            r.gpa.free(owned);
            r.gpa.free(content);
        };
    }

    /// 取走要打开的文件（列表和里面的路径、新建的内容归调用方，用 gpa 释放）
    pub fn takeOpenRequests(r: *Registry) []OpenRequest {
        return r.open_requests.toOwnedSlice(r.gpa) catch &.{};
    }

    /// 把一个视图切出来（id 要活得比这一帧久：登记时的常量）
    pub fn revealView(r: *Registry, id: []const u8) void {
        r.reveal = id;
    }

    pub fn view(r: *const Registry, id: []const u8) ?*const View {
        for (r.views.items) |*v| if (std.mem.eql(u8, v.id, id)) return v;
        return null;
    }

    pub fn editor(r: *const Registry, id: []const u8) ?*const Editor {
        for (r.editors.items) |*e| if (std.mem.eql(u8, e.id, id)) return e;
        return null;
    }

    /// 打开这个路径用哪个编辑器：扩展名对得上的先，否则是什么都认的（extensions 为空）
    pub fn editorFor(r: *const Registry, path: []const u8) ?*const Editor {
        for (r.editors.items) |*e| if (e.accepts(path)) return e;
        for (r.editors.items) |*e| if (e.extensions.len == 0) return e;
        return null;
    }
};

/// kernel 插件：提供 Registry 服务（别的插件 `inject` 它、在 init 里登记）
pub const Plugin = struct {
    pub const name = "ide.registry";
    pub const Service = Registry;
    pub fn init(self: *Registry, ctx: @import("core").kernel.Ctx(@This()), _: struct {}) !void {
        self.* = .init(ctx.gpa());
    }
    pub fn deinit(self: *Registry, _: @import("core").kernel.Ctx(@This())) void {
        self.deinit();
    }
};

test "登记：插件在 deinit 里先释放了 id 字串，作用域关闭时照样撤干净、别的登记不动" {
    const t = std.testing;
    var reg: Registry = .init(t.allocator);
    defer reg.deinit();
    var keep: Scope = .init(t.allocator, "keep");
    defer keep.deinit();
    try reg.addLibraryRoot(&keep, .{ .id = "keep.lib", .title = "keep", .path = "C:/keep" });
    var scope: Scope = .init(t.allocator, "zig");
    defer scope.deinit();
    for ([_][]const u8{ "std", "compiler_rt" }) |name| {
        const id = try t.allocator.print("zig.lib.{s}", .{name});
        defer t.allocator.free(id);
        try reg.addLibraryRoot(&scope, .{ .id = id, .title = name, .path = "C:/zig/lib" });
    }
    // 到这里 id 已经释放（调试分配器把内容改成了 0xAA），和插件 deinit 之后的情况一样
    scope.close();
    try t.expectEqual(@as(usize, 1), reg.library_roots.items.len);
    try t.expectEqualStrings("keep.lib", reg.library_roots.items[0].id);
    try t.expectEqual(@as(usize, 1), reg.keys[@intFromEnum(Registry.Kind.library)].items.len);
}
