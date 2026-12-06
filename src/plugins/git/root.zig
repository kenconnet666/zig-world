//! Git 插件（用户 2026-12-04 要求 Git 管理可视化，对照 IntelliJ IDEA；docs/design/ide.md）：
//! - 底部“Git”工具窗口（Alt+9）：左边本地 / 远程分支和标签，中间提交日志（提交图、标题、引用、作者、日期，按文字或哈希过滤），
//!   右边选中提交改动的文件（按目录排成带参考线的树，点文件看差异）和说明；
//! - 左边“提交”工具窗口（Alt+0、Ctrl+K）：改动的文件（勾选要提交的，全选；右键显示差异 / 打开 / 回滚）、
//!   修正（amend，改上一次提交）、提交说明、提交 / 提交并推送；
//! - 右键菜单（同 IDEA）：日志里的提交（复制修订号、优选、签出修订、重置到此处、还原、撤销、编辑消息、推送到此、新建分支 / 标记、
//!   转到父 / 子提交），分支和标记（签出、新建分支、合并、变基、推送、重命名、删除）。会丢东西的（硬重置、删除、回滚）先问，
//!   要名字的（新建、重命名、编辑消息）弹输入框（kit.Confirmer，在标题栏的分支小部件里弹）；
//! - 标题栏的分支小部件（当前分支、领先 / 落后），点开切换分支；Git 菜单：推送 Ctrl+Shift+K、更新项目 Ctrl+T。
//!
//! git 命令在后台线程跑（repo.zig），每帧的 tick 取回结果、解析进各自的 arena；状态每 5 秒、做完操作后刷新。
//! 操作是一串命令（提交 = add + commit），一条做完再做下一条，失败就停、把 git 的输出显示出来。
const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");
const kernel = @import("core").kernel;
const ide = @import("ide");
pub const repo = @import("repo.zig");
pub const graph = @import("graph.zig");
pub const diff = @import("diff.zig");
const LineChange = kit.code_editor.LineChange;

pub const name = "git";
pub const inject = .{ide.Registry};

pub const Config = struct {
    /// git.exe；空的用 PATH 里的 git
    git: []const u8 = "",
};

/// 叫醒界面的函数（宿主给，同 lsp.Plugin.wake）
pub var wake: ?*const fn () void = null;

/// 请求的种类（放在 tag 的高 8 位）
const Job = enum(u8) { status, refs, log, show, action, head, base, diff, last_message, patch, compare };

/// 日志最多取多少个提交（自己定的：IDEA 也是分批取；够看最近的历史，再多以后做翻页）
const log_limit = "2000";
/// 提交图一道的宽、日志一行的高（逻辑像素）
const lane_px: f32 = 12;
const row_px: f32 = 24;

