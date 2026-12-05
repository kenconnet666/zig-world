//! 日志查看器：运行日志、构建输出、服务端的日志流。十万行也只建看得见的行；按级别过滤、搜索（命中处高亮）、按行选中复制、跟随最新。
//! 没有 vue-tsx-pro 对应（自己定的形状，参照 VS Code 的输出面板、Chrome 开发者工具的控制台、Grafana 的日志面板）。
//!
//!   var logs: kit.log_view.State = .{};          // 调用方保留：过滤结果、选区、跟随、工具栏的开关
//!   defer logs.deinit(gpa);
//!   const r = g.logView("运行日志", &logs, lines.items, .{ .height_px = 480 });   // lines: []const kit.log_view.Line
//!   if (r.activated) |i| jumpTo(lines.items[i]);   // 双击一行
//!
//! - 行：行号（淡显、右对齐）、级别（等宽的英文缩写，按级别着色）、时间、来源、正文；等宽字体、字号 sm。
//!   错误行浅红底、警告行浅黄底，正文跟着变色（同开发者工具的控制台）。
//! - 数据只追加时每帧只扫新进来的行；行数变少（调用方清空、换了一批）整个重扫。换了内容而行数没变少时调 `State.reset`。
//! - 过滤：工具栏的级别开关（带各级行数）和搜索框（不分大小写的子串，查正文和来源，命中处 highlight 底色）。
//! - 跟随：停在底部时新行进来就滚到底；往上翻就停下，右下角出现“跳到最新”。
//! - 选中：点一行选中，Shift+点击扩展；有焦点时 ↑↓ 移动（Shift 扩展）、PageUp / PageDown 翻页、Home / End、
//!   Ctrl+A 全选（过滤后留下的行）、Ctrl+C 复制（每行“时间 级别 [来源] 正文”）、Esc 取消。
//!   选区记的是原数组的下标范围：过滤变了还是那几行，复制只复制留下的。
//! - 打开一行：双击（或有焦点时 Enter）在返回值的 activated 里（运行输出拿来跳到 `路径:行:列`）。
//! - 折行（工具栏的开关或 wrap）：长行折成多行，列表按实际高度测量；不折时一行一格，超出的截断。
//!
//! 自己定的：按行选中而不是任意文字选区（内核还没有静态文字的选区，见 components.md 的 text.selectable；
//! 日志按行复制也更常用）；级别缩写不翻译（TRACE / DEBUG / INFO / WARN / ERROR，同日志文件里的写法）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const virtual_list = @import("../data/virtual_list.zig");
const copy_button = @import("../base/copy_button.zig");

pub const Part = enum {
    root,
    toolbar,
    /// 工具栏末尾的“留下 / 总共”行数
    count,
    /// 列表和“跳到最新”的外框
    body,
    line,
    number,
    level,
    time,
    source,
    message,
    /// 正文里没命中搜索的片段
    text,
    /// 命中搜索的片段
    match,
    /// 没有日志、全被过滤掉时的说明
    empty,
    /// 往上翻后出现的“跳到最新”
    latest,
    pub const component = "log_view";
};

pub const Level = enum {
    trace,
    debug,
    info,
    warn,
    @"error",

    /// 行里显示的缩写（同日志文件里的写法）
    pub fn code(l: Level) []const u8 {
        return switch (l) {
            .trace => "TRACE",
            .debug => "DEBUG",
            .info => "INFO",
            .warn => "WARN",
            .@"error" => "ERROR",
        };
    }
};

/// 一行日志：文字借用调用方的，这一帧里要一直有效
pub const Line = struct {
    level: Level = .info,
    /// 时间（调用方格式化好的，如 "12:03:41.207"）；空串不显示
    time: []const u8 = "",
    /// 来源（模块、服务名）；空串不显示
    source: []const u8 = "",
    text: []const u8,
};

pub const Look = struct { wrap: bool = false };

pub const Own = struct {
    /// 列表区的高度（逻辑像素）；不写时填满父元素（父元素要有确定的高度）
    height_px: ?f32 = null,
    /// 不折行时每行的高度（逻辑像素）
    row_height: ?f32 = null,
    /// 一开始折不折行（之后工具栏的开关说了算）
    wrap: ?bool = null,
    /// 一开始跟随最新（停在底部）
    follow: ?bool = null,
    /// 顶部的级别开关、搜索框、行数和复制、折行按钮
    toolbar: ?bool = null,
    /// 显示行号
    line_numbers: ?bool = null,
};

