//! Windows 窗口的测试：建一个隐藏窗口，往它投系统消息，看引擎线程收到的事件对不对；命令改窗口；唤醒和超时。
const std = @import("std");
const win = @import("win32.zig");
const root = @import("../root.zig");
const Window = @import("window.zig").Window;
const testing = std.testing;

fn hwndOf(w: *Window) win.HWND {
    return @ptrCast(w.raw().windows.hwnd);
}

/// 等事件（最多 2 秒），把这批事件拷出来（切片只活到下一次 poll）
fn collect(w: *Window, out: *std.ArrayList(root.Event), text: *std.ArrayList(u8), want: usize) !void {
    var tries: usize = 0;
    while (out.items.len < want and tries < 200) : (tries += 1) {
        root.waitEvents(10 * std.time.ns_per_ms);
        for (w.poll()) |e| {
            var copy = e;
            switch (e) {
                .text => |t| {
                    try text.appendSlice(testing.allocator, t);
                    copy = .{ .text = "" };
                },
                else => {},
            }
            try out.append(testing.allocator, copy);
        }
    }
}

test "窗口：投进去的键盘、文字（含代理对）、鼠标、关闭消息变成对应的事件" {
    const w = try Window.create(testing.allocator, .{ .title = "测试窗口", .visible = false, .logical_width = 320, .logical_height = 200 });
    defer w.destroy();
    try testing.expect(w.size().width > 0);
    // 窗口线程开了 OLE、注册了拖放接收方
    try testing.expect(w.drop_registered);
    const hwnd = hwndOf(w);
    _ = w.poll(); // 建窗口时的事件（尺寸、移动）不管

    // F5 按下（扫描码 0x3F；字母键会被 TranslateMessage 再翻成一条 WM_CHAR），文字 "a"、"中"、"😀"（代理对分两条），左键在 (10, 20) 按下松开，滚轮一格，关闭
    _ = win.PostMessageW(hwnd, win.WM_KEYDOWN, 0x74, 0x3F << 16);
    _ = win.PostMessageW(hwnd, win.WM_CHAR, 'a', 0);
    _ = win.PostMessageW(hwnd, win.WM_CHAR, 0x4E2D, 0);
    _ = win.PostMessageW(hwnd, win.WM_CHAR, 0xD83D, 0);
    _ = win.PostMessageW(hwnd, win.WM_CHAR, 0xDE00, 0);
    _ = win.PostMessageW(hwnd, win.WM_CHAR, 0x08, 0); // 退格：控制字符不出文字
    _ = win.PostMessageW(hwnd, win.WM_LBUTTONDOWN, 0, 10 | (20 << 16));
    _ = win.PostMessageW(hwnd, win.WM_LBUTTONUP, 0, 10 | (20 << 16));
    _ = win.PostMessageW(hwnd, win.WM_MOUSEWHEEL, @as(usize, @as(u16, @bitCast(@as(i16, -120)))) << 16, 0);
    _ = win.PostMessageW(hwnd, win.WM_CLOSE, 0, 0);

    var events: std.ArrayList(root.Event) = .empty;
    defer events.deinit(testing.allocator);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try collect(w, &events, &text, 8);

    var saw_key = false;
    var texts: usize = 0;
    var buttons: usize = 0;
    var saw_scroll = false;
    var saw_close = false;
    for (events.items) |e| switch (e) {
        .key => |k| if (k.key == .f5 and k.pressed and !k.repeat and k.scan == 0x3F) {
            saw_key = true;
        },
        .text => texts += 1,
        .pointer_button => |b| {
            try testing.expectEqual(root.PointerButton.left, b.button);
            try testing.expectEqual(@as(f32, 10), b.x);
            try testing.expectEqual(@as(f32, 20), b.y);
            buttons += 1;
        },
        .scroll => |s| {
            try testing.expectEqual(@as(f32, -1), s.lines[1]);
            saw_scroll = true;
        },
        .close_requested => saw_close = true,
        else => {},
    };
    try testing.expect(saw_key);
    try testing.expectEqual(3, texts);
    try testing.expectEqualStrings("a中😀", text.items);
    try testing.expectEqual(2, buttons);
    try testing.expect(saw_scroll);
    try testing.expect(saw_close);
    // 窗口没有因为 WM_CLOSE 自己关掉
    try testing.expect(w.hwnd.load(.acquire) != 0);
}

