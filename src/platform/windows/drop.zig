//! OLE 拖放的接收方：别的程序（资源管理器、浏览器、编辑器）拖进窗口的文件和文字。world_engine 没有这个，按 Win32 文档写。
//!
//! 设计（自己定的）：
//! - IDropTarget 是嵌在窗口里的 COM 对象（生命期跟窗口走，引用计数只记数不释放），在窗口线程里注册、回调；
//! - 拖进来时出 drag_entered（带种类：文件 / 文字），移动出 drag_moved（位置没变不出），离开出 drag_left，放下出 dropped；
//!   文件路径用 `\n` 连成一段（Windows 文件名不能有换行），只占一段文字；
//! - 拖动时的光标（能不能放、复制还是移动）由界面决定：引擎线程调 `setDropEffect`，窗口线程下一次 DragOver 时用；
//!   每次新的拖动先清成"不能放"，不处理拖放的界面就显示禁止光标。
const std = @import("std");
const win = @import("win32.zig");
const root = @import("../root.zig");
const clipboard = @import("clipboard.zig");

pub const IID_IUnknown: win.GUID = .{ .Data1 = 0x00000000, .Data2 = 0x0000, .Data3 = 0x0000, .Data4 = .{ 0xC0, 0, 0, 0, 0, 0, 0, 0x46 } };
pub const IID_IDropTarget: win.GUID = .{ .Data1 = 0x00000122, .Data2 = 0x0000, .Data3 = 0x0000, .Data4 = .{ 0xC0, 0, 0, 0, 0, 0, 0, 0x46 } };

/// 接收方把事件交给谁（窗口实现这两个；测试里换成记录器）
pub const Sink = struct {
    ctx: *anyopaque,
    emit: *const fn (ctx: *anyopaque, e: root.Event) void,
    emitText: *const fn (ctx: *anyopaque, e: root.Event, text: []const u8) void,
    /// 屏幕坐标 → 客户区坐标
    toClient: *const fn (ctx: *anyopaque, x: i32, y: i32) [2]f32,
};

