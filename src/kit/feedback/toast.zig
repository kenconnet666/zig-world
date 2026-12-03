//! 通知（toast）：操作结果的短暂提示，几秒后自动消失。控制器 + 显示区域（同 vue-tsx-pro feedback/Toast，参考 Sonner、Radix Toast）：
//!
//!   var toaster: kit.Toaster = .init(gpa, .{});            // 应用里建一次（普通结构体，哪里都能调）
//!   defer toaster.deinit();
//!   _ = toaster.success("已保存", .{});                    // 或 toaster.show(.{ .tone = .success, .title = "已保存" })
//!   const id = toaster.show(.{ .title = "已删除 3 个文件", .action = "撤销" });
//!   _ = toaster.loading("正在导出", .{ .key = "export" }); …; _ = toaster.success("导出完成", .{ .key = "export" });  // 同一个 key 换掉那条
//!   // 界面里放一个显示区域（不管建在哪里，都贴着窗口的角）；点了哪条的操作在返回值里
//!   if (g.toaster(&toaster, .{ .placement = .bottom_end }).action) |hit| if (hit == id) undo();
//!   while (toaster.nextClosed()) |c| log(c.reason);         // 关闭的通知（到时 / 被关掉）
//!
//! 同对面：每条通知就是 Alert（surface 外观加阴影 lg）；默认 5 秒消失，指针停在通知上、焦点在里面时暂停；
//! 加载中的、duration 为无穷大的不自动消失；写了 key 的通知只有一条（再 show 时换掉那条、重新计时）；
//! max 限制同时显示的条数（默认 3），没轮到的不计时；progress 在底部显示剩余时间；焦点在一条通知里时 Esc 关闭它。
//! 区域宽 26em、内边距 lg、贴着视口（内核 placement screen_*），空白处不挡下面的点击；新通知靠近所在的边，
//! 进场从那一边滑进来，离场先淡出、高度收起，下面的补上来。
//!
//! 和 vue-tsx-pro 的不同：操作是一个按钮的文字（action），点了哪条在 g.toaster 的返回值里；onClose 是控制器里的事件队列（nextClosed）；
//! 没有 promise（调用方先 loading、完成后用同一个 key 换成结果）。key 最长 32 字节。
//! F8 跳到通知区域；关掉焦点所在的一条后焦点交给相邻的，最后一条关掉后回到进入区域之前的位置；窗口切到后台（失焦、最小化）时暂停。
//! stack 叠成一摞（每层错开 0.75em、两边各收 0.65em 代替对面的缩小 5%，第三层之后看不见），悬停或聚焦时展开；
//! 展开收起、前面一条关掉、新来一条时各条从旧位置移过去（内核 motion.layout，同对面 useLayoutAnimation）；
//! 能关的通知横向拖过宽度的 35% 就沿滑动方向滑出并淡掉，不够就弹簧弹回（过一点头再停住，同对面 bounce 0.35）。
//! 模态对话框开着时通知照样能点、能 Tab 到（区域在顶层，高于对话框的浮层），点通知不算点在对话框外面（`Core.pressedAbove`）：
//! 效果同对面把通知区域 Teleport 进最上面的模态。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const alert_mod = @import("alert.zig");
const button = @import("../base/button.zig");

pub const Tone = alert_mod.Tone;

/// 一条通知的内容和行为（文字当场复制，可以是临时拼出来的）
pub const Options = struct {
    title: ?[]const u8 = null,
    description: ?[]const u8 = null,
    tone: Tone = .neutral,
    /// 图标；不写时按色调选
    icon: ?*const ui.Vector = null,
    no_icon: bool = false,
    /// 进行中：图标换成转圈，不自动消失
    loading: bool = false,
    /// 右侧操作按钮的文字（如“撤销”）；点了在 g.toaster 的返回值里
    action: ?[]const u8 = null,
    /// 操作按钮的色调，默认 accent
    action_tone: ?button.Tone = null,
    /// 显示关闭按钮，默认 true
    closable: bool = true,
    /// 显示多久（秒）后自动消失；无穷大不自动消失；不写用控制器的默认值
    duration: ?f32 = null,
    /// 重要：读屏立即打断播报（出错、要马上处理的）
    important: bool = false,
    /// 同一个 key 的通知只有一条，再 show 时换掉它（最长 32 字节）
    key: ?[]const u8 = null,
};

/// 快捷方法的选项：标题是第一个参数、色调由方法定
pub const Shortcut = struct {
    description: ?[]const u8 = null,
    icon: ?*const ui.Vector = null,
    action: ?[]const u8 = null,
    action_tone: ?button.Tone = null,
    closable: ?bool = null,
    duration: ?f32 = null,
    important: ?bool = null,
    key: ?[]const u8 = null,
};

pub const Reason = enum { timeout, dismissed };

/// 关闭了的一条（nextClosed 取走）
pub const Closed = struct {
    id: Toaster.Id,
    reason: Reason,
    key_buf: [32]u8 = undefined,
    key_len: u8 = 0,
    pub fn key(c: *const Closed) []const u8 {
        return c.key_buf[0..c.key_len];
    }
};