pub const docs = .{
    .height_px = "列表区的高度（逻辑像素）；不写时填满父元素（父元素要有确定的高度）",
    .row_height = "不折行时每行的高度（逻辑像素），默认 22",
    .wrap = "一开始折不折行，默认 false；之后由工具栏的“自动换行”开关决定",
    .follow = "一开始跟随最新（停在底部、新行进来就滚到底），默认 true",
    .toolbar = "顶部的级别开关、搜索框、行数、复制和折行按钮，默认 true",
    .line_numbers = "显示行号（原数组里的序号，从 1 开始），默认 true",
};

pub const sub = .{ .latest = @import("../base/button.zig") };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .xs, .min_width = .none } },
        .toolbar = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .wrap = .on } },
        .count = .{ .layout = .{ .shrink = .off, .padding = .{ .x = .xs } }, .look = .{ .foreground = .text_muted }, .text = .{ .size = .sm } },
        // 外框同代码块：表面色、细描边、圆角 md；里面等宽、字号 sm、不折行
        .body = .{
            .layout = .{ .direction = .column, .min_width = .none, .min_height = .none, .overflow = .clip },
            .look = .{ .background = .surface, .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .md } },
            .text = .{ .family = .mono, .size = .sm, .line_height = .normal, .wrap = .off },
        },
        .line = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .width = .fill, .padding = .{ .x = .sm }, .min_width = .none, .overflow = .clip }, .input = .{ .cursor = .default } },
        .number = .{ .layout = .{ .shrink = .off }, .look = .{ .foreground = .text_muted }, .text = .{ .@"align" = .end } },
        .level = .{ .layout = .{ .shrink = .off }, .text = .{ .weight = .medium }, .raw = .{ .width_em = 3.25 } },
        .time = .{ .layout = .{ .shrink = .off }, .look = .{ .foreground = .text_muted } },
        .source = .{ .layout = .{ .shrink = .off }, .look = .{ .foreground = .code_function } },
        .message = .{ .layout = .{ .direction = .row, .grow = .on, .min_width = .none, .overflow = .clip } },
        .text = .{ .layout = .{ .shrink = .off } },
        .match = .{ .layout = .{ .shrink = .off }, .look = .{ .background = .highlight, .radius = .{ .all = .xs } } },
        // 说明在整块中间
        .empty = .{ .layout = .{ .padding = .{ .all = .lg } }, .look = .{ .foreground = .text_muted }, .text = .{ .family = .ui, .@"align" = .center } },
        // 贴右下角（同聊天窗口的“回到底部”）
        .latest = .{ .layout = .{ .position = .absolute, .inset = .{ .right = .md, .bottom = .md } }, .text = .{ .family = .ui } },
    },
    .variants = .{
        // 折行：各列顶对齐，正文是一段（片段跨行折）
        .wrap = .{ .@"true" = .{
            .line = .{ .layout = .{ .align_items = .start, .padding = .{ .y = .xxs } } },
            .message = .{ .layout = .{ .inline_flow = .on }, .text = .{ .wrap = .on } },
            .text = .{ .layout = .{ .shrink = .on } },
        } },
    },
};

const Self = @This();
const Shown = std.ArrayList(u32);