pub const State = struct {
    gpa: std.mem.Allocator,
    reg: *ide.Registry,
    runner: *repo.Runner,
    /// 不是 git 仓库（git status 失败）时只显示提示
    is_repo: bool = true,
    status_arena: std.heap.ArenaAllocator,
    status: repo.Status = .{},
    refs_arena: std.heap.ArenaAllocator,
    refs: []const repo.Ref = &.{},
    log_arena: std.heap.ArenaAllocator,
    log: []const repo.Commit = &.{},
    rows: []const graph.Row = &.{},
    /// 日志里最宽的提交图（道数）
    lanes: u16 = 1,
    detail_arena: std.heap.ArenaAllocator,
    detail: ?repo.Detail = null,
    /// 选中的提交（哈希，在 selected_buf 里）
    selected_buf: [64]u8 = undefined,
    selected: []const u8 = "",
    filter: std.ArrayList(u8) = .empty,
    /// 提交说明、不提交的文件（路径归它）
    message: std.ArrayList(u8) = .empty,
    excluded: std.StringHashMapUnmanaged(void) = .empty,
    /// 正在做的操作：剩下的命令（每条一个 argv，都在 action_arena 里）和名字
    action_arena: std.heap.ArenaAllocator,
    action_queue: std.ArrayList([]const []const u8) = .empty,
    action_name: []const u8 = "",
    /// 上一个操作的结果（git 的输出或错误）
    notice: std.ArrayList(u8) = .empty,
    notice_error: bool = false,
    pending: std.EnumSet(Job) = .empty,
    last_status: ?std.Io.Timestamp = null,
    branch_picker: bool = false,
    /// 差异预览（Git 工具窗口右边，点了文件时）：哪个文件、说明（哪个提交 / 工作区）、解析好的差异（在 diff_arena 里）
    diff_arena: std.heap.ArenaAllocator,
    diff_path: []const u8 = "",
    diff_from: []const u8 = "",
    diff: ?repo.DiffView = null,
    diff_open: bool = false,
    /// HEAD 的哈希（变了就扔掉取过的 HEAD 内容）
    head_buf: [64]u8 = undefined,
    head: []const u8 = "",
    /// 行号栏标记用的 HEAD 内容：路径（用 /）→ 取来的内容和算好的改动行
    bases: std.StringHashMapUnmanaged(*Base) = .empty,
    /// 在路上的 git show：请求号 → 路径（bases 的键）
    base_requests: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
    next_request: u32 = 0,
    /// 确认和填名字的对话框（分支小部件里每帧弹）；在等回答的操作（命令在 asked_arena 里）
    confirms: kit.Confirmer = .{},
    asked: ?Asked = null,
    asked_arena: std.heap.ArenaAllocator,
    /// 提交窗口的“修正”：改上一次提交（commit --amend）
    amend: bool = false,
    /// 提交详情里改动的文件按目录排成的树（在 detail_arena 里）和它的展开 / 选中状态
    detail_tree: []const FileNode = &.{},
    detail_tree_state: kit.TreeState = .{},
    /// “与本地比较”：哪个提交（在 compare_buf 里）、和工作区不同的文件排成的树（在 compare_arena 里）和它的状态；开着时详情面板显示它
    compare_buf: [64]u8 = undefined,
    compare: ?[]const u8 = null,
    compare_arena: std.heap.ArenaAllocator,
    compare_tree: []const FileNode = &.{},
    compare_count: usize = 0,
    compare_state: kit.TreeState = .{},
    /// 要放进剪贴板的文字（复制为补丁：后台取回来以后，下一次画日志时放）
    clip: std.ArrayList(u8) = .empty,

    /// 先问再做的操作：命令参数里的 "{}" 换成填的文字
    const Asked = struct { ticket: kit.confirmer.Ticket, label: []const u8, commands: []const []const []const u8 };

    const Base = struct {
        arena: std.heap.ArenaAllocator,
        /// HEAD 里的内容；missing 是 HEAD 里没有这个文件（新文件或被忽略的）
        text: []const u8 = "",
        loaded: bool = false,
        missing: bool = false,
        /// 上次算改动行时缓冲区的散列和结果（在 changes_arena 里）
        hash: ?u64 = null,
        changes_arena: std.heap.ArenaAllocator,
        changes: []const LineChange = &.{},
    };

    fn io() std.Io {
        return std.Io.Threaded.global_single_threaded.io();
    }

    fn ask(s: *State, job: Job, args: []const []const u8) void {
        if (job != .action and s.pending.contains(job)) return;
        s.pending.insert(job);
        s.runner.run(@as(u64, @intFromEnum(job)) << 56, args);
    }

    /// 全部刷新：状态、引用、日志
    pub fn refresh(s: *State) void {
        s.ask(.status, &repo.status_args);
        s.ask(.head, &.{ "rev-parse", "HEAD" });
        s.ask(.refs, &repo.refs_args);
        s.ask(.log, &.{ "log", "--all", "--date-order", "-n", log_limit, repo.log_format, repo.date_format });
        s.last_status = std.Io.Clock.awake.now(io());
    }

    /// 看一个文件在某个提交和工作区之间的差异（与本地比较）
    fn openCompareDiff(s: *State, hash: []const u8, path: []const u8) void {
        _ = s.diff_arena.reset(.retain_capacity);
        const a = s.diff_arena.allocator();
        s.diff_path = a.dupe(u8, path) catch return;
        s.diff_from = a.print("{s} → 工作区", .{hash[0..@min(hash.len, 8)]}) catch "";
        s.diff = null;
        s.diff_open = true;
        s.ask(.diff, &.{ "diff", hash, "--", s.diff_path });
    }

    /// 开始“与本地比较”：取这个提交和工作区不同的文件
    fn startCompare(s: *State, hash: []const u8) void {
        const n = @min(hash.len, s.compare_buf.len);
        @memcpy(s.compare_buf[0..n], hash[0..n]);
        s.compare = s.compare_buf[0..n];
        s.compare_tree = &.{};
        s.compare_count = 0;
        s.diff_open = false;
        s.reg.reveal = "git.log";
        s.ask(.compare, &.{ "diff", "--name-status", s.compare.? });
    }

    /// hash 在当前分支上（从 HEAD 顺着父提交走得到，按取回来的日志算）
    fn onCurrentBranch(s: *const State, a: std.mem.Allocator, hash: []const u8) bool {
        var index: std.StringHashMapUnmanaged(usize) = .empty;
        for (s.log, 0..) |c, i| index.put(a, c.hash, i) catch return false;
        var stack: std.ArrayList([]const u8) = .empty;
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        stack.append(a, s.head) catch return false;
        while (stack.pop()) |h| {
            if (std.mem.eql(u8, h, hash)) return true;
            if ((seen.getOrPut(a, h) catch return false).found_existing) continue;
            const i = index.get(h) orelse continue;
            for (s.log[i].parents) |p| stack.append(a, p) catch return false;
        }
        return false;
    }

    /// hash 离 HEAD 几个提交：顺着第一个父提交走，路上的提交都只有一个父提交（交互式变基改写历史要这样的直线，
    /// 合并提交会被拉平）；不在这条直线上是 null。顺便给出它的父提交（日志里取得到的话）
    fn linear(s: *const State, a: std.mem.Allocator, hash: []const u8) ?struct { distance: usize, parent: ?repo.Commit } {
        var index: std.StringHashMapUnmanaged(usize) = .empty;
        for (s.log, 0..) |c, i| index.put(a, c.hash, i) catch return null;
        var cur = s.head;
        for (0..s.log.len) |k| {
            const c = s.log[index.get(cur) orelse return null];
            if (std.mem.eql(u8, cur, hash)) return .{
                .distance = k,
                .parent = if (c.parents.len == 1) (if (index.get(c.parents[0])) |p| s.log[p] else null) else null,
            };
            if (c.parents.len != 1) return null;
            cur = c.parents[0];
        }
        return null;
    }

    /// 不开编辑器的交互式变基：从 HEAD~n 变基，待办列表第 line 行的 pick 换成 verb（sequence.editor 用 sed 改，Git for Windows
    /// 自带）；工作区的改动先收起、做完放回（--autostash）
    fn rebaseTodo(a: std.mem.Allocator, line: u8, verb: []const u8, n: usize) []const []const u8 {
        const editor = a.print("sequence.editor=sed -i {d}s/^pick/{s}/", .{ line, verb }) catch return &.{};
        const base = a.print("HEAD~{d}", .{n}) catch return &.{};
        return a.dupe([]const u8, &.{ "-c", editor, "-c", "core.editor=true", "rebase", "-i", "--autostash", base }) catch &.{};
    }
    const amend_message: []const []const u8 = &.{ "commit", "--amend", "--only", "-m", "{}" };
    const rebase_continue: []const []const u8 = &.{ "-c", "core.editor=true", "rebase", "--continue" };

    /// 看一个文件的差异：hash 是提交（和它的第一个父提交比），null 是工作区和 HEAD 比（没跟踪的新文件整篇算新增）
    fn openDiff(s: *State, hash: ?[]const u8, path: []const u8, untracked: bool) void {
        _ = s.diff_arena.reset(.retain_capacity);
        const a = s.diff_arena.allocator();
        s.diff_path = a.dupe(u8, path) catch return;
        s.diff_from = if (hash) |h| a.dupe(u8, h[0..@min(h.len, 8)]) catch "" else "工作区";
        s.diff = null;
        s.diff_open = true;
        s.reg.reveal = "git.log";
        if (hash) |h| {
            s.ask(.diff, &.{ "show", "--format=", h, "--", s.diff_path });
        } else if (untracked) {
            s.ask(.diff, &.{ "diff", "--no-index", "--", "/dev/null", s.diff_path });
        } else s.ask(.diff, &.{ "diff", "HEAD", "--", s.diff_path });
    }

    fn select(s: *State, hash: []const u8) void {
        s.diff_open = false;
        const n = @min(hash.len, s.selected_buf.len);
        @memcpy(s.selected_buf[0..n], hash[0..n]);
        s.selected = s.selected_buf[0..n];
        s.ask(.show, &.{ "show", repo.show_format, repo.date_format, "--name-status", s.selected });
    }

    /// 开始一个操作（一串 git 命令）；已经在做别的就不做
    fn startAction(s: *State, label: []const u8, commands: []const []const []const u8) void {
        if (s.action_queue.items.len > 0 or s.pending.contains(.action)) return;
        _ = s.action_arena.reset(.retain_capacity);
        const a = s.action_arena.allocator();
        for (commands) |argv| {
            const copy = a.alloc([]const u8, argv.len) catch return;
            for (argv, copy) |x, *o| o.* = a.dupe(u8, x) catch return;
            s.action_queue.append(s.gpa, copy) catch return;
        }
        s.action_name = a.dupe(u8, label) catch "";
        s.notice.clearRetainingCapacity();
        s.notice_error = false;
        s.nextAction();
    }

    /// 先问（确认，或者填一个名字），答了再做；命令参数里的 "{}" 换成填的文字。已经在问别的就不问
    fn askThen(s: *State, o: kit.confirmer.Options, label: []const u8, commands: []const []const []const u8) void {
        if (s.asked != null) return;
        _ = s.asked_arena.reset(.retain_capacity);
        const a = s.asked_arena.allocator();
        const cmds = a.alloc([]const []const u8, commands.len) catch return;
        for (commands, cmds) |argv, *out| {
            const copy = a.alloc([]const u8, argv.len) catch return;
            for (argv, copy) |x, *y| y.* = a.dupe(u8, x) catch return;
            out.* = copy;
        }
        s.asked = .{ .ticket = s.confirms.ask(s.gpa, o), .label = a.dupe(u8, label) catch "", .commands = cmds };
    }

    /// 问的有了回答：确认了就把填的文字代进命令、开始做
    fn answered(s: *State) void {
        const q = s.asked orelse return;
        const ans = s.confirms.take(s.gpa, q.ticket) orelse return;
        s.asked = null;
        const text = switch (ans) {
            .cancelled => return,
            .confirmed => |t| t,
        };
        const a = s.asked_arena.allocator();
        const cmds = a.alloc([]const []const u8, q.commands.len) catch return;
        for (q.commands, cmds) |argv, *out| {
            const copy = a.alloc([]const u8, argv.len) catch return;
            for (argv, copy) |x, *y| {
                if (!std.mem.eql(u8, x, "{}")) {
                    y.* = x;
                } else if (text.len == 0) return else y.* = text;
            }
            out.* = copy;
        }
        s.startAction(q.label, cmds);
    }

    fn nextAction(s: *State) void {
        if (s.action_queue.items.len == 0) return;
        const argv = s.action_queue.orderedRemove(0);
        s.ask(.action, argv);
    }

    /// 每帧：取回 git 的结果；状态 5 秒没刷新就刷新
    fn tick(s: *State, _: void) void {
        const results = s.runner.take();
        defer s.runner.free(results);
        for (results) |r| s.take(r);
        s.answered();
        if (s.last_status) |t| if (t.untilNow(io(), .awake).nanoseconds > 5 * std.time.ns_per_s and !s.pending.contains(.status)) {
            s.ask(.status, &repo.status_args);
            s.ask(.head, &.{ "rev-parse", "HEAD" });
            s.last_status = std.Io.Clock.awake.now(io());
        };
    }

    // ───────────── 行号栏的改动标记（ide.Registry.Vcs） ─────────────

    /// 文档现在的文字比 HEAD 改了哪些行：HEAD 的内容第一次问到时后台取（取回来之前是 null），文字变了才重算
    fn lineChanges(ctx: *anyopaque, path: []const u8, text: []const u8) ?[]const LineChange {
        const s: *State = @ptrCast(@alignCast(ctx));
        // 只管工作区里的相对路径
        if (path.len == 0 or path[0] == '/' or std.mem.findScalar(u8, path, ':') != null) return null;
        var buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        if (path.len > buf.len) return null;
        const key = buf[0..path.len];
        for (path, key) |c, *o| o.* = if (c == '\\') '/' else c;
        const b = s.bases.get(key) orelse {
            s.fetchBase(key);
            return null;
        };
        if (!b.loaded) return null;
        if (b.missing) {
            // HEAD 里没有：没跟踪的新文件整篇算新增，被忽略的不标
            const untracked = for (s.status.files) |f| {
                if (std.mem.eql(u8, f.path, key)) break f.index == '?' or f.index == 'A';
            } else false;
            if (!untracked) return null;
        }
        const h = std.hash.Wyhash.hash(0, text);
        if (b.hash != h) {
            _ = b.changes_arena.reset(.retain_capacity);
            const a = b.changes_arena.allocator();
            const changes = diff.lineChanges(a, b.text, text) catch return null;
            const out = a.alloc(LineChange, changes.len) catch return null;
            for (changes, out) |c, *o| o.* = .{ .line = c.line, .count = c.count, .kind = switch (c.kind) {
                .added => .added,
                .modified => .modified,
                .deleted => .deleted,
            } };
            b.changes = out;
            b.hash = h;
        }
        return b.changes;
    }

    fn fetchBase(s: *State, key: []const u8) void {
        const b = s.gpa.create(Base) catch return;
        b.* = .{ .arena = .init(s.gpa), .changes_arena = .init(s.gpa) };
        const owned = b.arena.allocator().dupe(u8, key) catch return s.destroyBase(b);
        s.bases.put(s.gpa, owned, b) catch return s.destroyBase(b);
        const id = s.next_request;
        s.next_request +%= 1;
        s.base_requests.put(s.gpa, id, owned) catch {};
        var spec_buf: [std.Io.Dir.max_path_bytes + 8]u8 = undefined;
        const spec = std.mem.print(&spec_buf, "HEAD:{s}", .{owned}) catch return;
        s.runner.run((@as(u64, @intFromEnum(Job.base)) << 56) | id, &.{ "show", spec });
    }

    fn destroyBase(s: *State, b: *Base) void {
        b.arena.deinit();
        b.changes_arena.deinit();
        s.gpa.destroy(b);
    }

    /// HEAD 变了（提交、签出、更新）：取过的内容都作废，下次问到重取
    fn dropBases(s: *State) void {
        var it = s.bases.valueIterator();
        while (it.next()) |b| s.destroyBase(b.*);
        s.bases.clearRetainingCapacity();
        s.base_requests.clearRetainingCapacity();
    }

    fn take(s: *State, r: repo.Result) void {
        const job: Job = @enumFromInt(@as(u8, @truncate(r.tag >> 56)));
        s.pending.remove(job);
        switch (job) {
            .head => if (r.ok) {
                const h = std.mem.trim(u8, r.out, " \r\n");
                if (!std.mem.eql(u8, h, s.head)) {
                    if (s.head.len > 0) s.dropBases();
                    const n = @min(h.len, s.head_buf.len);
                    @memcpy(s.head_buf[0..n], h[0..n]);
                    s.head = s.head_buf[0..n];
                }
            },
            .base => {
                const id: u32 = @truncate(r.tag);
                const kv = s.base_requests.fetchRemove(id) orelse return;
                const b = s.bases.get(kv.value) orelse return;
                b.loaded = true;
                b.missing = !r.ok;
                b.text = if (r.ok) b.arena.allocator().dupe(u8, r.out) catch "" else "";
                b.hash = null;
            },
            .status => {
                s.is_repo = r.ok;
                if (!r.ok) return;
                _ = s.status_arena.reset(.retain_capacity);
                const a = s.status_arena.allocator();
                s.status = repo.parseStatus(a, a.dupe(u8, r.out) catch return) catch .{};
            },
            .refs => if (r.ok) {
                _ = s.refs_arena.reset(.retain_capacity);
                const a = s.refs_arena.allocator();
                s.refs = repo.parseRefs(a, a.dupe(u8, r.out) catch return) catch &.{};
            },
            .log => if (r.ok) {
                _ = s.log_arena.reset(.retain_capacity);
                const a = s.log_arena.allocator();
                s.log = repo.parseLog(a, a.dupe(u8, r.out) catch return) catch &.{};
                s.rows = graph.layout(a, s.log) catch &.{};
                s.lanes = 1;
                for (s.rows) |row| s.lanes = @max(s.lanes, row.width);
                if (s.selected.len == 0 and s.log.len > 0) s.select(s.log[0].hash);
            },
            // git diff --no-index 有差别时退出码是 1：有输出就用
            .diff => if (r.ok or r.out.len > 0) {
                const a = s.diff_arena.allocator();
                s.diff = repo.parseUnified(a, a.dupe(u8, r.out) catch return) catch null;
            },
            .show => if (r.ok) {
                _ = s.detail_arena.reset(.retain_capacity);
                const a = s.detail_arena.allocator();
                s.detail = repo.parseShow(a, a.dupe(u8, r.out) catch return) catch null;
                // 改动的文件排成目录树，目录都展开（同 IDEA 的提交详情）
                s.detail_tree = if (s.detail) |d| fileTree(a, d.files) else &.{};
                s.detail_tree_state.expanded.clear(s.gpa);
                s.detail_tree_state.selected.clear(s.gpa);
                expandDirsIn(s.gpa, &s.detail_tree_state, s.detail_tree);
            },
            .patch => {
                s.notice.clearRetainingCapacity();
                s.notice_error = !r.ok;
                if (r.ok) {
                    s.clip.clearRetainingCapacity();
                    s.clip.appendSlice(s.gpa, r.out) catch {};
                    s.notice.appendSlice(s.gpa, "补丁已复制到剪贴板") catch {};
                } else s.notice.appendSlice(s.gpa, std.mem.trim(u8, r.err, " \r\n")) catch {};
            },
            .compare => if (r.ok and s.compare != null) {
                _ = s.compare_arena.reset(.retain_capacity);
                const a = s.compare_arena.allocator();
                const files = repo.parseNameStatus(a, a.dupe(u8, r.out) catch return) catch return;
                s.compare_count = files.len;
                s.compare_tree = fileTree(a, files);
                s.compare_state.expanded.clear(s.gpa);
                expandDirsIn(s.gpa, &s.compare_state, s.compare_tree);
            },
            // 勾上“修正”时取上一次提交的说明填进来（说明空着的时候）
            .last_message => if (r.ok and s.amend and std.mem.trim(u8, s.message.items, " \r\n\t").len == 0) {
                s.message.appendSlice(s.gpa, std.mem.trimEnd(u8, r.out, " \r\n")) catch {};
            },
            .action => {
                const text = std.mem.trim(u8, if (r.err.len > 0 and !r.ok) r.err else if (r.out.len > 0) r.out else r.err, " \r\n");
                if (s.notice.items.len > 0 and text.len > 0) s.notice.append(s.gpa, '\n') catch {};
                s.notice.appendSlice(s.gpa, text) catch {};
                if (!r.ok) {
                    s.notice_error = true;
                    s.action_queue.clearRetainingCapacity();
                }
                if (s.action_queue.items.len > 0) return s.nextAction();
                // 一串都做完了（或失败停下）：刷新
                if (r.ok and std.mem.eql(u8, s.action_name, "提交")) {
                    s.message.clearRetainingCapacity();
                    s.clearExcluded();
                    s.amend = false;
                }
                if (s.notice.items.len == 0) s.notice.appendSlice(s.gpa, if (r.ok) "完成" else "失败") catch {};
                s.refresh();
            },
        }
    }

    fn clearExcluded(s: *State) void {
        var it = s.excluded.keyIterator();
        while (it.next()) |k| s.gpa.free(k.*);
        s.excluded.clearRetainingCapacity();
    }

    // ───────────── 命令 ─────────────

    fn cmdCommit(s: *State, _: void) void {
        s.reg.reveal = "git.commit";
    }
    fn cmdShowLog(s: *State, _: void) void {
        s.reg.reveal = "git.log";
    }
    fn cmdPush(s: *State, _: void) void {
        s.startAction("推送", &.{&.{"push"}});
    }
    fn cmdUpdate(s: *State, _: void) void {
        // 自己定的：更新用 --ff-only（分叉了就报错让用户决定合并还是变基，不替用户做）
        s.startAction("更新项目", &.{&.{ "pull", "--ff-only" }});
    }
    fn cmdFetch(s: *State, _: void) void {
        s.startAction("获取", &.{&.{ "fetch", "--all", "--prune" }});
    }
    fn cmdBranches(s: *State, _: void) void {
        s.branch_picker = true;
    }
    fn cmdRefresh(s: *State, _: void) void {
        s.refresh();
    }

    /// 提交勾选的文件（先 add 让新文件和删除进索引，再只提交这些路径）；push 时接着推送。
    /// 修正（amend）时改上一次提交：没勾文件就只改说明（--only 不带路径）
    fn commit(s: *State, push: bool) void {
        var paths: std.ArrayList([]const u8) = .empty;
        defer paths.deinit(s.gpa);
        for (s.status.files) |f| if (!s.excluded.contains(f.path)) paths.append(s.gpa, f.path) catch return;
        if ((paths.items.len == 0 and !s.amend) or std.mem.trim(u8, s.message.items, " \r\n\t").len == 0) return;
        var add: std.ArrayList([]const u8) = .empty;
        defer add.deinit(s.gpa);
        var cm: std.ArrayList([]const u8) = .empty;
        defer cm.deinit(s.gpa);
        add.appendSlice(s.gpa, &.{ "add", "-A", "--" }) catch return;
        add.appendSlice(s.gpa, paths.items) catch return;
        cm.appendSlice(s.gpa, &.{ "commit", "-m", s.message.items }) catch return;
        if (s.amend) cm.appendSlice(s.gpa, &.{ "--amend", "--only" }) catch return;
        cm.append(s.gpa, "--") catch return;
        cm.appendSlice(s.gpa, paths.items) catch return;
        var steps: std.ArrayList([]const []const u8) = .empty;
        defer steps.deinit(s.gpa);
        if (paths.items.len > 0) steps.append(s.gpa, add.items) catch return;
        steps.append(s.gpa, cm.items) catch return;
        // 修正已经推送的提交要强推（带租约：远程被别人更新过就拒绝）
        if (push) steps.append(s.gpa, if (s.amend) &.{ "push", "--force-with-lease" } else &.{"push"}) catch return;
        s.startAction("提交", steps.items);
    }

    /// 上游“origin/main”拆成远程和分支
    fn splitRemote(full: []const u8) struct { remote: []const u8, branch: []const u8 } {
        const slash = std.mem.findScalar(u8, full, '/') orelse return .{ .remote = "origin", .branch = full };
        return .{ .remote = full[0..slash], .branch = full[slash + 1 ..] };
    }

    /// 日志里一个提交的右键菜单（同 IDEA 的 Git 日志）
    fn commitMenu(s: *State, g: *kit.Gui, region: u64, c: repo.Commit) void {
        const m = g.contextMenu(region, .{}) orelse return;
        defer m.end();
        if (!std.mem.eql(u8, s.selected, c.hash)) s.select(c.hash);
        const L = kit.lucide;
        const is_head = std.mem.eql(u8, c.hash, s.head);
        // 没推送的 HEAD 才能撤销（推送了的改历史要强推，同 IDEA 不给）
        const unpushed = s.status.upstream == null or s.status.ahead > 0;
        if (m.item("复制修订号", .{ .icon = &L.copy })) g.core.copyText(c.hash);
        if (m.item("复制为补丁", .{ .icon = &L.file_diff, .description = "git format-patch 的内容放进剪贴板" })) s.ask(.patch, &.{ "format-patch", "-1", "--stdout", c.hash });
        if (m.item("与本地比较", .{ .icon = &L.git_compare, .description = "这个提交和工作区不同的文件" })) s.startCompare(c.hash);
        m.separator();
        if (m.item("优选", .{ .icon = &L.cherry, .description = "把这个提交的改动应用到当前分支" })) s.startAction("优选", &.{&.{ "cherry-pick", c.hash }});
        if (m.item("签出修订", .{ .icon = &L.git_commit_horizontal })) s.startAction("签出修订", &.{&.{ "switch", "--detach", c.hash }});
        m.separator();
        if (m.sub("将当前分支重置到此处", .{ .icon = &L.undo_2 })) |sub| {
            defer sub.end();
            if (sub.item("软", .{ .description = "改动留在暂存区" })) s.startAction("重置", &.{&.{ "reset", "--soft", c.hash }});
            if (sub.item("混合", .{ .description = "改动留在工作区、不暂存" })) s.startAction("重置", &.{&.{ "reset", "--mixed", c.hash }});
            if (sub.item("保留", .{ .description = "保留本地改动，和目标冲突就不做" })) s.startAction("重置", &.{&.{ "reset", "--keep", c.hash }});
            if (sub.item("硬", .{ .tone = .danger, .description = "丢弃工作区和暂存区的改动" }))
                s.askThen(.{ .title = "硬重置当前分支？", .description = g.core.fmt("重置到 {s}（{s}），工作区和暂存区没提交的改动都会丢掉。", .{ c.hash[0..@min(c.hash.len, 8)], c.subject }), .tone = .danger, .confirm_text = "重置" }, "重置", &.{&.{ "reset", "--hard", c.hash }});
        }
        if (m.item("还原提交", .{ .icon = &L.rotate_ccw, .description = "新建一个反向的提交" })) s.startAction("还原提交", &.{&.{ "revert", "--no-edit", c.hash }});
        if (m.item("撤销提交", .{ .icon = &L.undo, .disabled = !is_head or c.parents.len != 1 or !unpushed, .description = "只能撤销没推送的最新提交；改动和说明回到提交窗口" })) {
            s.message.clearRetainingCapacity();
            s.message.appendSlice(s.gpa, s.messageOf(c)) catch {};
            s.startAction("撤销提交", &.{&.{ "reset", "--soft", "HEAD~1" }});
            s.reg.reveal = "git.commit";
        }
        // 删除：只有当前分支上的、不是合并的提交（rebase --onto 父提交 它，把它后面的提交接到它的父提交上）
        const droppable = c.parents.len == 1 and s.onCurrentBranch(g.core.arena(), c.hash);
        if (m.item("删除提交…", .{ .icon = &L.trash, .tone = .danger, .disabled = !droppable, .description = "只能删当前分支上不是合并的提交" }))
            s.askThen(.{ .title = "删除这个提交？", .description = g.core.fmt("从当前分支的历史里去掉 {s}（{s}），它后面的提交会重新应用。工作区要干净；已经推送的删了以后要强推。", .{ c.hash[0..@min(c.hash.len, 8)], c.subject }), .tone = .danger, .confirm_text = "删除" }, "删除提交", &.{&.{ "rebase", "--onto", g.core.fmt("{s}^", .{c.hash}), c.hash }});
        // 改写旧提交（同 IDEA 的“编辑提交消息”“压缩”）：当前分支上直线历史里的提交。HEAD 直接 --amend，更早的用不开编辑器的
        // 交互式变基：在那个提交停下（edit）、--amend 改消息、继续
        const ar = g.core.arena();
        const line = s.linear(ar, c.hash);
        const pushed = s.status.upstream != null and (line == null or line.?.distance >= s.status.ahead);
        const force_note: ?[]const u8 = if (pushed) "这个提交已经推送，改了以后要强推。" else null;
        const rewritable = line != null and c.parents.len == 1;
        if (m.item("编辑提交消息…", .{ .icon = &L.pencil, .disabled = !(is_head or rewritable), .description = "当前分支上、后面没有合并提交的" })) {
            const o: kit.confirmer.Options = .{ .title = "编辑提交消息", .description = force_note, .confirm_text = "确定", .reason = .{ .label = "提交消息", .required = true, .initial = s.messageOf(c) } };
            if (is_head) s.askThen(o, "编辑提交消息", &.{amend_message}) else s.askThen(o, "编辑提交消息", &.{ rebaseTodo(ar, 1, "edit", line.?.distance + 1), amend_message, rebase_continue });
        }
        // 和父提交合成一个：先把它 fixup 进父提交（合起来的在 HEAD~距离 处），再按上面的办法改成填的消息
        const parent = if (rewritable) line.?.parent else null;
        const squashable = parent != null and parent.?.parents.len == 1;
        if (m.item("与父提交合并…", .{ .icon = &L.combine, .disabled = !squashable, .description = "压缩成一个提交，消息可以改" })) {
            const k = line.?.distance;
            s.askThen(.{
                .title = "与父提交合并",
                .description = g.core.fmt("把 {s} 压缩进它的父提交 {s}，合起来的提交用下面的消息。工作区的改动先收起、做完放回。{s}", .{ c.hash[0..@min(c.hash.len, 8)], parent.?.hash[0..@min(parent.?.hash.len, 8)], force_note orelse "" }),
                .confirm_text = "合并",
                .reason = .{ .label = "提交消息", .required = true, .initial = g.core.fmt("{s}\n\n{s}", .{ parent.?.subject, s.messageOf(c) }) },
            }, "合并提交", &.{ rebaseTodo(ar, 2, "fixup", k + 2), rebaseTodo(ar, 1, "edit", k + 1), amend_message, rebase_continue });
        }
        m.separator();
        if (s.status.upstream) |up| {
            const r = splitRemote(up);
            if (m.item("推送此前所有提交", .{ .icon = &L.arrow_up_to_line, .description = g.core.fmt("推到 {s}", .{up}) })) s.startAction("推送", &.{&.{ "push", r.remote, g.core.fmt("{s}:refs/heads/{s}", .{ c.hash, r.branch }) }});
        }
        if (m.item("新建分支…", .{ .icon = &L.git_branch_plus })) s.askThen(.{ .title = "新建分支", .description = g.core.fmt("从 {s} 新建并签出", .{c.hash[0..@min(c.hash.len, 8)]}), .confirm_text = "创建", .reason = .{ .label = "分支名", .required = true, .single_line = true } }, "新建分支", &.{&.{ "switch", "-c", "{}", c.hash }});
        if (m.item("新建标记…", .{ .icon = &L.tag })) s.askThen(.{ .title = "新建标记", .confirm_text = "创建", .reason = .{ .label = "标记名", .required = true, .single_line = true } }, "新建标记", &.{&.{ "tag", "{}", c.hash }});
        m.separator();
        if (m.item("转到父提交", .{ .disabled = c.parents.len == 0 })) s.select(c.parents[0]);
        const child = childOf(s.log, c.hash);
        if (m.item("转到子提交", .{ .disabled = child == null })) s.select(child.?);
    }

    /// 一个提交的完整说明（详情取回来了用它，否则是标题）
    fn messageOf(s: *const State, c: repo.Commit) []const u8 {
        if (s.detail) |d| if (std.mem.eql(u8, d.hash, c.hash)) return d.message;
        return c.subject;
    }

    /// 日志里父提交是 hash 的提交（按日期排的日志里离它最近的那个）
    fn childOf(log: []const repo.Commit, hash: []const u8) ?[]const u8 {
        var found: ?[]const u8 = null;
        for (log) |o| for (o.parents) |p| if (std.mem.eql(u8, p, hash)) {
            found = o.hash;
        };
        return found;
    }

    /// 分支、标记的右键菜单（同 IDEA 的分支弹窗）
    fn refMenu(s: *State, g: *kit.Gui, region: u64, r: repo.Ref) void {
        const m = g.contextMenu(region, .{}) orelse return;
        defer m.end();
        const L = kit.lucide;
        const current = s.status.branch;
        switch (r.kind) {
            .local, .remote => {
                if (m.item("签出", .{ .icon = &L.git_branch, .disabled = r.head })) s.checkout(r);
                if (m.item(g.core.fmt("从 '{s}' 新建分支…", .{r.name}), .{ .icon = &L.git_branch_plus }))
                    s.askThen(.{ .title = "新建分支", .description = g.core.fmt("从 {s} 新建并签出", .{r.name}), .confirm_text = "创建", .reason = .{ .label = "分支名", .required = true, .single_line = true } }, "新建分支", &.{&.{ "switch", "-c", "{}", r.name }});
                m.separator();
                if (m.item(g.core.fmt("将 '{s}' 合并到 '{s}'", .{ r.name, current }), .{ .icon = &L.git_merge, .disabled = r.head })) s.startAction("合并", &.{&.{ "merge", r.name }});
                if (m.item(g.core.fmt("将 '{s}' 变基到 '{s}'", .{ current, r.name }), .{ .icon = &L.git_pull_request, .disabled = r.head })) s.startAction("变基", &.{&.{ "rebase", r.name }});
                m.separator();
                if (r.kind == .local) {
                    if (m.item("推送", .{ .icon = &L.arrow_up })) s.startAction("推送", &.{if (r.upstream.len > 0) &.{ "push", splitRemote(r.upstream).remote, r.name } else &.{ "push", "-u", "origin", r.name }});
                    if (m.item("重命名…", .{ .icon = &L.pencil }))
                        s.askThen(.{ .title = "重命名分支", .confirm_text = "重命名", .reason = .{ .label = "新名字", .required = true, .single_line = true, .initial = r.name } }, "重命名分支", &.{&.{ "branch", "-m", r.name, "{}" }});
                    if (m.item("删除", .{ .icon = &L.trash, .tone = .danger, .disabled = r.head }))
                        s.askThen(.{ .title = g.core.fmt("删除分支 '{s}'？", .{r.name}), .description = "没合并进当前分支的会拒绝（git branch -d）。", .tone = .danger, .confirm_text = "删除" }, "删除分支", &.{&.{ "branch", "-d", r.name }});
                } else {
                    const rr = splitRemote(r.name);
                    if (m.item("删除", .{ .icon = &L.trash, .tone = .danger }))
                        s.askThen(.{ .title = g.core.fmt("删除远程分支 '{s}'？", .{r.name}), .description = "会从远程仓库删掉这个分支（git push --delete）。", .tone = .danger, .confirm_text = "删除" }, "删除远程分支", &.{&.{ "push", rr.remote, "--delete", rr.branch }});
                }
            },
            .tag => {
                if (m.item("签出", .{ .icon = &L.tag })) s.startAction("签出", &.{&.{ "switch", "--detach", r.name }});
                if (m.item("推送标记", .{ .icon = &L.arrow_up })) s.startAction("推送标记", &.{&.{ "push", "origin", g.core.fmt("refs/tags/{s}", .{r.name}) }});
                if (m.item("删除", .{ .icon = &L.trash, .tone = .danger }))
                    s.askThen(.{ .title = g.core.fmt("删除标记 '{s}'？", .{r.name}), .description = "只删本地的（git tag -d）。", .tone = .danger, .confirm_text = "删除" }, "删除标记", &.{&.{ "tag", "-d", r.name }});
            },
        }
    }

    /// 提交窗口里一个改动的文件的右键菜单：显示差异、打开、回滚（先问）
    fn fileMenu(s: *State, g: *kit.Gui, region: u64, f: repo.FileStatus) void {
        const m = g.contextMenu(region, .{}) orelse return;
        defer m.end();
        const L = kit.lucide;
        const untracked = f.index == '?';
        if (m.item("显示差异", .{ .icon = &L.file_diff })) s.openDiff(null, f.path, untracked);
        if (m.item("打开", .{ .icon = &L.file_input, .disabled = f.work == 'D' or f.index == 'D' })) s.reg.requestOpen(f.path);
        m.separator();
        if (m.item("回滚…", .{ .icon = &L.undo_2, .tone = .danger })) {
            if (untracked) {
                s.askThen(.{ .title = "删除没跟踪的文件？", .description = g.core.fmt("{s} 还没加入版本库，回滚就是删掉它。", .{f.path}), .tone = .danger, .confirm_text = "删除" }, "回滚", &.{&.{ "clean", "-f", "--", f.path }});
            } else {
                s.askThen(.{ .title = "回滚改动？", .description = g.core.fmt("{s} 回到 HEAD 的样子（工作区和暂存区），没提交的改动会丢掉。", .{f.path}), .tone = .danger, .confirm_text = "回滚" }, "回滚", &.{&.{ "restore", "--source=HEAD", "--staged", "--worktree", "--", f.path }});
            }
        }
    }

    // ───────────── 界面 ─────────────

    fn notRepo(g: *kit.Gui) void {
        g.empty(.{ .title = "不是 Git 仓库", .description = "工作目录下没有 .git（或者找不到 git）" }).end();
    }

    /// 底部“Git”工具窗口：分支 | 日志 | 详情
    fn drawLog(s: *State, g: *kit.Gui) void {
        if (!s.is_repo) return notRepo(g);
        const row = g.flex(.{ .layout = .{ .direction = .row, .grow = .on, .min_height = .none, .align_items = .stretch } });
        defer row.end();
        s.drawRefs(g);
        {
            const mid = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none, .min_height = .none }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .left } } });
            defer mid.end();
            {
                const bar = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .padding = .{ .x = .sm, .y = .xxs }, .shrink = .off } });
                defer bar.end();
                _ = g.textField("过滤提交", &s.filter, .{ .placeholder = "文本或哈希", .size = .sm, .clearable = true, .layout = .{ .grow = .on } });
                // 上一个操作的结果（右键菜单做的优选、变基……失败了在这里看得到）
                const busy = s.action_queue.items.len > 0 or s.pending.contains(.action);
                if (busy) {
                    _ = g.text(g.core.fmt("{s}……", .{s.action_name}), .{ .size = .xs, .tone = .muted, .layout = .{ .shrink = .off } });
                } else if (s.notice.items.len > 0) {
                    const first = s.notice.items[0 .. std.mem.findScalar(u8, s.notice.items, '\n') orelse s.notice.items.len];
                    const t = g.text(first, .{ .size = .xs, .tone = if (s.notice_error) .danger else .muted, .truncate = true, .layout = .{ .min_width = .none }, .raw = .{ .max_width_px = 320 } });
                    if (std.mem.findScalar(u8, s.notice.items, '\n') != null) g.tooltip(t, s.notice.items, .{});
                }
                if (s.clip.items.len > 0) {
                    g.core.copyText(s.clip.items);
                    s.clip.clearRetainingCapacity();
                }
                const r = g.iconButton("刷新", &kit.lucide.refresh_cw, .{ .variant = .ghost, .size = .sm, .tone = .neutral });
                g.tooltip(r, "刷新", .{});
                if (r.clicked) s.refresh();
            }
            s.drawCommits(g);
        }
        s.drawDetail(g);
    }

    fn drawRefs(s: *State, g: *kit.Gui) void {
        const side = g.scrollArea(.{ .layout = .{ .shrink = .off, .min_height = .none }, .raw = .{ .width_px = 180 } });
        defer side.end();
        const col = g.flex(.{ .layout = .{ .direction = .column, .padding = .{ .x = .xs, .y = .xs } } });
        defer col.end();
        const Section = struct { []const u8, repo.RefKind, *const ui.Vector };
        for ([_]Section{ .{ "本地", .local, &kit.lucide.git_branch }, .{ "远程", .remote, &kit.lucide.cloud }, .{ "标签", .tag, &kit.lucide.tag } }, 0..) |sec, k| {
            _ = g.core.key(0x5EC0 + k);
            _ = g.text(sec[0], .{ .size = .xs, .tone = .muted, .weight = .medium, .layout = .{ .padding = .{ .x = .sm, .top = .sm } } });
            for (s.refs, 0..) |r, i| if (r.kind == sec[1]) {
                _ = g.core.key(0x8EF0_0000 + i);
                const b = g.button(r.name, .{ .variant = if (r.head) .soft else .ghost, .size = .sm, .tone = if (r.head) .accent else .neutral, .icon = if (r.head) &kit.lucide.check else sec[2], .layout = .{ .justify = .start, .width = .fill } });
                if (b.clicked) s.select(r.hash);
                g.tooltip(b, if (r.kind == .tag) r.name else g.core.fmt("{s}{s}{s}（双击签出，右键更多操作）", .{ r.name, if (r.upstream.len > 0) " → " else "", r.upstream }), .{});
                if (b.clicked and g.input().click_count == 2 and r.kind != .tag and !r.head) s.checkout(r);
                s.refMenu(g, b.id, r);
            };
        }
    }

    fn checkout(s: *State, r: repo.Ref) void {
        if (r.kind == .remote) {
            s.startAction("签出", &.{&.{ "switch", "--track", r.name }});
        } else s.startAction("签出", &.{&.{ "switch", r.name }});
    }

    /// 忽略 ASCII 大小写的包含（中文原样比）
    fn contains(hay: []const u8, needle: []const u8) bool {
        return std.ascii.findIgnoreCase(hay, needle) != null;
    }

    /// 过滤后的提交（下标）
    fn visible(s: *State, a: std.mem.Allocator) []const usize {
        const q = std.mem.trim(u8, s.filter.items, " ");
        const out = a.alloc(usize, s.log.len) catch return &.{};
        var n: usize = 0;
        for (s.log, 0..) |c, i| {
            if (q.len > 0 and !(contains(c.subject, q) or std.mem.startsWith(u8, c.hash, q) or contains(c.author, q))) continue;
            out[n] = i;
            n += 1;
        }
        return out[0..n];
    }

    fn drawCommits(s: *State, g: *kit.Gui) void {
        const a = g.core.arena();
        const shown = s.visible(a);
        // 过滤时不画提交图（连线是按完整日志算的）
        const draw_graph = shown.len == s.log.len;
        const graph_w = if (draw_graph) @as(f32, @floatFromInt(s.lanes)) * lane_px + 6 else 0;
        var list = g.virtualList("提交", shown.len, .{ .row_height = row_px, .viewport = 300, .layout = .{ .grow = .on, .min_height = .none } });
        defer list.end();
        while (list.next()) |item| {
            defer item.end();
            const i = shown[item.index];
            const c = s.log[i];
            const selected = std.mem.eql(u8, c.hash, s.selected);
            const b = g.buttonScope(c.subject, .{ .variant = if (selected) .soft else .ghost, .tone = if (selected) .accent else .neutral, .size = .sm, .layout = .{ .width = .fill, .justify = .start, .padding = .{ .x = .xs }, .gap = .sm }, .raw = .{ .height_px = row_px }, .parts = &.{ .content = .{ .layout = .{ .grow = .on, .min_width = .none, .gap = .sm, .align_items = .center } } } });
            if (b.clicked) s.select(c.hash);
            if (draw_graph) graphCell(g, s.rows[i], graph_w);
            // 引用标记在标题前（窄的时候标题截断、标记还看得见）
            refBadges(g, c.refs);
            _ = g.text(c.subject, .{ .size = .sm, .truncate = true, .layout = .{ .grow = .on, .min_width = .none } });
            _ = g.text(c.author, .{ .size = .sm, .tone = .muted, .truncate = true, .layout = .{ .shrink = .off }, .raw = .{ .width_px = 84 } });
            _ = g.text(c.date, .{ .size = .sm, .tone = .muted, .numeric = true, .layout = .{ .shrink = .off }, .raw = .{ .width_px = 116 } });
            b.end();
            s.commitMenu(g, b.id, c);
        }
    }

    /// 一行的提交图：直通的道是竖线，合进来、分出去的是斜线，提交是圆点；颜色按道循环取图表色
    fn graphCell(g: *kit.Gui, row: graph.Row, width: f32) void {
        const a = g.core.arena();
        const mid = row_px / 2;
        var shapes: std.ArrayList(*const ui.Shape) = .empty;
        for ([_][]const graph.Segment{ row.top, row.bottom }, 0..) |segs, half| for (segs) |seg| {
            const y0: f32 = if (half == 0) 0 else mid;
            const y1: f32 = if (half == 0) mid else row_px;
            const cmds = a.alloc(ui.PathCmd, 2) catch return;
            cmds[0] = .{ .move = .{ laneX(seg.from), y0 } };
            cmds[1] = .{ .line = .{ laneX(seg.to), y1 } };
            const shape = a.create(ui.Shape) catch return;
            // 合进来的线用来源那道的颜色，分出去的用去向那道的
            shape.* = .{ .cmds = cmds, .stroke = .{ .width = 1.5, .paint = .{ .color = laneColor(if (half == 0) seg.from else seg.to) } } };
            shapes.append(a, shape) catch return;
        };
        const dot = a.create(ui.Shape) catch return;
        dot.* = .{ .cmds = circle(a, laneX(row.lane), mid, 3.5), .fill = .{ .color = laneColor(row.lane) } };
        shapes.append(a, dot) catch return;
        g.shape(shapes.items, .{ .raw = .{ .width_px = width, .height_px = row_px } });
    }

    fn laneX(lane: u16) f32 {
        return @as(f32, @floatFromInt(lane)) * lane_px + lane_px / 2 + 3;
    }

    fn laneColor(lane: u16) ui.Color {
        const colors = [_]ui.Color{ .chart1, .chart3, .chart2, .chart4, .chart5, .chart6, .chart7, .chart8 };
        return colors[lane % colors.len];
    }

    /// 圆（四段三次曲线）
    fn circle(a: std.mem.Allocator, cx: f32, cy: f32, r: f32) []const ui.PathCmd {
        const k = r * 0.5523;
        const cmds = a.alloc(ui.PathCmd, 6) catch return &.{};
        cmds[0] = .{ .move = .{ cx + r, cy } };
        cmds[1] = .{ .cubic = .{ .{ cx + r, cy + k }, .{ cx + k, cy + r }, .{ cx, cy + r } } };
        cmds[2] = .{ .cubic = .{ .{ cx - k, cy + r }, .{ cx - r, cy + k }, .{ cx - r, cy } } };
        cmds[3] = .{ .cubic = .{ .{ cx - r, cy - k }, .{ cx - k, cy - r }, .{ cx, cy - r } } };
        cmds[4] = .{ .cubic = .{ .{ cx + k, cy - r }, .{ cx + r, cy - k }, .{ cx + r, cy } } };
        cmds[5] = .close;
        return cmds;
    }

    /// 引用名（"HEAD -> main, origin/main, tag: v1"）画成标记：当前分支品牌色、远程绿、标签黄
    fn refBadges(g: *kit.Gui, refs: []const u8) void {
        if (refs.len == 0) return;
        var it = std.mem.splitSequence(u8, refs, ", ");
        var k: u64 = 0;
        while (it.next()) |raw| : (k += 1) {
            _ = g.core.key(0xBAD6E + k);
            if (std.mem.startsWith(u8, raw, "HEAD -> ")) {
                _ = g.badge(raw[8..], .{ .size = .xs, .tone = .accent, .icon = &kit.lucide.git_branch });
            } else if (std.mem.startsWith(u8, raw, "tag: ")) {
                _ = g.badge(raw[5..], .{ .size = .xs, .tone = .warning, .icon = &kit.lucide.tag });
            } else if (std.mem.eql(u8, raw, "HEAD")) {
                _ = g.badge("HEAD", .{ .size = .xs, .tone = .danger });
            } else if (std.mem.findScalar(u8, raw, '/') != null) {
                _ = g.badge(raw, .{ .size = .xs, .tone = .success });
            } else _ = g.badge(raw, .{ .size = .xs, .tone = .neutral, .icon = &kit.lucide.git_branch });
        }
    }

    /// 右边的提交详情（同 IDEA）：上面是改动的文件树（占满剩下的高、自己滚），下面是说明、作者和日期、哈希
    ///（最高 120，长了自己滚，可以选中复制）；点文件看差异
    fn drawDetail(s: *State, g: *kit.Gui) void {
        const side = g.flex(.{ .layout = .{ .direction = .column, .shrink = .off, .min_height = .none }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .left } }, .raw = .{ .width_px = 320 } });
        defer side.end();
        if (s.diff_open) {
            const area = g.scrollArea(.{ .layout = .{ .grow = .on, .min_height = .none } });
            defer area.end();
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm, .padding = .{ .x = .md, .y = .sm } } });
            defer col.end();
            return s.drawDiff(g);
        }
        if (s.compare) |hash| return s.drawCompare(g, hash);
        const d = s.detail orelse {
            _ = g.text("选择要查看改动的提交", .{ .tone = .muted, .size = .sm, .layout = .{ .padding = .{ .x = .md, .y = .sm } } });
            return;
        };
        _ = g.text(g.core.fmt("{d} 个文件", .{d.files.len}), .{ .size = .xs, .tone = .muted, .weight = .medium, .layout = .{ .padding = .{ .x = .md, .top = .sm } } });
        // 改动的文件按目录排成树：目录后面写几个文件，文件名按改动上色
        var t = g.tree(FileNode, Files, "改动的文件", s.detail_tree, &s.detail_tree_state, .{ .selection = .single, .guides = true, .indent = 1, .layout = .{ .grow = .on, .min_height = .none } });
        while (t.next()) |row| {
            defer row.end();
            const n = row.node;
            _ = g.text(n.label, .{ .size = .sm, .truncate = true, .tone = if (n.dir) .inherit else textTone(n.change.status) });
            if (n.dir) _ = g.text(g.core.fmt("{d} 个文件", .{n.files}), .{ .size = .xs, .tone = .muted, .layout = .{ .shrink = .off, .padding = .{ .left = .sm } } });
        }
        t.end();
        if (t.picked) |n| if (!n.dir) s.openDiff(d.hash, n.change.path, false);
        const area = g.scrollArea(.{ .layout = .{ .shrink = .off, .min_height = .none }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .top } }, .raw = .{ .max_height_px = 120 } });
        defer area.end();
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .xs, .padding = .{ .x = .md, .y = .sm } } });
        defer col.end();
        _ = g.text(d.message, .{ .size = .sm, .text = .{ .selectable = .on } });
        _ = g.text(g.core.fmt("{s}  {s}", .{ d.author, d.date }), .{ .size = .xs, .tone = .muted });
        _ = g.text(d.hash, .{ .size = .xs, .tone = .muted, .mono = true, .text = .{ .selectable = .on } });
    }

    /// 与本地比较：上面一行是哪个提交和关闭，下面是和工作区不同的文件树（点文件看这个提交到工作区的差异）
    fn drawCompare(s: *State, g: *kit.Gui, hash: []const u8) void {
        {
            const head = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .padding = .{ .left = .md, .right = .xs, .top = .xs } } });
            defer head.end();
            const label = if (s.pending.contains(.compare)) g.core.fmt("{s} 与本地比较：正在取…", .{hash[0..@min(hash.len, 8)]}) else g.core.fmt("{s} 与本地比较：{d} 个文件不同", .{ hash[0..@min(hash.len, 8)], s.compare_count });
            _ = g.text(label, .{ .size = .xs, .tone = .muted, .weight = .medium, .truncate = true, .layout = .{ .grow = .on, .min_width = .none } });
            const close = g.iconButton("关闭比较", &kit.lucide.x, .{ .variant = .ghost, .size = .sm, .tone = .neutral });
            g.tooltip(close, "回到提交详情", .{});
            if (close.clicked) s.compare = null;
        }
        var t = g.tree(FileNode, Files, "和工作区不同的文件", s.compare_tree, &s.compare_state, .{ .selection = .single, .guides = true, .indent = 1, .layout = .{ .grow = .on, .min_height = .none } });
        while (t.next()) |row| {
            defer row.end();
            const n = row.node;
            _ = g.text(n.label, .{ .size = .sm, .truncate = true, .tone = if (n.dir) .inherit else textTone(n.change.status) });
            if (n.dir) _ = g.text(g.core.fmt("{d} 个文件", .{n.files}), .{ .size = .xs, .tone = .muted, .layout = .{ .shrink = .off, .padding = .{ .left = .sm } } });
        }
        t.end();
        if (t.picked) |n| if (!n.dir) s.openCompareDiff(hash, n.change.path);
    }

    /// 差异预览：返回、文件名、打开文件；下面是去掉前缀的差异（新增的行绿底、删除的红底，按扩展名高亮）
    fn drawDiff(s: *State, g: *kit.Gui) void {
        {
            const head = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs } });
            defer head.end();
            const back = g.iconButton("返回", &kit.lucide.arrow_left, .{ .variant = .ghost, .size = .sm, .tone = .neutral });
            g.tooltip(back, "返回提交详情", .{});
            if (back.clicked) s.diff_open = false;
            _ = g.text(g.core.fmt("{s}（{s}）", .{ std.Io.Dir.path.basename(s.diff_path), s.diff_from }), .{ .size = .sm, .weight = .medium, .truncate = true, .layout = .{ .grow = .on, .min_width = .none } });
            const open = g.iconButton("打开文件", &kit.lucide.file_input, .{ .variant = .ghost, .size = .sm, .tone = .neutral });
            g.tooltip(open, "打开文件", .{});
            if (open.clicked) s.reg.requestOpen(s.diff_path);
        }
        const v = s.diff orelse {
            _ = g.text(if (s.pending.contains(.diff)) "正在取差异…" else "没有差异（二进制文件或只改了权限）", .{ .tone = .muted, .size = .sm });
            return;
        };
        g.codeBlock(v.text, .{ .lang = langOf(s.diff_path), .copyable = false, .line_numbers = false, .added_lines = v.added, .removed_lines = v.removed });
    }

    fn langOf(path: []const u8) kit.code_editor.Lang {
        const ext = std.Io.Dir.path.extension(path);
        const eql = std.ascii.eqlIgnoreCase;
        if (eql(ext, ".zig") or eql(ext, ".zon")) return .zig;
        if (eql(ext, ".ts") or eql(ext, ".tsx") or eql(ext, ".js")) return .typescript;
        if (eql(ext, ".json") or eql(ext, ".jsonc")) return .json;
        if (eql(ext, ".md")) return .markdown;
        return .plain;
    }

    /// 改动的文件名的颜色（同 IDEA：新增绿、删除红、修改蓝）
    fn textTone(status: u8) kit.text.Tone {
        return switch (status) {
            'A', '?' => .success,
            'D' => .danger,
            'M', 'R' => .accent,
            else => .inherit,
        };
    }

    fn changeTone(status: u8) kit.button.Tone {
        return switch (status) {
            'A', '?' => .success,
            'D' => .danger,
            'M', 'R' => .accent,
            else => .neutral,
        };
    }

    /// 左边“提交”工具窗口：改动的文件（勾选）、说明、提交按钮
    fn drawCommit(s: *State, g: *kit.Gui) void {
        if (!s.is_repo) return notRepo(g);
        const col = g.flex(.{ .layout = .{ .direction = .column, .grow = .on, .min_height = .none, .gap = .sm, .padding = .{ .x = .sm, .bottom = .sm } } });
        defer col.end();
        {
            const head = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center, .shrink = .off } });
            defer head.end();
            // 全选：部分勾选时是横线
            const n = s.status.files.len;
            const excluded = s.excluded.count();
            var all = n > 0 and excluded == 0;
            if (g.checkbox(g.core.fmt("变更 {d} 个文件", .{n}), &all, .{ .size = .sm, .indeterminate = excluded > 0 and excluded < n, .disabled = n == 0 }).changed) {
                if (all) s.clearExcluded() else for (s.status.files) |f| if (!s.excluded.contains(f.path)) {
                    const key = s.gpa.dupe(u8, f.path) catch break;
                    s.excluded.put(s.gpa, key, {}) catch s.gpa.free(key);
                };
            }
            _ = g.flex(.{ .layout = .{ .grow = .on } }).end();
            const r = g.iconButton("刷新", &kit.lucide.refresh_cw, .{ .variant = .ghost, .size = .sm, .tone = .neutral });
            if (r.clicked) s.refresh();
        }
        {
            const list = g.scrollArea(.{ .layout = .{ .grow = .on, .min_height = .none } });
            defer list.end();
            const items = g.flex(.{ .layout = .{ .direction = .column } });
            defer items.end();
            if (s.status.files.len == 0) _ = g.text("没有改动", .{ .tone = .muted, .size = .sm });
            for (s.status.files, 0..) |f, i| {
                _ = g.core.key(0xC0FF_0000 + i);
                const line = g.flex(.{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs } });
                defer line.end();
                var on = !s.excluded.contains(f.path);
                const was = on;
                _ = g.checkbox("", &on, .{ .size = .sm, .a11y = .{ .label = f.path } });
                if (on != was) {
                    if (on) {
                        if (s.excluded.fetchRemove(f.path)) |kv| s.gpa.free(kv.key);
                    } else if (s.gpa.dupe(u8, f.path)) |key| s.excluded.put(s.gpa, key, {}) catch s.gpa.free(key) else |_| {}
                }
                const code: u8 = if (f.index == '?') '?' else if (f.work != ' ') f.work else f.index;
                const icon = ide.file_icon.of(std.Io.Dir.path.basename(f.path));
                const b = g.button(f.path, .{ .variant = .ghost, .size = .sm, .tone = changeTone(code), .icon = icon.vector, .layout = .{ .grow = .on, .justify = .start, .min_width = .none }, .parts = &.{ .icon = .{ .look = .{ .foreground = icon.color } } } });
                if (b.clicked and code != 'D') s.reg.requestOpen(f.path);
                s.fileMenu(g, b.id, f);
                const df = g.iconButton("显示差异", &kit.lucide.file_diff, .{ .variant = .ghost, .size = .sm, .tone = .neutral });
                g.tooltip(df, "显示差异", .{});
                if (df.clicked) s.openDiff(null, f.path, f.index == '?');
            }
        }
        // 修正：改上一次提交（说明空着时取它的说明填进来）
        if (g.checkbox("修正（改上一次提交）", &s.amend, .{ .size = .sm }).changed and s.amend) s.ask(.last_message, &.{ "log", "-1", "--format=%B" });
        _ = g.textarea("提交说明", &s.message, .{ .placeholder = "提交说明", .rows = 4, .max_rows = 10 });
        {
            const btns = g.flex(.{ .layout = .{ .direction = .row, .gap = .sm, .shrink = .off } });
            defer btns.end();
            const busy = s.action_queue.items.len > 0 or s.pending.contains(.action);
            const can = !busy and (s.amend or s.status.files.len > s.excluded.count()) and std.mem.trim(u8, s.message.items, " \r\n\t").len > 0;
            if (g.button("提交", .{ .variant = .solid, .tone = .accent, .size = .sm, .disabled = !can, .loading = busy }).clicked) s.commit(false);
            if (g.button("提交并推送…", .{ .size = .sm, .disabled = !can }).clicked) s.commit(true);
        }
        if (s.notice.items.len > 0) _ = g.text(s.notice.items, .{ .size = .xs, .tone = if (s.notice_error) .danger else .muted, .line_clamp = 6 });
    }

    /// 标题栏的分支小部件：当前分支和领先 / 落后，点开切换分支
    fn drawBranchWidget(s: *State, g: *kit.Gui) void {
        // 确认和填名字的对话框：标题栏的小部件每帧都画，弹在这里（Git 的两个工具窗口关着也能答）
        g.confirmHost(&s.confirms);
        if (!s.is_repo or s.status.branch.len == 0) return;
        const label = if (s.status.ahead > 0 or s.status.behind > 0)
            g.core.fmt("{s}  ↑{d} ↓{d}", .{ s.status.branch, s.status.ahead, s.status.behind })
        else
            s.status.branch;
        const b = g.button(label, .{ .variant = .ghost, .size = .sm, .tone = .neutral, .icon = &kit.lucide.git_branch, .icon_end = &kit.lucide.chevron_down });
        g.tooltip(b, if (s.status.upstream) |u| g.core.fmt("Git 分支：{s} → {s}", .{ s.status.branch, u }) else "Git 分支", .{});
        if (b.clicked) s.branch_picker = true;
        // 切换分支的面板：本地的在前，远程的签出成跟踪分支
        var opts: []const kit.ListOption([]const u8) = &.{};
        if (s.branch_picker) {
            const out = g.core.arena().alloc(kit.ListOption([]const u8), s.refs.len) catch return;
            var n: usize = 0;
            for (s.refs) |r| if (r.kind != .tag) {
                out[n] = .{ .value = r.name, .label = r.name, .description = if (r.head) "当前" else null, .group = if (r.kind == .local) "本地" else "远程", .icon = &kit.lucide.git_branch, .disabled = r.head };
                n += 1;
            };
            opts = out[0..n];
        }
        if (g.commandPalette(&s.branch_picker, opts, .{ .hotkey = .{}, .trigger = false, .label = "分支", .placeholder = "签出分支" }).picked) |picked| {
            for (s.refs) |r| if (r.kind != .tag and std.mem.eql(u8, r.name, picked)) {
                s.checkout(r);
                break;
            };
        }
    }
};