/// 开始关闭后：淡出、高度收起的时长（秒；同对面 durations.sm 的淡出、Collapse 的收起）
const fade_s = 0.15;
const collapse_s = 0.2;

/// 通知控制器：应用建一次、交给 g.toaster 显示，在任何地方调用
pub const Toaster = struct {
    gpa: std.mem.Allocator,
    toasts: std.ArrayList(Record) = .empty,
    closed: std.ArrayList(Closed) = .empty,
    seq: Id = 0,
    /// 默认显示时长（秒）
    duration: f32 = 5,
    /// 计时暂停中（指针在通知上、焦点在里面、窗口切到后台）
    paused: bool = false,
    /// 进入通知区域之前焦点所在的节点：最后一条被关掉后焦点回到这里
    outside_focus: u64 = 0,
    /// 叠放时展开着（上一帧指针在通知上或焦点在里面）
    expanded: bool = false,
    /// 上一次计时的时刻
    last_time: ?f64 = null,

    pub const Id = u32;

    pub const Record = struct {
        id: Id,
        key_buf: [32]u8 = undefined,
        key_len: u8 = 0,
        /// 文字的副本（标题、正文、操作拼在一起）
        text: []u8 = &.{},
        title: ?[]const u8 = null,
        description: ?[]const u8 = null,
        action: ?[]const u8 = null,
        action_tone: ?button.Tone = null,
        tone: Tone = .neutral,
        icon: ?*const ui.Vector = null,
        no_icon: bool = false,
        loading: bool = false,
        closable: bool = true,
        important: bool = false,
        /// 本轮计时的总时长和剩余（秒）；不自动消失时 total 是 null
        total: ?f32 = null,
        remaining: f32 = 0,
        /// 重新计时一次加一（剩余时间条换一根）
        countdown: u32 = 0,
        /// 已关闭、正在离场；离场从 closing_at 开始（下一帧计时时记下）
        closing: bool = false,
        closing_at: ?f64 = null,
        /// 开始离场时的高度（物理像素）：收起从它开始
        height: ?f32 = null,
        /// 横向滑动：按下时指针的 x（物理像素）、现在跟手移了多少（逻辑像素）
        swipe_from: ?f32 = null,
        swipe: f32 = 0,
        /// 松开时没过阈值：从这里（逻辑像素）弹回原位的弹簧动画
        swipe_back: ?struct { from: f32, start: f64 } = null,
        /// 滑动关掉的：离场时从 swipe 继续滑到这里（± 宽度）
        swipe_out: f32 = 0,

        pub fn key(r: *const Record) []const u8 {
            return r.key_buf[0..r.key_len];
        }
    };

    pub fn init(gpa: std.mem.Allocator, o: struct { duration: f32 = 5 }) Toaster {
        return .{ .gpa = gpa, .duration = o.duration };
    }

    pub fn deinit(t: *Toaster) void {
        for (t.toasts.items) |r| t.gpa.free(r.text);
        t.toasts.deinit(t.gpa);
        t.closed.deinit(t.gpa);
    }

    fn indexOf(t: *const Toaster, id: Id) ?usize {
        for (t.toasts.items, 0..) |r, i| if (r.id == id) return i;
        return null;
    }

    /// 写了 key 的那条（没关的）
    pub fn find(t: *const Toaster, k: []const u8) ?Id {
        for (t.toasts.items) |*r| if (!r.closing and std.mem.eql(u8, r.key(), k)) return r.id;
        return null;
    }

    /// 内容和计时按 o 重新设（不和原来的合并）
    fn fill(t: *Toaster, r: *Record, o: Options) void {
        t.gpa.free(r.text);
        const parts = [_][]const u8{ o.title orelse "", o.description orelse "", o.action orelse "" };
        r.text = std.mem.concat(t.gpa, u8, &parts) catch @panic("OOM");
        var at: usize = 0;
        var slices: [3]?[]const u8 = undefined;
        for (parts, [_]bool{ o.title != null, o.description != null, o.action != null }, 0..) |p, present, k| {
            slices[k] = if (present) r.text[at..][0..p.len] else null;
            at += p.len;
        }
        r.title = slices[0];
        r.description = slices[1];
        r.action = slices[2];
        r.action_tone = o.action_tone;
        r.tone = o.tone;
        r.icon = o.icon;
        r.no_icon = o.no_icon;
        r.loading = o.loading;
        r.closable = o.closable;
        r.important = o.important;
        if (o.key) |k| {
            r.key_len = @intCast(@min(k.len, r.key_buf.len));
            @memcpy(r.key_buf[0..r.key_len], k[0..r.key_len]);
        }
        const d = if (o.loading) std.math.inf(f32) else o.duration orelse t.duration;
        r.total = if (std.math.isFinite(d)) d else null;
        r.remaining = d;
        r.countdown +%= 1;
    }

    /// 显示一条通知，返回它的编号；key 已有时换掉那一条（重新计时）
    pub fn show(t: *Toaster, o: Options) Id {
        if (o.key) |k| if (t.find(k)) |id| {
            t.update(id, o);
            return id;
        };
        t.seq += 1;
        var r: Record = .{ .id = t.seq };
        t.fill(&r, o);
        t.toasts.append(t.gpa, r) catch @panic("OOM");
        return r.id;
    }

    fn shortcut(t: *Toaster, title: []const u8, s: Shortcut, tone: Tone, defaults: struct { important: bool = false, closable: bool = true, loading: bool = false }) Id {
        return t.show(.{
            .title = title,
            .tone = tone,
            .description = s.description,
            .icon = s.icon,
            .action = s.action,
            .action_tone = s.action_tone,
            .closable = s.closable orelse defaults.closable,
            .duration = s.duration,
            .important = s.important orelse defaults.important,
            .key = s.key,
            .loading = defaults.loading,
        });
    }

    pub fn success(t: *Toaster, title: []const u8, s: Shortcut) Id {
        return t.shortcut(title, s, .success, .{});
    }
    /// 出错：读屏立即播报
    pub fn @"error"(t: *Toaster, title: []const u8, s: Shortcut) Id {
        return t.shortcut(title, s, .danger, .{ .important = true });
    }
    pub fn warning(t: *Toaster, title: []const u8, s: Shortcut) Id {
        return t.shortcut(title, s, .warning, .{});
    }
    pub fn info(t: *Toaster, title: []const u8, s: Shortcut) Id {
        return t.shortcut(title, s, .info, .{});
    }
    /// 进行中（不自动消失、默认不能关）：完成后用同一个 key 调 success / error 换掉它，或 dismiss
    pub fn loading(t: *Toaster, title: []const u8, s: Shortcut) Id {
        return t.shortcut(title, s, .neutral, .{ .closable = false, .loading = true });
    }

    /// 换掉一条通知的内容；计时按新的 duration 重新开始
    pub fn update(t: *Toaster, id: Id, o: Options) void {
        const i = t.indexOf(id) orelse return;
        const r = &t.toasts.items[i];
        if (r.closing) return;
        t.fill(r, o);
    }

    fn close(t: *Toaster, r: *Record, reason: Reason) void {
        if (r.closing) return;
        r.closing = true;
        r.total = null;
        var c: Closed = .{ .id = r.id, .reason = reason, .key_len = r.key_len };
        @memcpy(c.key_buf[0..r.key_len], r.key_buf[0..r.key_len]);
        t.closed.append(t.gpa, c) catch @panic("OOM");
    }

    /// 关闭一条通知（离场后移除）；null 关闭全部
    pub fn dismiss(t: *Toaster, id: ?Id) void {
        for (t.toasts.items) |*r| if (id == null or r.id == id.?) t.close(r, .dismissed);
    }

    /// 取走一条关闭事件（按关闭的顺序）
    pub fn nextClosed(t: *Toaster) ?Closed {
        if (t.closed.items.len == 0) return null;
        return t.closed.orderedRemove(0);
    }

    /// 从列表里移除（没有离场动画）
    pub fn remove(t: *Toaster, id: Id) void {
        const i = t.indexOf(id) orelse return;
        t.gpa.free(t.toasts.items[i].text);
        _ = t.toasts.orderedRemove(i);
    }

    /// 走表：显示出来的（最新的 limit 条）在计时、暂停时都停；到时的关闭；离场完的移除，没轮到就被关掉的直接移除。
    /// 返回下一次要重画的时刻
    pub fn tick(t: *Toaster, now: f64, limit: usize) ?f64 {
        const dt: f32 = if (t.last_time) |l| @floatCast(@max(now - l, 0)) else 0;
        t.last_time = now;
        var wake: ?f64 = null;
        var i: usize = t.toasts.items.len;
        while (i > 0) {
            i -= 1;
            const r = &t.toasts.items[i];
            const shown = t.toasts.items.len - i <= limit;
            if (r.closing) {
                if (!shown) {
                    t.remove(r.id);
                    continue;
                }
                if (r.closing_at == null) r.closing_at = now;
                if (now - r.closing_at.? >= collapse_s) {
                    t.remove(r.id);
                    continue;
                }
                wake = now;
                continue;
            }
            if (r.total == null or !shown or t.paused) continue;
            r.remaining -= dt;
            if (r.remaining <= 0) {
                t.close(r, .timeout);
                r.closing_at = now;
                wake = now;
                continue;
            }
            const at = now + r.remaining;
            wake = if (wake) |w| @min(w, at) else at;
        }
        return wake;
    }
};

