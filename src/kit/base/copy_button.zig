//! 复制按钮：点击时取值，平台写入后才显示结果。调用方可传现成的文字，或传带 read 方法的取值器。
//! read(.start) 在这次点击调用；返回 null 时显示加载态，后续帧 read(.poll)；返回文字或错误时结束。
const std = @import("std");
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;
const button = @import("button.zig");
const lucide = @import("lucide.zig");

pub const copied_seconds = 2.0;
pub const Props = button.Props;
pub const Own = struct { label: ?[]const u8 = null };
pub const Phase = enum { start, poll };
pub const Outcome = union(enum) { copied, write_failed: ui.Core.CopyFailure, read_failed: anyerror };
pub const Result = struct { response: ui.Response, completed: ?Outcome };
pub const Options = struct { label: ?[]const u8 = null, timeout: f64 = copied_seconds, button: Props = .{} };

const State = struct {
    reading: bool = false,
    receipt: ?ui.Core.CopyResult = null,
    feedback: ?enum { copied, failed } = null,
    until: f64 = 0,
};

const Text = struct {
    value: []const u8,
    fn read(t: Text, _: Phase) error{}!?[]const u8 {
        return t.value;
    }
};

pub fn copyButton(g: *Gui, value: []const u8, o: Props) ui.Response {
    return copyButtonNamed(g, value, null, o);
}

pub fn copyButtonNamed(g: *Gui, value: []const u8, label: ?[]const u8, o: Props) ui.Response {
    return copyButtonWith(g, Text{ .value = value }, .{ .label = label, .button = o }).response;
}

/// source.read(phase) 返回 !?[]const u8；同一次请求只 start 一次。completed 只在收到结果的那一帧给出。
pub fn copyButtonWith(g: *Gui, source: anytype, o: Options) Result {
    const name = o.label orelse g.t(.copy);
    const id = g.core.scopeId(std.hash.Wyhash.hash(0xc0b1, name) ^ g.core.childCount());
    const s = g.state(State, id, .{});
    const now = g.input().time;
    var completed: ?Outcome = null;
    if (s.receipt) |result| {
        s.receipt = null;
        completed = switch (result) {
            .copied => .copied,
            .failed => |why| .{ .write_failed = why },
        };
        s.feedback = if (result == .copied) .copied else .failed;
        s.until = now + @max(0, o.timeout);
    }
    if (now >= s.until) s.feedback = null;
    const feedback: ?[]const u8 = if (s.feedback) |f| g.t(if (f == .copied) .copied else .copy_failed) else null;
    if (feedback != null) g.core.wakeAt(s.until);
    var props = o.button;
    if (s.reading) props.loading = true;
    const ok = if (s.feedback) |f| f == .copied else false;
    const icon = if (ok) &lucide.check else if (feedback != null) &lucide.circle_alert else &lucide.copy;
    const r = g.key(id).iconButton(feedback orelse name, icon, props);
    if (r.clicked or s.reading) {
        const phase: Phase = if (s.reading) .poll else .start;
        s.feedback = null;
        if (source.read(phase)) |maybe| {
            s.reading = maybe == null;
            if (maybe) |text| {
                g.core.copyTextTracked(text, &s.receipt);
            } else g.core.wakeAt(now + 1.0 / 60.0);
        } else |err| {
            s.reading = false;
            completed = .{ .read_failed = err };
            s.feedback = .failed;
            s.until = now + @max(0, o.timeout);
            g.core.wakeAt(now);
        }
    }
    // 状态区在按钮外，留在原处供 UIA 订阅；同一行的其他按钮不会因反馈出现而改变标识。
    const live = g.key(id).flex(.{
        .layout = .{ .position = .absolute, .overflow = .clip },
        .raw = .{ .width_px = 0, .height_px = 0 },
        .a11y = .{ .role = .status, .live = if (ok) .polite else .assertive, .label = feedback, .hidden = if (feedback == null) .on else .off },
    });
    live.end();
    return .{ .response = r, .completed = completed };
}