pub const DropTarget = struct {
    /// 交给系统的 COM 对象就是这个字段的地址（回调里用 @fieldParentPtr 找回整个结构，不依赖字段顺序）
    com: win.IUnknownHeader(win.IDropTargetVtbl) = .{ .vtbl = &vtbl },
    refs: u32 = 1,
    effect: std.atomic.Value(u8) = .init(@backingInt(root.DropEffect.none)),
    kind: u8 = 0,
    last_x: i32 = std.math.minInt(i32),
    last_y: i32 = std.math.minInt(i32),
    sink: Sink,
    gpa: std.mem.Allocator,

    const vtbl: win.IDropTargetVtbl = .{
        .QueryInterface = queryInterface,
        .AddRef = addRef,
        .Release = release,
        .DragEnter = dragEnter,
        .DragOver = dragOver,
        .DragLeave = dragLeave,
        .Drop = drop,
    };

    pub fn setEffect(self: *DropTarget, e: root.DropEffect) void {
        self.effect.store(@backingInt(e), .release);
    }

    fn of(p: *anyopaque) *DropTarget {
        const com: *win.IUnknownHeader(win.IDropTargetVtbl) = @ptrCast(@alignCast(p));
        return @fieldParentPtr("com", com);
    }

    fn queryInterface(this: *anyopaque, riid: *const win.GUID, out: *?*anyopaque) callconv(.winapi) win.HRESULT {
        if (std.meta.eql(riid.*, IID_IUnknown) or std.meta.eql(riid.*, IID_IDropTarget)) {
            out.* = this;
            _ = addRef(this);
            return win.S_OK;
        }
        out.* = null;
        return win.E_NOINTERFACE;
    }
    fn addRef(this: *anyopaque) callconv(.winapi) u32 {
        const self = of(this);
        self.refs += 1;
        return self.refs;
    }
    fn release(this: *anyopaque) callconv(.winapi) u32 {
        const self = of(this);
        self.refs -|= 1;
        return self.refs;
    }

    /// 能接的种类：文件优先，其次文字
    fn kindOf(data: *win.IDataObject) ?root.DragKind {
        var f: win.FORMATETC = .{ .cfFormat = win.CF_HDROP };
        if (data.vtbl.QueryGetData(data, &f) == win.S_OK) return .files;
        f.cfFormat = win.CF_UNICODETEXT;
        if (data.vtbl.QueryGetData(data, &f) == win.S_OK) return .text;
        return null;
    }

    fn currentEffect(self: *DropTarget) win.DWORD {
        return switch (@as(root.DropEffect, @fromBackingInt(@intCast(self.effect.load(.acquire))))) {
            .none => win.DROPEFFECT_NONE,
            .copy => win.DROPEFFECT_COPY,
            .move => win.DROPEFFECT_MOVE,
            .link => win.DROPEFFECT_LINK,
        };
    }

    fn dragEnter(this: *anyopaque, data: *win.IDataObject, _: win.DWORD, pt: win.POINTL, effect: *win.DWORD) callconv(.winapi) win.HRESULT {
        const self = of(this);
        self.setEffect(.none);
        const k = kindOf(data) orelse {
            self.kind = 0;
            effect.* = win.DROPEFFECT_NONE;
            return win.S_OK;
        };
        // DragKind 的标签是 u1，先放宽再加
        self.kind = @as(u8, @backingInt(k)) + 1;
        self.last_x = pt.x;
        self.last_y = pt.y;
        const p = self.sink.toClient(self.sink.ctx, pt.x, pt.y);
        self.sink.emit(self.sink.ctx, .{ .drag_entered = .{ .x = p[0], .y = p[1], .kind = k } });
        effect.* = win.DROPEFFECT_NONE;
        return win.S_OK;
    }

    fn dragOver(this: *anyopaque, _: win.DWORD, pt: win.POINTL, effect: *win.DWORD) callconv(.winapi) win.HRESULT {
        const self = of(this);
        if (self.kind == 0) {
            effect.* = win.DROPEFFECT_NONE;
            return win.S_OK;
        }
        // 系统没移动也会反复调 DragOver
        if (pt.x != self.last_x or pt.y != self.last_y) {
            self.last_x = pt.x;
            self.last_y = pt.y;
            self.sink.emit(self.sink.ctx, .{ .drag_moved = self.sink.toClient(self.sink.ctx, pt.x, pt.y) });
        }
        // 界面没允许的效果交给系统也会被拒，这里只报界面的决定
        effect.* &= self.currentEffect();
        return win.S_OK;
    }

    fn dragLeave(this: *anyopaque) callconv(.winapi) win.HRESULT {
        const self = of(this);
        if (self.kind != 0) self.sink.emit(self.sink.ctx, .drag_left);
        self.kind = 0;
        return win.S_OK;
    }

    fn drop(this: *anyopaque, data: *win.IDataObject, _: win.DWORD, pt: win.POINTL, effect: *win.DWORD) callconv(.winapi) win.HRESULT {
        const self = of(this);
        const k = self.kind;
        self.kind = 0;
        effect.* &= self.currentEffect();
        if (k == 0) return win.S_OK;
        if (effect.* == win.DROPEFFECT_NONE) {
            self.sink.emit(self.sink.ctx, .drag_left);
            return win.S_OK;
        }
        const kind: root.DragKind = @fromBackingInt(@intCast(k - 1));
        const text = readData(self.gpa, data, kind) orelse {
            effect.* = win.DROPEFFECT_NONE;
            self.sink.emit(self.sink.ctx, .drag_left);
            return win.S_OK;
        };
        defer self.gpa.free(text);
        const p = self.sink.toClient(self.sink.ctx, pt.x, pt.y);
        const placeholder: root.DropData = switch (kind) {
            .files => .{ .files = "" },
            .text => .{ .text = "" },
        };
        self.sink.emitText(self.sink.ctx, .{ .dropped = .{ .x = p[0], .y = p[1], .data = placeholder } }, text);
        return win.S_OK;
    }
};

/// 读拖进来的数据：文件是 `\n` 连起来的路径（WTF-8），文字换行统一 `\n`
fn readData(gpa: std.mem.Allocator, data: *win.IDataObject, kind: root.DragKind) ?[]u8 {
    var f: win.FORMATETC = .{ .cfFormat = if (kind == .files) win.CF_HDROP else win.CF_UNICODETEXT };
    var medium: win.STGMEDIUM = .{};
    if (data.vtbl.GetData(data, &f, &medium) != win.S_OK) return null;
    defer win.ReleaseStgMedium(&medium);
    if (medium.tymed != win.TYMED_HGLOBAL) return null;
    const h = medium.hGlobal orelse return null;
    switch (kind) {
        .text => {
            const count = win.GlobalSize(h) / @sizeOf(u16);
            const ptr: [*]const u16 = @ptrCast(@alignCast(win.GlobalLock(h) orelse return null));
            defer _ = win.GlobalUnlock(h);
            const end = std.mem.findScalar(u16, ptr[0..count], 0) orelse return null;
            return clipboard.fromClipboardText(gpa, ptr[0..end]) catch null;
        },
        .files => {
            const count = win.DragQueryFileW(h, 0xFFFFFFFF, null, 0);
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(gpa);
            var buf: [32768]u16 = undefined;
            var u8buf: [32768 * 3]u8 = undefined;
            for (0..count) |i| {
                const n = win.DragQueryFileW(h, @intCast(i), &buf, buf.len);
                if (n == 0) continue;
                if (out.items.len > 0) out.append(gpa, '\n') catch return null;
                out.appendSlice(gpa, u8buf[0..std.unicode.wtf16LeToWtf8(&u8buf, buf[0..n])]) catch return null;
            }
            return out.toOwnedSlice(gpa) catch null;
        },
    }
}