// ───────────── 显示区域 ─────────────

pub const Part = enum {
    root,
    item,
    toast,
    progress,
    bar,
    pub const component = "toaster";
};

/// 视口里的六个位置
pub const Placement = enum { top_start, top, top_end, bottom_start, bottom, bottom_end };
pub const Look = struct { placement: Placement = .bottom_end };

pub const Own = struct {
    placement: ?Placement = null,
    /// 最多同时显示几条，更早的先排队；默认 3
    max: ?u32 = null,
    /// 在自动关闭的通知底部显示剩余时间条（暂停时一起停）
    progress: ?bool = null,
    /// 叠成一摞：最新的一条留在原位，更早的叠在它后面（每层错开 0.75em、窄一点，第三层之后看不见），悬停或聚焦时展开
    stack: ?bool = null,
};

/// 滑动超过宽度的这个比例就关闭（同对面 SWIPE_RATIO）
const swipe_ratio: f32 = 0.35;
/// 弹回的时长（秒）：衰减的余弦，过一点头（约 5%）再停住，同对面 animate 的 bounce 0.35
const spring_s: f32 = 0.45;

/// 弹回进度 p（0～1）时还剩多少位移（1 是起点、0 是原位，中间过一点头是负的）
fn springBack(p: f32) f32 {
    if (p >= 1) return 0;
    return @exp(-5 * p) * @cos(2.6 * std.math.pi * p);
}

