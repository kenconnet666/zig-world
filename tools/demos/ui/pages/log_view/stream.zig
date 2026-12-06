// 模拟服务端的日志流：先有两千行，之后每秒进来几行；可以暂停、清空
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("stream.zig");

const Line = kit.log_view.Line;

const State = struct {
    view: kit.log_view.State = .{},
    lines: std.ArrayList(Line) = .empty,
    /// 日志文字放在这里（清空时一起释放）
    arena: ?std.heap.ArenaAllocator = null,
    next_at: f64 = 0,
    seq: u32 = 0,
    paused: bool = false,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.view.deinit(gpa);
        s.lines.deinit(gpa);
        if (s.arena) |*a| a.deinit();
    }
};

const events = [_]struct { level: kit.log_view.Level, source: []const u8, text: []const u8 }{
    .{ .level = .info, .source = "http", .text = "GET /api/orders?page={d} 200 in {d} ms" },
    .{ .level = .debug, .source = "cache", .text = "hit order:{d} (ttl {d}s)" },
    .{ .level = .info, .source = "worker", .text = "job report:daily #{d} finished in {d} ms" },
    .{ .level = .warn, .source = "db", .text = "slow query on orders ({d} rows, {d} ms)" },
    .{ .level = .info, .source = "http", .text = "POST /api/payments/{d}/callback 204 in {d} ms" },
    .{ .level = .trace, .source = "pool", .text = "connection {d} returned, {d} idle" },
    .{ .level = .@"error", .source = "pay", .text = "callback signature mismatch for payment {d}, retry {d}/3" },
    .{ .level = .info, .source = "auth", .text = "user {d} signed in from 10.0.{d}.12" },
};

fn push(s: *State, gpa: std.mem.Allocator) void {
    if (s.arena == null) s.arena = .init(gpa);
    const arena = if (s.arena) |*a| a.allocator() else unreachable;
    const n = s.seq;
    s.seq += 1;
    // 大致每 370 ms 一行的时间戳
    const ms: u64 = 9 * 3600_000 + @as(u64, n) * 370;
    const pick = (n * 7 + n / 5) % events.len;
    // 格式串要编译期已知：逐个展开
    inline for (events, 0..) |ev, k| if (k == pick) {
        s.lines.append(gpa, .{
            .level = ev.level,
            .source = ev.source,
            .time = arena.print("{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}", .{ (ms / 3600_000) % 24, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000 }) catch return,
            .text = arena.print(ev.text, .{ 1000 + n % 977, 3 + (n * 37) % 480 }) catch return,
        }) catch return;
    };
}

pub fn demo(g: *kit.Gui) void {
    const gpa = g.core.gpa;
    const s = g.state(State, g.core.scopeId(0), .{});
    const now = g.input().time;
    if (s.seq == 0) {
        for (0..2000) |_| push(s, gpa);
        s.next_at = now;
    }
    // 每 0.25 秒进来一行
    if (!s.paused) {
        while (s.next_at <= now) : (s.next_at += 0.25) push(s, gpa);
        g.core.wakeAt(s.next_at);
    }
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .xs } });
        defer row.end();
        if (g.button(if (s.paused) "继续" else "暂停", .{ .size = .sm, .variant = .soft, .icon = if (s.paused) &kit.lucide.play else &kit.lucide.pause }).clicked) {
            s.paused = !s.paused;
            s.next_at = now;
        }
        if (g.button("清空", .{ .size = .sm, .variant = .ghost, .tone = .neutral, .icon = &kit.lucide.trash }).clicked) {
            s.lines.clearRetainingCapacity();
            if (s.arena) |*a| _ = a.reset(.retain_capacity);
        }
    }
    _ = g.logView("服务日志", &s.view, s.lines.items, .{ .height_px = 360 });
}
