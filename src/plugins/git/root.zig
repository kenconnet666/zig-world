//! Git 插件（用户 2026-12-04 要求 Git 管理可视化，对照 IntelliJ IDEA；docs/design/ide.md）：
//! - 底部“Git”工具窗口（Alt+9）：左边本地 / 远程分支和标签，中间提交日志（提交图、标题、引用、作者、日期，按文字或哈希过滤），
//!   右边选中提交的说明和改动的文件（点文件打开）；
//! - 左边“提交”工具窗口（Alt+0、Ctrl+K）：改动的文件（勾选要提交的）、提交说明、提交 / 提交并推送；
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
const Job = enum(u8) { status, refs, log, show, action, head, base, diff };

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
        s.runner.run(@as(u64, @intFromEnum(Job.base)) << 56 | id, &.{ "show", spec });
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

    /// 提交勾选的文件（先 add 让新文件和删除进索引，再只提交这些路径）；push 时接着推送
    fn commit(s: *State, push: bool) void {
        var paths: std.ArrayList([]const u8) = .empty;
        defer paths.deinit(s.gpa);
        for (s.status.files) |f| if (!s.excluded.contains(f.path)) paths.append(s.gpa, f.path) catch return;
        if (paths.items.len == 0 or std.mem.trim(u8, s.message.items, " \r\n\t").len == 0) return;
        var add: std.ArrayList([]const u8) = .empty;
        defer add.deinit(s.gpa);
        var cm: std.ArrayList([]const u8) = .empty;
        defer cm.deinit(s.gpa);
        add.appendSlice(s.gpa, &.{ "add", "-A", "--" }) catch return;
        add.appendSlice(s.gpa, paths.items) catch return;
        cm.appendSlice(s.gpa, &.{ "commit", "-m", s.message.items, "--" }) catch return;
        cm.appendSlice(s.gpa, paths.items) catch return;
        if (push) s.startAction("提交", &.{ add.items, cm.items, &.{"push"} }) else s.startAction("提交", &.{ add.items, cm.items });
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
                g.tooltip(b, if (r.kind == .tag) r.name else g.core.fmt("{s}{s}{s}（双击签出）", .{ r.name, if (r.upstream.len > 0) " → " else "", r.upstream }), .{});
                if (b.clicked and g.input().click_count >= 1 and r.kind != .tag and !r.head) s.checkout(r);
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

    fn drawDetail(s: *State, g: *kit.Gui) void {
        const side = g.scrollArea(.{ .layout = .{ .shrink = .off, .min_height = .none }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .left } }, .raw = .{ .width_px = 320 } });
        defer side.end();
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm, .padding = .{ .x = .md, .y = .sm } } });
        defer col.end();
        if (s.diff_open) return s.drawDiff(g);
        const d = s.detail orelse {
            _ = g.text("选择要查看改动的提交", .{ .tone = .muted, .size = .sm });
            return;
        };
        // 说明、作者和日期、哈希在上（可以选中复制），改动的文件在下（点了打开）
        _ = g.text(d.message, .{ .size = .sm, .text = .{ .selectable = .on } });
        _ = g.text(g.core.fmt("{s}  {s}", .{ d.author, d.date }), .{ .size = .xs, .tone = .muted });
        _ = g.text(d.hash, .{ .size = .xs, .tone = .muted, .mono = true, .text = .{ .selectable = .on } });
        g.separator(.{});
        _ = g.text(g.core.fmt("{d} 个文件", .{d.files.len}), .{ .size = .xs, .tone = .muted, .weight = .medium });
        for (d.files, 0..) |f, i| {
            _ = g.core.key(0xF11E_0000 + i);
            const icon = ide.file_icon.of(std.Io.Dir.path.basename(f.path));
            const b = g.button(f.path, .{ .variant = .ghost, .size = .sm, .tone = changeTone(f.status), .icon = icon.vector, .layout = .{ .justify = .start, .width = .fill }, .parts = &.{ .icon = .{ .look = .{ .foreground = icon.color } } } });
            if (b.clicked) s.openDiff(d.hash, f.path, false);
        }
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
            _ = g.text(g.core.fmt("变更（{d}）", .{s.status.files.len}), .{ .size = .sm, .weight = .medium, .layout = .{ .grow = .on } });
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
                const df = g.iconButton("显示差异", &kit.lucide.file_diff, .{ .variant = .ghost, .size = .sm, .tone = .neutral });
                g.tooltip(df, "显示差异", .{});
                if (df.clicked) s.openDiff(null, f.path, f.index == '?');
            }
        }
        _ = g.textarea("提交说明", &s.message, .{ .placeholder = "提交说明", .rows = 4, .max_rows = 10 });
        {
            const btns = g.flex(.{ .layout = .{ .direction = .row, .gap = .sm, .shrink = .off } });
            defer btns.end();
            const busy = s.action_queue.items.len > 0 or s.pending.contains(.action);
            const can = !busy and s.status.files.len > s.excluded.count() and std.mem.trim(u8, s.message.items, " \r\n\t").len > 0;
            if (g.button("提交", .{ .variant = .solid, .tone = .accent, .size = .sm, .disabled = !can, .loading = busy }).clicked) s.commit(false);
            if (g.button("提交并推送…", .{ .size = .sm, .disabled = !can }).clicked) s.commit(true);
        }
        if (s.notice.items.len > 0) _ = g.text(s.notice.items, .{ .size = .xs, .tone = if (s.notice_error) .danger else .muted, .line_clamp = 6 });
    }

    /// 标题栏的分支小部件：当前分支和领先 / 落后，点开切换分支
    fn drawBranchWidget(s: *State, g: *kit.Gui) void {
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
}

test {
    _ = repo;
    _ = graph;
    _ = diff;
}