test "窗口：命令改尺寸发 resized、改最小尺寸、请求关闭发 close_requested" {
    const w = try Window.create(testing.allocator, .{ .visible = false, .logical_width = 300, .logical_height = 200 });
    defer w.destroy();
    _ = w.poll();
    w.setTitle("改过的标题");
    w.setSize(400, 250);
    w.requestClose();
    var events: std.ArrayList(root.Event) = .empty;
    defer events.deinit(testing.allocator);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try collect(w, &events, &text, 2);
    var resized: ?root.PhysicalSize = null;
    var closed = false;
    for (events.items) |e| switch (e) {
        .resized => |s| resized = s,
        .close_requested => closed = true,
        else => {},
    };
    const k = w.scaleFactor();
    try testing.expect(resized != null);
    try testing.expectApproxEqAbs(400 * k, @as(f32, @floatFromInt(resized.?.width)), 1);
    try testing.expectApproxEqAbs(250 * k, @as(f32, @floatFromInt(resized.?.height)), 1);
    try testing.expectEqual(resized.?.width, w.size().width);
    try testing.expect(closed);
}

test "无边框窗口：整个窗口都是客户区，命中测试按 setChrome 给的区域回答" {
    const w = try Window.create(testing.allocator, .{ .visible = false, .decorations = false, .logical_width = 400, .logical_height = 300 });
    defer w.destroy();
    const hwnd = hwndOf(w);
    var wr: win.RECT = .{};
    _ = win.GetWindowRect(hwnd, &wr);
    try testing.expectEqual(@as(i32, @intCast(w.size().width)), wr.right - wr.left);
    try testing.expectEqual(@as(i32, @intCast(w.size().height)), wr.bottom - wr.top);

    const width: f32 = @floatFromInt(w.size().width);
    w.setChrome(.{ .drag = &.{.{ .width = width - 60, .height = 40 }}, .maximize_button = .{ .x = width - 60, .width = 50, .height = 40 } });
    const at = struct {
        fn f(h: win.HWND, r: win.RECT, x: i32, y: i32) win.LRESULT {
            const sx: u16 = @bitCast(@as(i16, @intCast(r.left + x)));
            const sy: u16 = @bitCast(@as(i16, @intCast(r.top + y)));
            return win.SendMessageW(h, win.WM_NCHITTEST, 0, @as(win.LPARAM, sx) | (@as(win.LPARAM, sy) << 16));
        }
    }.f;
    const right: i32 = @intFromFloat(width);
    try testing.expectEqual(win.HTCAPTION, at(hwnd, wr, 100, 20));
    try testing.expectEqual(win.HTMAXBUTTON, at(hwnd, wr, right - 40, 20));
    try testing.expectEqual(win.HTCLIENT, at(hwnd, wr, 100, 150));
    try testing.expectEqual(win.HTTOPLEFT, at(hwnd, wr, 0, 0));
    try testing.expectEqual(win.HTRIGHT, at(hwnd, wr, right - 1, 150));
    // 改掉拖动区域后那里变回客户区
    w.setChrome(.{});
    try testing.expectEqual(win.HTCLIENT, at(hwnd, wr, 100, 20));
}

