//! 时限标记：按工作日算还剩几天、今天到期、超时几天，颜色随状态（超时 danger、今天到期与快到期 warning、还早 neutral、
//! 按时完成 success、超时完成 danger）。用在收件箱、待办、各种有时限的列表里。对照 vue-tsx-pro patterns/DeadlineBadge。
//!
//!   _ = g.deadlineBadge(.{ .due = "2026-10-23" }, .{});                                   截止日直接给
//!   _ = g.deadlineBadge(.{ .start = verified_on, .workdays = 10 }, .{});                 开始日加几个工作日
//!   _ = g.deadlineBadge(.{ .due = item.due, .done = item.completed_on }, .{ .size = .xs }); 完成了按完成那天算
//!
//! 日期是 ISO 字符串（YYYY-MM-DD，同对面）；写错或没有截止日时什么都不画。第二个参数是 Badge 的参数（样式、字号、形状），色调按状态定。
//! 工作日按范围里提供的 `WorkCalendar`（`g.provide(kit.WorkCalendar, cal)`，同对面 Provider 的 workCalendar：法定节假日与调休），
//! 没给时只按周末。“今天”默认是宿主给的本地日期（`Input.today`），业务以服务器的日期为准时传 `today`。
//! 指针停在上面显示截止日（同对面的 title），读屏把它作为描述念；标记不可交互，放在可点的表格行里不抢点击。
//!
//! 工作日的算法（同对面 utils/data/workdays，参考 date-fns 的 addBusinessDays / differenceInBusinessDays）也在这里：
//! `day` 解析日期、`WorkCalendar` 哪天上班、`addWorkdays` / `workdaysBetween`、`deadlineOf`。
//!
//! 和 vue-tsx-pro 的不同：时限和外观分成两个参数（对面未声明的属性落到 Badge 上）；截止日是描述（对面是给读屏的隐藏文字）。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const badge = @import("../base/badge.zig");

// ───────────── 日期与工作日 ─────────────

/// 日期：1970-01-01 起的天数（同 `Input.today`）
pub const Day = i32;