/// 提交详情里改动的文件树的一个节点：目录（只套着一个目录、自己没有文件的连成一段，同 IDEA 的“docs\design”）或文件
const FileNode = struct {
    key: []const u8,
    label: []const u8,
    dir: bool,
    /// 目录下一共几个文件
    files: usize = 0,
    change: repo.Change = .{ .status = ' ', .path = "" },
    children: ?[]const FileNode = null,
};

/// 树取数据的方式
const Files = struct {
    pub fn key(n: *const FileNode) []const u8 {
        return n.key;
    }
    pub fn label(n: *const FileNode) []const u8 {
        return n.label;
    }
    pub fn children(n: *const FileNode) ?[]const FileNode {
        return n.children;
    }
    fn iconOf(n: *const FileNode, expanded: bool) ide.file_icon.Icon {
        return if (n.dir) ide.file_icon.folder(std.Io.Dir.path.basename(n.key), expanded) else ide.file_icon.of(std.Io.Dir.path.basename(n.key));
    }
    pub fn icon(n: *const FileNode, expanded: bool) ?*const ui.Vector {
        return iconOf(n, expanded).vector;
    }
    pub fn iconColor(n: *const FileNode) ?ui.Color {
        return iconOf(n, false).color;
    }
};

/// 改动的文件排成目录树：目录在前、文件在后，都按路径排（在 a 里）
fn fileTree(a: std.mem.Allocator, files: []const repo.Change) []const FileNode {
    const sorted = a.dupe(repo.Change, files) catch return &.{};
    std.mem.sort(repo.Change, sorted, {}, struct {
        fn lt(_: void, x: repo.Change, y: repo.Change) bool {
            return std.mem.lessThan(u8, x.path, y.path);
        }
    }.lt);
    return treeLevel(a, sorted, 0) catch &.{};
}