pub const docs = .{
    .placement = "显示位置：视口的六个位置，默认 bottom_end",
    .max = "最多同时显示几条，更早的先排队、不计时；默认 3",
    .progress = "在自动关闭的通知底部显示剩余时间条（暂停时一起停）",
    .stack = "叠成一摞：最新的留在原位，更早的叠在后面（每层错开 0.75em，第三层之后看不见），悬停或聚焦时展开",
};

pub const managed = .{ .root = .{ .a11y = .{ .role, .label, .live } } };
/// 每条通知本身是 Alert
pub const sub = .{ .toast = alert_mod };
pub const Props = ui.PropsOf(@This());

fn placements() std.enums.EnumFieldStruct(Placement, ui.PartDivs(Part), .{}) {
    var out: std.enums.EnumFieldStruct(Placement, ui.PartDivs(Part), .{}) = .{};
    for (@typeInfo(Placement).@"enum".field_names) |name| {
        @field(out, name) = .{ .root = .{ .layout = .{ .placement = @field(ui.Placement, "screen_" ++ name) } } };
        // 在顶部：进场从上方滑进来
        if (std.mem.startsWith(u8, name, "top")) @field(out, name).item = .{ .motion = .{ .enter = .slide_down } };
    }
    return out;
}

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 区域：贴着视口、宽 26em、内边距 lg；本身不挡下面的点击（只有通知能点）
        .root = .{
            .layout = .{ .layer = .top, .direction = .column, .padding = .{ .all = .lg } },
            .text = .{ .weight = .regular, .family = .ui, .@"align" = .start },
            .input = .{ .passthrough = .on },
            .a11y = .{ .role = .group },
            .raw = .{ .width_em = 26 },
        },
        // 一项：间距放在里面（离场收起高度时间距一起收掉）；进场从所在的边滑进来
        .item = .{
            .layout = .{ .direction = .column, .padding = .{ .y = .xs }, .overflow = .clip },
            .input = .{ .passthrough = .on },
            .motion = .{ .enter = .slide_up, .duration = .normal, .easing = .enter },
        },
        .toast = .{ .look = .{ .shadow = .lg } },
        // 剩余时间条：贴着通知底边，左右缩进 md，2px 高、次要文字色的一半，从满到空
        .progress = .{ .layout = .{ .position = .absolute, .inset = .{ .x = .md, .bottom = .xs } }, .input = .{ .passthrough = .on }, .raw = .{ .height_px = 2, .margin_px = .{ 0, 0, 1, 0 } } },
        .bar = .{ .layout = .{ .height = .fill }, .look = .{ .background = .text_muted, .radius = .{ .all = .full } }, .raw = .{ .opacity = 0.5 } },
    },
    .variants = .{ .placement = placements() },
};

const Self = @This();

pub const Result = struct {
    /// 这一帧点了操作按钮的那条通知
    action: ?Toaster.Id = null,
};

