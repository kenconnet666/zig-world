//! 调试会话给人看的样子（同 Rust 版 mat 的 debug/mod.rs 的“显示”部分）：一次给全——状态、调用栈（库和运行时的帧折叠）、
//! 当前帧附近的源码、局部变量、新的程序输出。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Workspace = @import("../workspace.zig").Workspace;
const session_mod = @import("session.zig");
const Session = session_mod.Session;
const get = session_mod.get;
const str = session_mod.str;

pub fn stateText(a: Allocator, s: *Session) []const u8 {
    const snap = s.snapshot();
    return switch (snap.state) {
        .starting => "启动中",
        .running => "运行中",
        .stopped => a.print("停住了（{s}）", .{reasonText(snap.stop.reason)}) catch "停住了",
        .ended => if (snap.exit_code) |c| a.print("已结束，退出码 {d}", .{c}) catch "已结束" else "已结束",
        .failed => a.print("启动失败：{s}", .{snap.failure}) catch "启动失败",
    };
}

fn reasonText(reason: []const u8) []const u8 {
    const table = [_][2][]const u8{
        .{ "breakpoint", "断点" },       .{ "step", "单步" },          .{ "exception", "异常" },
        .{ "pause", "暂停" },            .{ "entry", "入口" },         .{ "function breakpoint", "函数断点" },
        .{ "data breakpoint", "数据断点" }, .{ "goto", "跳转" },
    };
    for (table) |t| if (std.mem.eql(u8, t[0], reason)) return t[1];
    return reason;
}

/// 一行显示：换行换成 ⏎，太长截断
pub fn oneLine(a: Allocator, text: []const u8, max: usize) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it: std.unicode.Utf8Iterator = .{ .bytes = text, .i = 0 };
    var n: usize = 0;
    while (it.nextCodepoint()) |c| {
        if (c == '\r') continue;
        if (n >= max) {
            out.appendSlice(a, "…") catch {};
            break;
        }
        if (c == '\n') {
            out.appendSlice(a, "⏎") catch {};
        } else {
            var buf: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(c, &buf) catch 1;
            out.appendSlice(a, buf[0..len]) catch {};
        }
        n += 1;
    }
    return out.items;
}

pub fn stack(a: Allocator, s: *Session, thread: i64) ![]const Value {
    var why: []const u8 = "";
    const body = try s.request(a, "stackTrace", .{ .threadId = thread, .startFrame = 0, .levels = 60 }, session_mod.request_ms, &why, a);
    return if (get(body, "stackFrames") == .array) get(body, "stackFrames").array.items else &.{};
}

pub fn framePath(f: Value) ?[]const u8 {
    return str(get(get(f, "source"), "path"));
}

pub fn frameName(f: Value) []const u8 {
    const name = str(get(f, "name")) orelse "?";
    // Zig 的 PDB 里有些函数 LLDB 认成了弱符号的名字（".weak.__ubsan_handle_…"）：不可信，只看位置
    return if (std.mem.startsWith(u8, name, ".weak.")) "?" else name;
}

fn frameLine(f: Value) ?u32 {
    return if (get(f, "line") == .integer and get(f, "line").integer > 0) @intCast(get(f, "line").integer) else null;
}

/// 小写、/ 分隔的路径（比较用）
fn normPath(a: Allocator, p: []const u8) []const u8 {
    const out = std.ascii.allocLowerString(a, p) catch return p;
    std.mem.replaceScalar(u8, out, '\\', '/');
    return out;
}

/// Zig 的 panic：前几帧在 std/process.zig（abort 里的 @breakpoint）或 std/debug.zig（panic 处理）
pub fn isZigPanic(a: Allocator, frames: []const Value) bool {
    for (frames[0..@min(4, frames.len)]) |f| {
        const p = normPath(a, framePath(f) orelse continue);
        if (std.mem.endsWith(u8, p, "/lib/std/process.zig") or std.mem.endsWith(u8, p, "/lib/std/debug.zig")) return true;
    }
    return false;
}