/// 路径在目录 dir 下
fn inDir(path: []const u8, dir: []const u8) bool {
    return path.len > dir.len and std.mem.startsWith(u8, path, dir) and path[dir.len] == '/';
}

/// 一层：items 按路径排好、都在同一个目录下，off 是这一层名字开始的字节（同一个前缀的路径在排好的列表里是连着的）
fn treeLevel(a: std.mem.Allocator, items: []const repo.Change, off: usize) ![]const FileNode {
    var dirs: std.ArrayList(FileNode) = .empty;
    var leaves: std.ArrayList(FileNode) = .empty;
    var i: usize = 0;
    while (i < items.len) {
        const path = items[i].path;
        const slash = std.mem.findScalar(u8, path[off..], '/') orelse {
            try leaves.append(a, .{ .key = path, .label = path[off..], .dir = false, .change = items[i] });
            i += 1;
            continue;
        };
        var end = off + slash;
        var j = i + 1;
        while (j < items.len and inDir(items[j].path, path[0..end])) j += 1;
        // 这一组都接着在同一个子目录里时连成一段
        while (std.mem.findScalar(u8, path[end + 1 ..], '/')) |s2| {
            const cand = end + 1 + s2;
            for (items[i..j]) |it| {
                if (!inDir(it.path, path[0..cand])) break;
            } else {
                end = cand;
                continue;
            }
            break;
        }
        const label = try a.dupe(u8, path[off..end]);
        std.mem.replaceScalar(u8, label, '/', '\\');
        try dirs.append(a, .{ .key = path[0..end], .label = label, .dir = true, .files = j - i, .children = try treeLevel(a, items[i..j], end + 1) });
        i = j;
    }
    try dirs.appendSlice(a, leaves.items);
    return dirs.items;
}

