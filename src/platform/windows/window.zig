//! Windows 的窗口：每个窗口一个窗口线程跑 GetMessageW 循环；引擎线程经命令队列改窗口、经事件队列收事件。
//! 移植自 world_engine `platform/windows/mod.rs`、`wndproc.rs`。
//!
//! 和 Rust 版不同（自己定的）：
//! - 事件队列是两个缓冲轮换：窗口线程往"待取"里追加，`poll` 换过来交给引擎线程，事件里的文字切片指进这批的文字缓冲，
//!   活到下一次 `poll`；稳定后每帧不分配；
//! - 锁用 SRWLOCK（平台层本来就是 Windows 专有的，不用 std.Io 的锁）。
const std = @import("std");
const win = @import("win32.zig");
const keymap = @import("keymap.zig");
const frame = @import("frame.zig");
const settings = @import("settings.zig");
const clipboard = @import("clipboard.zig");
const cursors = @import("cursors.zig");
const shell = @import("shell.zig");
const drop = @import("drop.zig");
const uia = @import("uia.zig");
const wake = @import("wake.zig").wake;
const root = @import("../root.zig");
const Allocator = std.mem.Allocator;
const Atomic = std.atomic.Value;
const Event = root.Event;

/// 窗口线程收到它就去取命令队列
const wm_run_commands: win.UINT = win.WM_APP + 1;

// ─── 事件缓冲 ───

const EventBuffer = struct {
    events: std.ArrayList(Event) = .empty,
    text: std.ArrayList(u8) = .empty,
    /// 哪些事件带文字：事件下标、文字在 text 里的起点和长度（追加期间 text 可能搬家，取的时候再拼成切片）
    fixups: std.ArrayList(Fixup) = .empty,

    const Fixup = struct { event: u32, start: u32, len: u32 };

    fn clear(b: *EventBuffer) void {
        b.events.clearRetainingCapacity();
        b.text.clearRetainingCapacity();
        b.fixups.clearRetainingCapacity();
    }
    fn deinit(b: *EventBuffer, gpa: Allocator) void {
        b.events.deinit(gpa);
        b.text.deinit(gpa);
        b.fixups.deinit(gpa);
    }
    /// 把文字切片指到 text 上
    fn resolve(b: *EventBuffer) void {
        for (b.fixups.items) |f| {
            const s = b.text.items[f.start..][0..f.len];
            switch (b.events.items[f.event]) {
                .text => |*t| t.* = s,
                .ime => |*ime| switch (ime.*) {
                    .preedit => |*p| p.text = s,
                    .commit => |*c| c.* = s,
                    else => unreachable,
                },
                .save_path => |*p| p.result = .{ .chosen = s },
                .open_paths => |*p| p.result = .{ .chosen = s },
                .dropped => |*d| switch (d.data) {
                    .files => |*paths| paths.* = s,
                    .text => |*x| x.* = s,
                },
                .accessibility_action => |*r| switch (r.action) {
                    .set_value => |*v| v.* = s,
                    else => unreachable,
                },
                else => unreachable,
            }
        }
    }
};

// ─── 命令 ───

const Command = union(enum) {
    /// 标题在命令文字缓冲里的起点和长度
    set_title: [2]u32,
    /// 链接在命令文字缓冲里的起点和长度（已经查过）
    open_url: [2]u32,
    set_cursor: root.Cursor,
    set_pointer_lock: bool,
    set_ime_area: root.PhysicalRect,
    set_ime_enabled: bool,
    set_visible: bool,
    minimize,
    maximize,
    restore,
    toggle_maximize,
    set_fullscreen: bool,
    set_always_on_top: bool,
    /// 客户区逻辑尺寸
    set_size: [2]u32,
    set_position: [2]i32,
    set_min_size: [2]u32,
    focus,
    request_attention,
    request_close,
    close,
};

/// 请求中的文字由命令队列持有，直到窗口线程退出模态循环。
const FileDialogRequest = union(enum) {
    save: struct { tag: u32, stem: []u8, extension: []u8 },
    open: struct { tag: u64, options: root.OpenOptions },

    fn deinit(req: FileDialogRequest, gpa: Allocator) void {
        switch (req) {
            .save => |s| {
                gpa.free(s.stem);
                gpa.free(s.extension);
            },
            .open => |o| gpa.free(o.options.accept),
        }
    }
};

/// 窗口线程收到它就处理队首的文件对话框，避开取普通命令的循环。
const wm_file_dialog: win.UINT = win.WM_APP + 2;

/// 进全屏之前的样式和位置
const Windowed = struct { style: isize, ex_style: isize, placement: win.WINDOWPLACEMENT };