test "无边框最大化按钮：独立松开和拖出都取消，同一按钮按住与松开只触发一次" {
    const w = try Window.create(testing.allocator, .{ .decorations = false, .logical_width = 400, .logical_height = 300 });
    defer w.destroy();
    const hwnd = hwndOf(w);
    var window: win.RECT = .{};
    _ = win.GetWindowRect(hwnd, &window);
    w.setChrome(.{ .maximize_button = .{ .x = 100, .y = 30, .width = 60, .height = 45 } });
    const point = struct {
        fn at(x: i32, y: i32) win.LPARAM {
            const px: u16 = @bitCast(@as(i16, @intCast(x)));
            const py: u16 = @bitCast(@as(i16, @intCast(y)));
            return @as(win.LPARAM, px) | (@as(win.LPARAM, py) << 16);
        }
    }.at;
    const screen = point(window.left + 120, window.top + 50);
    _ = win.SendMessageW(hwnd, win.WM_NCLBUTTONUP, win.HTMAXBUTTON, screen);
    try testing.expectEqual(0, win.IsZoomed(hwnd));
    _ = win.SendMessageW(hwnd, win.WM_NCLBUTTONDOWN, win.HTMAXBUTTON, screen);
    _ = win.SendMessageW(hwnd, win.WM_LBUTTONUP, 0, point(200, 100));
    try testing.expectEqual(0, win.IsZoomed(hwnd));
    _ = win.SendMessageW(hwnd, win.WM_NCLBUTTONDOWN, win.HTMAXBUTTON, screen);
    _ = win.SendMessageW(hwnd, win.WM_CANCELMODE, 0, 0);
    _ = win.SendMessageW(hwnd, win.WM_NCLBUTTONUP, win.HTMAXBUTTON, screen);
    try testing.expectEqual(0, win.IsZoomed(hwnd));
    _ = win.SendMessageW(hwnd, win.WM_NCLBUTTONDOWN, win.HTMAXBUTTON, screen);
    _ = win.SendMessageW(hwnd, win.WM_LBUTTONUP, 0, point(120, 50));
    try testing.expect(win.IsZoomed(hwnd) != 0);
}

test "等待超时是亚毫秒精度（不按 15.6 ms 的时钟滴答取整）" {
    const io = testing.io;
    // 先把前面测试留下的唤醒清掉
    root.waitEvents(0);
    // 实测：要 2 ms 平均睡 2.3 ms（改之前 15.9 ms）；留余量给忙的机器
    var total: u64 = 0;
    for (0..10) |_| {
        const t0 = std.Io.Clock.awake.now(io);
        root.waitEvents(2 * std.time.ns_per_ms);
        total += @intCast(t0.untilNow(io, .awake).nanoseconds);
    }
    const avg = total / 10;
    try testing.expect(avg >= 2 * std.time.ns_per_ms);
    try testing.expect(avg < 6 * std.time.ns_per_ms);
}

test "唤醒：wake 叫醒等待、睡之前的唤醒不漏、没事睡满超时" {
    // 睡之前 wake：立刻返回
    root.wake();
    const io = testing.io;
    var t0 = std.Io.Clock.awake.now(io);
    root.waitEvents(5 * std.time.ns_per_s);
    try testing.expect(t0.untilNow(io, .awake).nanoseconds < std.time.ns_per_s);
    // 别的线程 wake
    const helper = try std.Thread.spawn(.{}, struct {
        fn run() void {
            std.Io.sleep(testing.io, .fromMilliseconds(50), .awake) catch {};
            root.wake();
        }
    }.run, .{});
    t0 = std.Io.Clock.awake.now(io);
    root.waitEvents(5 * std.time.ns_per_s);
    try testing.expect(t0.untilNow(io, .awake).nanoseconds < 2 * std.time.ns_per_s);
    helper.join();
    // 没事：睡满
    t0 = std.Io.Clock.awake.now(io);
    root.waitEvents(80 * std.time.ns_per_ms);
    try testing.expect(t0.untilNow(io, .awake).nanoseconds >= 79 * std.time.ns_per_ms);
}