/// 树里的目录都展开
fn expandDirsIn(gpa: std.mem.Allocator, state: *kit.TreeState, nodes: []const FileNode) void {
    for (nodes) |n| if (n.dir) {
        state.expanded.put(gpa, n.key);
        expandDirsIn(gpa, state, n.children orelse &.{});
    };
}

test "提交详情：改动的文件排成目录树，只套一层的目录连成一段，目录在前" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const files = [_]repo.Change{
        .{ .status = 'M', .path = "src/agent/check/check.zig" },
        .{ .status = 'M', .path = "docs/design/ide.md" },
        .{ .status = 'M', .path = "docs/design/agent.md" },
        .{ .status = 'A', .path = "src/agent/files/edit.zig" },
        .{ .status = 'M', .path = "build.zig" },
    };
    const t = fileTree(arena.allocator(), &files);
    try std.testing.expectEqual(@as(usize, 3), t.len);
    try std.testing.expectEqualStrings("docs\\design", t[0].label);
    try std.testing.expectEqual(@as(usize, 2), t[0].files);
    try std.testing.expectEqualStrings("src\\agent", t[1].label);
    try std.testing.expectEqual(@as(usize, 2), t[1].children.?.len);
    try std.testing.expectEqualStrings("check", t[1].children.?[0].label);
    try std.testing.expectEqualStrings("check.zig", t[1].children.?[0].children.?[0].label);
    try std.testing.expectEqualStrings("build.zig", t[2].label);
    try std.testing.expect(!t[2].dir);
}