/// 调用方保留的状态：过滤结果、选区、跟随，和工具栏上的级别开关、搜索词、折行开关
pub const State = struct {
    /// 过滤后留下的行在原数组里的下标（升序）
    shown: Shown = .empty,
    /// 原数组扫到了哪里（只追加时从这里接着扫）
    scanned: usize = 0,
    /// 级别开关和搜索词的指纹：变了整个重扫
    filter_key: u64 = 0,
    /// 各级别的行数（不看过滤）
    counts: std.EnumArray(Level, u32) = .initFill(0),
    /// 工具栏的级别开关
    show: std.EnumArray(Level, bool) = .initFill(true),
    query: std.ArrayList(u8) = .empty,
    /// 选区的两头（原数组下标）：anchor 是 Shift 扩展的起点，caret 是键盘移动的那头
    anchor: ?u32 = null,
    caret: ?u32 = null,
    /// 停在底部：新行进来时滚到底
    follow: bool = true,
    /// 下一帧滚到底（跟随时来了新行、点了“跳到最新”）
    to_bottom: bool = false,
    /// 刚请求滚到底，还没到：这期间不按滚动位置改 follow
    pinning: bool = false,
    /// 折行；null 时按 wrap 参数
    wrap: ?bool = null,
    started: bool = false,
    /// 折行时按实际高度测量的列表（键是原数组下标）
    model: virtual_list.MeasuredState = .{},
    keys: std.ArrayList(u64) = .empty,
    model_stale: bool = true,
    /// 上一帧列表的 id（读滚动位置、焦点）
    list_id: u64 = 0,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.shown.deinit(gpa);
        s.query.deinit(gpa);
        s.model.deinit(gpa);
        s.keys.deinit(gpa);
        s.* = .{};
    }

    /// 换了一批内容（不是追加）且行数没变少时调：下一帧整个重扫，清掉选区
    pub fn reset(s: *State) void {
        s.scanned = std.math.maxInt(usize);
        s.anchor = null;
        s.caret = null;
    }

    /// 选中的原数组下标范围（含两头）
    pub fn selection(s: *const State) ?struct { first: u32, last: u32 } {
        const a = s.anchor orelse return null;
        const c = s.caret orelse a;
        return .{ .first = @min(a, c), .last = @max(a, c) };
    }

    fn selected(s: *const State, i: u32) bool {
        const r = s.selection() orelse return false;
        return i >= r.first and i <= r.last;
    }

    fn filterKey(s: *const State) u64 {
        var h = std.hash.Wyhash.init(0x109);
        for (s.show.values) |on| h.update(&.{@intFromBool(on)});
        h.update(s.query.items);
        return h.final();
    }

    fn accepts(s: *const State, l: Line) bool {
        if (!s.show.get(l.level)) return false;
        const q = s.query.items;
        if (q.len == 0) return true;
        return std.ascii.findIgnoreCase(l.text, q) != null or std.ascii.findIgnoreCase(l.source, q) != null;
    }

    /// 接着扫新进来的行（过滤条件变了、行数变少时从头扫）；返回留下的行有没有变
    fn sync(s: *State, gpa: std.mem.Allocator, lines: []const Line) bool {
        const key = s.filterKey();
        var changed = false;
        if (lines.len < s.scanned or key != s.filter_key) {
            if (lines.len < s.scanned) {
                s.anchor = null;
                s.caret = null;
            }
            s.shown.clearRetainingCapacity();
            s.counts = .initFill(0);
            s.scanned = 0;
            s.filter_key = key;
            changed = true;
        }
        if (s.scanned < lines.len) {
            for (lines[s.scanned..], s.scanned..) |l, i| {
                s.counts.getPtr(l.level).* += 1;
                if (s.accepts(l)) s.shown.append(gpa, @intCast(i)) catch @panic("OOM");
            }
            s.scanned = lines.len;
            changed = true;
        }
        if (changed) s.model_stale = true;
        return changed;
    }

    /// 原数组下标 i 在留下的行里的位置（i 被过滤掉时是它后面的第一行）
    fn positionOf(s: *const State, i: u32) usize {
        var lo: usize = 0;
        var hi: usize = s.shown.items.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (s.shown.items[mid] < i) lo = mid + 1 else hi = mid;
        }
        return lo;
    }

    /// 选中的行连成复制的文字：每行“时间 级别 [来源] 正文”，只含留下的行
    fn copyText(s: *const State, a: std.mem.Allocator, lines: []const Line) []const u8 {
        const r = s.selection() orelse return "";
        var out: std.ArrayList(u8) = .empty;
        var k = s.positionOf(r.first);
        while (k < s.shown.items.len and s.shown.items[k] <= r.last) : (k += 1) {
            const l = lines[s.shown.items[k]];
            if (out.items.len > 0) out.append(a, '\n') catch @panic("OOM");
            if (l.time.len > 0) out.print(a, "{s} ", .{l.time}) catch @panic("OOM");
            out.print(a, "{s} ", .{l.level.code()}) catch @panic("OOM");
            if (l.source.len > 0) out.print(a, "[{s}] ", .{l.source}) catch @panic("OOM");
            out.appendSlice(a, l.text) catch @panic("OOM");
        }
        return out.items;
    }
};