pub const Window = struct {
    gpa: Allocator,
    thread: ?std.Thread = null,
    hwnd: Atomic(usize) = .init(0),
    width: Atomic(u32) = .init(0),
    height: Atomic(u32) = .init(0),
    dpi: Atomic(u32) = .init(96),
    x: Atomic(i32) = .init(0),
    y: Atomic(i32) = .init(0),
    /// 位 0 最大化、位 1 最小化、位 2 全屏
    status_bits: Atomic(u8) = .init(0),
    min_width: Atomic(u32) = .init(0),
    min_height: Atomic(u32) = .init(0),
    decorations: bool,
    resizable: bool,

    lock: win.Lock = .{},
    pending: EventBuffer = .{},
    consumed: EventBuffer = .{},
    commands: std.ArrayList(Command) = .empty,
    command_text: std.ArrayList(u8) = .empty,
    /// 拖放的接收方（窗口线程回调；引擎线程只经 setDropEffect 写它的原子量）
    drop_target: drop.DropTarget = undefined,
    drop_registered: bool = false,
    /// 无障碍（UIA）的共享状态：窗口、引擎线程和 UIA 的调用线程都碰，提供者可能比窗口活得久（带引用计数）
    a11y: *uia.Hub = undefined,
    /// 打开与保存共用同一个模态队列。
    dialogs: std.ArrayList(FileDialogRequest) = .empty,
    /// 无边框窗口的拖动区域和最大化按钮（引擎线程写、窗口线程命中测试时读，都在锁里）
    chrome_drag: std.ArrayList(root.PhysicalRect) = .empty,
    chrome_maximize: ?root.PhysicalRect = null,

    /// 创建窗口的结果（窗口线程设好后 SetEvent(ready)）
    ready: win.HANDLE,
    create_failed: bool = false,

    /// 下面只在窗口线程里用
    t: ThreadState = .{},

    const ThreadState = struct {
        /// WM_CHAR 分两条发来的代理对，先到的高位
        high_surrogate: ?u16 = null,
        tracking_leave: bool = false,
        /// 无边框窗口的最大化按钮上跟踪离开（非客户区）
        tracking_nc_leave: bool = false,
        maximize_pressed: bool = false,
        /// 上次读到的系统设置，没变就不发事件（系统常常无缘无故广播 WM_SETTINGCHANGE）
        settings: root.SystemSettings = .{},
        cursor: root.Cursor = .arrow,
        ime_area: root.PhysicalRect = .{},
        ime_enabled: bool = true,
        /// 按住的鼠标键数，有键按着时捕获鼠标
        buttons_down: u32 = 0,
        background: ?win.HBRUSH = null,
        fullscreen: ?Windowed = null,
        last_status: u8 = 0,
        /// 窗口线程里取命令的临时列表
        run: std.ArrayList(Command) = .empty,
        run_text: std.ArrayList(u8) = .empty,
        /// 正在取命令（某个命令里系统泵了消息、又来一条 wm_run_commands 时不重入，外层会接着取）
        running_commands: bool = false,
        /// 保存对话框开着（一次只开一个，关了再开队里的下一个）
        in_file_dialog: bool = false,
        pinch: @import("gesture.zig").Pinch = .{},
        /// 指针锁定中（原始输入已登记、光标关在一点、藏起来）
        pointer_locked: bool = false,
        /// 宽字符转 UTF-8 的临时缓冲
        utf16: std.ArrayList(u16) = .empty,
    };

    /// 建窗口：启动窗口线程，等窗口建好再返回。用完 `destroy`。
    pub fn create(gpa: Allocator, options: root.WindowOptions) root.Error!*Window {
        const self = try gpa.create(Window);
        errdefer gpa.destroy(self);
        const ready = win.CreateEventW(null, 1, 0, null) orelse return error.SystemResources;
        errdefer _ = win.CloseHandle(ready);
        self.* = .{
            .gpa = gpa,
            .decorations = options.decorations,
            .resizable = options.resizable,
            .ready = ready,
            .min_width = .init(if (options.min_logical_size) |m| m[0] else 0),
            .min_height = .init(if (options.min_logical_size) |m| m[1] else 0),
        };
        self.a11y = uia.Hub.create(gpa, .{ .ctx = self, .emit = dropEmit, .emitText = dropEmitText, .hwnd = a11yHwnd }) catch return error.OutOfMemory;
        errdefer self.a11y.detach();
        // 标题转宽字符给窗口线程（线程函数参数里带着）
        const title = std.unicode.utf8ToUtf16LeAllocZ(gpa, options.title) catch return error.OutOfMemory;
        defer gpa.free(title);
        self.thread = std.Thread.spawn(.{}, threadMain, .{ self, options, title }) catch return error.ThreadSpawnFailed;
        _ = win.WaitForSingleObject(ready, win.INFINITE);
        if (self.create_failed) {
            self.thread.?.join();
            return error.WindowCreationFailed;
        }
        return self;
    }

    /// 关掉窗口、等窗口线程结束、释放
    pub fn destroy(self: *Window) void {
        self.send(.close);
        if (self.thread) |t| t.join();
        self.a11y.detach();
        _ = win.CloseHandle(self.ready);
        self.pending.deinit(self.gpa);
        self.consumed.deinit(self.gpa);
        self.commands.deinit(self.gpa);
        self.command_text.deinit(self.gpa);
        self.chrome_drag.deinit(self.gpa);
        for (self.dialogs.items) |r| r.deinit(self.gpa);
        self.dialogs.deinit(self.gpa);
        self.t.run.deinit(self.gpa);
        self.t.run_text.deinit(self.gpa);
        self.t.utf16.deinit(self.gpa);
        self.gpa.destroy(self);
    }

    /// 取出到目前为止的所有事件，不阻塞。返回的切片（和事件里的文字）活到下一次 poll
    pub fn poll(self: *Window) []const Event {
        self.consumed.clear();
        self.lock.lock();
        std.mem.swap(EventBuffer, &self.pending, &self.consumed);
        self.lock.unlock();
        self.consumed.resolve();
        return self.consumed.events.items;
    }

    pub fn raw(self: *const Window) root.RawWindow {
        return .{ .windows = .{ .hinstance = win.GetModuleHandleW(null).?, .hwnd = @ptrFromInt(self.hwnd.load(.acquire)) } };
    }

    pub fn size(self: *const Window) root.PhysicalSize {
        return .{ .width = self.width.load(.acquire), .height = self.height.load(.acquire) };
    }

    /// DPI / 96
    pub fn scaleFactor(self: *const Window) f32 {
        return @as(f32, @floatFromInt(self.dpi.load(.acquire))) / 96;
    }

    pub fn status(self: *const Window) root.WindowStatus {
        return statusFromBits(self.status_bits.load(.acquire));
    }

    /// 窗口左上角的屏幕坐标（物理像素）
    pub fn position(self: *const Window) [2]i32 {
        return .{ self.x.load(.acquire), self.y.load(.acquire) };
    }

    pub fn setTitle(self: *Window, title: []const u8) void {
        self.send(.{ .set_title = self.commandText(title) orelse return });
    }
    /// 用默认程序打开网页或邮件地址（只接受 http、https、mailto）；系统打不开时发 open_url_failed
    pub fn openUrl(self: *Window, url: []const u8) error{ InvalidUrl, OutOfMemory }!void {
        if (!shell.validUrl(url)) return error.InvalidUrl;
        self.send(.{ .open_url = self.commandText(url) orelse return error.OutOfMemory });
    }
    /// 弹系统的"另存为"（文件名预填 stem.extension），结果以 save_path 事件送回，tag 原样带回去；一次开一个，多的排队
    pub fn requestSavePath(self: *Window, tag: u32, stem: []const u8, extension: []const u8) error{ InvalidExtension, OutOfMemory }!void {
        var probe: [512]u8 = undefined;
        _ = shell.suggestedName(&probe, stem, extension) catch |e| switch (e) {
            error.InvalidExtension => return error.InvalidExtension,
            error.NoSpaceLeft => {},
        };
        const name = try self.gpa.dupe(u8, stem);
        errdefer self.gpa.free(name);
        const ext = try self.gpa.dupe(u8, extension);
        errdefer self.gpa.free(ext);
        try self.enqueueDialog(.{ .save = .{ .tag = tag, .stem = name, .extension = ext } });
    }

    pub fn requestOpenPaths(self: *Window, tag: u64, options: root.OpenOptions) error{OutOfMemory}!void {
        var copy = options;
        copy.accept = try self.gpa.dupe(u8, options.accept);
        errdefer self.gpa.free(copy.accept);
        try self.enqueueDialog(.{ .open = .{ .tag = tag, .options = copy } });
    }

    fn enqueueDialog(self: *Window, req: FileDialogRequest) error{OutOfMemory}!void {
        self.lock.lock();
        self.dialogs.append(self.gpa, req) catch |err| {
            self.lock.unlock();
            return err;
        };
        if (self.hwndPtr()) |hwnd| {
            if (win.PostMessageW(hwnd, wm_file_dialog, 0, 0) != 0) {
                self.lock.unlock();
                return;
            }
        }
        _ = self.dialogs.pop();
        self.lock.unlock();
        defer req.deinit(self.gpa);
        switch (req) {
            .save => |s| self.emit(.{ .save_path = .{ .tag = s.tag, .result = .failed } }),
            .open => |o| self.emit(.{ .open_paths = .{ .tag = o.tag, .directory = o.options.directory, .result = .failed } }),
        }
    }

    /// 无障碍：交一棵新的树（拿走调用方的那份引用）。和上一棵比较，有读屏在听时发 UIA 事件。
    /// 收到 accessibility_requested 之后才需要调（没人要时不用每帧建树）
    pub fn setAccessibilityTree(self: *Window, tree: *root.a11y.Tree) void {
        self.a11y.update(tree);
    }

    /// 有无障碍客户端来要过界面（之后要每帧建树）
    pub fn accessibilityActive(self: *const Window) bool {
        return self.a11y.requested.load(.acquire);
    }

    /// 拖放：界面对当前拖进来的东西的决定（收到 drag_entered / drag_moved 时调；一次新的拖动开始时清回 none）
    pub fn setDropEffect(self: *Window, e: root.DropEffect) void {
        self.drop_target.setEffect(e);
    }

    /// 命令带的文字放进命令文字缓冲，返回起点和长度
    fn commandText(self: *Window, text: []const u8) ?[2]u32 {
        self.lock.lock();
        defer self.lock.unlock();
        const start: u32 = @intCast(self.command_text.items.len);
        self.command_text.appendSlice(self.gpa, text) catch return null;
        return .{ start, @intCast(text.len) };
    }
    pub fn setCursor(self: *Window, c: root.Cursor) void {
        self.send(.{ .set_cursor = c });
    }
    /// 指针锁定（视口里拖动转视角）：光标藏起来、关在锁定时的位置，移动以 pointer_delta（原始输入的相对量）送来；
    /// 窗口失去焦点时自动解除并发 pointer_lock_lost
    pub fn setPointerLock(self: *Window, on: bool) void {
        self.send(.{ .set_pointer_lock = on });
    }
    /// 输入法的组字框和候选框跟着这个区域（光标所在那一行）
    pub fn setImeArea(self: *Window, area: root.PhysicalRect) void {
        self.send(.{ .set_ime_area = area });
    }
    /// 焦点不在文字输入上时关掉输入法，免得按键被它吃掉
    pub fn setImeEnabled(self: *Window, on: bool) void {
        self.send(.{ .set_ime_enabled = on });
    }
    pub fn setVisible(self: *Window, on: bool) void {
        self.send(.{ .set_visible = on });
    }
    pub fn minimize(self: *Window) void {
        self.send(.minimize);
    }
    pub fn maximize(self: *Window) void {
        self.send(.maximize);
    }
    pub fn restore(self: *Window) void {
        self.send(.restore);
    }
    pub fn toggleMaximize(self: *Window) void {
        self.send(.toggle_maximize);
    }
    pub fn setFullscreen(self: *Window, on: bool) void {
        self.send(.{ .set_fullscreen = on });
    }
    pub fn setAlwaysOnTop(self: *Window, on: bool) void {
        self.send(.{ .set_always_on_top = on });
    }
    /// 客户区逻辑尺寸（最大化、全屏时不动）
    pub fn setSize(self: *Window, logical_width: u32, logical_height: u32) void {
        self.send(.{ .set_size = .{ logical_width, logical_height } });
    }
    pub fn setPosition(self: *Window, x: i32, y: i32) void {
        self.send(.{ .set_position = .{ x, y } });
    }
    pub fn setMinSize(self: *Window, logical_width: u32, logical_height: u32) void {
        self.send(.{ .set_min_size = .{ logical_width, logical_height } });
    }
    /// 提到最前并给键盘焦点（最小化的先恢复）
    pub fn focus(self: *Window) void {
        self.send(.focus);
    }
    /// 任务栏图标闪烁，提醒用户回来
    pub fn requestAttention(self: *Window) void {
        self.send(.request_attention);
    }
    /// 和点关闭按钮一样：窗口不立刻关，发 close_requested
    pub fn requestClose(self: *Window) void {
        self.send(.request_close);
    }
    /// 无边框窗口的拖动区域和最大化按钮（拷一份，布局变了就重新设）；有系统标题栏的窗口忽略
    pub fn setChrome(self: *Window, chrome: root.Chrome) void {
        self.lock.lock();
        defer self.lock.unlock();
        self.chrome_drag.clearRetainingCapacity();
        self.chrome_drag.appendSlice(self.gpa, chrome.drag) catch {};
        self.chrome_maximize = chrome.maximize_button;
    }
    /// 窗口线程：登记 / 注销鼠标的原始输入，把光标关在现在的位置（1×1 的裁剪框）并藏起来；解除时放开、显示
    fn pointerLock(self: *Window, hwnd: win.HWND, on: bool) void {
        if (on == self.t.pointer_locked) return;
        const device: win.RAWINPUTDEVICE = .{ .usUsagePage = 0x01, .usUsage = 0x02, .dwFlags = if (on) 0 else win.RIDEV_REMOVE, .hwndTarget = if (on) hwnd else null };
        if (win.RegisterRawInputDevices(@ptrCast(&device), 1, @sizeOf(win.RAWINPUTDEVICE)) == 0 and on) return;
        self.t.pointer_locked = on;
        if (on) {
            var p: win.POINT = undefined;
            if (win.GetCursorPos(&p) != 0) _ = win.ClipCursor(&.{ .left = p.x, .top = p.y, .right = p.x + 1, .bottom = p.y + 1 });
            _ = win.SetCursor(null);
        } else {
            _ = win.ClipCursor(null);
            _ = win.SetCursor(loadCursor(self.t.cursor, self.dpi.load(.acquire)));
        }
    }

    /// 读剪贴板里的文字（UTF-8，换行是 `\n`），调用方用 gpa 释放。哪个线程调都行
    pub fn clipboardGet(self: *Window, gpa: Allocator) root.ClipboardError![]u8 {
        return clipboard.get(gpa, self.hwndPtr());
    }
    /// 把文字放进剪贴板（窗口是所有者）
    pub fn clipboardSet(self: *Window, text: []const u8) root.ClipboardError!void {
        return clipboard.set(self.gpa, self.hwndPtr(), text);
    }

    fn send(self: *Window, c: Command) void {
        self.lock.lock();
        self.commands.append(self.gpa, c) catch {};
        self.lock.unlock();
        // 窗口已经销毁时只是失败
        _ = win.PostMessageW(self.hwndPtr(), wm_run_commands, 0, 0);
    }

    fn hwndPtr(self: *const Window) ?win.HWND {
        const h = self.hwnd.load(.acquire);
        return if (h == 0) null else @ptrFromInt(h);
    }

    // ─── 窗口线程 ───

    /// 追加一个事件（窗口线程），顺手唤醒引擎线程
    fn emit(self: *Window, e: Event) void {
        self.lock.lock();
        self.pending.events.append(self.gpa, e) catch {};
        self.lock.unlock();
        wake();
    }

    /// 追加一个带文字的事件：text 先放进待取的文字缓冲，取的时候再拼切片
    fn emitText(self: *Window, e: Event, text: []const u8) void {
        self.lock.lock();
        defer self.lock.unlock();
        const b = &self.pending;
        if (text.len > std.math.maxInt(u32) -| b.text.items.len or b.events.items.len > std.math.maxInt(u32)) return;
        b.text.ensureUnusedCapacity(self.gpa, text.len) catch return;
        b.events.ensureUnusedCapacity(self.gpa, 1) catch return;
        b.fixups.ensureUnusedCapacity(self.gpa, 1) catch return;
        b.fixups.appendAssumeCapacity(.{ .event = @intCast(b.events.items.len), .start = @intCast(b.text.items.len), .len = @intCast(text.len) });
        b.text.appendSliceAssumeCapacity(text);
        b.events.appendAssumeCapacity(e);
        wake();
    }

    fn threadMain(self: *Window, options: root.WindowOptions, title: [:0]const u16) void {
        // OLE 的单线程套间：拖放、外壳（打开链接、保存对话框）都要
        const ole = win.OleInitialize(null) >= 0;
        defer if (ole) win.OleUninitialize();
        if (!registerClass()) {
            self.create_failed = true;
            _ = win.SetEvent(self.ready);
            return;
        }
        var style = win.WS_OVERLAPPEDWINDOW;
        if (!options.resizable) style &= ~(win.WS_THICKFRAME | win.WS_MAXIMIZEBOX);
        const dpi = win.GetDpiForSystem();
        const scale = @as(f32, @floatFromInt(dpi)) / 96;
        var rect: win.RECT = .{ .right = @intFromFloat(@round(@as(f32, @floatFromInt(options.logical_width)) * scale)), .bottom = @intFromFloat(@round(@as(f32, @floatFromInt(options.logical_height)) * scale)) };
        // 无边框窗口整个都是客户区
        if (options.decorations) _ = win.AdjustWindowRectExForDpi(&rect, style, 0, win.WS_EX_APPWINDOW, dpi);
        const bg = options.background;
        self.t.background = win.CreateSolidBrush(@as(u32, bg[0]) | (@as(u32, bg[1]) << 8) | (@as(u32, bg[2]) << 16));
        const pos = options.position;
        const hwnd = win.CreateWindowExW(
            win.WS_EX_APPWINDOW,
            class_name,
            title.ptr,
            style,
            if (pos) |p| p[0] else win.CW_USEDEFAULT,
            if (pos) |p| p[1] else win.CW_USEDEFAULT,
            rect.right - rect.left,
            rect.bottom - rect.top,
            null,
            null,
            win.GetModuleHandleW(null),
            self,
        ) orelse {
            if (self.t.background) |b| _ = win.DeleteObject(b);
            self.create_failed = true;
            _ = win.SetEvent(self.ready);
            return;
        };
        self.hwnd.store(@intFromPtr(hwnd), .release);
        self.dpi.store(win.GetDpiForWindow(hwnd), .release);
        self.t.settings = settings.read();
        if (!options.decorations) frame.enableBorderless(hwnd);
        self.drop_target = .{ .sink = .{ .ctx = self, .emit = dropEmit, .emitText = dropEmitText, .toClient = dropToClient }, .gpa = self.gpa };
        self.drop_registered = ole and win.RegisterDragDrop(hwnd, &self.drop_target.com) == win.S_OK;
        var client: win.RECT = .{};
        _ = win.GetClientRect(hwnd, &client);
        self.width.store(@intCast(@max(client.right, 0)), .release);
        self.height.store(@intCast(@max(client.bottom, 0)), .release);
        if (options.always_on_top) _ = win.SetWindowPos(hwnd, win.hwndTopmost(), 0, 0, 0, 0, win.SWP_NOMOVE | win.SWP_NOSIZE | win.SWP_NOACTIVATE);
        var wr: win.RECT = .{};
        _ = win.GetWindowRect(hwnd, &wr);
        self.x.store(wr.left, .release);
        self.y.store(wr.top, .release);
        if (options.visible) _ = win.ShowWindow(hwnd, if (options.maximized) win.SW_MAXIMIZE else win.SW_SHOW);
        // 首次显示会同步激活输入法，显示完再放行调用线程（避免和图形驱动第一次加载互相等）
        _ = win.SetEvent(self.ready);

        var msg: win.MSG = undefined;
        while (win.GetMessageW(&msg, null, 0, 0) > 0) {
            _ = win.TranslateMessage(&msg);
            _ = win.DispatchMessageW(&msg);
        }
        if (self.t.background) |b| _ = win.DeleteObject(b);
    }

    fn dropEmit(ctx: *anyopaque, e: Event) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        self.emit(e);
    }
    fn dropEmitText(ctx: *anyopaque, e: Event, text: []const u8) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        self.emitText(e, text);
    }
    fn a11yHwnd(ctx: *anyopaque) ?win.HWND {
        const self: *Window = @ptrCast(@alignCast(ctx));
        return self.hwndPtr();
    }
    fn dropToClient(ctx: *anyopaque, x: i32, y: i32) [2]f32 {
        const self: *Window = @ptrCast(@alignCast(ctx));
        var p: win.POINT = .{ .x = x, .y = y };
        if (self.hwndPtr()) |h| _ = win.ScreenToClient(h, &p);
        return .{ @floatFromInt(p.x), @floatFromInt(p.y) };
    }

    fn statusFromBits(b: u8) root.WindowStatus {
        return .{ .maximized = b & 1 != 0, .minimized = b & 2 != 0, .fullscreen = b & 4 != 0 };
    }

    /// 最大化 / 最小化 / 全屏变了就发事件
    fn syncStatus(self: *Window, hwnd: win.HWND) void {
        // 全屏时不算最大化（从最大化进全屏，系统还记着 zoomed）
        const b: u8 = @as(u8, @intFromBool(win.IsZoomed(hwnd) != 0 and self.t.fullscreen == null)) | (@as(u8, @intFromBool(win.IsIconic(hwnd) != 0)) << 1) | (@as(u8, @intFromBool(self.t.fullscreen != null)) << 2);
        self.status_bits.store(b, .release);
        if (b != self.t.last_status) {
            self.t.last_status = b;
            self.emit(.{ .status_changed = statusFromBits(b) });
        }
    }

    fn handle(self: *Window, hwnd: win.HWND, msg: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) win.LRESULT {
        switch (msg) {
            wm_run_commands => {
                if (self.t.running_commands) return 0;
                self.t.running_commands = true;
                defer self.t.running_commands = false;
                while (true) {
                    self.lock.lock();
                    std.mem.swap(std.ArrayList(Command), &self.commands, &self.t.run);
                    std.mem.swap(std.ArrayList(u8), &self.command_text, &self.t.run_text);
                    self.lock.unlock();
                    if (self.t.run.items.len == 0) break;
                    for (self.t.run.items) |c| self.runCommand(hwnd, c);
                    self.t.run.clearRetainingCapacity();
                    self.t.run_text.clearRetainingCapacity();
                }
                return 0;
            },
            wm_file_dialog => {
                if (self.t.in_file_dialog) return 0;
                self.lock.lock();
                const req = if (self.dialogs.items.len > 0) self.dialogs.orderedRemove(0) else null;
                self.lock.unlock();
                const r = req orelse return 0;
                defer r.deinit(self.gpa);
                self.t.in_file_dialog = true;
                const result = switch (r) {
                    .save => |s| shell.chooseSavePath(self.gpa, hwnd, s.stem, s.extension),
                    .open => |o| shell.chooseOpenPaths(self.gpa, hwnd, o.options),
                };
                self.t.in_file_dialog = false;
                const outcome: root.PathDialogResult = switch (result) {
                    .chosen, .cancelled => .cancelled,
                    .failed => .failed,
                };
                const event: Event = switch (r) {
                    .save => |s| .{ .save_path = .{ .tag = s.tag, .result = outcome } },
                    .open => |o| .{ .open_paths = .{ .tag = o.tag, .directory = o.options.directory, .result = outcome } },
                };
                if (result == .chosen) {
                    defer self.gpa.free(result.chosen);
                    self.emitText(event, result.chosen);
                } else self.emit(event);
                // 模态期间新来的消息可能已经被重入的过程取走，退出后重新检查队列。
                self.lock.lock();
                const more = self.dialogs.items.len != 0;
                self.lock.unlock();
                if (more) _ = win.PostMessageW(hwnd, wm_file_dialog, 0, 0);
                return 0;
            },
            win.WM_GESTURE => switch (self.t.pinch.read(lparam)) {
                .not_zoom => return win.DefWindowProcW(hwnd, msg, wparam, lparam),
                .zoom => |z| {
                    if (z.factor) |f| {
                        var p: win.POINT = .{ .x = z.x, .y = z.y };
                        _ = win.ScreenToClient(hwnd, &p);
                        self.emit(.{ .pinch = .{ .x = @floatFromInt(p.x), .y = @floatFromInt(p.y), .factor = f } });
                    }
                    return 0;
                },
            },
            win.WM_CLOSE => {
                self.emit(.close_requested);
                return 0;
            },
            win.WM_DESTROY => {
                uia.Hub.disconnect(hwnd);
                _ = win.RevokeDragDrop(hwnd);
                _ = win.SetWindowLongPtrW(hwnd, win.GWLP_USERDATA, 0);
                self.hwnd.store(0, .release);
                win.PostQuitMessage(0);
                return 0;
            },
            win.WM_ERASEBKGND => {
                var r: win.RECT = .{};
                _ = win.GetClientRect(hwnd, &r);
                if (self.t.background) |b| _ = win.FillRect(@ptrFromInt(wparam), &r, b);
                return 1;
            },
            win.WM_SIZE => {
                const w: u32 = if (wparam == win.SIZE_MINIMIZED) 0 else win.loword(lparam);
                const h: u32 = if (wparam == win.SIZE_MINIMIZED) 0 else win.hiword(lparam);
                self.width.store(w, .release);
                self.height.store(h, .release);
                self.emit(.{ .resized = .{ .width = w, .height = h } });
                self.syncStatus(hwnd);
                return 0;
            },
            win.WM_MOVE => {
                var r: win.RECT = .{};
                _ = win.GetWindowRect(hwnd, &r);
                self.x.store(r.left, .release);
                self.y.store(r.top, .release);
                self.emit(.{ .moved = .{ r.left, r.top } });
                return 0;
            },
            win.WM_GETMINMAXINFO => {
                const info: *win.MINMAXINFO = @ptrFromInt(@as(usize, @bitCast(lparam)));
                const mw = self.min_width.load(.acquire);
                const mh = self.min_height.load(.acquire);
                if (mw != 0 or mh != 0) {
                    // 客户区最小尺寸换成整个窗口的
                    const dpi = win.GetDpiForWindow(hwnd);
                    const s = @as(f32, @floatFromInt(dpi)) / 96;
                    var r: win.RECT = .{ .right = @intFromFloat(@as(f32, @floatFromInt(mw)) * s), .bottom = @intFromFloat(@as(f32, @floatFromInt(mh)) * s) };
                    if (self.decorations) _ = win.AdjustWindowRectExForDpi(&r, @truncate(@as(usize, @bitCast(win.GetWindowLongPtrW(hwnd, win.GWL_STYLE)))), 0, win.WS_EX_APPWINDOW, dpi);
                    info.ptMinTrackSize = .{ .x = r.right - r.left, .y = r.bottom - r.top };
                }
                return 0;
            },
            // 无边框窗口：整个窗口都是客户区，拖动、调整大小、最大化按钮由命中测试告诉系统
            win.WM_NCCALCSIZE => {
                if (self.decorations or wparam == 0) return win.DefWindowProcW(hwnd, msg, wparam, lparam);
                frame.calcClientArea(hwnd, @ptrFromInt(@as(usize, @bitCast(lparam))), self.dpi.load(.acquire), self.t.fullscreen != null);
                return 0;
            },
            win.WM_NCHITTEST => {
                if (self.decorations) return win.DefWindowProcW(hwnd, msg, wparam, lparam);
                return self.chromeHit(hwnd, frame.toClient(hwnd, lparam));
            },
            // 最大化按钮不是 HTCLIENT，鼠标消息走非客户区的版本：悬停、按下照常通知界面，真正的最大化在松开时做
            win.WM_NCMOUSEMOVE => {
                if (self.decorations or @as(win.LRESULT, @bitCast(wparam)) != win.HTMAXBUTTON) return win.DefWindowProcW(hwnd, msg, wparam, lparam);
                if (!self.t.tracking_nc_leave) {
                    var tme: win.TRACKMOUSEEVENT = .{ .dwFlags = win.TME_LEAVE | win.TME_NONCLIENT, .hwndTrack = hwnd };
                    _ = win.TrackMouseEvent(&tme);
                    self.t.tracking_nc_leave = true;
                }
                self.emit(.{ .pointer_moved = frame.toClient(hwnd, lparam) });
                return win.DefWindowProcW(hwnd, msg, wparam, lparam);
            },
            win.WM_NCMOUSELEAVE => {
                if (self.decorations) return win.DefWindowProcW(hwnd, msg, wparam, lparam);
                self.t.tracking_nc_leave = false;
                self.emit(.pointer_left);
                return 0;
            },
            win.WM_NCLBUTTONDOWN, win.WM_NCLBUTTONDBLCLK => {
                if (self.decorations or @as(win.LRESULT, @bitCast(wparam)) != win.HTMAXBUTTON) return win.DefWindowProcW(hwnd, msg, wparam, lparam);
                const p = frame.toClient(hwnd, lparam);
                self.t.maximize_pressed = true;
                _ = win.SetCapture(hwnd);
                self.emit(.{ .pointer_button = .{ .button = .left, .pressed = true, .x = p[0], .y = p[1] } });
                return 0;
            },
            win.WM_NCRBUTTONDOWN, win.WM_NCRBUTTONUP => {
                if (self.decorations or @as(win.LRESULT, @bitCast(wparam)) != win.HTCAPTION) return win.DefWindowProcW(hwnd, msg, wparam, lparam);
                if (msg == win.WM_NCRBUTTONUP) frame.showSystemMenu(hwnd, self.resizable, lparam);
                return 0;
            },
            win.WM_NCLBUTTONUP => {
                if (self.t.maximize_pressed) self.finishMaximizePress(hwnd, frame.toClient(hwnd, lparam)) else if (self.decorations or @as(win.LRESULT, @bitCast(wparam)) != win.HTMAXBUTTON) return win.DefWindowProcW(hwnd, msg, wparam, lparam);
                return 0;
            },
            win.WM_CAPTURECHANGED => {
                if (self.t.maximize_pressed) {
                    self.t.maximize_pressed = false;
                    self.emit(.{ .pointer_button = .{ .button = .left, .pressed = false, .x = -1, .y = -1 } });
                }
                return win.DefWindowProcW(hwnd, msg, wparam, lparam);
            },
            win.WM_SETTINGCHANGE, win.WM_SYSCOLORCHANGE, win.WM_THEMECHANGED => {
                const now = settings.read();
                if (!std.meta.eql(now, self.t.settings)) {
                    self.t.settings = now;
                    self.emit(.{ .settings_changed = now });
                }
                return win.DefWindowProcW(hwnd, msg, wparam, lparam);
            },
            win.WM_DPICHANGED => {
                const dpi: u32 = win.loword(wparam);
                self.dpi.store(dpi, .release);
                const r: *const win.RECT = @ptrFromInt(@as(usize, @bitCast(lparam)));
                _ = win.SetWindowPos(hwnd, null, r.left, r.top, r.right - r.left, r.bottom - r.top, win.SWP_NOZORDER | win.SWP_NOACTIVATE);
                self.emit(.{ .scale_changed = @as(f32, @floatFromInt(dpi)) / 96 });
                return 0;
            },
            win.WM_SETFOCUS => {
                self.emit(.{ .focused = true });
                return 0;
            },
            win.WM_KILLFOCUS => {
                if (self.t.pointer_locked) {
                    self.pointerLock(hwnd, false);
                    self.emit(.pointer_lock_lost);
                }
                self.emit(.{ .focused = false });
                return 0;
            },
            win.WM_INPUT => {
                // 锁定时的相对移动（绝对坐标的设备，远程桌面、触控板的绝对模式不算）
                var data: win.RAWINPUT = undefined;
                var len: win.UINT = @sizeOf(win.RAWINPUT);
                if (self.t.pointer_locked and win.GetRawInputData(@ptrFromInt(@as(usize, @bitCast(lparam))), win.RID_INPUT, &data, &len, @sizeOf(win.RAWINPUTHEADER)) != std.math.maxInt(win.UINT) and
                    data.header.dwType == win.RIM_TYPEMOUSE and data.mouse.usFlags & win.MOUSE_MOVE_ABSOLUTE == 0 and (data.mouse.lLastX != 0 or data.mouse.lLastY != 0))
                    self.emit(.{ .pointer_delta = .{ @floatFromInt(data.mouse.lLastX), @floatFromInt(data.mouse.lLastY) } });
                return win.DefWindowProcW(hwnd, msg, wparam, lparam);
            },
            win.WM_SETCURSOR => {
                if (win.loword(lparam) == win.HTCLIENT and self.t.pointer_locked) {
                    _ = win.SetCursor(null);
                    return 1;
                }
                if (win.loword(lparam) == win.HTCLIENT) {
                    _ = win.SetCursor(loadCursor(self.t.cursor, self.dpi.load(.acquire)));
                    return 1;
                }
                return win.DefWindowProcW(hwnd, msg, wparam, lparam);
            },
            win.WM_MOUSEMOVE => {
                if (!self.t.tracking_leave) {
                    var tme: win.TRACKMOUSEEVENT = .{ .dwFlags = win.TME_LEAVE, .hwndTrack = hwnd };
                    _ = win.TrackMouseEvent(&tme);
                    self.t.tracking_leave = true;
                }
                self.emit(.{ .pointer_moved = .{ @floatFromInt(win.xFromLparam(lparam)), @floatFromInt(win.yFromLparam(lparam)) } });
                return 0;
            },
            win.WM_MOUSELEAVE => {
                self.t.tracking_leave = false;
                self.emit(.pointer_left);
                return 0;
            },
            win.WM_LBUTTONDOWN, win.WM_LBUTTONUP, win.WM_RBUTTONDOWN, win.WM_RBUTTONUP, win.WM_MBUTTONDOWN, win.WM_MBUTTONUP, win.WM_XBUTTONDOWN, win.WM_XBUTTONUP => {
                const button: root.PointerButton, const pressed = switch (msg) {
                    win.WM_LBUTTONDOWN => .{ .left, true },
                    win.WM_LBUTTONUP => .{ .left, false },
                    win.WM_RBUTTONDOWN => .{ .right, true },
                    win.WM_RBUTTONUP => .{ .right, false },
                    win.WM_MBUTTONDOWN => .{ .middle, true },
                    win.WM_MBUTTONUP => .{ .middle, false },
                    else => .{ if (win.hiword(wparam) == win.XBUTTON1) .back else .forward, msg == win.WM_XBUTTONDOWN },
                };
                if (msg == win.WM_LBUTTONUP and self.t.maximize_pressed) {
                    self.finishMaximizePress(hwnd, .{ @floatFromInt(win.xFromLparam(lparam)), @floatFromInt(win.yFromLparam(lparam)) });
                    return 0;
                }
                // 有键按着时捕获鼠标：拖出窗口外也收得到移动和松开
                if (pressed) {
                    if (self.t.buttons_down == 0) _ = win.SetCapture(hwnd);
                    self.t.buttons_down += 1;
                } else {
                    self.t.buttons_down -|= 1;
                    if (self.t.buttons_down == 0 and !self.t.maximize_pressed) _ = win.ReleaseCapture();
                }
                self.emit(.{ .pointer_button = .{ .button = button, .pressed = pressed, .x = @floatFromInt(win.xFromLparam(lparam)), .y = @floatFromInt(win.yFromLparam(lparam)) } });
                // 侧键要返回 TRUE
                return if (msg == win.WM_XBUTTONDOWN or msg == win.WM_XBUTTONUP) 1 else 0;
            },
            win.WM_MOUSEWHEEL, win.WM_MOUSEHWHEEL => {
                const d = @as(f32, @floatFromInt(@as(i16, @bitCast(win.hiword(wparam))))) / win.WHEEL_DELTA;
                self.emit(.{ .scroll = .{ .lines = if (msg == win.WM_MOUSEWHEEL) .{ 0, d } else .{ d, 0 } } });
                return 0;
            },
            win.WM_KEYDOWN, win.WM_KEYUP, win.WM_SYSKEYDOWN, win.WM_SYSKEYUP => {
                const pressed = msg == win.WM_KEYDOWN or msg == win.WM_SYSKEYDOWN;
                const l: usize = @bitCast(lparam);
                const k = keymap.fromMessage(wparam, lparam);
                self.emit(.{ .key = .{ .key = k.key, .pressed = pressed, .repeat = pressed and (l >> 30) & 1 == 1, .modifiers = modifiers(), .scan = k.scan, .vk = k.vk } });
                // Alt+F4 等系统组合键仍交给系统
                if (msg == win.WM_SYSKEYDOWN or msg == win.WM_SYSKEYUP) return win.DefWindowProcW(hwnd, msg, wparam, lparam);
                return 0;
            },
            // 单按 Alt 不进菜单模式；Alt+字母不响铃
            win.WM_SYSCOMMAND => return if (wparam & 0xFFF0 == win.SC_KEYMENU and lparam != ' ') 0 else win.DefWindowProcW(hwnd, msg, wparam, lparam),
            win.WM_SYSCHAR => return if (wparam == ' ') win.DefWindowProcW(hwnd, msg, wparam, lparam) else 0,
            win.WM_CHAR => {
                self.onChar(@truncate(wparam));
                return 0;
            },
            // 组字文字我们自己在输入框里画，不要系统的组字框
            win.WM_IME_SETCONTEXT => return win.DefWindowProcW(hwnd, msg, wparam, lparam & ~win.ISC_SHOWUICOMPOSITIONWINDOW),
            win.WM_IME_STARTCOMPOSITION => {
                self.emit(.{ .ime = .start });
                placeImeWindows(hwnd, self.t.ime_area);
                return 0;
            },
            win.WM_IME_COMPOSITION => {
                self.onImeComposition(hwnd, @truncate(@as(usize, @bitCast(lparam))));
                return 0;
            },
            win.WM_IME_ENDCOMPOSITION => {
                self.emit(.{ .ime = .end });
                return 0;
            },
            // UIA 来要根元素（其它对象 id 交给默认处理）
            win.WM_GETOBJECT => return self.a11y.getObject(hwnd, wparam, lparam) orelse win.DefWindowProcW(hwnd, msg, wparam, lparam),
            else => return win.DefWindowProcW(hwnd, msg, wparam, lparam),
        }
    }

    fn runCommand(self: *Window, hwnd: win.HWND, c: Command) void {
        switch (c) {
            .set_title => |r| {
                const t = self.t.run_text.items[r[0]..][0..r[1]];
                const w = std.unicode.utf8ToUtf16LeAllocZ(self.gpa, t) catch return;
                defer self.gpa.free(w);
                _ = win.SetWindowTextW(hwnd, w.ptr);
            },
            .open_url => |r| if (!shell.openUrl(self.gpa, hwnd, self.t.run_text.items[r[0]..][0..r[1]])) self.emit(.open_url_failed),
            .set_cursor => |cur| {
                self.t.cursor = cur;
                if (!self.t.pointer_locked) _ = win.SetCursor(loadCursor(cur, self.dpi.load(.acquire)));
            },
            .set_pointer_lock => |on| self.pointerLock(hwnd, on),
            .set_ime_area => |a| {
                self.t.ime_area = a;
                placeImeWindows(hwnd, a);
            },
            .set_ime_enabled => |on| if (on != self.t.ime_enabled) {
                self.t.ime_enabled = on;
                _ = win.ImmAssociateContextEx(hwnd, null, if (on) win.IACE_DEFAULT else 0);
            },
            .set_visible => |on| _ = win.ShowWindow(hwnd, if (on) win.SW_SHOW else win.SW_HIDE),
            .minimize => _ = win.ShowWindow(hwnd, win.SW_MINIMIZE),
            .maximize => self.maximizeNow(hwnd),
            .restore => self.restoreNow(hwnd),
            .toggle_maximize => self.toggleMaximizeNow(hwnd),
            .set_fullscreen => |on| {
                self.setFullscreenNow(hwnd, on);
                self.syncStatus(hwnd);
            },
            .set_always_on_top => |on| _ = win.SetWindowPos(hwnd, if (on) win.hwndTopmost() else win.hwndNoTopmost(), 0, 0, 0, 0, win.SWP_NOMOVE | win.SWP_NOSIZE | win.SWP_NOACTIVATE),
            .set_size => |s| if (self.t.fullscreen == null and win.IsZoomed(hwnd) == 0) {
                const dpi = win.GetDpiForWindow(hwnd);
                const k = @as(f32, @floatFromInt(dpi)) / 96;
                var r: win.RECT = .{ .right = @intFromFloat(@round(@as(f32, @floatFromInt(s[0])) * k)), .bottom = @intFromFloat(@round(@as(f32, @floatFromInt(s[1])) * k)) };
                if (self.decorations) _ = win.AdjustWindowRectExForDpi(&r, @truncate(@as(usize, @bitCast(win.GetWindowLongPtrW(hwnd, win.GWL_STYLE)))), 0, win.WS_EX_APPWINDOW, dpi);
                _ = win.SetWindowPos(hwnd, null, 0, 0, r.right - r.left, r.bottom - r.top, win.SWP_NOMOVE | win.SWP_NOZORDER | win.SWP_NOACTIVATE);
            },
            .set_position => |p| _ = win.SetWindowPos(hwnd, null, p[0], p[1], 0, 0, win.SWP_NOSIZE | win.SWP_NOZORDER | win.SWP_NOACTIVATE),
            .set_min_size => |s| {
                self.min_width.store(s[0], .release);
                self.min_height.store(s[1], .release);
            },
            .focus => {
                if (win.IsIconic(hwnd) != 0) _ = win.ShowWindow(hwnd, win.SW_RESTORE);
                _ = win.SetForegroundWindow(hwnd);
            },
            .request_attention => {
                const fi: win.FLASHWINFO = .{ .hwnd = hwnd, .dwFlags = win.FLASHW_ALL | win.FLASHW_TIMERNOFG, .uCount = 0, .dwTimeout = 0 };
                _ = win.FlashWindowEx(&fi);
            },
            .request_close => self.emit(.close_requested),
            .close => {
                self.a11y.disconnectClients();
                _ = win.DestroyWindow(hwnd);
            },
        }
    }

    /// 最大化（不能调整大小的窗口不动；全屏时先退出全屏）
    fn maximizeNow(self: *Window, hwnd: win.HWND) void {
        if (!self.resizable) return;
        self.setFullscreenNow(hwnd, false);
        _ = win.ShowWindow(hwnd, win.SW_MAXIMIZE);
    }

    fn restoreNow(self: *Window, hwnd: win.HWND) void {
        if (self.t.fullscreen != null) self.setFullscreenNow(hwnd, false) else _ = win.ShowWindow(hwnd, win.SW_RESTORE);
    }

    fn chromeHit(self: *Window, hwnd: win.HWND, point: [2]f32) win.LRESULT {
        if (self.t.fullscreen != null) return win.HTCLIENT;
        const edges = self.resizable and win.IsZoomed(hwnd) == 0;
        const bounds: frame.HitFrame = .{
            .width = @floatFromInt(self.width.load(.acquire)),
            .height = @floatFromInt(self.height.load(.acquire)),
            .edge = if (edges) @floatFromInt(frame.frameThickness(self.dpi.load(.acquire))) else 0,
        };
        self.lock.lock();
        defer self.lock.unlock();
        return frame.hitTest(bounds, .{ .drag = self.chrome_drag.items, .maximize_button = if (self.resizable) self.chrome_maximize else null }, point[0], point[1]);
    }

    fn finishMaximizePress(self: *Window, hwnd: win.HWND, p: [2]f32) void {
        self.t.maximize_pressed = false;
        if (self.t.buttons_down == 0) _ = win.ReleaseCapture();
        self.emit(.{ .pointer_button = .{ .button = .left, .pressed = false, .x = p[0], .y = p[1] } });
        if (self.chromeHit(hwnd, p) == win.HTMAXBUTTON) self.toggleMaximizeNow(hwnd);
    }

    fn toggleMaximizeNow(self: *Window, hwnd: win.HWND) void {
        if (win.IsZoomed(hwnd) != 0 and self.t.fullscreen == null) self.restoreNow(hwnd) else self.maximizeNow(hwnd);
    }

    /// 全屏：去掉边框、盖住整个显示器；退出时恢复原来的样式和位置
    fn setFullscreenNow(self: *Window, hwnd: win.HWND, on: bool) void {
        if (on == (self.t.fullscreen != null)) return;
        if (on) {
            var saved: Windowed = .{ .style = win.GetWindowLongPtrW(hwnd, win.GWL_STYLE), .ex_style = win.GetWindowLongPtrW(hwnd, win.GWL_EXSTYLE), .placement = .{} };
            _ = win.GetWindowPlacement(hwnd, &saved.placement);
            const mon = win.MonitorFromWindow(hwnd, win.MONITOR_DEFAULTTONEAREST) orelse return;
            var mi: win.MONITORINFO = .{};
            if (win.GetMonitorInfoW(mon, &mi) == 0) return;
            self.t.fullscreen = saved;
            const style: usize = (@as(usize, @bitCast(saved.style)) & ~@as(usize, win.WS_OVERLAPPEDWINDOW)) | win.WS_POPUP;
            _ = win.SetWindowLongPtrW(hwnd, win.GWL_STYLE, @bitCast(style));
            const r = mi.rcMonitor;
            _ = win.SetWindowPos(hwnd, win.HWND_TOP, r.left, r.top, r.right - r.left, r.bottom - r.top, win.SWP_NOOWNERZORDER | win.SWP_FRAMECHANGED);
        } else {
            const saved = self.t.fullscreen.?;
            self.t.fullscreen = null;
            _ = win.SetWindowLongPtrW(hwnd, win.GWL_STYLE, saved.style);
            _ = win.SetWindowLongPtrW(hwnd, win.GWL_EXSTYLE, saved.ex_style);
            _ = win.SetWindowPlacement(hwnd, &saved.placement);
            _ = win.SetWindowPos(hwnd, null, 0, 0, 0, 0, win.SWP_NOMOVE | win.SWP_NOSIZE | win.SWP_NOZORDER | win.SWP_NOOWNERZORDER | win.SWP_FRAMECHANGED);
        }
    }

    fn onChar(self: *Window, unit: u16) void {
        var buf: [4]u8 = undefined;
        var cp: u21 = undefined;
        if (unit >= 0xD800 and unit < 0xDC00) {
            self.t.high_surrogate = unit;
            return;
        } else if (unit >= 0xDC00 and unit < 0xE000) {
            const high = self.t.high_surrogate orelse return;
            self.t.high_surrogate = null;
            cp = 0x10000 + ((@as(u21, high) - 0xD800) << 10) + (unit - 0xDC00);
        } else {
            self.t.high_surrogate = null;
            cp = unit;
            // 控制字符（回车、退格、Tab、Ctrl+字母）走按键事件
            if (cp < 0x20 or (cp >= 0x7F and cp < 0xA0)) return;
        }
        const n = std.unicode.utf8Encode(cp, &buf) catch return;
        self.emitText(.{ .text = "" }, buf[0..n]);
    }

    fn onImeComposition(self: *Window, hwnd: win.HWND, flags: u32) void {
        const himc = win.ImmGetContext(hwnd) orelse return;
        defer _ = win.ImmReleaseContext(hwnd, himc);
        if (flags & win.GCS_RESULTSTR != 0) {
            if (self.compositionUtf8(himc, win.GCS_RESULTSTR)) |text| {
                defer self.gpa.free(text);
                if (text.len > 0) self.emitText(.{ .ime = .{ .commit = "" } }, text);
            }
        }
        if (flags & win.GCS_COMPSTR != 0) {
            const units = self.compositionUnits(himc, win.GCS_COMPSTR) orelse return;
            const cursor_units: usize = if (flags & win.GCS_CURSORPOS != 0) @intCast(@max(win.ImmGetCompositionStringW(himc, win.GCS_CURSORPOS, null, 0), 0)) else units.len;
            const text = std.unicode.utf16LeToUtf8Alloc(self.gpa, units) catch return;
            defer self.gpa.free(text);
            const before = std.unicode.utf16LeToUtf8Alloc(self.gpa, units[0..@min(cursor_units, units.len)]) catch return;
            defer self.gpa.free(before);
            self.emitText(.{ .ime = .{ .preedit = .{ .text = "", .cursor = before.len } } }, text);
        }
    }

    /// 组字串（宽字符），放在 t.utf16 里
    fn compositionUnits(self: *Window, himc: win.HIMC, kind: u32) ?[]const u16 {
        const bytes = win.ImmGetCompositionStringW(himc, kind, null, 0);
        if (bytes <= 0) return &.{};
        const n: usize = @intCast(@divTrunc(bytes, 2));
        self.t.utf16.resize(self.gpa, n) catch return null;
        _ = win.ImmGetCompositionStringW(himc, kind, self.t.utf16.items.ptr, @intCast(bytes));
        return self.t.utf16.items;
    }

    fn compositionUtf8(self: *Window, himc: win.HIMC, kind: u32) ?[]u8 {
        const units = self.compositionUnits(himc, kind) orelse return null;
        return std.unicode.utf16LeToUtf8Alloc(self.gpa, units) catch null;
    }
};