// ─── 测试：一个最小的假 IDataObject，直接调接收方的方法（不用真的拖鼠标） ───

const FakeData = extern struct {
    vtbl: *const win.IDataObjectVtbl = &fake_vtbl,
    /// 0 文件，1 文字
    which: u32,

    const fake_vtbl: win.IDataObjectVtbl = .{
        .QueryInterface = fakeQi,
        .AddRef = fakeRef,
        .Release = fakeRef,
        .GetData = fakeGetData,
        .QueryGetData = fakeQueryGetData,
    };
    fn fakeQi(_: *win.IDataObject, _: *const win.GUID, out: *?*anyopaque) callconv(.winapi) win.HRESULT {
        out.* = null;
        return win.E_NOINTERFACE;
    }
    fn fakeRef(_: *win.IDataObject) callconv(.winapi) u32 {
        return 1;
    }
    fn self(d: *win.IDataObject) *FakeData {
        return @ptrCast(@alignCast(d));
    }
    fn wanted(d: *win.IDataObject) u16 {
        return if (self(d).which == 0) win.CF_HDROP else win.CF_UNICODETEXT;
    }
    fn fakeQueryGetData(d: *win.IDataObject, f: *const win.FORMATETC) callconv(.winapi) win.HRESULT {
        return if (f.cfFormat == wanted(d)) win.S_OK else win.DV_E_FORMATETC;
    }
    fn fakeGetData(d: *win.IDataObject, f: *const win.FORMATETC, m: *win.STGMEDIUM) callconv(.winapi) win.HRESULT {
        if (f.cfFormat != wanted(d)) return win.DV_E_FORMATETC;
        // 文件：DROPFILES 头（20 字节）后面跟两个以 0 结尾的宽字符路径，再一个 0 结尾；文字：以 0 结尾的宽字符
        const body = if (self(d).which == 0) std.unicode.utf8ToUtf16LeStringLiteral("C:\\a\\一.txt\x00D:\\b.png\x00\x00") else std.unicode.utf8ToUtf16LeStringLiteral("拖进来的\r\n文字\x00");
        const header: usize = if (self(d).which == 0) 20 else 0;
        const h = win.GlobalAlloc(win.GMEM_MOVEABLE, header + body.len * 2) orelse return win.E_NOTIMPL;
        const p: [*]u8 = @ptrCast(win.GlobalLock(h).?);
        if (header > 0) {
            @memset(p[0..20], 0);
            std.mem.writeInt(u32, p[0..4], 20, .little); // pFiles
            std.mem.writeInt(u32, p[16..20], 1, .little); // fWide
        }
        @memcpy(p[header..][0 .. body.len * 2], std.mem.sliceAsBytes(body));
        _ = win.GlobalUnlock(h);
        m.* = .{ .tymed = win.TYMED_HGLOBAL, .hGlobal = h };
        return win.S_OK;
    }
};

const Recorder = struct {
    events: std.ArrayList(root.Event) = .empty,
    text: std.ArrayList(u8) = .empty,
    fn emit(ctx: *anyopaque, e: root.Event) void {
        const r: *Recorder = @ptrCast(@alignCast(ctx));
        r.events.append(std.testing.allocator, e) catch {};
    }
    fn emitText(ctx: *anyopaque, e: root.Event, text: []const u8) void {
        const r: *Recorder = @ptrCast(@alignCast(ctx));
        r.text.appendSlice(std.testing.allocator, text) catch {};
        r.events.append(std.testing.allocator, e) catch {};
    }
    fn toClient(_: *anyopaque, x: i32, y: i32) [2]f32 {
        return .{ @floatFromInt(x - 100), @floatFromInt(y - 100) };
    }
    fn deinit(r: *Recorder) void {
        r.events.deinit(std.testing.allocator);
        r.text.deinit(std.testing.allocator);
    }
};