/// 工具栏的复制按钮：点了才拼文字
const CopySelection = struct {
    s: *const State,
    lines: []const Line,
    a: std.mem.Allocator,
    pub fn read(c: CopySelection, _: copy_button.Phase) error{}!?[]const u8 {
        return c.s.copyText(c.a, c.lines);
    }
};

const level_msgs = std.EnumArray(Level, kit.Msg).init(.{ .trace = .log_trace, .debug = .log_debug, .info = .log_info, .warn = .log_warn, .@"error" = .log_error });

fn levelColor(l: Level) ui.Color {
    return switch (l) {
        .trace, .debug => .text_muted,
        .info => .info_text,
        .warn => .warning_text,
        .@"error" => .danger_text,
    };
}

/// 这一帧的结果
pub const Result = struct {
    /// 双击的行（或有焦点时按 Enter 的当前行）在 lines 里的下标：调用方拿来跳到日志里写的位置（同 IDEA 控制台的链接）
    activated: ?usize = null,
};

pub fn logView(g: *Gui, label: []const u8, s: *State, lines: []const Line, o: Props) Result {
    var res: Result = .{};
    build(g, label, s, lines, o, &res);
    return res;
}

fn build(g: *Gui, label: []const u8, s: *State, lines: []const Line, o: Props, res: *Result) void {
    const m = g.resolve(@This(), o);
    const gpa = g.core.gpa;
    if (!s.started) {
        s.started = true;
        s.follow = m.follow orelse true;
        s.to_bottom = s.follow;
    }
    const wrap = s.wrap orelse (m.wrap orelse false);
    const el = g.open(@This(), "", &m, g.recipeParts(@TypeOf(recipe), &recipe, .{ .wrap = wrap }));
    defer el.close();
    if (m.height_px == null) el.patchRoot(&.{ .layout = .{ .height = .fill } });

    // ─── 工具栏：先扫新进来的行（行数是这一帧的），级别开关、搜索词这一帧改了就再扫一遍 ───
    var appended = s.sync(gpa, lines);
    if (m.toolbar orelse true) {
        toolbar(g, el, s, lines, wrap);
        if (s.sync(gpa, lines)) appended = true;
    }
    const count = s.shown.items.len;

    // 跟随：按上一帧的滚动位置，停在底部就跟随，往上翻了就停
    const scale = g.core.media.scale;
    var scrollable = false;
    if (g.core.scrollState(s.list_id)) |st| {
        scrollable = st.max[1] > 0.5;
        const at_bottom = st.max[1] - st.offset[1] <= 2 * scale;
        if (s.pinning) {
            if (at_bottom) s.pinning = false;
        } else s.follow = at_bottom;
    }
    if (appended and s.follow) s.to_bottom = true;

    _ = g.core.key(0xB0D7);
    const body = el.child(.body, "");
    defer body.close();
    if (m.height_px) |h| body.patchRoot(&.{ .raw = .{ .height_px = h } }) else body.patchRoot(&.{ .layout = .{ .grow = .on } });
    if (count == 0) {
        s.list_id = 0;
        body.patchRoot(&.{ .layout = .{ .justify = .center } });
        body.leaf(.empty, g.t(if (lines.len == 0) .log_empty else .log_no_match));
        return;
    }

    const row_h = blk: {
        const h = m.row_height orelse 22;
        break :blk if (std.math.isFinite(h) and h > 0) h else 22;
    };
    if (wrap and s.model_stale) {
        s.keys.resize(gpa, count) catch @panic("OOM");
        for (s.keys.items, s.shown.items) |*k, i| k.* = i;
        s.model.replace(gpa, s.keys.items, row_h) catch @panic("OOM");
        s.model_stale = false;
    }
    // 列表自己不接方向键滚动（方向键移动选中的行），焦点和焦点环在这里给
    _ = g.core.key(0x1157);
    const list_props: virtual_list.Props = .{ .row_height = row_h, .viewport = m.height_px orelse 384, .input = .{ .focusable = .off } };
    var list = if (wrap) g.measuredVirtualList(label, &s.model, list_props) else g.virtualList(label, count, list_props);
    list.el.patchRoot(&.{ .input = .{ .focusable = .on }, .look = .{ .ring_place = .inset }, .states = .{ .focus = .{ .ring = .accent } } });
    s.list_id = list.el.id();
    keyboard(g, s, &list, lines, row_h);
    if (g.input().focused == list.el.id() and g.input().enter) if (s.caret) |c| {
        res.activated = c;
    };
    if (s.to_bottom) {
        _ = list.scrollToIndex(count - 1, .end);
        s.to_bottom = false;
        s.pinning = true;
        s.follow = true;
    }

    const numbers = m.line_numbers orelse true;
    const digits: f32 = @floatFromInt(std.fmt.count("{d}", .{lines.len}));
    const clicked = g.input().clicked;
    while (list.next()) |row| {
        defer row.end();
        const i = s.shown.items[row.index];
        const l = lines[i];
        const sel = s.selected(i);
        var d: ui.KitDiv = .{ .a11y = .{ .selected = if (sel) .yes else .no } };
        if (!wrap) d.layout.height = .fill;
        if (sel) {
            d.look.background = .selection;
        } else switch (l.level) {
            .@"error" => d.look.background = .danger_soft,
            .warn => d.look.background = .warning_soft,
            else => d.states.hover.background = .fill_hover,
        }
        // id 按原数组下标算：滚动、追加、过滤时同一行的 id 不变（点击按上一帧的 id 对）
        _ = g.core.key(@as(u64, i) + 1);
        const line = el.childWith(.line, l.text, &d);
        defer line.close();
        if (clicked != 0 and clicked == line.id() and g.input().click_count == 2) res.activated = i;
        if (clicked != 0 and clicked == line.id()) {
            if (g.input().shift and s.anchor != null) s.caret = i else {
                s.anchor = i;
                s.caret = i;
            }
            s.follow = false;
            g.core.wakeAt(g.input().time);
        }
        if (numbers) line.leafWith(.number, g.core.fmt("{d}", .{i + 1}), &.{ .raw = .{ .width_em = digits * 0.6 + 0.2 } });
        line.leafWith(.level, l.level.code(), &.{ .look = .{ .foreground = levelColor(l.level) } });
        if (l.time.len > 0) line.leaf(.time, l.time);
        if (l.source.len > 0) line.leaf(.source, l.source);
        const tone: ui.Color = switch (l.level) {
            .@"error" => .danger_text,
            .warn => .warning_text,
            else => .unset,
        };
        message(line, l.text, s.query.items, tone, wrap);
    }
    list.end();

    // ─── 往上翻了：右下角“跳到最新” ───
    if (!s.follow and scrollable) {
        _ = g.core.key(0x1A7E);
        if (g.button(g.t(.log_latest), body.sub(.latest, .{ .size = .sm, .variant = .solid, .icon = &kit.lucide.arrow_down_to_line })).clicked) {
            s.to_bottom = true;
            g.core.wakeAt(g.input().time);
        }
    }
}