/// 通知的显示区域：放一个即可（不管建在哪里，都贴着视口）
pub fn toaster(g: *Gui, t: *Toaster, o: Props) Result {
    const m = g.resolve(@This(), o);
    const look = ui.lookOf(Look, m);
    const in = g.input();
    const max: usize = m.max orelse 3;
    if (t.tick(in.time, max)) |w| g.core.wakeAt(w);
    var out: Result = .{};
    // 节点文字留空（没有通知时区域是空的叶子，会把文字画出来），名称只给读屏
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, look));
    defer el.close();
    el.patchRoot(&.{ .a11y = .{ .label = g.t(.toaster_label), .live = .polite } });
    const items = t.toasts.items;
    const first = items.len - @min(items.len, max);
    const from_top = switch (look.placement) {
        .top_start, .top, .top_end => true,
        else => false,
    };
    var hovered = false;
    // F8 跳到通知区域（同对面、Radix Toast；输入框里也能用）
    if (in.function_key == 8 and items.len > first) g.core.focusFirstIn(el.id());
    // 这一帧各项的 id（显示顺序）、有没有在离场；焦点所在的那条被用户关掉时把焦点交给相邻的
    const shown = g.core.arena().alloc(struct { id: u64, closing: bool }, items.len - first) catch @panic("OOM");
    var handoff: ?usize = null;
    // 新通知靠近所在的边：在顶部时最新的在最上面
    for (0..items.len - first) |k| {
        const i = if (from_top) items.len - 1 - k else first + k;
        const r = &t.toasts.items[i];
        _ = g.core.key(r.id);
        const it = el.child(.item, "");
        defer it.close();
        // 叠放的展开收起、前面一条关掉、新来一条：各条从旧位置移过去（对面 useLayoutAnimation，md 标准缓动）
        it.patchRoot(&.{ .motion = .{ .layout = .on, .duration = .normal, .easing = .standard } });
        const was_closing = r.closing;
        defer shown[k] = .{ .id = it.id(), .closing = r.closing };
        defer if (!was_closing and r.closing and in.focused != 0 and it.contains(in.focused)) {
            handoff = k;
        };
        // 叠放（收着时）：最新的一条留在文档流里撑起高度，更早的叠在它后面：每深一层错开 0.75em、两边各收 0.65em
        //（对面是缩小 5%，这里没有子树缩放，收窄代替），第三层之后看不见；离场的不占一层
        if ((m.stack orelse false) and !t.expanded and !r.closing) {
            var depth: f32 = 0;
            for (items[i + 1 ..]) |newer| {
                if (!newer.closing) depth += 1;
            }
            const dir: f32 = if (from_top) 1 else -1;
            if (depth > 0) {
                it.patchRoot(&.{
                    .layout = .{ .position = .absolute, .inset = if (from_top) .{ .x = .lg, .top = .lg } else .{ .x = .lg, .bottom = .lg } },
                    .raw = .{ .translate_px = .{ 0, dir * 0.75 * 14 * depth }, .margin_x_em = 0.65 * depth, .opacity = if (depth > 2) 0 else null },
                });
            } else if (from_top) {
                // 在顶部时最新的排在最前面：让它画在叠在后面的之上
                it.patchRoot(&.{ .raw = .{ .raised = true } });
            }
        }
        if (r.closing) {
            // 离场：先淡出，同时高度收起（从开始离场时的高度收到 0）
            const since: f32 = if (r.closing_at) |c| @floatCast(in.time - c) else 0;
            if (r.height == null) r.height = if (g.core.lastRect(it.id())) |rect| rect[3] else null;
            const k_fade = std.math.clamp(since / fade_s, 0, 1);
            const k_col = std.math.clamp(since / collapse_s, 0, 1);
            const eased = k_col * k_col * (3 - 2 * k_col);
            it.patchRoot(&.{ .raw = .{
                .opacity = 1 - k_fade,
                .max_height_px = if (r.height) |h| h * (1 - eased) / g.core.media.scale else null,
            } });
        }
        var a = g.alert(el.sub(.toast, .{
            .variant = .surface,
            .tone = r.tone,
            .icon = r.icon,
            .no_icon = r.no_icon,
            .loading = r.loading,
            .title = r.title,
            .description = r.description,
            .closable = r.closable,
            .live = if (r.important) .assertive else .off,
            // 能关的通知可以横向拖动：要能按住它
            .input = .{ .cursor = if (r.closable) .default else .unset },
        }));
        if (a.closed) t.close(r, .dismissed);
        // 横向滑动：按住跟手，松开时过了宽度的 35% 就关（照着滑出的位置淡出），不够就弹回（同对面、Sonner）
        if (r.closable and !r.closing) {
            const aid = a.el.id();
            const scale = g.core.media.scale;
            if (in.pressed == aid) {
                if (r.swipe_from == null) r.swipe_from = in.press_point[0];
                r.swipe = (in.pointer[0] - r.swipe_from.?) / scale;
                r.swipe_back = null;
            } else if (r.swipe_from != null) {
                r.swipe_from = null;
                const w = if (g.core.lastRect(aid)) |rect| rect[2] / scale else 0;
                if (w > 0 and @abs(r.swipe) > w * swipe_ratio) {
                    // 过了阈值：沿滑动方向滑出一个宽度、同时淡出，再收起
                    r.swipe_out = if (g.core.reduced_motion) r.swipe else std.math.sign(r.swipe) * w;
                    t.close(r, .dismissed);
                } else {
                    // 不够：弹簧弹回（减少动效时直接回去）
                    if (!g.core.reduced_motion and r.swipe != 0) r.swipe_back = .{ .from = r.swipe, .start = in.time };
                    r.swipe = 0;
                }
            }
        }
        var dx = r.swipe;
        if (r.swipe_back) |b| {
            const p: f32 = @floatCast((in.time - b.start) / spring_s);
            if (p >= 1) r.swipe_back = null else {
                dx = b.from * springBack(p);
                g.core.wakeAt(in.time + 1.0 / 120.0);
            }
        }
        if (r.closing and r.swipe_out != 0) {
            const since: f32 = if (r.closing_at) |c| @floatCast(in.time - c) else 0;
            dx = r.swipe + (r.swipe_out - r.swipe) * ui.ease(.exit, std.math.clamp(since / fade_s, 0, 1));
        }
        if (dx != 0) a.el.patchRoot(&.{ .raw = .{ .translate_px = .{ dx, 0 } } });
        if (r.action) |label| {
            a.action();
            if (g.button(label, .{ .size = .sm, .variant = .soft, .tone = r.action_tone orelse .accent }).clicked) out.action = r.id;
        }
        a.end();
        // 焦点在这条通知里：Esc 关闭它（不能关的不处理）
        if (r.closable and !r.closing and in.focused != 0 and it.contains(in.focused) and g.core.takeEscape(it.id())) t.close(r, .dismissed);
        if ((m.progress orelse false) and r.total != null and !r.closing) {
            _ = g.core.key(0x9F0 + @as(u64, r.countdown));
            const track = it.child(.progress, "");
            defer track.close();
            track.leafWith(.bar, "", &.{ .raw = .{ .width_pct = std.math.clamp(r.remaining / r.total.?, 0, 1) * 100 } });
            if (!t.paused) g.core.wakeAt(in.time + 1.0 / 60.0);
        }
        if (g.core.lastRect(it.id())) |rect| {
            const p = in.pointer;
            if (p[0] >= rect[0] and p[0] < rect[0] + rect[2] and p[1] >= rect[1] and p[1] < rect[1] + rect[3]) hovered = true;
        }
    }
    // 焦点在区域外时记下它：最后一条关掉后还回去（同对面 outsideFocus）。通知建完了才看得出在不在里面
    const focus_inside = in.focused != 0 and el.contains(in.focused);
    if (in.focused != 0 and !focus_inside) t.outside_focus = in.focused;
    // 关掉了焦点所在的那条：交给相邻的（后面的，没有就前面的），都没有就回到进入区域之前的位置（同对面 focusAfterRemoval）
    if (handoff) |h| {
        var next: ?u64 = null;
        for (shown[h + 1 ..]) |s| if (!s.closing) {
            next = s.id;
            break;
        };
        if (next == null) {
            var k = h;
            while (k > 0) {
                k -= 1;
                if (!shown[k].closing) {
                    next = shown[k].id;
                    break;
                }
            }
        }
        if (next) |id| g.core.focusFirstIn(id) else if (t.outside_focus != 0) g.core.requestFocus(t.outside_focus);
    }
    // 指针停在通知上、焦点在区域里、窗口切到后台：暂停计时
    t.paused = hovered or focus_inside or !in.window_active;
    // 叠放时：指针在通知上或焦点在里面就展开（下一帧生效）
    t.expanded = hovered or focus_inside;
    return out;
}