/// 自己的代码：有源文件、不在标准库 / 依赖 / 运行时里、适配器没标成“淡化”
pub fn isUserFrame(a: Allocator, f: Value) bool {
    const path = framePath(f) orelse return false;
    const hint = str(get(get(f, "source"), "presentationHint")) orelse str(get(f, "presentationHint")) orelse "";
    if (std.mem.eql(u8, hint, "deemphasize") or std.mem.eql(u8, hint, "subtle") or std.mem.eql(u8, hint, "label")) return false;
    const p = normPath(a, path);
    // MSVC 调试信息里标准库的路径是相对的（library\std\src\…）
    const absolute = std.mem.startsWith(u8, p, "/") or (p.len > 2 and p[1] == ':');
    // Zig 的标准库、编译器运行库、包缓存（%LOCALAPPDATA%\zig\<版本>\lib\std\…、%LOCALAPPDATA%\zig\p\…）
    const zig_lib = std.mem.find(u8, p, "/zig/") != null and (std.mem.find(u8, p, "/lib/std/") != null or std.mem.find(u8, p, "/lib/compiler_rt") != null or std.mem.find(u8, p, "/lib/libc/") != null or std.mem.find(u8, p, "/zig/p/") != null);
    const libs = [_][]const u8{ "/.rustup/", "/rustc/", "/.cargo/registry/", "/.cargo/git/", "/lib/rustlib/", "/vctools/", "/windows kits/", "/minkernel/", "/onecore/", "node_modules/" };
    for (libs) |l| if (std.mem.find(u8, p, l) != null) return false;
    if (std.mem.startsWith(u8, p, "<node_internals>")) return false;
    return absolute and !zig_lib;
}

pub fn firstUserFrame(a: Allocator, frames: []const Value) usize {
    for (frames, 0..) |f, i| if (isUserFrame(a, f)) return i;
    return 0;
}

/// 调用栈：自己的帧都列出来，连着的库帧折成一行；最多 20 行
fn stackText(a: Allocator, ws: Workspace, frames: []const Value, selected: usize) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines: usize = 0;
    var i: usize = 0;
    while (i < frames.len) {
        if (lines >= 20) {
            try out.print(a, "   … 后面还有 {d} 帧\n", .{frames.len - i});
            break;
        }
        const f = frames[i];
        if (isUserFrame(a, f) or i == 0 or i == selected) {
            const place = if (framePath(f)) |p| (if (frameLine(f)) |l| try a.print("  {s}:{d}", .{ ws.show(a, p), l }) else "") else "";
            try out.print(a, "{s}#{d} {s}{s}\n", .{ if (i == selected) "→" else " ", i, oneLine(a, frameName(f), 160), place });
            lines += 1;
            i += 1;
        } else {
            const start = i;
            while (i < frames.len and !isUserFrame(a, frames[i]) and i != selected) i += 1;
            const n = i - start;
            if (n == 1) {
                try out.print(a, "  #{d} {s}（库）\n", .{ start, oneLine(a, frameName(frames[start]), 120) });
            } else try out.print(a, "  #{d}–#{d} 库/运行时 {d} 帧（{s} …）\n", .{ start, i - 1, n, oneLine(a, frameName(frames[start]), 60) });
            lines += 1;
        }
    }
    return out.items;
}

fn snippet(a: Allocator, io: std.Io, path: []const u8, line: u32, context: u32) []const u8 {
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(16 << 20)) catch return "（读不到源文件）\n";
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    var n: u32 = 1;
    while (it.next()) |l| : (n += 1) {
        if (n + context < line) continue;
        if (n > line + context) break;
        out.print(a, "{s} {d:>5}│{s}\n", .{ if (n == line) "→" else " ", n, oneLine(a, std.mem.trimEnd(u8, l, "\r"), 200) }) catch {};
    }
    return out.items;
}