/// 正文：搜索词的命中处单独一段（highlight 底色）；不折行时最后一段截断
fn message(line: ui.El(Self), text: []const u8, query: []const u8, tone: ui.Color, wrap: bool) void {
    const msg = line.childWith(.message, "", &.{ .look = .{ .foreground = tone } });
    defer msg.close();
    const last: ui.KitDiv = if (wrap) .{} else .{ .layout = .{ .shrink = .on, .min_width = .none }, .text = .{ .truncate = .on } };
    if (query.len == 0) return msg.leafWith(.text, text, &last);
    var at: usize = 0;
    var hits: usize = 0;
    // 一行最多标 32 处（再多也看不过来）
    while (hits < 32) : (hits += 1) {
        const k = std.ascii.findIgnoreCasePos(text, at, query) orelse break;
        if (k > at) msg.leaf(.text, text[at..k]);
        msg.leaf(.match, text[k..][0..query.len]);
        at = k + query.len;
    }
    if (at < text.len) msg.leafWith(.text, text[at..], &last);
}

fn toolbar(g: *Gui, el: ui.El(Self), s: *State, lines: []const Line, wrap: bool) void {
    _ = g.core.key(0x7001);
    const bar = el.child(.toolbar, "");
    defer bar.close();
    {
        var grp = g.toggleGroup(g.t(.log_levels), .{ .size = .sm });
        defer grp.end();
        for (std.enums.values(Level)) |lv| {
            _ = g.core.key(0x1E7E1 + @as(u64, @intFromEnum(lv)));
            _ = grp.toggle(g.core.fmt("{s} {d}", .{ g.t(level_msgs.get(lv)), s.counts.get(lv) }), s.show.getPtr(lv), .{});
        }
    }
    _ = g.core.key(0x5EA);
    _ = g.searchField(&s.query, .{ .size = .sm, .placeholder = g.t(.log_search), .a11y = .{ .label = g.t(.log_search) }, .raw = .{ .grow = 1, .width_em = 12 }, .layout = .{ .min_width = .none } });
    bar.leaf(.count, g.tf(.log_shown, &.{ g.core.fmt("{d}", .{s.shown.items.len}), g.core.fmt("{d}", .{lines.len}) }));
    {
        var grp = g.toggleGroup(g.t(.log_wrap), .{ .size = .sm });
        defer grp.end();
        var on = wrap;
        _ = grp.toggle(g.t(.log_wrap), &on, .{ .icon = &kit.lucide.text_wrap, .icon_only = true });
        if (on != wrap) {
            s.wrap = on;
            s.model_stale = true;
        }
    }
    const r = copy_button.copyButtonWith(g, CopySelection{ .s = s, .lines = lines, .a = g.core.arena() }, .{ .label = g.t(.log_copy), .button = .{ .size = .sm, .disabled = s.anchor == null } }).response;
    g.tooltip(r, g.t(.log_copy), .{});
}