// ───────────── 测试 ─────────────

test "通知在模态对话框上面：对话框开着也能点通知的关闭按钮，点通知不算点在对话框外面" {
    const B = struct {
        t: *Toaster,
        open: bool = true,
        fn build(g: *Gui, d: *@This()) void {
            if (g.dialog("编辑资料", &d.open, .{})) |dlg| {
                defer dlg.end();
                _ = g.text("正文", .{});
            }
            _ = g.toaster(d.t, .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var t: Toaster = .init(std.testing.allocator, .{});
    defer t.deinit();
    var d: B = .{ .t = &t };
    var h = ui.Harness(Gui, *B).init(&g, &d, B.build, .{ .width = 800, .height = 600 });
    _ = t.info("已保存草稿", .{});
    try h.frame();
    try h.frame();
    try h.advance(0.4);
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "alert", .part = "root", .text = "已保存草稿" }));
    // 通知里的关闭按钮（最后一个“关闭”；对话框自己的关闭按钮在前面）
    const closes = try h.all(.{ .component = "button", .part = "root", .text = "关闭" });
    try std.testing.expect(closes.len >= 2);
    h.pointer.x, h.pointer.y = closes[closes.len - 1].center();
    h.pointer.down = true;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    // 关闭按钮点中了：先淡出（120 ms），然后这条通知关闭
    for (0..12) |_| try h.advance(1.0 / 30.0);
    try std.testing.expectEqual(Reason.dismissed, t.nextClosed().?.reason);
    // 对话框还开着
    try std.testing.expect(d.open);
}