/// 年月日 → 天数（Howard Hinnant 的 days_from_civil，前后几千年都对）
pub fn fromCivil(year: i32, month: u8, d: u8) Day {
    const y = year - @intFromBool(month <= 2);
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const m: i32 = month;
    const doy = @divFloor(153 * (if (m > 2) m - 3 else m + 9) + 2, 5) + @as(i32, d) - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

pub const Civil = struct { year: i32, month: u8, day: u8 };

/// 天数 → 年月日
pub fn toCivil(z: Day) Civil {
    const n = z + 719468;
    const era = @divFloor(n, 146097);
    const doe = n - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d = doy - @divFloor(153 * mp + 2, 5) + 1;
    const m = if (mp < 10) mp + 3 else mp - 9;
    return .{ .year = yoe + era * 400 + @intFromBool(m <= 2), .month = @intCast(m), .day = @intCast(d) };
}

/// 星期几：0 周日 … 6 周六（1970-01-01 是周四）
pub fn weekday(d: Day) u3 {
    return @intCast(@mod(d + 4, 7));
}

/// 解析 ISO 日期（YYYY-MM-DD）；不是这个格式或没有这一天（2 月 30 日）时是 null
pub fn parse(iso: []const u8) ?Day {
    if (iso.len != 10 or iso[4] != '-' or iso[7] != '-') return null;
    const year = std.fmt.parseUnsigned(u16, iso[0..4], 10) catch return null;
    const month = std.fmt.parseUnsigned(u8, iso[5..7], 10) catch return null;
    const d = std.fmt.parseUnsigned(u8, iso[8..10], 10) catch return null;
    if (month < 1 or month > 12 or d < 1) return null;
    const leap = (year % 4 == 0 and year % 100 != 0) or year % 400 == 0;
    const days_in_month = [_]u8{ 31, if (leap) 29 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
    if (d > days_in_month[month - 1]) return null;
    return fromCivil(year, month, d);
}

/// 写在代码里的日期（节假日表这类）：写错是编程错误，编译期就报错
pub fn day(comptime iso: []const u8) Day {
    return comptime parse(iso) orelse @compileError("不是 ISO 日期：" ++ iso);
}

/// 写成 ISO 日期（公元 1～9999 年）
pub fn format(buf: *[10]u8, d: Day) []const u8 {
    const c = toCivil(d);
    return std.mem.print(buf, "{d:0>4}-{d:0>2}-{d:0>2}", .{ @as(u32, @intCast(std.math.clamp(c.year, 0, 9999))), c.month, c.day }) catch unreachable;
}

/// 工作日历：哪天上班。节假日每年发布一次，组件库不内置，应用把数据放进来（同对面 createWorkCalendar）：
///
///   const holidays: kit.WorkCalendar = .{
///       .holidays = &.{.{ day("2026-10-01"), day("2026-10-08") }},   // 放假（含两端；单日写两遍）
///       .workdays = &.{ day("2026-09-27"), day("2026-10-10") },       // 调休上班的周末
///   };
pub const WorkCalendar = struct {
    /// 休息的星期几（下标 0 周日 … 6 周六），默认周六、周日
    weekend: [7]bool = .{ true, false, false, false, false, false, true },
    /// 放假的日子：[开始, 结束]（含两端）
    holidays: []const [2]Day = &.{},
    /// 调休上班的日子（落在周末的补班）
    workdays: []const Day = &.{},

    /// 只按周末算：范围里没提供日历时用它
    pub const weekdays: WorkCalendar = .{};

    pub fn isWorkday(c: *const WorkCalendar, d: Day) bool {
        for (c.workdays) |w| if (w == d) return true;
        for (c.holidays) |r| if (d >= r[0] and d <= r[1]) return false;
        return !c.weekend[weekday(d)];
    }
};

/// from 之后到 to（含）有几个工作日：周五到下周一是 1；to 在 from 之前时为负（两端对调再取负，同 date-fns 的方向）
pub fn workdaysBetween(c: *const WorkCalendar, from: Day, to: Day) i32 {
    if (to < from) return -workdaysBetween(c, to, from);
    var count: i32 = 0;
    var d = from;
    while (d < to) {
        d += 1;
        count += @intFromBool(c.isWorkday(d));
    }
    return count;
}

/// 从 from 起数 count 个工作日后的那一天（count 为负往前数，为 0 时原样）
pub fn addWorkdays(c: *const WorkCalendar, from: Day, count: i32) Day {
    const step: i32 = if (count >= 0) 1 else -1;
    var d = from;
    var left = @abs(count);
    while (left > 0) {
        d += step;
        if (c.isWorkday(d)) left -= 1;
    }
    return d;
}

/// 时限的状态
pub const State = enum {
    /// 还早
    pending,
    /// 快到期：剩下的工作日不多于 soon
    soon,
    /// 今天到期
    due,
    /// 超期
    overdue,
    /// 已完成（按完成那天算剩余或超期）
    done,
};

pub const Deadline = struct {
    due: Day,
    /// 离截止还有几个工作日：截止当天为 0，超期为负；完成了按完成那天算
    remaining: i32,
    state: State,
};

/// 算时限的输入：截止日直接给，或开始日加几个工作日
pub const When = struct {
    due: ?Day = null,
    start: ?Day = null,
    workdays: ?i32 = null,
    done: ?Day = null,
    today: Day,
    soon: i32 = 2,
};

/// 算时限：截止日、还剩几个工作日、状态；既没有截止日也没有开始日 + 工作日时是 null
pub fn deadlineOf(c: *const WorkCalendar, w: When) ?Deadline {
    const due = w.due orelse if (w.start != null and w.workdays != null) addWorkdays(c, w.start.?, w.workdays.?) else return null;
    const at = w.done orelse w.today;
    const remaining = workdaysBetween(c, at, due);
    // 过没过期按日期比：周五截止、周六还没完成也算超期（虽然中间没有工作日）
    const state: State = if (w.done != null) .done else if (at > due) .overdue else if (at == due) .due else if (remaining <= w.soon) .soon else .pending;
    return .{ .due = due, .remaining = remaining, .state = state };
}

// ───────────── 组件 ─────────────

/// 时限（第一个参数）：日期都是 ISO 字符串
pub const Own = struct {
    /// 截止日；与 start + workdays 二选一
    due: ?[]const u8 = null,
    /// 开始日：截止日是它加 workdays 个工作日
    start: ?[]const u8 = null,
    /// 开始日之后几个工作日截止
    workdays: ?i32 = null,
    /// 完成的日期：完成了按完成那天算，显示按时或超时完成
    done: ?[]const u8 = null,
    /// 今天；不写按宿主给的本地日期
    today: ?[]const u8 = null,
    /// 剩下几个工作日以内算快到期
    soon: ?i32 = null,
    /// 工作日历；不写用范围里提供的（`g.provide(kit.WorkCalendar, …)`），都没有时只按周末
    calendar: ?*const WorkCalendar = null,
};

pub const docs = .{
    .due = "截止日（ISO 日期）；与 start + workdays 二选一，都没有时什么都不画",
    .start = "开始日（ISO 日期）：截止日是它加 workdays 个工作日",
    .workdays = "开始日之后几个工作日截止",
    .done = "完成的日期：完成了按完成那天算，显示按时或超时完成",
    .today = "今天（ISO 日期），默认按宿主给的本地日期；业务以服务器的日期为准时传它",
    .soon = "剩下几个工作日以内算快到期（warning），默认 2",
    .calendar = "工作日历（法定节假日与调休）；不写用范围里提供的 kit.WorkCalendar，都没有时只按周末",
};

fn tone(d: Deadline) badge.Tone {
    return switch (d.state) {
        .pending => .neutral,
        .soon, .due => .warning,
        .overdue => .danger,
        .done => if (d.remaining < 0) .danger else .success,
    };
}

/// 标记的文字（同对面 patterns 的 deadline* 文案）
pub fn label(g: *Gui, d: Deadline) []const u8 {
    const n = @abs(d.remaining);
    const count = g.core.fmt("{d}", .{n});
    return switch (d.state) {
        .overdue => if (n == 0) g.t(.deadline_overdue_today) else g.tf(if (n == 1) .deadline_overdue_one else .deadline_overdue, &.{count}),
        .due => g.t(.deadline_due),
        .done => if (d.remaining < 0) g.tf(if (n == 1) .deadline_done_late_one else .deadline_done_late, &.{count}) else g.t(.deadline_done),
        .pending, .soon => g.tf(if (n == 1) .deadline_remaining_one else .deadline_remaining, &.{count}),
    };
}

/// 按工作日算的时限标记；o 是 Badge 的参数（色调按状态定，写了也不用）。
/// 没有截止日、日期写错或不知道今天时不画，返回 null
pub fn deadlineBadge(g: *Gui, w: Own, o: badge.Props) ?ui.Response {
    const cal: *const WorkCalendar = w.calendar orelse g.core.inject(WorkCalendar) orelse &WorkCalendar.weekdays;
    const today = if (w.today) |s| parse(s) orelse return null else g.input().today orelse return null;
    const d = deadlineOf(cal, .{
        .due = if (w.due) |s| parse(s) orelse return null else null,
        .start = if (w.start) |s| parse(s) orelse return null else null,
        .workdays = w.workdays,
        .done = if (w.done) |s| parse(s) orelse return null else null,
        .today = today,
        .soon = w.soon orelse 2,
    }) orelse return null;
    var p = o;
    p.tone = tone(d);
    var r = badge.badge(g, label(g, d), p);
    // 指针停在标记上显示截止日（同对面的 title），读屏把它作描述；标记不可交互，按子树里有没有指针算悬停
    r.over = r.over or g.core.hoverWithin(r.id);
    var buf: [10]u8 = undefined;
    g.tooltip(r, g.tf(.deadline_on, &.{format(&buf, d.due)}), .{});
    return r;
}

test "工作日：日期换算、星期几；开始日加工作日跳过周末和节假日、调休补班算上班" {
    const t = std.testing;
    try t.expectEqual(@as(Day, 0), day("1970-01-01"));
    try t.expectEqual(@as(u3, 3), weekday(day("2026-10-21")));
    try t.expectEqual(Civil{ .year = 2024, .month = 2, .day = 29 }, toCivil(day("2024-02-29")));
    try t.expect(parse("2026-02-29") == null);
    try t.expect(parse("2026-1-01") == null);
    var buf: [10]u8 = undefined;
    try t.expectEqualStrings("1999-12-31", format(&buf, day("1999-12-31")));
    const w = &WorkCalendar.weekdays;
    // 周五开始，加 2 个工作日是下周二；周五到下周一是 1，反过来是 -1
    try t.expectEqual(day("2026-10-20"), addWorkdays(w, day("2026-10-16"), 2));
    try t.expectEqual(@as(i32, 1), workdaysBetween(w, day("2026-10-16"), day("2026-10-19")));
    try t.expectEqual(@as(i32, -1), workdaysBetween(w, day("2026-10-19"), day("2026-10-16")));
    // 国庆：10-01～10-08 放假，09-27（周日）、10-10（周六）补班
    const national: WorkCalendar = .{ .holidays = &.{.{ day("2026-10-01"), day("2026-10-08") }}, .workdays = &.{ day("2026-09-27"), day("2026-10-10") } };
    try t.expectEqual(day("2026-10-09"), addWorkdays(&national, day("2026-09-28"), 3));
    try t.expectEqual(day("2026-10-12"), addWorkdays(&national, day("2026-09-28"), 5));
    try t.expectEqual(day("2026-09-30"), addWorkdays(w, day("2026-09-28"), 2));
}

test "时限标记：还早、快到期、今天到期、超时、完成的文字和色调；悬停显示截止日；不知道今天时不画；范围里的工作日历" {
    const D = struct {
        fn build(g: *Gui, _: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .align_items = .start, .gap = .sm }, .raw = .{ .padding_px = .{ 60, 20, 20, 20 } } });
            defer col.end();
            const today = "2026-10-21";
            _ = g.deadlineBadge(.{ .due = "2026-10-30", .today = today }, .{});
            _ = g.deadlineBadge(.{ .due = "2026-10-23", .today = today }, .{});
            _ = g.deadlineBadge(.{ .due = today, .today = today }, .{});
            _ = g.deadlineBadge(.{ .due = "2026-10-16", .today = today }, .{});
            _ = g.deadlineBadge(.{ .due = "2026-10-20", .done = "2026-10-19", .today = today }, .{});
            _ = g.deadlineBadge(.{ .due = "2026-10-16", .done = "2026-10-20", .today = today }, .{});
            // 不知道今天（无头没有宿主的日期）、没有截止日：不画
            _ = g.deadlineBadge(.{ .due = "2026-10-30" }, .{});
            _ = g.deadlineBadge(.{ .today = today }, .{});
            // 10-22、10-23 放假：到 10-26 只剩 1 个工作日
            g.provide(WorkCalendar, .{ .holidays = &.{.{ day("2026-10-22"), day("2026-10-23") }} });
            _ = g.deadlineBadge(.{ .due = "2026-10-26", .today = today }, .{});
        }
    };
    const t = std.testing;
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 500 });
    try h.frame();
    const all = try h.all(.{ .component = "badge", .part = "root" });
    try t.expectEqual(@as(usize, 7), all.len);
    const expect = [_]struct { []const u8, ui.Color }{
        .{ "剩 7 个工作日", .neutral_soft },
        .{ "剩 2 个工作日", .warning_soft },
        .{ "今天到期", .warning_soft },
        .{ "超时 3 个工作日", .danger_soft },
        .{ "按时完成", .success_soft },
        .{ "超时 2 个工作日完成", .danger_soft },
        .{ "剩 1 个工作日", .warning_soft },
    };
    for (all, expect) |b, e| {
        try t.expectEqualStrings(e[0], b.node.text);
        try t.expectEqual(e[1], b.node.props.look.background);
    }
    // 截止日是读屏的描述；指针停在文字上（标记不可交互）过 0.5 秒显示提示
    try t.expectEqualStrings("截止 2026-10-16", all[3].node.props.a11y.description.?);
    try t.expectEqual(@as(usize, 0), h.count(.{ .component = "tooltip" }));
    try h.hover(.{ .component = "badge", .part = "label", .text = "超时 3 个工作日" });
    try h.advance(0.6);
    _ = try h.get(.{ .component = "tooltip", .text = "截止 2026-10-16" });
    // 宿主给了今天：没写 today 的那个也画出来
    h.today = day("2026-10-21");
    try h.frame();
    try t.expectEqual(@as(usize, 8), h.count(.{ .component = "badge", .part = "root" }));
}