/// 列变量：`名字: 类型 = 值`；depth > 0 时展开子项
pub fn vars(a: Allocator, s: *Session, reference: i64, depth: u32, indent: usize, out: *std.ArrayList(u8), budget: *i32) void {
    var why: []const u8 = "";
    const body = s.request(a, "variables", .{ .variablesReference = reference }, session_mod.request_ms, &why, a) catch return;
    const all = if (get(body, "variables") == .array) get(body, "variables").array.items else return;
    // 本机程序的局部变量是整个函数一起列的（Zig 尤其多）：还没进作用域、被优化掉的都是 <variable not available>，只报个数
    var list: std.ArrayList(Value) = .empty;
    var unavailable: usize = 0;
    for (all) |v| {
        if (s.lang.native() and indent == 0 and std.mem.find(u8, str(get(v, "value")) orelse "", "<variable not available>") != null) {
            unavailable += 1;
            continue;
        }
        list.append(a, v) catch return;
    }
    if (unavailable > 0) out.print(a, "（另有 {d} 个局部变量在这里不可用：还没进作用域或被优化掉了）\n", .{unavailable}) catch {};
    const pad = a.alloc(u8, indent * 2) catch return;
    @memset(pad, ' ');
    for (list.items, 0..) |v, i| {
        if (budget.* <= 0) {
            out.print(a, "{s}…（太多了，省略；用 debug_eval 看具体的）\n", .{pad}) catch {};
            return;
        }
        if (i >= 60) {
            out.print(a, "{s}… 还有 {d} 项\n", .{ pad, list.items.len - i }) catch {};
            return;
        }
        const name = str(get(v, "name")) orelse "";
        const value = str(get(v, "value")) orelse "";
        if (std.mem.eql(u8, name, "[raw]") and depth == 0) continue;
        // CommonJS 包装函数的参数（每个模块顶层都有）、原型、全局的 this：都是噪音
        if (s.lang == .node) {
            const noise = [_][]const u8{ "[[Prototype]]", "__proto__", "__dirname", "__filename", "exports", "module", "require" };
            const skip = for (noise) |n| {
                if (std.mem.eql(u8, n, name)) break true;
            } else std.mem.eql(u8, name, "this") and (std.mem.eql(u8, value, "global") or std.mem.eql(u8, value, "undefined") or std.mem.eql(u8, value, "Object"));
            if (skip) continue;
        }
        // Node 不写类型（值里已经看得出）
        const ty = if (s.lang == .node) "" else str(get(v, "type")) orelse "";
        if (ty.len > 0) out.print(a, "{s}{s}: {s} = {s}\n", .{ pad, name, oneLine(a, ty, 80), oneLine(a, value, 200) }) catch {} else out.print(a, "{s}{s} = {s}\n", .{ pad, name, oneLine(a, value, 200) }) catch {};
        budget.* -= 1;
        const child: i64 = if (get(v, "variablesReference") == .integer) get(v, "variablesReference").integer else 0;
        // 字符串（展开是一个个字符）、[raw] 不往下展开
        const leaf = std.mem.startsWith(u8, value, "ƒ") or std.mem.startsWith(u8, value, "class ") or std.mem.startsWith(u8, value, "\"") or std.mem.startsWith(u8, value, "'") or std.mem.eql(u8, name, "[raw]") or std.mem.find(u8, value, "not available>") != null;
        if (depth > 0 and child > 0 and !leaf) vars(a, s, child, depth - 1, indent + 1, out, budget);
    }
}