test "通知叠放：收着时只有最新的一条占高度、更早的叠在后面；悬停就展开。横向滑动过了 35% 关闭、不够弹回" {
    const B = struct {
        t: *Toaster,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.toaster(d.t, .{ .stack = true });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var t: Toaster = .init(std.testing.allocator, .{});
    defer t.deinit();
    var d: B = .{ .t = &t };
    var h = ui.Harness(Gui, *B).init(&g, &d, B.build, .{ .width = 800, .height = 600 });
    const tst = std.testing;
    _ = t.info("第一条", .{});
    _ = t.info("第二条", .{});
    _ = t.info("第三条", .{});
    try h.frame();
    try h.frame();
    const root = try h.get(.{ .component = "toaster", .part = "root" });
    const newest = try h.get(.{ .component = "alert", .part = "root", .text = "第三条" });
    const older = try h.get(.{ .component = "alert", .part = "root", .text = "第二条" });
    // 收着：区域只有一条高；更早的叠在后面、往上错开、窄一点
    // 区域是一条的高加上自己的内边距 lg 和项的 xs（展开时是三条）
    try tst.expect(root.box.h < newest.box.h + 40);
    try tst.expect(older.box.y < newest.box.y and older.box.y > newest.box.y - 20);
    try tst.expect(older.box.w < newest.box.w);
    // 悬停：展开，三条上下排开
    try h.hover(.{ .component = "alert", .part = "root", .text = "第三条" });
    try h.frame();
    try h.frame();
    const n2 = try h.get(.{ .component = "alert", .part = "root", .text = "第三条" });
    const o2 = try h.get(.{ .component = "alert", .part = "root", .text = "第二条" });
    try tst.expect(o2.box.y + o2.box.h <= n2.box.y + 1);
    // 滑动：按住最新的一条往右拖 30%，松开弹回
    h.pointer.x = n2.box.x + 20;
    h.pointer.y = n2.box.y + n2.box.h / 2;
    h.pointer.down = true;
    try h.frame();
    h.pointer.x += n2.box.w * 0.3;
    try h.frame();
    try tst.expect((try h.get(.{ .component = "alert", .part = "root", .text = "第三条" })).node.props.raw.translate_px != null);
    h.pointer.down = false;
    try h.frame();
    try tst.expect(!t.toasts.items[2].closing);
    try tst.expectEqual(@as(f32, 0), t.toasts.items[2].swipe);
    // 弹簧弹回：松开后还在右边一点，0.45 秒后回到原位
    const back = (try h.get(.{ .component = "alert", .part = "root", .text = "第三条" })).node.props.raw.translate_px;
    try tst.expect(back != null and back.?[0] > 0 and back.?[0] <= n2.box.w * 0.3 + 1);
    try h.advance(0.1);
    const mid = (try h.get(.{ .component = "alert", .part = "root", .text = "第三条" })).node.props.raw.translate_px.?;
    try tst.expect(mid[0] < back.?[0]);
    try h.advance(0.5);
    try tst.expect((try h.get(.{ .component = "alert", .part = "root", .text = "第三条" })).node.props.raw.translate_px == null);
    // 各条开了布局动画：展开收起时从旧位置移过去
    try tst.expectEqual(ui.Switch.on, (try h.get(.{ .component = "toaster", .part = "item" })).node.props.motion.layout);
    // 再拖 50%：关闭
    h.pointer.x = n2.box.x + 20;
    h.pointer.down = true;
    try h.frame();
    h.pointer.x += n2.box.w * 0.5;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try tst.expect(t.toasts.items[2].closing);
    // 沿滑动方向继续滑出：离场一半时已经超过松手时的位置
    try h.advance(0.03);
    try h.advance(0.03);
    const out = (try h.get(.{ .component = "alert", .part = "root", .text = "第三条" })).node.props.raw.translate_px.?;
    try tst.expect(out[0] > n2.box.w * 0.5 + 1);
}

test "通知叠放：展开时更早的一条从叠着的位置移过去（带绘制跑，看布局动画的偏移）" {
    const B = struct {
        t: *Toaster,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.toaster(d.t, .{ .stack = true });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var t: Toaster = .init(std.testing.allocator, .{});
    defer t.deinit();
    var d: B = .{ .t = &t };
    var canvas: ui.Canvas = .init(std.testing.allocator);
    defer canvas.deinit();
    var h = ui.Harness(Gui, *B).init(&g, &d, B.build, .{ .width = 800, .height = 600, .paint = .{ .canvas = &canvas, .palette = &ui.light_palette } });
    const tst = std.testing;
    _ = t.info("第一条", .{});
    _ = t.info("第二条", .{});
    try h.frame();
    // 进场淡入走完（完全透明时不画，也不记位置）
    try h.advance(0.3);
    try h.frame();
    const items = try h.all(.{ .component = "toaster", .part = "item" });
    const older = items[0].id();
    try tst.expectEqual([2]f32{ 0, 0 }, g.core.motion.entries.get(older).?.shift.?.from);
    try h.hover(.{ .component = "alert", .part = "root", .text = "第二条" });
    try h.frame();
    try h.frame();
    // 展开了：更早的一条往上挪了一条的高度，画的时候先加上向下的偏移（从叠着的地方开始）
    const s = g.core.motion.entries.get(older).?.shift.?;
    try tst.expect(s.from[1] > 20);
    try tst.expect(g.core.motion.animating);
}

test "通知：F8 跳进通知区域；Esc 关掉一条后焦点交给相邻的，最后一条关掉后回到进来之前的地方；窗口切到后台时暂停" {
    const B = struct {
        t: *Toaster,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{});
            defer col.end();
            _ = g.button("保存", .{});
            _ = g.toaster(d.t, .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var t: Toaster = .init(std.testing.allocator, .{});
    defer t.deinit();
    var d: B = .{ .t = &t };
    var h = ui.Harness(Gui, *B).init(&g, &d, B.build, .{ .width = 800, .height = 600 });
    const tst = std.testing;
    _ = t.show(.{ .title = "第一条", .action = "撤销" });
    _ = t.show(.{ .title = "第二条", .action = "重试" });
    try h.frame();
    try h.click(.{ .component = "button", .text = "保存" });
    const save = (try h.get(.{ .component = "button", .text = "保存" })).id();
    // 窗口切到后台：暂停
    h.window_active = false;
    try h.frame();
    try tst.expect(t.paused);
    h.window_active = true;
    try h.frame();
    try tst.expect(!t.paused);
    // F8：焦点进到通知区域（第一条的第一个按钮）
    try h.press(.f8);
    try h.frame();
    try tst.expectEqual((try h.get(.{ .component = "button", .text = "撤销" })).id(), h.input.focused);
    // Esc 关掉第一条：焦点到第二条
    try h.press(.escape);
    try h.frame();
    try tst.expectEqual((try h.get(.{ .component = "button", .text = "重试" })).id(), h.input.focused);
    // 再 Esc 关掉第二条：焦点回到“保存”
    try h.press(.escape);
    try h.frame();
    try tst.expectEqual(save, h.input.focused);
}

test "通知：贴着视口右下角；5 秒后到时关闭并离场移除；指针停在上面暂停；同一个 key 只有一条；操作按钮在返回值里；max 限制条数" {
    const B = struct {
        t: *Toaster,
        acted: ?Toaster.Id = null,
        fn build(g: *Gui, d: *@This()) void {
            const r = g.toaster(d.t, .{});
            if (r.action) |id| d.acted = id;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var t: Toaster = .init(std.testing.allocator, .{});
    defer t.deinit();
    var d: B = .{ .t = &t };
    var h = ui.Harness(Gui, *B).init(&g, &d, B.build, .{ .width = 800, .height = 600 });
    const tst = std.testing;
    const id = t.show(.{ .title = "已删除 3 个文件", .action = "撤销" });
    try h.frame();
    const alert = try h.get(.{ .component = "alert", .part = "root" });
    // 右下角：区域内边距 lg，通知贴着右边和底边（加上项的 xs 间距）
    try tst.expect(alert.box.x + alert.box.w > 800 - 30 and alert.box.x + alert.box.w <= 800);
    try tst.expect(alert.box.y + alert.box.h > 600 - 40 and alert.box.y + alert.box.h <= 600);
    try tst.expectEqual(ui.Color.surface, alert.node.props.look.background);
    // 点操作
    try h.click(.{ .component = "button", .text = "撤销" });
    try tst.expectEqual(@as(?Toaster.Id, id), d.acted);
    // 指针停在上面：过了 6 秒也还在
    try h.hover(.{ .component = "alert", .part = "root" });
    try h.advance(3);
    try h.advance(3);
    try tst.expectEqual(@as(usize, 1), h.count(.{ .component = "alert", .part = "root" }));
    // 移开、在空白处点一下（焦点还在“撤销”上时计时也暂停）：5 秒后到时关闭、离场后移除，关闭事件是 timeout
    try tst.expect(t.paused);
    h.pointer.x = 10;
    h.pointer.y = 10;
    h.pointer.down = true;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try h.frame();
    try tst.expect(!t.paused);
    try h.advance(5.1);
    try tst.expect(t.toasts.items[0].closing);
    try h.advance(0.3);
    try h.frame();
    try tst.expectEqual(@as(usize, 0), t.toasts.items.len);
    try tst.expectEqual(Reason.timeout, t.nextClosed().?.reason);
    // 同一个 key：只有一条，内容换成新的；loading 不自动消失
    _ = t.loading("正在导出", .{ .key = "export" });
    try h.advance(10);
    try tst.expectEqual(@as(usize, 1), t.toasts.items.len);
    _ = t.success("已导出", .{ .key = "export" });
    try h.frame();
    try tst.expectEqual(@as(usize, 1), t.toasts.items.len);
    try tst.expectEqualStrings("已导出", (try h.get(.{ .component = "alert", .part = "title" })).node.text);
    // max 3：再来四条，只显示最新的三条
    for (0..4) |_| _ = t.info("新消息", .{});
    try h.frame();
    try tst.expectEqual(@as(usize, 3), h.count(.{ .component = "alert", .part = "root" }));
    // 全部关闭
    t.dismiss(null);
    try h.frame();
    try h.advance(0.3);
    try h.frame();
    try tst.expectEqual(@as(usize, 0), t.toasts.items.len);
}
