//! 宿主的本机控制端口：agent（Zig 版 mat）不用 computer-use 也能看和操作界面（用户 2026-12-04 要求：编辑器接无障碍树和截图）。
//!
//! 在 127.0.0.1 的空闲端口上听，说 mat 工作进程那套协议（一行一条 JSON-RPC：initialize、tools/list、tools/call），
//! 端口写进发现文件 `%LOCALAPPDATA%\zig-world\control\<应用>-<进程号>.json`（进程号、端口、应用名、工作目录）。
//! 工具：ide_tree（读屏树）、ide_screenshot（整窗 PNG）、ide_click / ide_focus / ide_set_value / ide_expand（读屏操作）、
//! ide_type（输入文字）、ide_key（按键）、ide_pointer（鼠标）、ide_window（还原 / 最小化 / 最大化 / 大小）。
//!
//! 应用可以加自己的工具（IDE 的 ide_documents / ide_apply / ide_reveal / ide_activity / ide_diagnostics）：`Ui.control_tools` 给列表，
//! `Ui.controlCall` 在界面线程里做（不认的返回 null，交给宿主）。
//! 网络在后台线程里收；tools/call 排进队列、叫醒界面线程，由宿主在每帧里取出来做（操作合成成平台事件，和真实输入走同一条路），
//! 做完了在界面线程里回复。
const std = @import("std");
const Allocator = std.mem.Allocator;
const platform = @import("platform");
const ui = @import("ui");
const png = @import("core").png;

/// 给 agent 看的工具列表（tools/list 的 tools）；多行字符串行间的换行去掉（协议是一行一条）
pub const tools_json: []const u8 = blk: {
    @setEvalBranchQuota(tools_lines.len * 4);
    var out: [tools_lines.len]u8 = undefined;
    var n: usize = 0;
    for (tools_lines) |ch| if (ch != '\n') {
        out[n] = ch;
        n += 1;
    };
    const final = out[0..n].*;
    break :blk &final;
};

const tools_lines =
    \\[{"name":"ide_tree","title":"界面读屏树","description":"The running app's accessibility tree (what UIA/screen readers see): one line per node with role「name」, #id, value, states, focus and bounds (logical px). filter keeps matching nodes and their ancestors.","inputSchema":{"type":"object","properties":{"filter":{"type":["string","null"],"description":"Only nodes whose role, name or value contains this (plus ancestors)"},"max_depth":{"type":["integer","null"],"minimum":0}},"required":[]}},
    \\{"name":"ide_screenshot","title":"界面截图","description":"Capture the app window as a PNG file and return its path (read the image to look at it).","inputSchema":{"type":"object","properties":{"path":{"type":["string","null"],"description":"Where to write the PNG (default: a temp file)"}},"required":[]}},
    \\{"name":"ide_click","title":"点界面","description":"Click a node through its accessibility action. target is #id from ide_tree or the node's name (exact first, then contains); role narrows it; nth picks among several.","inputSchema":{"type":"object","properties":{"target":{"type":"string"},"role":{"type":["string","null"]},"nth":{"type":["integer","null"],"minimum":0}},"required":["target"]}},
    \\{"name":"ide_focus","title":"聚焦","description":"Move keyboard focus to a node (target as in ide_click).","inputSchema":{"type":"object","properties":{"target":{"type":"string"},"role":{"type":["string","null"]},"nth":{"type":["integer","null"],"minimum":0}},"required":["target"]}},
    \\{"name":"ide_set_value","title":"设值","description":"Replace the text of an input (target as in ide_click).","inputSchema":{"type":"object","properties":{"target":{"type":"string"},"role":{"type":["string","null"]},"nth":{"type":["integer","null"],"minimum":0},"value":{"type":"string"}},"required":["target","value"]}},
    \\{"name":"ide_expand","title":"展开 / 收起","description":"Expand or collapse a node that has an expanded state (target as in ide_click).","inputSchema":{"type":"object","properties":{"target":{"type":"string"},"role":{"type":["string","null"]},"nth":{"type":["integer","null"],"minimum":0},"open":{"type":"boolean"}},"required":["target","open"]}},
    \\{"name":"ide_type","title":"打字","description":"Type text into whatever has keyboard focus.","inputSchema":{"type":"object","properties":{"text":{"type":"string"}},"required":["text"]}},
    \\{"name":"ide_key","title":"按键","description":"Press keys or shortcuts, e.g. \"Ctrl+B\", \"Shift+F9\", \"Enter\", \"Escape\", \"Down\"; several separated by spaces are pressed in order.","inputSchema":{"type":"object","properties":{"keys":{"type":"string"}},"required":["keys"]}},
    \\{"name":"ide_window","title":"窗口","description":"Restore, minimize, maximize or focus the app window, or set its client size (logical px). A minimized window draws nothing: restore it before ide_screenshot or input.","inputSchema":{"type":"object","properties":{"state":{"type":["string","null"],"enum":["restore","minimize","maximize","focus",null]},"width":{"type":["integer","null"]},"height":{"type":["integer","null"]}},"required":[]}},
    \\{"name":"ide_pointer","title":"鼠标","description":"Move the pointer to (x, y) in logical px and optionally click (button left/right/middle).","inputSchema":{"type":"object","properties":{"x":{"type":"number"},"y":{"type":"number"},"click":{"type":"boolean"},"button":{"type":["string","null"],"enum":["left","right","middle",null]}},"required":["x","y"]}}]