test "拖放：文件拖进来、移动、界面允许后放下，路径用换行连起来；界面不允许时放下当成离开" {
    const t = std.testing;
    var rec: Recorder = .{};
    defer rec.deinit();
    const gpa = t.allocator;
    var target: DropTarget = .{ .sink = .{ .ctx = &rec, .emit = Recorder.emit, .emitText = Recorder.emitText, .toClient = Recorder.toClient }, .gpa = gpa };
    const this: *anyopaque = &target.com;
    const vt = target.com.vtbl;
    var files: FakeData = .{ .which = 0 };
    const data: *win.IDataObject = @ptrCast(&files);
    var effect: win.DWORD = win.DROPEFFECT_COPY | win.DROPEFFECT_MOVE;

    _ = vt.DragEnter(this, data, 0, .{ .x = 110, .y = 120 }, &effect);
    try t.expectEqual(win.DROPEFFECT_NONE, effect);
    // 没动：不出事件；界面还没允许：不能放
    effect = win.DROPEFFECT_COPY | win.DROPEFFECT_MOVE;
    _ = vt.DragOver(this, 0, .{ .x = 110, .y = 120 }, &effect);
    try t.expectEqual(win.DROPEFFECT_NONE, effect);
    target.setEffect(.copy);
    effect = win.DROPEFFECT_COPY | win.DROPEFFECT_MOVE;
    _ = vt.DragOver(this, 0, .{ .x = 130, .y = 140 }, &effect);
    try t.expectEqual(win.DROPEFFECT_COPY, effect);
    effect = win.DROPEFFECT_COPY | win.DROPEFFECT_MOVE;
    _ = vt.Drop(this, data, 0, .{ .x = 130, .y = 140 }, &effect);
    try t.expectEqual(win.DROPEFFECT_COPY, effect);

    try t.expectEqual(3, rec.events.items.len);
    try t.expectEqual(root.DragKind.files, rec.events.items[0].drag_entered.kind);
    try t.expectEqual(10, rec.events.items[0].drag_entered.x);
    try t.expectEqual([2]f32{ 30, 40 }, rec.events.items[1].drag_moved);
    try t.expect(rec.events.items[2].dropped.data == .files);
    try t.expectEqualStrings("C:\\a\\一.txt\nD:\\b.png", rec.text.items);

    // 新的一次拖动：效果清回"不能放"，放下当成离开
    rec.events.clearRetainingCapacity();
    var text_data: FakeData = .{ .which = 1 };
    const data2: *win.IDataObject = @ptrCast(&text_data);
    effect = win.DROPEFFECT_COPY;
    _ = vt.DragEnter(this, data2, 0, .{ .x = 100, .y = 100 }, &effect);
    try t.expectEqual(root.DragKind.text, rec.events.items[0].drag_entered.kind);
    effect = win.DROPEFFECT_COPY;
    _ = vt.Drop(this, data2, 0, .{ .x = 100, .y = 100 }, &effect);
    try t.expectEqual(win.DROPEFFECT_NONE, effect);
    try t.expect(rec.events.items[1] == .drag_left);

    // 文字：允许后放下，换行统一成 \n
    rec.events.clearRetainingCapacity();
    rec.text.clearRetainingCapacity();
    effect = win.DROPEFFECT_COPY;
    _ = vt.DragEnter(this, data2, 0, .{ .x = 100, .y = 100 }, &effect);
    target.setEffect(.copy);
    effect = win.DROPEFFECT_COPY;
    _ = vt.Drop(this, data2, 0, .{ .x = 100, .y = 100 }, &effect);
    try t.expectEqualStrings("拖进来的\n文字", rec.text.items);
    try t.expect(rec.events.items[1].dropped.data == .text);

    // 离开
    rec.events.clearRetainingCapacity();
    _ = vt.DragEnter(this, data, 0, .{ .x = 100, .y = 100 }, &effect);
    _ = vt.DragLeave(this);
    try t.expect(rec.events.items[1] == .drag_left);
    // QueryInterface 认 IUnknown 和 IDropTarget
    var out: ?*anyopaque = null;
    try t.expectEqual(win.S_OK, vt.QueryInterface(this, &IID_IDropTarget, &out));
    try t.expectEqual(this, out.?);
}