test "改写旧提交：不开编辑器的交互式变基把提交压进父提交、改消息，工作区的改动放回去" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(t.io, ".", a);
    const git = struct {
        fn run(al: std.mem.Allocator, cwd: []const u8, args: []const []const u8, msg: []const u8) ![]const u8 {
            const argv = try al.alloc([]const u8, args.len + 1);
            argv[0] = "git";
            for (args, argv[1..]) |x, *o| o.* = if (std.mem.eql(u8, x, "{}")) msg else x;
            const r = try std.process.run(al, t.io, .{ .argv = argv, .cwd = .{ .path = cwd } });
            if (!r.term.success()) {
                std.debug.print("git {s}: {s}\n", .{ args[0], r.stderr });
                return error.GitFailed;
            }
            return r.stdout;
        }
    }.run;
    _ = git(a, dir, &.{ "init", "-q" }, "") catch return error.SkipZigTest;
    for ([_][]const u8{ "a", "b", "c", "d" }) |n| {
        try tmp.dir.writeFile(t.io, .{ .sub_path = try a.print("{s}.txt", .{n}), .data = n });
        _ = try git(a, dir, &.{ "add", "." }, "");
        _ = try git(a, dir, &.{ "-c", "user.email=t@example.com", "-c", "user.name=t", "commit", "-qm", try a.print("add {s}", .{n}) }, "");
    }
    try tmp.dir.writeFile(t.io, .{ .sub_path = "a.txt", .data = "没提交的改动" });
    // 把 c（离 HEAD 1 个）压进 b，消息改成填的（和菜单里“与父提交合并”的命令一样）
    const ident: []const []const u8 = &.{ "-c", "user.email=t@example.com", "-c", "user.name=t" };
    const k = 1;
    for ([_][]const []const u8{ State.rebaseTodo(a, 2, "fixup", k + 2), State.rebaseTodo(a, 1, "edit", k + 1), State.amend_message, State.rebase_continue }) |cmd|
        _ = try git(a, dir, try std.mem.concat(a, []const u8, &.{ ident, cmd }), "b 和 c");
    const log = try git(a, dir, &.{ "log", "--format=%s" }, "");
    try t.expectEqualStrings("add d\nb 和 c\nadd a\n", log);
    const files = try git(a, dir, &.{ "show", "--name-only", "--format=", "HEAD~1" }, "");
    try t.expectEqualStrings("b.txt\nc.txt\n", files);
    try t.expectEqualStrings("没提交的改动", try tmp.dir.readFileAlloc(t.io, "a.txt", a, .limited(100)));
}

