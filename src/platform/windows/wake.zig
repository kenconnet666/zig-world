//! 全局唤醒：引擎线程没事做时在 `waitEvents` 里睡，窗口线程来了事件、后台线程做完事调 `wake` 叫醒它。
//! 移植自 world_engine `platform/windows/wake.rs`。
//!
//! 超时用高精度可等待计时器（CREATE_WAITABLE_TIMER_HIGH_RESOLUTION，Windows 10 1803 起），不用 WaitForSingleObject 的毫秒超时：
//! 后者按系统时钟滴答（15.6 ms）取整，实测要 1 ms 睡 14.5 ms、要 5 ms 睡 15.8 ms，120 Hz 一帧才 8.3 ms。
//! 也不用 timeBeginPeriod（整个进程的时钟都变快、耗电）。计时器每个等待的线程一个（自己定的）。
const std = @import("std");
const win = @import("win32.zig");
const Atomic = std.atomic.Value;

var wake_event: Atomic(usize) = .init(0);

fn wakeHandle() win.HANDLE {
    const cur = wake_event.load(.acquire);
    if (cur != 0) return @ptrFromInt(cur);
    // 自动复位：WaitForSingleObject 醒来时自己清掉，睡之前来的唤醒会让下一次等待立刻返回
    const h = win.CreateEventW(null, 0, 0, null) orelse @panic("CreateEventW failed");
    if (wake_event.cmpxchgStrong(0, @intFromPtr(h), .acq_rel, .acquire)) |other| {
        _ = win.CloseHandle(h);
        return @ptrFromInt(other);
    }
    return h;
}

pub fn wake() void {
    _ = win.SetEvent(wakeHandle());
}

/// 本线程的高精度计时器；建不出来（系统太旧）时是 null，退回毫秒超时
threadlocal var timer: ?win.HANDLE = null;
threadlocal var timer_tried = false;

fn threadTimer() ?win.HANDLE {
    if (!timer_tried) {
        timer_tried = true;
        timer = win.CreateWaitableTimerExW(null, null, win.CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, win.TIMER_ALL_ACCESS);
    }
    return timer;
}

/// 等到有事件、有人 wake、或者超时（纳秒，精度约 0.5 ms；null 一直等，0 只看一眼不睡）
pub fn waitEvents(timeout_ns: ?u64) void {
    const wake_h = wakeHandle();
    const ns = timeout_ns orelse {
        _ = win.WaitForSingleObject(wake_h, win.INFINITE);
        return;
    };
    if (ns == 0) {
        _ = win.WaitForSingleObject(wake_h, 0);
        return;
    }
    // 负数是相对时间，单位 100 ns
    const due: i64 = -@as(i64, @intCast(@min(ns / 100, std.math.maxInt(i64))));
    const t = threadTimer() orelse return waitMs(wake_h, ns);
    if (win.SetWaitableTimer(t, &due, 0, null, null, 0) == 0) return waitMs(wake_h, ns);
    const handles = [2]win.HANDLE{ wake_h, t };
    // 被唤醒时计时器还在跑，下次 SetWaitableTimer 会重设它，不用取消
    _ = win.WaitForMultipleObjects(2, &handles, 0, win.INFINITE);
}

/// 没有高精度计时器时：毫秒超时，往上取整（宁可晚醒不早醒）
fn waitMs(wake_h: win.HANDLE, ns: u64) void {
    const ms = std.math.divCeil(u64, ns, std.time.ns_per_ms) catch unreachable; // 除数是常量、不为 0
    _ = win.WaitForSingleObject(wake_h, @intCast(@min(ms, win.INFINITE - 1)));
}