// ───────────── 测试 ─────────────

const kit = @import("../root.zig");
const testing = std.testing;

const Demo = struct {
    fn build(g: *Gui, _: *Demo) void {
        _ = g.copyButton("const x = 1;", .{});
    }
};

const test_theme: kit.Theme = .{};

test "按需复制：只在点击时启动，忽略重复点击、区分取值和写入失败，下一次可重试" {
    const Job = struct {
        starts: usize = 0,
        polls: usize = 0,
        response: ?Outcome = null,
        mode: enum { pending, ready, fail } = .pending,

        pub fn read(j: *@This(), phase: Phase) !?[]const u8 {
            if (phase == .start) j.starts += 1 else j.polls += 1;
            return switch (j.mode) {
                .pending => null,
                .ready => "完成的内容",
                .fail => error.ReadFailed,
            };
        }
        fn build(g: *Gui, j: *@This()) void {
            j.response = g.key(1).copyButtonWith(j, .{ .label = "复制全文" }).completed;
            _ = g.key(2).copyButtonNamed("其他文字", "复制另一段", .{});
        }
    };
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var job: Job = .{};
    var h = ui.Harness(Gui, *Job).init(&g, &job, Job.build, .{});
    try h.frame();
    const first: ui.Query = .{ .component = "button", .part = "root" };
    const id = (try h.get(first)).id();
    try testing.expectEqual(@as(usize, 0), job.starts);
    try h.click(first);
    try h.frame();
    try testing.expectEqual(ui.Switch.on, (try h.get(first)).node.props.a11y.busy);
    try h.click(first);
    try testing.expectEqual(@as(usize, 1), job.starts);
    try testing.expect(job.polls > 0);
    job.mode = .fail;
    try h.frame();
    try testing.expectEqual(error.ReadFailed, job.response.?.read_failed);
    try h.frame();
    try testing.expectEqualStrings("复制失败", (try h.get(.{ .role = .status })).node.props.a11y.label.?);
    try testing.expect(g.core.takeCopy() == null);
    try h.frame();
    try testing.expect(job.response == null);

    job.mode = .ready;
    try h.click(first);
    try testing.expectEqualStrings("完成的内容", g.core.takeCopy().?);
    g.core.finishCopy(error.ClipboardBusy);
    try h.frame();
    try testing.expectEqual(ui.Core.CopyFailure.unavailable, job.response.?.write_failed);
    try testing.expectEqual(id, (try h.get(first)).id());
    try testing.expectEqualStrings("复制另一段", (try h.get(.{ .component = "button", .part = "root", .nth = 1 })).node.props.a11y.label.?);
    try h.click(first);
    _ = g.core.takeCopy();
    g.core.finishCopy(null);
    try h.frame();
    try testing.expect(job.response.? == .copied);
    try testing.expectEqualStrings("已复制", (try h.get(first)).node.props.a11y.label.?);
    try h.advance(2.1);
    try testing.expectEqualStrings("复制全文", (try h.get(first)).node.props.a11y.label.?);
}

test "复制按钮：点了请求宿主复制、图标换成对勾、读屏名称换成已复制，2 秒后复原" {
    var g: Gui = .init(testing.allocator, &test_theme, &kit.zh_cn);
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    const q: ui.Query = .{ .component = "button", .part = "root" };
    try testing.expectEqualStrings("复制", (try h.get(q)).node.props.a11y.label.?);
    try h.click(q);
    try testing.expectEqualStrings("const x = 1;", g.core.copy_request.?);
    g.core.finishCopy(null);
    try h.advance(0.1);
    try testing.expectEqualStrings("已复制", (try h.get(q)).node.props.a11y.label.?);
    try testing.expect(g.core.wake_at != null);
    try h.advance(2.0);
    try testing.expectEqualStrings("复制", (try h.get(q)).node.props.a11y.label.?);
}