pub fn init(self: *State, ctx: kernel.Ctx(@This()), config: Config) !void {
    const gpa = ctx.gpa();
    const io = std.Io.Threaded.global_single_threaded.io();
    const root = try std.Io.Dir.cwd().realPathFileAlloc(io, ".", gpa);
    defer gpa.free(root);
    self.* = .{
        .gpa = gpa,
        .reg = ctx.get(ide.Registry),
        .runner = try repo.Runner.create(gpa, if (config.git.len > 0) config.git else "git", root, wake),
        .status_arena = .init(gpa),
        .refs_arena = .init(gpa),
        .log_arena = .init(gpa),
        .detail_arena = .init(gpa),
        .action_arena = .init(gpa),
        .diff_arena = .init(gpa),
        .asked_arena = .init(gpa),
        .compare_arena = .init(gpa),
    };
    self.refresh();
    const reg = self.reg;
    reg.vcs = .{ .ctx = self, .line_changes = State.lineChanges };
    // 工具窗口：名字、位置和 Alt+数字同 IntelliJ IDEA（Alt+9 Git、Alt+0 提交）
    try reg.addView(ctx.scope, .{ .id = "git.log", .title = "Git", .location = .bottom, .icon = &kit.lucide.git_branch, .hotkey = .parse("Alt+9"), .draw = .of(self, State.drawLog) });
    try reg.addView(ctx.scope, .{ .id = "git.commit", .title = "提交", .icon = &kit.lucide.git_commit_horizontal, .hotkey = .parse("Alt+0"), .draw = .of(self, State.drawCommit) });
    try reg.addToolbar(ctx.scope, .{ .id = "git.branch", .draw = .of(self, State.drawBranchWidget) });
    try reg.addTick(ctx.scope, .{ .id = "git", .run = .of(self, State.tick) });
    const Cmd = struct { id: []const u8, label: []const u8, key: ?[]const u8 = null, icon: ?*const ui.Vector = null, run: fn (*State, void) void };
    inline for ([_]Cmd{
        .{ .id = "git.commit", .label = "提交…", .key = "Ctrl+K", .icon = &kit.lucide.git_commit_horizontal, .run = State.cmdCommit },
        .{ .id = "git.push", .label = "推送…", .key = "Ctrl+Shift+K", .icon = &kit.lucide.arrow_up, .run = State.cmdPush },
        .{ .id = "git.update", .label = "更新项目…", .key = "Ctrl+T", .icon = &kit.lucide.arrow_down, .run = State.cmdUpdate },
        .{ .id = "git.fetch", .label = "获取", .run = State.cmdFetch },
        .{ .id = "git.branches", .label = "分支…", .icon = &kit.lucide.git_branch, .run = State.cmdBranches },
        .{ .id = "git.show_log", .label = "显示 Git 日志", .run = State.cmdShowLog },
        .{ .id = "git.refresh", .label = "刷新 Git 状态", .icon = &kit.lucide.refresh_cw, .run = State.cmdRefresh },
    }) |c| try reg.addCommand(ctx.scope, .{ .command = .{ .id = c.id, .label = c.label, .icon = c.icon, .hotkey = if (c.key) |k| .parse(k) else null, .group = "Git", .in_inputs = true }, .run = .of(self, c.run) });
}

pub fn deinit(self: *State, _: kernel.Ctx(@This())) void {
    if (self.reg.vcs) |v| if (v.ctx == @as(*anyopaque, self)) {
        self.reg.vcs = null;
    };
    self.runner.destroy();
    self.dropBases();
    self.bases.deinit(self.gpa);
    self.base_requests.deinit(self.gpa);
    self.status_arena.deinit();
    self.refs_arena.deinit();
    self.log_arena.deinit();
    self.detail_arena.deinit();
    self.action_arena.deinit();
    self.diff_arena.deinit();
    self.action_queue.deinit(self.gpa);
    self.filter.deinit(self.gpa);
    self.message.deinit(self.gpa);
    self.notice.deinit(self.gpa);
    self.clearExcluded();
    self.excluded.deinit(self.gpa);
    self.confirms.deinit(self.gpa);
    self.asked_arena.deinit();
    self.detail_tree_state.deinit(self.gpa);
    self.compare_arena.deinit();
    self.compare_state.deinit(self.gpa);
    self.clip.deinit(self.gpa);
}

test {
    _ = repo;
    _ = graph;
    _ = diff;
}