/// 有焦点时的键盘：↑↓ / 翻页 / Home / End 移动选中的行（Shift 扩展），Ctrl+A 全选，Ctrl+C 复制，Esc 取消
fn keyboard(g: *Gui, s: *State, list: *virtual_list.VirtualList, lines: []const Line, row_h: f32) void {
    const in = g.input();
    const count = s.shown.items.len;
    const id = list.el.id();
    if (s.anchor != null and in.focused == id and g.core.takeEscape(id)) {
        s.anchor = null;
        s.caret = null;
        return;
    }
    if (in.focused != id) return;
    var target: ?usize = null;
    var shift = in.shift;
    const cur: ?usize = if (s.caret) |c| @min(s.positionOf(c), count - 1) else null;
    if (in.arrow[1] != 0) {
        target = if (cur) |c| (if (in.arrow[1] > 0) @min(c + 1, count - 1) else c -| 1) else if (in.arrow[1] > 0) 0 else count - 1;
    }
    if (in.page != 0) {
        const view = if (g.core.lastRect(id)) |r| r[3] / g.core.media.scale else 384;
        const per: usize = @max(1, @as(usize, @intFromFloat(view / row_h)) -| 1);
        const c = cur orelse 0;
        target = if (in.page > 0) @min(c + per, count - 1) else c -| per;
    }
    for (in.edits) |e| {
        if (e.shift) shift = true;
        switch (e.key) {
            .home => target = 0,
            .end => target = count - 1,
            .select_all => {
                s.anchor = s.shown.items[0];
                s.caret = s.shown.items[count - 1];
            },
            .copy => if (s.anchor != null) g.core.copyText(s.copyText(g.core.arena(), lines)),
            else => {},
        }
    }
    const t = target orelse return;
    const i = s.shown.items[t];
    if (shift and s.anchor != null) s.caret = i else {
        s.anchor = i;
        s.caret = i;
    }
    s.follow = false;
    s.pinning = false;
    _ = list.scrollToIndex(t, .nearest);
}

// ───────────── 测试 ─────────────

const testing = std.testing;

fn sampleLines(a: std.mem.Allocator, n: usize) ![]Line {
    const out = try a.alloc(Line, n);
    const msgs = [_][]const u8{ "订单服务健康检查通过", "支付回调重试第 2 次", "缓存命中率 97.4%", "库存同步超时，已放入重试队列", "用户 1024 登录成功" };
    for (out, 0..) |*l, i| l.* = .{
        .level = switch (i % 10) {
            0 => .@"error",
            1, 2 => .warn,
            3 => .debug,
            else => .info,
        },
        .time = "12:00:00",
        .source = if (i % 2 == 0) "order" else "pay",
        .text = msgs[i % msgs.len],
    };
    return out;
}

const TestData = struct {
    s: State = .{},
    lines: []const Line,
    o: Props = .{ .height_px = 220 },
    activated: ?usize = null,
    fn build(g: *Gui, d: *@This()) void {
        d.activated = g.logView("运行日志", &d.s, d.lines, d.o).activated;
    }
};