;

/// 一条连接：读线程和还没回复的请求各拿一个引用
const Conn = struct {
    stream: std.Io.net.Stream,
    lock: std.Io.Mutex = .init,
    refs: std.atomic.Value(u32) = .init(1),

    fn release(c: *Conn, ctl: *Control) void {
        if (c.refs.fetchSub(1, .acq_rel) != 1) return;
        c.stream.close(ctl.io);
        ctl.gpa.destroy(c);
    }
};

/// 一次 tools/call（界面线程做完调 Control.reply）
pub const Request = struct {
    conn: *Conn,
    /// 请求号（JSON 文字）
    id: []u8,
    tool: []u8,
    /// 参数（JSON 文字）
    args: []u8,
};

pub const Control = struct {
    gpa: Allocator,
    io: std.Io,
    server: std.Io.net.Server,
    port: u16,
    notify: ?*const fn () void,
    lock: std.Io.Mutex = .init,
    queue: std.ArrayList(Request) = .empty,
    /// 发现文件的路径
    file: []u8,
    /// tools/list 的 tools：宿主的加上应用自己的（Ui.control_tools）
    tools: []u8,
    stopping: std.atomic.Value(bool) = .init(false),
    thread: std.Thread = undefined,
    /// 开着的连接（在锁里）和还在跑的读线程数：停的时候关掉连接、等读线程都退出再释放（读线程是 detach 的）
    conns: std.ArrayList(*Conn) = .empty,
    readers: std.atomic.Value(u32) = .init(0),

    /// 开始听；写发现文件（local_app_data 是 %LOCALAPPDATA%）。app_tools 是应用自己的工具（逗号分开的 JSON 对象，可以是空的）
    pub fn start(gpa: Allocator, io: std.Io, app: []const u8, local_app_data: []const u8, app_tools: []const u8, notify: ?*const fn () void) !*Control {
        const c = try gpa.create(Control);
        errdefer gpa.destroy(c);
        var addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(0) };
        var server = try addr.listen(io, .{});
        errdefer server.deinit(io);
        const port = server.socket.address.getPort();
        const pid = GetCurrentProcessId();
        const dir = try std.Io.Dir.path.join(gpa, &.{ local_app_data, "zig-world", "control" });
        defer gpa.free(dir);
        try std.Io.Dir.cwd().createDirPath(io, dir);
        const name = try gpa.print("{s}-{d}.json", .{ app, pid });
        defer gpa.free(name);
        const file = try std.Io.Dir.path.join(gpa, &.{ dir, name });
        errdefer gpa.free(file);
        const cwd = try std.Io.Dir.cwd().realPathFileAlloc(io, ".", gpa);
        defer gpa.free(cwd);
        const info = try std.json.Stringify.valueAlloc(gpa, .{ .pid = pid, .port = port, .app = app, .cwd = cwd }, .{});
        defer gpa.free(info);
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = file, .data = info });
        const tools = if (app_tools.len == 0) try gpa.dupe(u8, tools_json) else try std.mem.concat(gpa, u8, &.{ tools_json[0 .. tools_json.len - 1], ",", app_tools, "]" });
        c.* = .{ .gpa = gpa, .io = io, .server = server, .port = port, .notify = notify, .file = file, .tools = tools };
        c.thread = try std.Thread.spawn(.{}, acceptLoop, .{c});
        std.log.info("control port {d} ({s})", .{ port, file });
        return c;
    }

    /// 停：删发现文件，叫醒并等接受线程退出（连一下自己），关掉还开着的连接、等读线程退出，没回复的请求丢掉
    /// （等着界面建完再回的请求在 Remote.deinit 里已经回复了）
    pub fn stop(c: *Control) void {
        std.Io.Dir.cwd().deleteFile(c.io, c.file) catch {};
        c.stopping.store(true, .release);
        const addr: std.Io.net.IpAddress = .{ .ip4 = .loopback(c.port) };
        if (addr.connect(c.io, .{ .mode = .stream })) |s| s.close(c.io) else |_| {}
        c.thread.join();
        c.server.deinit(c.io);
        c.lock.lockUncancelable(c.io);
        for (c.conns.items) |conn| conn.stream.shutdown(c.io, .both) catch {};
        c.lock.unlock(c.io);
        // 读线程读到连接关了就退出；最多等 2 秒（对面卡住也不拖住退出）
        var waited: u32 = 0;
        while (c.readers.load(.acquire) > 0 and waited < 1000) : (waited += 1) c.io.sleep(.fromMilliseconds(2), .awake) catch {};
        c.conns.deinit(c.gpa);
        for (c.queue.items) |r| c.freeRequest(r);
        c.queue.deinit(c.gpa);
        c.gpa.free(c.file);
        c.gpa.free(c.tools);
        c.gpa.destroy(c);
    }

    fn acceptLoop(c: *Control) void {
        while (true) {
            const stream = c.server.accept(c.io) catch break;
            if (c.stopping.load(.acquire)) {
                stream.close(c.io);
                break;
            }
            const conn = c.gpa.create(Conn) catch {
                stream.close(c.io);
                continue;
            };
            conn.* = .{ .stream = stream };
            c.lock.lockUncancelable(c.io);
            c.conns.append(c.gpa, conn) catch {
                c.lock.unlock(c.io);
                conn.release(c);
                continue;
            };
            c.lock.unlock(c.io);
            _ = c.readers.fetchAdd(1, .acq_rel);
            const th = std.Thread.spawn(.{}, readLoop, .{ c, conn }) catch {
                c.closed(conn);
                continue;
            };
            th.detach();
        }
    }

    /// 读线程结束：从连接表里去掉、放掉读线程的引用，最后才减计数（stop 等到 0 时这些都做完了）
    fn closed(c: *Control, conn: *Conn) void {
        c.lock.lockUncancelable(c.io);
        if (std.mem.findScalar(*Conn, c.conns.items, conn)) |i| _ = c.conns.swapRemove(i);
        c.lock.unlock(c.io);
        conn.release(c);
        _ = c.readers.fetchSub(1, .acq_rel);
    }

    fn readLoop(c: *Control, conn: *Conn) void {
        defer c.closed(conn);
        const buf = c.gpa.alloc(u8, 4 << 20) catch return;
        defer c.gpa.free(buf);
        var r = conn.stream.reader(c.io, buf);
        while (true) {
            const line = r.interface.takeDelimiter('\n') catch break orelse break;
            c.handle(conn, std.mem.trim(u8, line, " \r\t"));
        }
    }

    fn handle(c: *Control, conn: *Conn, line: []const u8) void {
        if (line.len == 0) return;
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        // 坏 JSON 也要回（不然对面一直等）
        const msg = std.json.parseFromSliceLeaky(std.json.Value, a, line, .{}) catch
            return write(c, conn, "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}");
        if (msg != .object) return;
        const id = msg.object.get("id") orelse return; // 通知不用回
        const id_text = std.json.Stringify.valueAlloc(a, id, .{}) catch return;
        const method = if (msg.object.get("method")) |m| (if (m == .string) m.string else "") else "";
        if (std.mem.eql(u8, method, "initialize")) {
            write(c, conn, a.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{{\"tools\":{{}}}},\"serverInfo\":{{\"name\":\"zig-world-host\",\"version\":\"0.1\"}}}}}}", .{id_text}) catch return);
        } else if (std.mem.eql(u8, method, "tools/list")) {
            write(c, conn, a.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"tools\":{s}}}}}", .{ id_text, c.tools }) catch return);
        } else if (std.mem.eql(u8, method, "tools/call")) {
            const params = msg.object.get("params") orelse return;
            if (params != .object) return;
            const name = params.object.get("name") orelse return;
            if (name != .string) return;
            const args = params.object.get("arguments") orelse std.json.Value{ .object = .empty };
            const req: Request = .{
                .conn = conn,
                .id = c.gpa.dupe(u8, id_text) catch return,
                .tool = c.gpa.dupe(u8, name.string) catch return,
                .args = std.json.Stringify.valueAlloc(c.gpa, args, .{}) catch return,
            };
            _ = conn.refs.fetchAdd(1, .acq_rel);
            c.lock.lockUncancelable(c.io);
            c.queue.append(c.gpa, req) catch {};
            c.lock.unlock(c.io);
            if (c.notify) |f| f();
        } else write(c, conn, a.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":-32601,\"message\":\"Method not found\"}}}}", .{id_text}) catch return);
    }

    fn write(c: *Control, conn: *Conn, text: []const u8) void {
        conn.lock.lockUncancelable(c.io);
        defer conn.lock.unlock(c.io);
        var buf: [4096]u8 = undefined;
        var w = conn.stream.writer(c.io, &buf);
        w.interface.writeAll(text) catch return;
        w.interface.writeByte('\n') catch return;
        w.interface.flush() catch {};
    }

    /// 界面线程：取走排着的请求（列表用 gpa 分配，调用方每个都要 reply）
    pub fn take(c: *Control) []Request {
        c.lock.lockUncancelable(c.io);
        defer c.lock.unlock(c.io);
        return c.queue.toOwnedSlice(c.gpa) catch &.{};
    }

    fn freeRequest(c: *Control, r: Request) void {
        c.gpa.free(r.id);
        c.gpa.free(r.tool);
        c.gpa.free(r.args);
        r.conn.release(c);
    }

    /// 回复一次调用（文字就是工具的结果）并释放请求
    pub fn reply(c: *Control, r: Request, text: []const u8, is_error: bool) void {
        defer c.freeRequest(r);
        var arena: std.heap.ArenaAllocator = .init(c.gpa);
        defer arena.deinit();
        const body = std.json.Stringify.valueAlloc(arena.allocator(), .{ .content = .{.{ .type = "text", .text = text }}, .isError = is_error }, .{}) catch return;
        write(c, r.conn, arena.allocator().print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{s}}}", .{ r.id, body }) catch return);
    }
};

extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;

/// 宿主这边做请求：读屏树当场回；操作合成成平台事件（和真实输入走同一条路），等处理它们的帧建完再回；
/// 截图请求下一帧的屏幕内容，编 PNG、写文件、回复在后台线程（界面不卡）。除了这个后台线程，都在界面线程里调
pub const Remote = struct {
    gpa: Allocator,
    io: std.Io,
    /// 还没交给宿主的合成事件 / 正在被宿主消耗的一批（事件里的文字在各自的 arena 里）
    next: std.ArrayList(platform.Event) = .empty,
    next_arena: std.heap.ArenaAllocator,
    current: std.ArrayList(platform.Event) = .empty,
    current_arena: std.heap.ArenaAllocator,
    /// 等界面建到第 due 次再回的请求
    waiting: std.ArrayList(Waiting) = .empty,
    shot: ?Shot = null,
    shot_requested: bool = false,
    shots: u32 = 0,
    /// 在编上一张截图的后台线程（下一张、退出时先等它）
    encoder: ?std.Thread = null,

    const Waiting = struct { req: Request, due: u64, text: []u8 };
    const Shot = struct { req: Request, path: []u8 };

    /// 当前宿主的状态（建读屏树、换算坐标用）
    pub const Env = struct {
        core: *const ui.Core,
        arranged: ?*const ui.Arranged,
        /// 客户区大小（物理像素）、缩放比例、键盘焦点
        size: [2]f32,
        scale: f32,
        focused: u64,
        /// 宿主已经建了几次界面
        builds: u64,
        window: *platform.Window,
        /// 最小化时不建界面、不出画面：截图和输入做不了
        minimized: bool,
        temp_dir: []const u8,
    };

    pub fn init(gpa: Allocator, io: std.Io) Remote {
        return .{ .gpa = gpa, .io = io, .next_arena = .init(gpa), .current_arena = .init(gpa) };
    }

    /// 程序退出（在 Control.stop 之前调）：等着界面建完再回的请求现在就回（操作已经做了，比如点的就是“关闭”），
    /// 没截到的图回错误；对面收到的是回复，不是连接断了
    pub fn deinit(r: *Remote, ctl: ?*Control) void {
        if (r.encoder) |t| t.join();
        r.next.deinit(r.gpa);
        r.current.deinit(r.gpa);
        r.next_arena.deinit();
        r.current_arena.deinit();
        for (r.waiting.items) |w| {
            if (ctl) |c| c.reply(w.req, w.text, false);
            r.gpa.free(w.text);
        }
        r.waiting.deinit(r.gpa);
        if (r.shot) |s| {
            if (ctl) |c| c.reply(s.req, "程序退出了，没截到图", true);
            r.gpa.free(s.path);
        }
    }

    /// 还有没做完的：宿主别睡
    pub fn busy(r: *const Remote) bool {
        return r.next.items.len > 0 or r.waiting.items.len > 0 or r.shot != null;
    }

    /// 下一批合成事件（上一批消耗完了才换）
    pub fn takeEvents(r: *Remote) ?[]const platform.Event {
        if (r.next.items.len == 0) return null;
        std.mem.swap(std.ArrayList(platform.Event), &r.next, &r.current);
        std.mem.swap(std.heap.ArenaAllocator, &r.next_arena, &r.current_arena);
        r.next.clearRetainingCapacity();
        _ = r.next_arena.reset(.retain_capacity);
        return r.current.items;
    }

    fn later(r: *Remote, req: Request, env: Env, text: []const u8) void {
        const copy = r.gpa.dupe(u8, text) catch return;
        r.waiting.append(r.gpa, .{ .req = req, .due = env.builds + 2, .text = copy }) catch r.gpa.free(copy);
    }

    fn push(r: *Remote, e: platform.Event) void {
        r.next.append(r.gpa, e) catch {};
    }

    /// 做一个请求
    pub fn handle(r: *Remote, ctl: *Control, req: Request, env: Env) void {
        var arena: std.heap.ArenaAllocator = .init(r.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const args = std.json.parseFromSliceLeaky(std.json.Value, a, req.args, .{}) catch std.json.Value{ .object = .empty };
        const tool = req.tool;
        const eql = std.mem.eql;
        if (eql(u8, tool, "ide_window")) {
            const state = str(args, "state") orelse "";
            if (eql(u8, state, "restore")) env.window.restore() else if (eql(u8, state, "minimize")) env.window.minimize() else if (eql(u8, state, "maximize")) env.window.maximize() else if (eql(u8, state, "focus")) env.window.focus() else if (state.len > 0) return ctl.reply(req, "state 是 restore / minimize / maximize / focus", true);
            const width = num(args, "width");
            const height = num(args, "height");
            if (width != null and height != null) env.window.setSize(@intFromFloat(@max(width.?, 200)), @intFromFloat(@max(height.?, 150)));
            return ctl.reply(req, a.print("窗口：{s}{s}", .{ if (state.len > 0) state else "大小不变", if (width != null and height != null) "，改了大小" else "" }) catch "好了", false);
        }
        const draws = !(eql(u8, tool, "ide_tree") or eql(u8, tool, "ide_focus"));
        if (env.minimized and draws) return ctl.reply(req, "窗口最小化了，不建界面也不出画面：先 ide_window {\"state\":\"restore\"}", true);
        if (eql(u8, tool, "ide_screenshot")) {
            if (r.shot != null) return ctl.reply(req, "上一张截图还没做完", true);
            r.shots += 1;
            const path = if (str(args, "path")) |p| r.gpa.dupe(u8, p) catch return ctl.reply(req, "内存不够", true) else std.Io.Dir.path.join(r.gpa, &.{ env.temp_dir, a.print("zig-world-shot-{d}-{d}.png", .{ GetCurrentProcessId(), r.shots }) catch "shot.png" }) catch return ctl.reply(req, "内存不够", true);
            r.shot = .{ .req = req, .path = path };
            r.shot_requested = false;
            return;
        }
        if (eql(u8, tool, "ide_type")) {
            const t = str(args, "text") orelse return ctl.reply(req, "要给 text", true);
            r.push(.{ .text = r.next_arena.allocator().dupe(u8, t) catch return });
            return r.later(req, env, a.print("输入了 {d} 个字节", .{t.len}) catch "输入了");
        }
        if (eql(u8, tool, "ide_key")) {
            const spec = str(args, "keys") orelse return ctl.reply(req, "要给 keys", true);
            var it = std.mem.tokenizeScalar(u8, spec, ' ');
            while (it.next()) |one| {
                const k = parseKey(one) orelse return ctl.reply(req, a.print("不认识的按键：{s}", .{one}) catch "不认识的按键", true);
                r.push(.{ .key = .{ .key = k.key, .pressed = true, .repeat = false, .modifiers = k.mods } });
                r.push(.{ .key = .{ .key = k.key, .pressed = false, .repeat = false, .modifiers = k.mods } });
            }
            return r.later(req, env, a.print("按了 {s}", .{spec}) catch "按了");
        }
        if (eql(u8, tool, "ide_pointer")) {
            const x = num(args, "x") orelse return ctl.reply(req, "要给 x", true);
            const y = num(args, "y") orelse return ctl.reply(req, "要给 y", true);
            const px = x * env.scale;
            const py = y * env.scale;
            r.push(.{ .pointer_moved = .{ px, py } });
            const click = if (args == .object) (if (args.object.get("click")) |v| v == .bool and v.bool else false) else false;
            if (click) {
                const name = str(args, "button") orelse "left";
                const button: platform.PointerButton = if (eql(u8, name, "right")) .right else if (eql(u8, name, "middle")) .middle else .left;
                r.push(.{ .pointer_button = .{ .button = button, .pressed = true, .x = px, .y = py } });
                r.push(.{ .pointer_button = .{ .button = button, .pressed = false, .x = px, .y = py } });
            }
            return r.later(req, env, a.print("指针在 {d},{d}{s}", .{ x, y, if (click) "，点了" else "" }) catch "好了");
        }
        // 下面的都要读屏树
        const arranged = env.arranged orelse return ctl.reply(req, "界面还没建好", true);
        const tree = ui.a11y.Tree.create(r.gpa) catch return ctl.reply(req, "内存不够", true);
        defer tree.release();
        ui.a11y.build(tree, env.core, arranged, env.size, env.focused) catch return ctl.reply(req, "建不了读屏树", true);
        if (eql(u8, tool, "ide_tree")) {
            var aw: std.Io.Writer.Allocating = .init(a);
            const depth: ?usize = if (num(args, "max_depth")) |d| @intFromFloat(@max(d, 0)) else null;
            tree.write(&aw.writer, .{ .scale = env.scale, .ids = true, .filter = str(args, "filter"), .max_depth = depth }) catch {};
            return ctl.reply(req, if (aw.written().len > 0) aw.written() else "（没有对得上的节点）", false);
        }
        const target = str(args, "target") orelse return ctl.reply(req, "要给 target（ide_tree 里的 #id 或名字）", true);
        const nth: usize = if (num(args, "nth")) |n| @intFromFloat(@max(n, 0)) else 0;
        const id = tree.find(target, str(args, "role"), nth) orelse return ctl.reply(req, a.print("找不到 {s}（先用 ide_tree 看看，或者写 #id）", .{target}) catch "找不到", true);
        const node = tree.get(id).?;
        const label = a.print("{t}「{s}」", .{ node.role, node.name }) catch "";
        if (eql(u8, tool, "ide_click")) {
            if (!node.actions.click) {
                // 读屏说它不能点：按它的中心点一下鼠标
                const cx = node.visible.x + node.visible.w / 2;
                const cy = node.visible.y + node.visible.h / 2;
                r.push(.{ .pointer_moved = .{ cx, cy } });
                r.push(.{ .pointer_button = .{ .button = .left, .pressed = true, .x = cx, .y = cy } });
                r.push(.{ .pointer_button = .{ .button = .left, .pressed = false, .x = cx, .y = cy } });
                return r.later(req, env, a.print("在 {s} 的中心点了鼠标（它没有读屏的点击动作）", .{label}) catch "点了");
            }
            r.push(.{ .accessibility_action = .{ .target = id, .action = .click } });
            return r.later(req, env, a.print("点了 {s}", .{label}) catch "点了");
        }
        if (eql(u8, tool, "ide_focus")) {
            r.push(.{ .accessibility_action = .{ .target = id, .action = .focus } });
            return r.later(req, env, a.print("焦点到 {s}", .{label}) catch "好了");
        }
        if (eql(u8, tool, "ide_set_value")) {
            const value = str(args, "value") orelse return ctl.reply(req, "要给 value", true);
            r.push(.{ .accessibility_action = .{ .target = id, .action = .{ .set_value = r.next_arena.allocator().dupe(u8, value) catch return } } });
            return r.later(req, env, a.print("{s} 设成了「{s}」", .{ label, value }) catch "好了");
        }
        if (eql(u8, tool, "ide_expand")) {
            const open = if (args == .object) (if (args.object.get("open")) |v| v == .bool and v.bool else true) else true;
            r.push(.{ .accessibility_action = .{ .target = id, .action = .{ .set_expanded = open } } });
            return r.later(req, env, a.print("{s} {s}", .{ label, if (open) "展开了" else "收起了" }) catch "好了");
        }
        ctl.reply(req, a.print("没有这个工具：{s}", .{tool}) catch "没有这个工具", true);
    }

    /// 每次建完界面：等到了的请求回复
    pub fn tick(r: *Remote, ctl: *Control, builds: u64) void {
        var i: usize = 0;
        while (i < r.waiting.items.len) {
            const w = r.waiting.items[i];
            if (w.due <= builds and r.next.items.len == 0) {
                ctl.reply(w.req, w.text, false);
                r.gpa.free(w.text);
                _ = r.waiting.orderedRemove(i);
            } else i += 1;
        }
    }

    /// 要不要请求这一帧的截图（只请求一次）
    pub fn wantsCapture(r: *Remote) bool {
        if (r.shot == null or r.shot_requested) return false;
        r.shot_requested = true;
        return true;
    }

    /// 截图来了（交换链读回的 BGRA，由 gpa 分配，交给这里释放）：后台线程编 PNG、写到请求的路径、回复。
    /// 4K 的窗口在界面线程里用标准库的 zlib 编要 3 秒多（调试构建），这期间界面卡住；现在用 png 的 `.fast`，还不占界面线程
    pub fn finishShot(r: *Remote, ctl: *Control, width: u32, height: u32, bgra: []u8) void {
        const s = r.shot orelse {
            r.gpa.free(bgra);
            return;
        };
        r.shot = null;
        if (r.encoder) |t| t.join();
        r.encoder = null;
        const job: ShotJob = .{ .gpa = r.gpa, .io = r.io, .ctl = ctl, .shot = s, .width = width, .height = height, .bgra = bgra };
        r.encoder = std.Thread.spawn(.{}, ShotJob.run, .{job}) catch {
            job.run();
            return;
        };
    }

    const ShotJob = struct {
        gpa: Allocator,
        io: std.Io,
        ctl: *Control,
        shot: Shot,
        width: u32,
        height: u32,
        bgra: []u8,

        fn run(j: ShotJob) void {
            defer j.gpa.free(j.bgra);
            defer j.gpa.free(j.shot.path);
            var arena: std.heap.ArenaAllocator = .init(j.gpa);
            defer arena.deinit();
            const a = arena.allocator();
            const bytes = png.encode(a, j.width, j.height, j.bgra, .{ .order = .bgrx }) catch return j.ctl.reply(j.shot.req, "编不了 PNG", true);
            std.Io.Dir.cwd().writeFile(j.io, .{ .sub_path = j.shot.path, .data = bytes }) catch |e| return j.ctl.reply(j.shot.req, a.print("写不了 {s}：{t}", .{ j.shot.path, e }) catch "写不了", true);
            j.ctl.reply(j.shot.req, a.print("截图：{s}（{d}×{d} 物理像素）", .{ j.shot.path, j.width, j.height }) catch "截图好了", false);
        }
    };
};

fn str(v: std.json.Value, key: []const u8) ?[]const u8 {
    if (v != .object) return null;
    const x = v.object.get(key) orelse return null;
    return if (x == .string) x.string else null;
}

fn num(v: std.json.Value, key: []const u8) ?f32 {
    if (v != .object) return null;
    const x = v.object.get(key) orelse return null;
    return switch (x) {
        .integer => |i| @floatFromInt(i),
        .float => |f| @floatCast(f),
        else => null,
    };
}

/// 按键的写法 → 平台按键："Ctrl+Shift+F9"、"Enter"、"Esc"、"Down"、"a"、"7"
pub fn parseKey(spec: []const u8) ?struct { key: platform.Key, mods: platform.Modifiers } {
    var mods: platform.Modifiers = .{};
    var it = std.mem.splitScalar(u8, spec, '+');
    var key: ?platform.Key = null;
    while (it.next()) |raw| {
        const part = std.mem.trim(u8, raw, " ");
        var lower_buf: [32]u8 = undefined;
        if (part.len == 0 or part.len > lower_buf.len) return null;
        const lower = std.ascii.lowerString(&lower_buf, part);
        if (it.peek() != null) {
            if (std.mem.eql(u8, lower, "ctrl") or std.mem.eql(u8, lower, "control")) mods.ctrl = true else if (std.mem.eql(u8, lower, "shift")) mods.shift = true else if (std.mem.eql(u8, lower, "alt")) mods.alt = true else if (std.mem.eql(u8, lower, "win") or std.mem.eql(u8, lower, "meta")) mods.meta = true else return null;
            continue;
        }
        const Alias = struct { []const u8, platform.Key };
        const aliases = [_]Alias{ .{ "esc", .escape }, .{ "return", .enter }, .{ "del", .delete }, .{ "ins", .insert }, .{ "left", .arrow_left }, .{ "right", .arrow_right }, .{ "up", .arrow_up }, .{ "down", .arrow_down }, .{ "pageup", .page_up }, .{ "pagedown", .page_down }, .{ "pgup", .page_up }, .{ "pgdn", .page_down }, .{ "menu", .context_menu } };
        for (aliases) |al| if (std.mem.eql(u8, lower, al[0])) {
            key = al[1];
        };
        if (key == null and lower.len == 1 and std.ascii.isDigit(lower[0])) {
            var b: [8]u8 = undefined;
            key = std.meta.stringToEnum(platform.Key, std.mem.print(&b, "digit{c}", .{lower[0]}) catch return null);
        }
        // 符号键直接写字符："Ctrl+/"、"Ctrl+Shift+["
        const Sym = struct { u8, platform.Key };
        const syms = [_]Sym{ .{ '/', .slash }, .{ '\\', .backslash }, .{ '-', .minus }, .{ '=', .equal }, .{ ',', .comma }, .{ '.', .period }, .{ ';', .semicolon }, .{ '\'', .quote }, .{ '`', .backquote }, .{ '[', .bracket_left }, .{ ']', .bracket_right } };
        if (key == null and lower.len == 1) for (syms) |sy| if (sy[0] == lower[0]) {
            key = sy[1];
        };
        if (key == null) key = std.meta.stringToEnum(platform.Key, lower);
    }
    return .{ .key = key orelse return null, .mods = mods };
}

test "控制端口：工具列表是一行、是合法的 JSON" {
    try std.testing.expect(std.mem.findScalar(u8, tools_json, '\n') == null);
    const v = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, tools_json, .{});
    defer v.deinit();
    try std.testing.expectEqual(@as(usize, 10), v.value.array.items.len);
}

test "控制端口：按键的写法" {
    const t = std.testing;
    const a = parseKey("Ctrl+Shift+F9").?;
    try t.expectEqual(platform.Key.f9, a.key);
    try t.expect(a.mods.ctrl and a.mods.shift and !a.mods.alt);
    try t.expectEqual(platform.Key.escape, parseKey("Esc").?.key);
    try t.expectEqual(platform.Key.arrow_down, parseKey("Down").?.key);
    try t.expectEqual(platform.Key.digit7, parseKey("Alt+7").?.key);
    try t.expectEqual(platform.Key.b, parseKey("ctrl+b").?.key);
    try t.expectEqual(platform.Key.slash, parseKey("Ctrl+/").?.key);
    try t.expectEqual(platform.Key.bracket_left, parseKey("Ctrl+Shift+[").?.key);
    try t.expect(parseKey("Hyper+X") == null);
    try t.expect(parseKey("Nope") == null);
}
