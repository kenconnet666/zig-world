//! 全局唤醒：引擎线程没事做时在 `waitEvents` 里睡，窗口线程来了事件、后台线程做完事调 `wake` 叫醒它。
//! 移植自 world_engine `platform/windows/wake.rs`。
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

/// 等到有事件、有人 wake、或者超时（毫秒；null 一直等）
pub fn waitEvents(timeout_ms: ?u32) void {
    _ = win.WaitForSingleObject(wakeHandle(), timeout_ms orelse win.INFINITE);
}