fn scopesText(a: Allocator, s: *Session, frame: Value, depth: u32, all: bool) ![]const u8 {
    var why: []const u8 = "";
    const body = try s.request(a, "scopes", .{ .frameId = get(frame, "id") }, session_mod.request_ms, &why, a);
    const scopes = if (get(body, "scopes") == .array) get(body, "scopes").array.items else &.{};
    var out: std.ArrayList(u8) = .empty;
    var budget: i32 = 200;
    var shown: usize = 0;
    for (scopes) |scope| {
        const name = str(get(scope, "name")) orelse "";
        const lower = try std.ascii.allocLowerString(a, name);
        const skip = std.mem.startsWith(u8, lower, "global") or std.mem.startsWith(u8, lower, "static") or std.mem.startsWith(u8, lower, "register") or std.mem.eql(u8, lower, "script") or (get(scope, "expensive") == .bool and get(scope, "expensive").bool);
        if (skip and !all) continue;
        const ref: i64 = if (get(scope, "variablesReference") == .integer) get(scope, "variablesReference").integer else 0;
        if (ref == 0) continue;
        if (shown > 0 or (scopes.len > 1 and !std.mem.startsWith(u8, lower, "local"))) try out.print(a, "[{s}]\n", .{name});
        shown += 1;
        vars(a, s, ref, depth, 0, &out, &budget);
    }
    if (out.items.len == 0) try out.appendSlice(a, "（没有局部变量）\n");
    return out.items;
}

pub fn pushOutput(a: Allocator, out: *std.ArrayList(u8), lines: []const []const u8, skipped: usize) !void {
    if (lines.len == 0) return;
    try out.print(a, "── 程序输出（新的{s} {d} 行", .{ if (skipped > 0) "最后" else "", lines.len });
    if (skipped > 0) try out.print(a, "，前面还有 {d} 行", .{skipped});
    try out.appendSlice(a, "）\n");
    for (lines) |l| try out.print(a, "{s}\n", .{oneLine(a, l, 400)});
}

/// 一次给全：状态、调用栈、源码、变量、新输出
pub fn view(a: Allocator, io: std.Io, ws: Workspace, s: *Session, frame: ?usize, depth: u32, all_scopes: bool) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var state = stateText(a, s);
    const snap = s.snapshot();
    var head: std.ArrayList(u8) = .empty;
    switch (snap.state) {
        .stopped => {
            const stop = snap.stop;
            var why: []const u8 = "";
            var exception: ?[]const u8 = if (stop.text) |t| (if (t.len > 0) t else null) else null;
            if (std.mem.eql(u8, stop.reason, "exception") and exception == null) {
                if (s.request(a, "exceptionInfo", .{ .threadId = stop.thread }, session_mod.request_ms, &why, a)) |info| {
                    exception = str(get(info, "description")) orelse str(get(get(info, "details"), "message")) orelse str(get(info, "exceptionId"));
                } else |_| {}
            }
            var description = stop.description;
            const frames = stack(a, s, stop.thread) catch |e| {
                try out.print(a, "会话 {s} · {s} {s} · {s}\n（取不到调用栈：{t}）\n", .{ s.id, s.lang.name(), s.target, state, e });
                return finishView(a, s, &out);
            };
            if (frames.len > 0) {
                if (s.lang == .rust and std.mem.endsWith(u8, frameName(frames[0]), "rust_panic")) state = "停住了（panic）";
                // Zig 的 panic：停在 std/process.zig 的 abort 里（它发现调试器就 @breakpoint）；“Exception 0x80000003”没有信息，
                // 换成 panic 的消息（程序自己打印在输出里）
                if (s.lang == .zig and isZigPanic(a, frames)) {
                    state = "停住了（panic）";
                    if (description) |d| if (std.mem.startsWith(u8, d, "Exception 0x80000003")) {
                        description = null;
                    };
                    if (exception) |e| if (std.mem.startsWith(u8, e, "Exception 0x80000003")) {
                        exception = null;
                    };
                    const text = s.outputText(a);
                    var lines = std.mem.splitBackwardsScalar(u8, text, '\n');
                    while (lines.next()) |l| if (std.mem.find(u8, l, " panic: ")) |i| {
                        try head.print(a, "panic：{s}\n", .{std.mem.trim(u8, l[i + " panic: ".len ..], " \r")});
                        break;
                    };
                }
            }
            try out.print(a, "会话 {s} · {s} {s} · {s}\n", .{ s.id, s.lang.name(), s.target, state });
            try out.appendSlice(a, head.items);
            if (description) |d| if (d.len > 0 and !std.mem.startsWith(u8, d, "Paused on")) try out.print(a, "说明：{s}\n", .{oneLine(a, d, 300)});
            if (exception) |e| {
                var it = std.mem.splitScalar(u8, e, '\n');
                var parts: std.ArrayList([]const u8) = .empty;
                while (it.next()) |l| if (parts.items.len < 3) try parts.append(a, l);
                try out.print(a, "异常：{s}\n", .{try std.mem.join(a, "\n      ", parts.items)});
            }
            if (frames.len == 0) {
                try out.appendSlice(a, "（没有调用栈）\n");
                return finishView(a, s, &out);
            }
            const index = @min(frame orelse firstUserFrame(a, frames), frames.len - 1);
            try out.print(a, "线程 {d}\n── 调用栈\n", .{stop.thread});
            try out.appendSlice(a, try stackText(a, ws, frames, index));
            const f = frames[index];
            if (framePath(f)) |p| if (frameLine(f)) |l| {
                try out.print(a, "── 源码 {s}\n", .{ws.show(a, p)});
                try out.appendSlice(a, snippet(a, io, p, l, 3));
            };
            try out.print(a, "── 变量（#{d} {s}）\n", .{ index, frameName(f) });
            if (scopesText(a, s, f, depth, all_scopes)) |t| try out.appendSlice(a, t) else |e| try out.print(a, "（取不到：{t}）\n", .{e});
        },
        .starting, .running => {
            try out.print(a, "会话 {s} · {s} {s} · {s}\n", .{ s.id, s.lang.name(), s.target, state });
            try out.appendSlice(a, "（没停下：在等输入就用 debug_input；也可以 debug_step pause，或者下断点后 debug_view 带 wait_ms 等）\n");
        },
        .ended, .failed => try out.print(a, "会话 {s} · {s} {s} · {s}\n", .{ s.id, s.lang.name(), s.target, state }),
    }
    return finishView(a, s, &out);
}