test "日志查看器：双击一行报告它的下标（单击只选中）" {
    const lines = try sampleLines(testing.allocator, 5);
    defer testing.allocator.free(lines);
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{ .lines = lines };
    defer d.s.deinit(testing.allocator);
    var h = ui.Harness(Gui, *TestData).init(&g, &d, TestData.build, .{ .width = 900, .height = 400 });
    for (0..3) |_| try h.frame();
    try h.click(.{ .component = "log_view", .part = "line", .nth = 2 });
    try testing.expectEqual(@as(?usize, null), d.activated);
    try h.advance(1);
    try h.doubleClick(.{ .component = "log_view", .part = "line", .nth = 2 });
    try testing.expectEqual(@as(?usize, 2), d.activated);
}

test "日志查看器：十万行只建看得见的行、一开始停在底部；按级别过滤和搜索只扫一次，追加时只扫新行" {
    const lines = try sampleLines(testing.allocator, 100_000);
    defer testing.allocator.free(lines);
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{ .lines = lines[0..99_990] };
    defer d.s.deinit(testing.allocator);
    var h = ui.Harness(Gui, *TestData).init(&g, &d, TestData.build, .{ .width = 900, .height = 400 });
    for (0..3) |_| try h.frame();
    const built = h.count(.{ .component = "log_view", .part = "line" });
    try testing.expect(built > 5 and built < 30);
    // 停在底部：最后一行（第 99990 行）建出来了
    _ = try h.get(.{ .component = "log_view", .part = "number", .text = "99990" });
    // 级别开关带行数；错误行浅红底、级别缩写红字
    _ = try h.get(.{ .component = "button", .text = "错误 9999" });
    const err_level = try h.get(.{ .component = "log_view", .part = "level", .text = "ERROR" });
    try testing.expectEqual(ui.Color.danger_text, err_level.node.props.look.foreground);
    // 追加 10 行：跟随着，滚到新的最后一行；只扫新进来的 10 行
    d.lines = lines;
    for (0..3) |_| try h.frame();
    try testing.expectEqual(@as(usize, 100_000), d.s.scanned);
    _ = try h.get(.{ .component = "log_view", .part = "number", .text = "100000" });
    _ = try h.get(.{ .component = "log_view", .part = "count", .text = "100000 / 100000 行" });
    // 关掉“信息”：留下错误、警告、调试（每 10 行 4 行）
    try h.click(.{ .component = "button", .text = "信息 60000" });
    for (0..2) |_| try h.frame();
    try testing.expectEqual(@as(usize, 40_000), d.s.shown.items.len);
    for (try h.all(.{ .component = "log_view", .part = "level" })) |lv| try testing.expect(!std.mem.eql(u8, lv.node.text, "INFO"));
    // 搜索“超时”（不分大小写的子串）：命中处单独一段
    try h.click(.{ .component = "text_field", .part = "input" });
    try h.typeText("超时");
    for (0..3) |_| try h.frame();
    const hits = try h.all(.{ .component = "log_view", .part = "match" });
    try testing.expect(hits.len > 0);
    try testing.expectEqualStrings("超时", hits[0].node.text);
    try testing.expectEqual(ui.Color.highlight, hits[0].node.props.look.background);
    for (d.s.shown.items) |i| try testing.expect(std.mem.find(u8, lines[i].text, "超时") != null);
}