const class_name = std.unicode.utf8ToUtf16LeStringLiteral("ZigWorldWindow");
var class_registered: Atomic(u8) = .init(0);

/// 窗口类只注册一次；顺便设进程的 DPI 感知（每个显示器各自的 DPI，v2）
fn registerClass() bool {
    if (class_registered.load(.acquire) == 1) return true;
    _ = win.SetProcessDpiAwarenessContext(win.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    const wc: win.WNDCLASSEXW = .{ .style = win.CS_OWNDC, .lpfnWndProc = windowProc, .hInstance = win.GetModuleHandleW(null), .lpszClassName = class_name };
    // 别的线程刚注册过时返回 0、错误码 1410（类已存在），也算成功
    if (win.RegisterClassExW(&wc) == 0 and win.GetLastError() != 1410) return false;
    class_registered.store(1, .release);
    return true;
}

fn windowProc(hwnd: win.HWND, msg: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) callconv(.winapi) win.LRESULT {
    if (msg == win.WM_NCCREATE) {
        const cs: *const win.CREATESTRUCTW = @ptrFromInt(@as(usize, @bitCast(lparam)));
        _ = win.SetWindowLongPtrW(hwnd, win.GWLP_USERDATA, @bitCast(@intFromPtr(cs.lpCreateParams)));
        return win.DefWindowProcW(hwnd, msg, wparam, lparam);
    }
    const p = win.GetWindowLongPtrW(hwnd, win.GWLP_USERDATA);
    if (p == 0) return win.DefWindowProcW(hwnd, msg, wparam, lparam);
    const self: *Window = @ptrFromInt(@as(usize, @bitCast(p)));
    return self.handle(hwnd, msg, wparam, lparam);
}

fn modifiers() root.Modifiers {
    const down = struct {
        fn f(vk: i32) bool {
            return win.GetKeyState(vk) < 0;
        }
    }.f;
    return .{ .shift = down(win.VK_SHIFT), .ctrl = down(win.VK_CONTROL), .alt = down(win.VK_MENU), .meta = down(win.VK_LWIN) or down(win.VK_RWIN) };
}

/// 系统有的用系统的，没有的自己画（自绘失败退回箭头）
fn loadCursor(c: root.Cursor, dpi: u32) ?win.HCURSOR {
    if (cursors.Shape.of(c)) |s| return cursors.get(s, dpi) orelse win.LoadCursorW(null, win.IDC_ARROW);
    const id: usize = switch (c) {
        .arrow => win.IDC_ARROW,
        .pointer => win.IDC_HAND,
        .text => win.IDC_IBEAM,
        .wait => win.IDC_WAIT,
        .progress => win.IDC_APPSTARTING,
        .help => win.IDC_HELP,
        .not_allowed => win.IDC_NO,
        .crosshair => win.IDC_CROSS,
        .move => win.IDC_SIZEALL,
        .up_arrow => win.IDC_UPARROW,
        .resize_horizontal => win.IDC_SIZEWE,
        .resize_vertical => win.IDC_SIZENS,
        .resize_nwse => win.IDC_SIZENWSE,
        .resize_nesw => win.IDC_SIZENESW,
        .hidden => return null,
        .grab, .grabbing, .zoom_in, .zoom_out, .copy, .alias, .vertical_text => unreachable,
    };
    return win.LoadCursorW(null, id);
}

/// 组字框放在区域左上角，候选框避开这个区域（通常在它下面）
fn placeImeWindows(hwnd: win.HWND, area: root.PhysicalRect) void {
    const himc = win.ImmGetContext(hwnd) orelse return;
    defer _ = win.ImmReleaseContext(hwnd, himc);
    const r: win.RECT = .{ .left = @intFromFloat(area.x), .top = @intFromFloat(area.y), .right = @intFromFloat(area.x + area.width), .bottom = @intFromFloat(area.y + area.height) };
    _ = win.ImmSetCompositionWindow(himc, &.{ .dwStyle = win.CFS_POINT, .ptCurrentPos = .{ .x = r.left, .y = r.top }, .rcArea = r });
    _ = win.ImmSetCandidateWindow(himc, &.{ .dwIndex = 0, .dwStyle = win.CFS_EXCLUDE, .ptCurrentPos = .{ .x = r.left, .y = r.bottom }, .rcArea = r });
}