fn finishView(a: Allocator, s: *Session, out: *std.ArrayList(u8)) ![]const u8 {
    if (!s.alive()) s.drainOutput(200);
    for (s.takeNotes(a)) |n| try out.print(a, "注意：{s}\n", .{n});
    const o = try s.takeOutput(a, 40);
    try pushOutput(a, out, o.lines, o.skipped);
    if (s.screen(a)) |sc| {
        // tty 模式：程序的输出在终端屏幕上
        try out.print(a, "── 程序的终端（{s}）\n", .{sc.status});
        try @import("../shell/term.zig").renderScreen(a, out, sc.snap);
        return out.items;
    }
    // 最后一行还没换行（多半是等输入的提示符）
    const partial = s.partialOutput(a);
    if (std.mem.trim(u8, partial, " \t\r").len > 0 and s.alive()) try out.print(a, "── 末尾没换行的输出：{s}\n", .{oneLine(a, partial, 300)});
    return out.items;
}

test "用户帧：标准库、Rust 运行时、相对路径的不算" {
    const t = std.testing;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const frame = struct {
        fn f(al: Allocator, p: []const u8) Value {
            return std.json.parseFromSliceLeaky(Value, al, al.print("{{\"name\":\"x\",\"source\":{{\"path\":\"{s}\"}}}}", .{p}) catch unreachable, .{}) catch unreachable;
        }
    }.f;
    try t.expect(isUserFrame(a, frame(a, "C:/code/w/src/main.zig")));
    try t.expect(!isUserFrame(a, frame(a, "C:/Users/x/AppData/Local/zig/0.17.1/lib/std/debug.zig")));
    try t.expect(!isUserFrame(a, frame(a, "library/std/src/panicking.rs")));
    try t.expect(!isUserFrame(a, frame(a, "C:/Users/x/.cargo/registry/src/a/lib.rs")));
    try t.expectEqualStrings("a⏎b…", oneLine(a, "a\r\nbcd", 3));
}