test "日志查看器：点一行选中、Shift+↓ 扩展、↑ 移动、Ctrl+A 全选、Ctrl+C 复制；往上翻停止跟随、跳到最新" {
    const lines = try sampleLines(testing.allocator, 200);
    defer testing.allocator.free(lines);
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{ .lines = lines, .o = .{ .height_px = 220, .follow = false, .toolbar = false } };
    defer d.s.deinit(testing.allocator);
    var h = ui.Harness(Gui, *TestData).init(&g, &d, TestData.build, .{ .width = 900, .height = 400 });
    for (0..2) |_| try h.frame();
    // 不跟随：从第一行开始
    _ = try h.get(.{ .component = "log_view", .part = "number", .text = "1" });
    try h.click(.{ .component = "log_view", .part = "line", .nth = 1 });
    try h.frame();
    try testing.expectEqual(@as(?u32, 1), d.s.anchor);
    const sel = (try h.all(.{ .component = "log_view", .part = "line" }))[1];
    try testing.expectEqual(ui.Color.selection, sel.node.props.look.background);
    // ↓↓ 带 Shift：选到第 4 行（下标 3）
    try h.frameWith(.{ .arrow = .{ 0, 1 }, .edits = &.{.{ .key = .down, .shift = true }} });
    try h.frameWith(.{ .arrow = .{ 0, 1 }, .edits = &.{.{ .key = .down, .shift = true }} });
    try testing.expectEqual(@as(?u32, 3), d.s.caret);
    try h.frameWith(.{ .edits = &.{.{ .key = .copy }} });
    try testing.expectEqualStrings(
        "12:00:00 WARN [pay] 支付回调重试第 2 次\n12:00:00 WARN [order] 缓存命中率 97.4%\n12:00:00 DEBUG [pay] 库存同步超时，已放入重试队列",
        h.core().copy_request.?,
    );
    // 不带 Shift 的 ↑：只选第 3 行
    try h.press(.up);
    try testing.expectEqual(d.s.anchor, d.s.caret);
    try testing.expectEqual(@as(?u32, 2), d.s.caret);
    // Ctrl+A 全选，Esc 取消
    try h.press(.select_all);
    try testing.expectEqual(@as(?u32, 0), d.s.selection().?.first);
    try testing.expectEqual(@as(?u32, 199), d.s.selection().?.last);
    try h.press(.escape);
    try h.frame();
    try testing.expect(d.s.selection() == null);
    // End 到最后一行：滚到底，之后再往上翻就停止跟随、出现“跳到最新”
    try h.press(.end);
    for (0..2) |_| try h.frame();
    _ = try h.get(.{ .component = "log_view", .part = "number", .text = "200" });
    // 滚轮放在列表中间（第一行在视口上方的预建区里）
    try h.scroll(.{ .component = "virtual_list", .part = "root" }, -10);
    try h.advance(0.5);
    try h.frame();
    try testing.expect(!d.s.follow);
    try h.click(.{ .component = "button", .text = "跳到最新" });
    for (0..3) |_| try h.frame();
    try testing.expect(d.s.follow);
    _ = try h.get(.{ .component = "log_view", .part = "number", .text = "200" });
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "button", .text = "跳到最新" }));
}

test "日志查看器：跟随时每帧进来几行，看得见的行都排了版" {
    const lines = try sampleLines(testing.allocator, 300);
    defer testing.allocator.free(lines);
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{ .lines = lines[0..100], .o = .{ .height_px = 220, .toolbar = false } };
    defer d.s.deinit(testing.allocator);
    var h = ui.Harness(Gui, *TestData).init(&g, &d, TestData.build, .{ .width = 900, .height = 400 });
    for (0..2) |_| try h.frame();
    for (0..20) |k| {
        d.lines = lines[0 .. 100 + k * 4];
        try h.frame();
    }
    const body = try h.get(.{ .component = "log_view", .part = "body" });
    var visible: usize = 0;
    for (try h.all(.{ .component = "virtual_list", .part = "row" })) |row| {
        if (row.box.y + row.box.h <= body.box.y or row.box.y >= body.box.y + body.box.h) continue;
        visible += 1;
        // 行的第一个孩子是 log_view.line（先序紧跟着）
        const line = h.arranged.?.boxes[row.index + 1];
        try testing.expect(line.h > 0);
    }
    try testing.expect(visible >= 9);
}

test "日志查看器：折行时按实际高度排；没有日志、全被过滤掉时显示说明" {
    const long = [_]Line{
        .{ .text = "短的一行" },
        .{ .level = .@"error", .text = "很长的一行：连接池耗尽，等待 30 秒后重试，期间所有写请求都会排队，读请求走只读副本，监控面板上会看到延迟升高，请勿重启服务" },
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: TestData = .{ .lines = &long, .o = .{ .height_px = 220, .wrap = true, .toolbar = false } };
    defer d.s.deinit(testing.allocator);
    var h = ui.Harness(Gui, *TestData).init(&g, &d, TestData.build, .{ .width = 400, .height = 400 });
    for (0..3) |_| try h.frame();
    const rows = try h.all(.{ .component = "log_view", .part = "line" });
    try testing.expectEqual(@as(usize, 2), rows.len);
    try testing.expect(rows[1].box.h > rows[0].box.h * 1.8);
    d.lines = &.{};
    try h.frame();
    _ = try h.get(.{ .component = "log_view", .part = "empty", .text = "暂无日志" });
}
