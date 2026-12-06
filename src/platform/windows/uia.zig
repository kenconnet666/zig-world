//! UI Automation 提供者：把界面生成的无障碍树（`root.a11y.Tree`）交给系统，读屏（讲述人、NVDA）、语音控制和自动化测试
//! 都经它读界面、操作界面。移植自 world_engine 的 crates/platform/src/windows/uia（接口的方法顺序、GUID 和常量照
//! Windows SDK 的 UIAutomationCore.h / UIAutomationClient.h 核对过）。
//!
//! - 窗口线程收到 `WM_GETOBJECT`（UIA 来要根元素）时返回根提供者，并发一次 `accessibility_requested`，界面从此开始每帧建树；
//! - 引擎线程把新树交进来（`Hub.update`）：换掉共享的快照，再把和上一棵树的差别变成 UIA 事件（焦点、属性、结构）；
//! - 提供者对象只带节点 id，属性每次调用时从最新的快照现读，界面换了以后旧的提供者不会读到过期的数据
//!   （节点不在了返回 UIA_E_ELEMENTNOTAVAILABLE）；读屏请求的操作变成 `accessibility_action` 事件交给引擎线程，
//!   界面当普通输入处理，不让别的线程直接改界面状态。
//!
//! 设计（自己定的）：
//! - 共享状态（`Hub`）在堆上、带引用计数，每个提供者都拿一份：UIA 客户端可能在窗口关掉后还握着提供者，
//!   窗口销毁时断开所有提供者、把窗口的回调清掉，之后来的调用都返回"元素不可用"；
//! - 调 UIA（发事件）时不拿锁：发事件时系统可能同步回调提供者，拿着锁会死锁；
//! - 一个提供者对象同时实现几个接口，接口指针就是对象里对应虚表字段的地址，回调里用 `@fieldParentPtr` 找回对象。
//!
//! 还没做的（组件用到时再加）：Selection / SelectionItem、Text、虚拟项的占位提供者、通知事件。
const std = @import("std");
const win = @import("win32.zig");
const root = @import("../root.zig");
const model = root.a11y;
const Atomic = std.atomic.Value;

// ─── 绑定 ───

/// 编译期解析 "d6dd68d1-86fd-4332-8666-9abedea2d24c"（直接抄头文件里的写法，免得手拆字节抄错）
fn guid(comptime s: []const u8) win.GUID {
    comptime {
        std.debug.assert(s.len == 36 and s[8] == '-' and s[13] == '-' and s[18] == '-' and s[23] == '-');
        const tail = ((std.fmt.parseInt(u64, s[19..23], 16) catch unreachable) << 48) | (std.fmt.parseInt(u64, s[24..36], 16) catch unreachable);
        var d4: [8]u8 = undefined;
        std.mem.writeInt(u64, &d4, tail, .big);
        return .{
            .Data1 = std.fmt.parseInt(u32, s[0..8], 16) catch unreachable,
            .Data2 = std.fmt.parseInt(u16, s[9..13], 16) catch unreachable,
            .Data3 = std.fmt.parseInt(u16, s[14..18], 16) catch unreachable,
            .Data4 = d4,
        };
    }
}

const IID_IUnknown = guid("00000000-0000-0000-c000-000000000046");
const IID_IRawElementProviderSimple = guid("d6dd68d1-86fd-4332-8666-9abedea2d24c");
const IID_IRawElementProviderFragment = guid("f7063da8-8359-439c-9297-bbc5299a7d87");
const IID_IRawElementProviderFragmentRoot = guid("620ce2a5-ab8f-40a9-86cb-de3c75599b58");
const IID_IInvokeProvider = guid("54fcb24b-e18e-47a2-b4d3-eccbe77599a2");
const IID_IValueProvider = guid("c7935180-6fb3-4201-b174-7df73adbf64a");
const IID_IRangeValueProvider = guid("36dc7aef-33e6-4691-afe1-2be7274b3d33");
const IID_IScrollProvider = guid("b38b8077-1fc3-42a5-8cae-d40c2215055a");
const IID_IScrollItemProvider = guid("2360c714-4bf1-4b26-ba65-9b21316127eb");
const IID_IToggleProvider = guid("56d00bd0-c4f4-433c-a836-1a52a57e0892");
const IID_IExpandCollapseProvider = guid("d847d3a5-cab0-4a98-8c32-ecb45c59ad24");
const IID_IGridProvider = guid("b17d6187-0907-464b-a168-0ef17a1572b1");
const IID_IGridItemProvider = guid("d02541f1-fb81-4d64-ae32-f520f8a6dbd1");
const IID_ITableProvider = guid("9c860395-97b3-490a-b52a-858cc22af166");
const IID_ITableItemProvider = guid("b9734fa6-771f-4d78-9c90-2517999349cd");
const IID_ISelectionProvider = guid("fb8b03af-3bdf-48d4-bd36-1a65793be168");
const IID_ISelectionItemProvider = guid("2acad808-b2d4-452d-a407-91ff1ad167b2");

const E_POINTER: win.HRESULT = @bitCast(@as(u32, 0x80004003));
const E_OUTOFMEMORY: win.HRESULT = @bitCast(@as(u32, 0x8007000E));
const E_INVALIDARG: win.HRESULT = @bitCast(@as(u32, 0x80070057));
const UIA_E_ELEMENTNOTENABLED: win.HRESULT = @bitCast(@as(u32, 0x80040200));
const UIA_E_ELEMENTNOTAVAILABLE: win.HRESULT = @bitCast(@as(u32, 0x80040201));
const UIA_E_TIMEOUT: win.HRESULT = @bitCast(@as(u32, 0x80131505));
const UIA_E_INVALIDOPERATION: win.HRESULT = @bitCast(@as(u32, 0x80131509));
const UIA_E_NOTSUPPORTED: win.HRESULT = @bitCast(@as(u32, 0x80040204));

const UiaRootObjectId: i32 = -25;
const UiaAppendRuntimeId: i32 = 3;
const ProviderOptions_ServerSideProvider: i32 = 0x2;

const Pattern = struct {
    const invoke: i32 = 10000;
    const selection: i32 = 10001;
    const value: i32 = 10002;
    const range_value: i32 = 10003;
    const scroll: i32 = 10004;
    const expand_collapse: i32 = 10005;
    const grid: i32 = 10006;
    const grid_item: i32 = 10007;
    const table: i32 = 10012;
    const selection_item: i32 = 10010;
    const table_item: i32 = 10013;
    const toggle: i32 = 10015;
    const scroll_item: i32 = 10017;

    fn forInterface(id: win.GUID) ?i32 {
        inline for (.{
            .{ IID_IRangeValueProvider, range_value },
            .{ IID_IInvokeProvider, invoke },
            .{ IID_IValueProvider, value },
            .{ IID_IScrollProvider, scroll },
            .{ IID_IScrollItemProvider, scroll_item },
            .{ IID_IToggleProvider, toggle },
            .{ IID_IExpandCollapseProvider, expand_collapse },
            .{ IID_IGridProvider, grid },
            .{ IID_IGridItemProvider, grid_item },
            .{ IID_ITableProvider, table },
            .{ IID_ITableItemProvider, table_item },
            .{ IID_ISelectionProvider, selection },
            .{ IID_ISelectionItemProvider, selection_item },
        }) |entry| if (std.meta.eql(id, entry[0])) return entry[1];
        return null;
    }
};

const Prop = struct {
    const control_type: i32 = 30003;
    const name: i32 = 30005;
    const has_keyboard_focus: i32 = 30008;
    const is_keyboard_focusable: i32 = 30009;
    const is_enabled: i32 = 30010;
    const automation_id: i32 = 30011;
    const class_name: i32 = 30012;
    const help_text: i32 = 30013;
    const is_control_element: i32 = 30016;
    const is_content_element: i32 = 30017;
    const is_password: i32 = 30019;
    const selection_can_select_multiple: i32 = 30060;
    const selection_is_required: i32 = 30061;
    const selection_item_is_selected: i32 = 30079;
    const is_offscreen: i32 = 30022;
    const framework_id: i32 = 30024;
    const is_required_for_form: i32 = 30025;
    const item_status: i32 = 30026;
    const value_value: i32 = 30045;
    const range_value: i32 = 30047;
    const range_readonly: i32 = 30048;
    const range_min: i32 = 30049;
    const range_max: i32 = 30050;
    const range_large: i32 = 30051;
    const range_small: i32 = 30052;
    const scroll_available: i32 = 30034;
    const horizontal_percent: i32 = 30053;
    const horizontal_view: i32 = 30054;
    const vertical_percent: i32 = 30055;
    const vertical_view: i32 = 30056;
    const horizontally_scrollable: i32 = 30057;
    const vertically_scrollable: i32 = 30058;
    const grid_rows: i32 = 30062;
    const grid_columns: i32 = 30063;
    const cell_row: i32 = 30064;
    const cell_column: i32 = 30065;
    const cell_rows: i32 = 30066;
    const cell_columns: i32 = 30067;
    const expand_state: i32 = 30070;
    const toggle_state: i32 = 30086;
    const aria_properties: i32 = 30102;
    const is_data_valid_for_form: i32 = 30103;
    const live_setting: i32 = 30135;
    const landmark_type: i32 = 30157;
    /// 标题级别：HeadingLevel_None 80050，1～9 级是 80051～80059
    const position_in_set: i32 = 30152;
    const size_of_set: i32 = 30153;
    const level: i32 = 30154;
    const heading_level: i32 = 30173;
    const localized_landmark_type: i32 = 30158;
};

const Landmark = struct {
    const custom: i32 = 80000;
    const main: i32 = 80002;
    const navigation: i32 = 80003;
};

const Event = struct {
    const focus_changed: i32 = 20005;
    const live_region_changed: i32 = 20024;
};

const StructureChangeType_ChildrenInvalidated: i32 = 2;

const Navigate = struct {
    const parent: i32 = 0;
    const next_sibling: i32 = 1;
    const previous_sibling: i32 = 2;
    const first_child: i32 = 3;
    const last_child: i32 = 4;
};

const ControlType = struct {
    const separator: i32 = 50038;
    const button: i32 = 50000;
    const checkbox: i32 = 50002;
    const combo_box: i32 = 50003;
    const edit: i32 = 50004;
    const hyperlink: i32 = 50005;
    const image: i32 = 50006;
    const list_item: i32 = 50007;
    const list: i32 = 50008;
    const menu: i32 = 50009;
    const menu_item: i32 = 50011;
    const progress_bar: i32 = 50012;
    const radio_button: i32 = 50013;
    const slider: i32 = 50015;
    const spinner: i32 = 50016;
    const tab: i32 = 50018;
    const tab_item: i32 = 50019;
    const text: i32 = 50020;
    const tool_bar: i32 = 50021;
    const tooltip: i32 = 50022;
    const tree: i32 = 50023;
    const tree_item: i32 = 50024;
    const custom: i32 = 50025;
    const group: i32 = 50026;
    const data_grid: i32 = 50028;
    const data_item: i32 = 50029;
    const window: i32 = 50032;
    const pane: i32 = 50033;
    const header_item: i32 = 50035;
    const table: i32 = 50036;
};

const UiaRect = extern struct { left: f64 = 0, top: f64 = 0, width: f64 = 0, height: f64 = 0 };

const VT_EMPTY: u16 = 0;
const VT_I4: u16 = 3;
const VT_R8: u16 = 5;
const VT_BSTR: u16 = 8;
const VT_BOOL: u16 = 11;
const VT_UNKNOWN: u16 = 13;

/// 64 位下 VARIANT 是 24 字节：类型标记 + 保留 + 16 字节联合体
const VARIANT = extern struct {
    vt: u16 = VT_EMPTY,
    reserved: [3]u16 = .{ 0, 0, 0 },
    val: [2]u64 = .{ 0, 0 },

    const empty: VARIANT = .{};

    fn int(v: i32) VARIANT {
        return .{ .vt = VT_I4, .val = .{ @as(u32, @bitCast(v)), 0 } };
    }
    fn number(v: f64) VARIANT {
        return .{ .vt = VT_R8, .val = .{ @bitCast(v), 0 } };
    }
    /// VARIANT_BOOL：真是 -1（0xFFFF）
    fn boolean(v: bool) VARIANT {
        return .{ .vt = VT_BOOL, .val = .{ if (v) 0xFFFF else 0, 0 } };
    }
    /// 字符串（BSTR 由系统分配，交给接收方或 VariantClear 释放）；分配失败是空 VARIANT
    fn string(s: []const u8) VARIANT {
        const b = bstr(s) orelse return empty;
        return .{ .vt = VT_BSTR, .val = .{ @intFromPtr(b), 0 } };
    }
};

extern "oleaut32" fn SysAllocStringLen(s: ?[*]const u16, len: u32) callconv(.winapi) ?[*]u16;
extern "oleaut32" fn SysFreeString(s: ?[*]u16) callconv(.winapi) void;
extern "oleaut32" fn VariantClear(v: *VARIANT) callconv(.winapi) win.HRESULT;
extern "oleaut32" fn SafeArrayCreateVector(vt: u16, lower: i32, count: u32) callconv(.winapi) ?*anyopaque;
extern "oleaut32" fn SafeArrayDestroy(psa: *anyopaque) callconv(.winapi) win.HRESULT;
extern "oleaut32" fn SafeArrayGetUBound(psa: *anyopaque, dim: u32, upper: *i32) callconv(.winapi) win.HRESULT;
extern "oleaut32" fn SafeArrayPutElement(psa: *anyopaque, indices: *const i32, value: *const anyopaque) callconv(.winapi) win.HRESULT;
extern "uiautomationcore" fn UiaDisconnectProvider(provider: *anyopaque) callconv(.winapi) win.HRESULT;
extern "uiautomationcore" fn UiaClientsAreListening() callconv(.winapi) win.BOOL;
extern "uiautomationcore" fn UiaReturnRawElementProvider(hwnd: win.HWND, wparam: win.WPARAM, lparam: win.LPARAM, provider: ?*anyopaque) callconv(.winapi) win.LRESULT;
extern "uiautomationcore" fn UiaHostProviderFromHwnd(hwnd: win.HWND, provider: *?*anyopaque) callconv(.winapi) win.HRESULT;
extern "uiautomationcore" fn UiaRaiseAutomationEvent(provider: *anyopaque, event_id: i32) callconv(.winapi) win.HRESULT;
extern "uiautomationcore" fn UiaRaiseAutomationPropertyChangedEvent(provider: *anyopaque, property_id: i32, old: VARIANT, new: VARIANT) callconv(.winapi) win.HRESULT;
extern "uiautomationcore" fn UiaRaiseStructureChangedEvent(provider: *anyopaque, change: i32, runtime_id: ?[*]i32, len: i32) callconv(.winapi) win.HRESULT;
extern "user32" fn ClientToScreen(hwnd: win.HWND, point: *win.POINT) callconv(.winapi) win.BOOL;

/// UTF-8 → 系统分配的 BSTR（UTF-16）。按长度分配再原地转，不经临时缓冲
fn bstr(s: []const u8) ?[*]u16 {
    const len = std.unicode.calcUtf16LeLen(s) catch return null;
    const out = SysAllocStringLen(null, @intCast(len)) orelse return null;
    _ = std.unicode.utf8ToUtf16Le(out[0..len], s) catch {
        SysFreeString(out);
        return null;
    };
    return out;
}

fn safeArrayI32(values: []const i32) ?*anyopaque {
    const psa = SafeArrayCreateVector(VT_I4, 0, @intCast(values.len)) orelse return null;
    for (values, 0..) |*v, i| {
        const index: i32 = @intCast(i);
        _ = SafeArrayPutElement(psa, &index, v);
    }
    return psa;
}

/// UIA 认识的运行时 id：接在宿主窗口的后面，加上自己的 64 位 id
fn runtimeId(id: u64) [3]i32 {
    return .{ UiaAppendRuntimeId, @bitCast(@as(u32, @truncate(id))), @bitCast(@as(u32, @truncate(id >> 32))) };
}

// ─── 共享状态 ───

/// 提供者往窗口回报事件、取窗口句柄（窗口实现；窗口销毁后清掉）
pub const Sink = struct {
    ctx: *anyopaque,
    emit: *const fn (ctx: *anyopaque, e: root.Event) void,
    emitText: *const fn (ctx: *anyopaque, e: root.Event, text: []const u8) void,
    hwnd: *const fn (ctx: *anyopaque) ?win.HWND,
};

/// 单次离屏取格。请求存活到系统调用返回，入队、完成和超时移除都持有 Hub 的锁。
const CellWait = struct {
    link: std.DoublyLinkedList.Node = .{},
    event: win.HANDLE,
    table: u64,
    row: u32,
    column: u32,
    sent_to: u64 = 0,
    offset: f32 = -1,
    finished: bool = false,
    result: win.HRESULT = UIA_E_ELEMENTNOTAVAILABLE,
    cell: ?u64 = null,
};

/// 窗口、引擎线程和 UIA 调用线程共享的状态（带引用计数：窗口一份，每个提供者一份）
pub const Hub = struct {
    gpa: std.mem.Allocator,
    refs: Atomic(u32) = .init(1),
    lock: win.Lock = .{},
    /// 快照、窗口回调和仍有引用的提供者都在锁里。链表不持有引用。
    providers: std.DoublyLinkedList = .{},
    pending_cells: std.DoublyLinkedList = .{},
    closing_root: ?*Provider = null,
    closing_hwnd: ?win.HWND = null,
    tree: ?*model.Tree = null,
    sink: ?Sink,
    /// 已经发过 accessibility_requested
    requested: Atomic(bool) = .init(false),

    pub fn create(gpa: std.mem.Allocator, sink: Sink) !*Hub {
        const h = try gpa.create(Hub);
        h.* = .{ .gpa = gpa, .sink = sink };
        return h;
    }

    fn retain(h: *Hub) void {
        _ = h.refs.fetchAdd(1, .monotonic);
    }

    pub fn release(h: *Hub) void {
        if (h.refs.fetchSub(1, .acq_rel) != 1) return;
        if (h.tree) |t| t.release();
        h.gpa.destroy(h);
    }

    /// 销毁 HWND 前断开本窗口的提供者。UIA 在断开时仍需通过片段根找到宿主窗口。
    pub fn disconnectClients(h: *Hub) void {
        h.lock.lock();
        const sink = h.sink orelse {
            h.lock.unlock();
            return;
        };
        h.closing_hwnd = if (h.requested.load(.acquire)) sink.hwnd(sink.ctx) else null;
        if (h.closing_hwnd != null) h.closing_root = Provider.createLocked(h, model.root_id);
        h.sink = null;
        const tree = h.tree;
        h.tree = null;
        h.dispatchCellsLocked();
        var live = h.providers;
        h.providers = .{};
        var node = live.first;
        while (node) |link| : (node = link.next) {
            const p: *Provider = @fieldParentPtr("link", link);
            _ = p.addRef();
        }
        h.lock.unlock();
        if (tree) |t| t.release();
        while (live.popFirst()) |link| {
            const p: *Provider = @fieldParentPtr("link", link);
            if (h.closing_hwnd != null and p != h.closing_root) {
                const hr = UiaDisconnectProvider(p.iface("simple"));
                if (hr < 0) std.log.warn("UiaDisconnectProvider failed: 0x{x}", .{@as(u32, @bitCast(hr))});
            }
            _ = p.release();
        }
        h.lock.lock();
        const root_provider = h.closing_root;
        h.closing_root = null;
        h.closing_hwnd = null;
        h.lock.unlock();
        if (root_provider) |p| _ = p.release();
    }

    pub fn detach(h: *Hub) void {
        h.disconnectClients();
        h.release();
    }

    /// 最新的树（多拿一份引用，用完 release）
    fn snapshot(h: *Hub) ?*model.Tree {
        h.lock.lock();
        defer h.lock.unlock();
        return if (h.tree) |t| t.retain() else null;
    }

    // 同一窗口一次请求一个滚动位置，避免同时取相距很远的格子时两个位置互相覆盖。
    fn dispatchCellsLocked(h: *Hub) void {
        while (h.pending_cells.first) |link| {
            const req: *CellWait = @fieldParentPtr("link", link);
            const table = if (h.tree) |tree| tree.get(req.table) else null;
            if (table) |n| if (n.grid) |g| {
                if (req.row >= g.rows or req.column >= g.columns) {
                    req.result = E_INVALIDARG;
                } else if (g.at(req.row, req.column)) |id| {
                    req.cell = id;
                    req.result = win.S_OK;
                } else if (g.hasRow(req.row)) {
                    req.result = win.S_OK;
                } else if (g.virtual_body) |body| {
                    const offset = @as(f32, @floatFromInt(req.row -| 1)) * body.row_height;
                    if (body.id != req.sent_to or req.offset != offset) {
                        req.sent_to = body.id;
                        req.offset = offset;
                        const sink = h.sink.?;
                        sink.emit(sink.ctx, .{ .accessibility_action = .{ .target = body.id, .action = .{ .scroll_to_y = offset } } });
                    }
                    return;
                }
            };
            h.pending_cells.remove(link);
            req.finished = true;
            _ = win.SetEvent(req.event);
        }
    }

    fn realizeCell(h: *Hub, table: u64, row: u32, col: u32, cell: *?u64) win.HRESULT {
        const event = win.CreateEventW(null, 0, 0, null) orelse return E_OUTOFMEMORY;
        defer _ = win.CloseHandle(event);
        var req: CellWait = .{ .event = event, .table = table, .row = row, .column = col };
        h.lock.lock();
        h.pending_cells.append(&req.link);
        h.dispatchCellsLocked();
        h.lock.unlock();
        // 先发布快照再通知系统，等待过程中不占用 Hub 的锁。宿主停止响应时调用仍能返回。
        _ = win.WaitForSingleObject(event, 2000);
        h.lock.lock();
        defer h.lock.unlock();
        if (!req.finished) {
            h.pending_cells.remove(&req.link);
            h.dispatchCellsLocked();
            return UIA_E_TIMEOUT;
        }
        cell.* = req.cell;
        return req.result;
    }

    fn currentSink(h: *Hub) ?Sink {
        h.lock.lock();
        defer h.lock.unlock();
        return h.sink;
    }

    fn hwnd(h: *Hub) ?win.HWND {
        h.lock.lock();
        defer h.lock.unlock();
        return if (h.sink) |s| s.hwnd(s.ctx) else h.closing_hwnd;
    }

    /// 窗口线程收到 WM_GETOBJECT：是 UIA 要根元素就返回根提供者；不是返回 null（交给默认处理）
    pub fn getObject(h: *Hub, hwnd_: win.HWND, wparam: win.WPARAM, lparam: win.LPARAM) ?win.LRESULT {
        if (@as(i32, @truncate(lparam)) != UiaRootObjectId) return null;
        if (!h.requested.swap(true, .acq_rel)) if (h.currentSink()) |s| s.emit(s.ctx, .accessibility_requested);
        const p = Provider.create(h, model.root_id) orelse return null;
        defer _ = p.release();
        return UiaReturnRawElementProvider(hwnd_, wparam, lparam, p.iface("simple"));
    }

    /// WM_DESTROY 中通知系统移除本窗口的事件映射。客户端持有的提供者在消息循环外另行断开。
    pub fn disconnect(hwnd_: win.HWND) void {
        _ = UiaReturnRawElementProvider(hwnd_, 0, 0, null);
    }

    /// 引擎线程交来新的树（拿走调用方的那份引用）：换掉快照，有读屏在听时把变化变成 UIA 事件
    pub fn update(h: *Hub, tree: *model.Tree) void {
        h.lock.lock();
        if (h.sink == null) {
            h.lock.unlock();
            tree.release();
            return;
        }
        const old = h.tree;
        h.tree = tree.retain();
        h.dispatchCellsLocked();
        h.lock.unlock();
        defer tree.release();
        const o = old orelse return;
        defer o.release();
        if (UiaClientsAreListening() == 0) return;
        h.raiseEvents(o, tree);
    }

    fn raiseEvents(h: *Hub, old: *const model.Tree, new: *const model.Tree) void {
        var changes: std.ArrayList(model.Change) = .empty;
        defer changes.deinit(h.gpa);
        model.diff(old, new, h.gpa, &changes) catch return;
        for (changes.items) |c| switch (c) {
            .focus => |f| if (f.to) |id| h.raise(id, Event.focus_changed),
            .added => |id| if (new.get(id)) |n| if (n.isLive()) h.raise(id, Event.live_region_changed),
            .removed => {},
            .updated => |u| {
                const o = old.get(u.id).?;
                const n = new.get(u.id).?;
                if (u.what.name) {
                    h.propertyChanged(u.id, Prop.name, .string(o.name), .string(n.name));
                    if (n.isLive()) h.raise(u.id, Event.live_region_changed);
                }
                if (u.what.description) h.propertyChanged(u.id, Prop.help_text, .string(o.description), .string(n.description));
                if (u.what.value) h.propertyChanged(u.id, Prop.value_value, optString(o.value), optString(n.value));
                if (u.what.state and (o.range != null or n.range != null)) {
                    inline for (.{ "value", "readonly", "min", "max", "large", "small" }, .{ Prop.range_value, Prop.range_readonly, Prop.range_min, Prop.range_max, Prop.range_large, Prop.range_small }) |field, prop| {
                        if (o.range == null or n.range == null or !std.meta.eql(@field(o.range.?.*, field), @field(n.range.?.*, field))) {
                            h.propertyChanged(u.id, prop, rangeProperty(o.range, field), rangeProperty(n.range, field));
                        }
                    }
                }
                if (u.what.state and (o.scroll != null or n.scroll != null)) {
                    if ((o.scroll == null) != (n.scroll == null)) h.propertyChanged(u.id, Prop.scroll_available, .boolean(o.scroll != null), .boolean(n.scroll != null));
                    for (Prop.horizontal_percent..Prop.vertically_scrollable + 1) |id| {
                        const prop: i32 = @intCast(id);
                        const before = scrollProperty(o.scroll, prop);
                        const after = scrollProperty(n.scroll, prop);
                        if (!std.meta.eql(before, after)) h.propertyChanged(u.id, prop, before, after);
                    }
                }
                if (o.offscreen != n.offscreen) h.propertyChanged(u.id, Prop.is_offscreen, .boolean(o.offscreen), .boolean(n.offscreen));
                if (o.disabled != n.disabled) h.propertyChanged(u.id, Prop.is_enabled, .boolean(!o.disabled), .boolean(!n.disabled));
                if (o.focusable != n.focusable) h.propertyChanged(u.id, Prop.is_keyboard_focusable, .boolean(o.focusable), .boolean(n.focusable));
                if (o.required != n.required) h.propertyChanged(u.id, Prop.is_required_for_form, .boolean(o.required), .boolean(n.required));
                if (o.invalid != n.invalid) h.propertyChanged(u.id, Prop.is_data_valid_for_form, .boolean(!o.invalid), .boolean(!n.invalid));
                if (o.position_in_set != n.position_in_set) h.propertyChanged(u.id, Prop.position_in_set, optInt(o.position_in_set), optInt(n.position_in_set));
                if (o.size_of_set != n.size_of_set) h.propertyChanged(u.id, Prop.size_of_set, optInt(o.size_of_set), optInt(n.size_of_set));
                if (o.hierarchy_level != n.hierarchy_level) h.propertyChanged(u.id, Prop.level, optInt(o.hierarchy_level), optInt(n.hierarchy_level));
                if (o.level != n.level) h.propertyChanged(u.id, Prop.heading_level, headingLevel(o.level), headingLevel(n.level));
                if (o.current != n.current) h.propertyChanged(u.id, Prop.aria_properties, ariaProperties(o.current), ariaProperties(n.current));
                if (o.busy != n.busy) h.propertyChanged(u.id, Prop.item_status, itemStatus(o.busy), itemStatus(n.busy));
                if (toggleState(o)) |a| if (toggleState(n)) |b| if (a != b) h.propertyChanged(u.id, Prop.toggle_state, .int(a), .int(b));
                if (o.selected != n.selected and o.selected != .unset and n.selected != .unset) h.propertyChanged(u.id, Prop.selection_item_is_selected, .boolean(o.selected == .yes), .boolean(n.selected == .yes));
                if (expandState(o)) |a| if (expandState(n)) |b| if (a != b) h.propertyChanged(u.id, Prop.expand_state, .int(a), .int(b));
                if (u.what.children) {
                    if (o.grid) |before| if (n.grid) |after| {
                        if (before.rows != after.rows) h.propertyChanged(u.id, Prop.grid_rows, .int(@intCast(before.rows)), .int(@intCast(after.rows)));
                        if (before.columns != after.columns) h.propertyChanged(u.id, Prop.grid_columns, .int(@intCast(before.columns)), .int(@intCast(after.columns)));
                    };
                    h.structureChanged(u.id);
                }
                if (u.what.grid_item) {
                    if (o.grid_cell) |before| if (n.grid_cell) |after| {
                        inline for (.{ "row", "column", "rows", "columns" }, .{ Prop.cell_row, Prop.cell_column, Prop.cell_rows, Prop.cell_columns }) |name, prop| {
                            const from = @field(before.range, name);
                            const to = @field(after.range, name);
                            if (from != to) h.propertyChanged(u.id, prop, .int(@intCast(from)), .int(@intCast(to)));
                        }
                    };
                }
            },
        };
    }

    fn raise(h: *Hub, id: u64, event: i32) void {
        const p = Provider.create(h, id) orelse return;
        defer _ = p.release();
        _ = UiaRaiseAutomationEvent(p.iface("simple"), event);
    }

    fn propertyChanged(h: *Hub, id: u64, property: i32, old: VARIANT, new: VARIANT) void {
        var o = old;
        var n = new;
        defer _ = VariantClear(&o);
        defer _ = VariantClear(&n);
        const p = Provider.create(h, id) orelse return;
        defer _ = p.release();
        _ = UiaRaiseAutomationPropertyChangedEvent(p.iface("simple"), property, o, n);
    }

    fn structureChanged(h: *Hub, id: u64) void {
        const p = Provider.create(h, id) orelse return;
        defer _ = p.release();
        var rid = runtimeId(id);
        // 根的运行时 id 由宿主窗口给
        _ = if (id == model.root_id) UiaRaiseStructureChangedEvent(p.iface("simple"), StructureChangeType_ChildrenInvalidated, null, 0) else UiaRaiseStructureChangedEvent(p.iface("simple"), StructureChangeType_ChildrenInvalidated, &rid, rid.len);
    }
};

fn rangeProperty(range: ?*const model.RangeValue, comptime field: []const u8) VARIANT {
    const r = range orelse return .empty;
    const v = @field(r.*, field);
    return switch (@TypeOf(v)) {
        bool => .boolean(v),
        ?f64 => .number(v orelse std.math.nan(f64)),
        f64 => .number(v),
        else => unreachable,
    };
}

fn scrollProperty(scroll: ?*const model.Scroll, id: i32) VARIANT {
    const s = scroll orelse return .empty;
    return switch (id) {
        Prop.horizontal_percent => .number(s[0].percent()),
        Prop.vertical_percent => .number(s[1].percent()),
        Prop.horizontal_view => .number(s[0].viewPercent()),
        Prop.vertical_view => .number(s[1].viewPercent()),
        Prop.horizontally_scrollable => .boolean(s[0].scrollable()),
        Prop.vertically_scrollable => .boolean(s[1].scrollable()),
        else => unreachable,
    };
}

fn optInt(value: ?i32) VARIANT {
    return if (value) |v| .int(v) else .empty;
}

fn headingLevel(level: u3) VARIANT {
    return if (level > 0) .int(80050 + @as(i32, level)) else .empty;
}

fn optString(s: ?[]const u8) VARIANT {
    return if (s) |x| .string(x) else .empty;
}

fn ariaProperties(current: model.Current) VARIANT {
    return switch (current) {
        .unset, .none => .empty,
        inline else => |kind| .string("current=" ++ @tagName(kind)),
    };
}

fn itemStatus(busy: bool) VARIANT {
    return if (busy) .string("忙碌") else .empty;
}

/// 选择容器（提供 Selection 模式）：列表、树、标签列、网格
fn selectionContainer(n: *const model.Node) bool {
    return switch (n.role) {
        .listbox, .tree, .tablist, .grid => true,
        else => false,
    };
}

/// 节点所在的选择容器（最近的那个祖先）在树里的下标；没有是 model.none
fn containerOf(nodes: []const model.Node, n: *const model.Node) u32 {
    var j = n.parent;
    while (j != model.none) : (j = nodes[j].parent) {
        if (selectionContainer(&nodes[j])) return j;
    }
    return model.none;
}

/// UIA 的 ToggleState：0 关、1 开、2 半选；没有勾选状态的控件是 null
fn toggleState(n: *const model.Node) ?i32 {
    return switch (n.checked) {
        .unset => null,
        .no => 0,
        .yes => 1,
        .mixed => 2,
    };
}

/// UIA 的 ExpandCollapseState：0 收起、1 展开、2 部分展开
fn expandState(n: *const model.Node) ?i32 {
    return switch (n.expanded) {
        .unset => null,
        .no => 0,
        .yes => 1,
        .mixed => 2,
    };
}

/// 角色 → UIA 控件类型（读屏据此念"按钮""编辑框"）
fn controlType(role: model.Role) i32 {
    return switch (role) {
        .generic => ControlType.custom,
        .group => ControlType.group,
        .window, .dialog, .alertdialog => ControlType.window,
        .button, .@"switch" => ControlType.button,
        .link => ControlType.hyperlink,
        .checkbox => ControlType.checkbox,
        .radio => ControlType.radio_button,
        .textbox => ControlType.edit,
        .slider => ControlType.slider,
        .combobox => ControlType.combo_box,
        .spinbutton => ControlType.spinner,
        // 条目列表（ul / li）同 Chromium：List / ListItem
        .listbox, .list => ControlType.list,
        .option, .listitem => ControlType.list_item,
        .menu => ControlType.menu,
        .toolbar => ControlType.tool_bar,
        // UIA 里勾选、单选的菜单项也是 MenuItem（勾选状态另外报）
        .menuitem, .menuitemcheckbox, .menuitemradio => ControlType.menu_item,
        .tablist => ControlType.tab,
        .tab => ControlType.tab_item,
        .tabpanel => ControlType.pane,
        .tree => ControlType.tree,
        .treeitem => ControlType.tree_item,
        .grid => ControlType.data_grid,
        .table => ControlType.table,
        .row, .cell => ControlType.data_item,
        .columnheader, .rowheader => ControlType.header_item,
        .heading, .text, .status, .alert => ControlType.text,
        .image => ControlType.image,
        // 量表同 Chromium：UIA 没有专门的类型，用 ProgressBar
        .progressbar, .meter => ControlType.progress_bar,
        .tooltip => ControlType.tooltip,
        .separator => ControlType.separator,
        .banner, .navigation, .main, .complementary, .contentinfo, .region => ControlType.group,
    };
}

/// 地标角色 → UIA 的 LandmarkType；banner、complementary、contentinfo 没有对应的，用 Custom 加本地化的类型名（同 Chromium 的做法）
fn landmark(role: model.Role) ?struct { type: i32, name: ?[]const u8 = null } {
    return switch (role) {
        .main => .{ .type = Landmark.main },
        .navigation => .{ .type = Landmark.navigation },
        .banner => .{ .type = Landmark.custom, .name = "banner" },
        .complementary => .{ .type = Landmark.custom, .name = "complementary" },
        .contentinfo => .{ .type = Landmark.custom, .name = "content information" },
        else => null,
    };
}

// ─── 提供者 ───

const QiFn = *const fn (*anyopaque, ?*const win.GUID, ?*?*anyopaque) callconv(.winapi) win.HRESULT;
const RefFn = *const fn (*anyopaque) callconv(.winapi) u32;
const OutPtrFn = *const fn (*anyopaque, ?*?*anyopaque) callconv(.winapi) win.HRESULT;
const VoidFn = *const fn (*anyopaque) callconv(.winapi) win.HRESULT;
const OutI32Fn = *const fn (*anyopaque, ?*i32) callconv(.winapi) win.HRESULT;

const SimpleVtbl = extern struct {
    QueryInterface: QiFn,
    AddRef: RefFn,
    Release: RefFn,
    get_ProviderOptions: OutI32Fn,
    GetPatternProvider: *const fn (*anyopaque, i32, ?*?*anyopaque) callconv(.winapi) win.HRESULT,
    GetPropertyValue: *const fn (*anyopaque, i32, ?*VARIANT) callconv(.winapi) win.HRESULT,
    get_HostRawElementProvider: OutPtrFn,
};

const FragmentVtbl = extern struct {
    QueryInterface: QiFn,
    AddRef: RefFn,
    Release: RefFn,
    Navigate: *const fn (*anyopaque, i32, ?*?*anyopaque) callconv(.winapi) win.HRESULT,
    GetRuntimeId: OutPtrFn,
    get_BoundingRectangle: *const fn (*anyopaque, ?*UiaRect) callconv(.winapi) win.HRESULT,
    GetEmbeddedFragmentRoots: OutPtrFn,
    SetFocus: VoidFn,
    get_FragmentRoot: OutPtrFn,
};

const RootVtbl = extern struct {
    QueryInterface: QiFn,
    AddRef: RefFn,
    Release: RefFn,
    ElementProviderFromPoint: *const fn (*anyopaque, f64, f64, ?*?*anyopaque) callconv(.winapi) win.HRESULT,
    GetFocus: OutPtrFn,
};

const InvokeVtbl = extern struct { QueryInterface: QiFn, AddRef: RefFn, Release: RefFn, Invoke: VoidFn };

const OutDoubleFn = *const fn (*anyopaque, ?*f64) callconv(.winapi) win.HRESULT;
const RangeVtbl = extern struct {
    QueryInterface: QiFn,
    AddRef: RefFn,
    Release: RefFn,
    SetValue: *const fn (*anyopaque, f64) callconv(.winapi) win.HRESULT,
    get_Value: OutDoubleFn,
    get_IsReadOnly: OutI32Fn,
    get_Maximum: OutDoubleFn,
    get_Minimum: OutDoubleFn,
    get_LargeChange: OutDoubleFn,
    get_SmallChange: OutDoubleFn,
};

const ValueVtbl = extern struct {
    QueryInterface: QiFn,
    AddRef: RefFn,
    Release: RefFn,
    SetValue: *const fn (*anyopaque, ?[*:0]const u16) callconv(.winapi) win.HRESULT,
    get_Value: *const fn (*anyopaque, ?*?[*]u16) callconv(.winapi) win.HRESULT,
    get_IsReadOnly: OutI32Fn,
};

const ScrollVtbl = extern struct {
    QueryInterface: QiFn,
    AddRef: RefFn,
    Release: RefFn,
    Scroll: *const fn (*anyopaque, i32, i32) callconv(.winapi) win.HRESULT,
    SetScrollPercent: *const fn (*anyopaque, f64, f64) callconv(.winapi) win.HRESULT,
    get_HorizontalScrollPercent: OutDoubleFn,
    get_VerticalScrollPercent: OutDoubleFn,
    get_HorizontalViewSize: OutDoubleFn,
    get_VerticalViewSize: OutDoubleFn,
    get_HorizontallyScrollable: OutI32Fn,
    get_VerticallyScrollable: OutI32Fn,
};

const ScrollItemVtbl = extern struct { QueryInterface: QiFn, AddRef: RefFn, Release: RefFn, ScrollIntoView: VoidFn };

const ToggleVtbl = extern struct { QueryInterface: QiFn, AddRef: RefFn, Release: RefFn, Toggle: VoidFn, get_ToggleState: OutI32Fn };

const SelectionVtbl = extern struct { QueryInterface: QiFn, AddRef: RefFn, Release: RefFn, GetSelection: OutPtrFn, get_CanSelectMultiple: OutI32Fn, get_IsSelectionRequired: OutI32Fn };

const SelectionItemVtbl = extern struct { QueryInterface: QiFn, AddRef: RefFn, Release: RefFn, Select: VoidFn, AddToSelection: VoidFn, RemoveFromSelection: VoidFn, get_IsSelected: OutI32Fn, get_SelectionContainer: OutPtrFn };

const ExpandVtbl = extern struct { QueryInterface: QiFn, AddRef: RefFn, Release: RefFn, Expand: VoidFn, Collapse: VoidFn, get_ExpandCollapseState: OutI32Fn };

const GridVtbl = extern struct {
    QueryInterface: QiFn,
    AddRef: RefFn,
    Release: RefFn,
    GetItem: *const fn (*anyopaque, i32, i32, ?*?*anyopaque) callconv(.winapi) win.HRESULT,
    get_RowCount: OutI32Fn,
    get_ColumnCount: OutI32Fn,
};

const GridItemVtbl = extern struct {
    QueryInterface: QiFn,
    AddRef: RefFn,
    Release: RefFn,
    get_Row: OutI32Fn,
    get_Column: OutI32Fn,
    get_RowSpan: OutI32Fn,
    get_ColumnSpan: OutI32Fn,
    get_ContainingGrid: OutPtrFn,
};

const TableVtbl = extern struct {
    QueryInterface: QiFn,
    AddRef: RefFn,
    Release: RefFn,
    GetRowHeaders: OutPtrFn,
    GetColumnHeaders: OutPtrFn,
    get_RowOrColumnMajor: OutI32Fn,
};

const TableItemVtbl = extern struct {
    QueryInterface: QiFn,
    AddRef: RefFn,
    Release: RefFn,
    GetRowHeaderItems: OutPtrFn,
    GetColumnHeaderItems: OutPtrFn,
};

/// 一个节点的提供者：前几个字段是各接口的虚表指针（接口指针就是字段地址）
const Provider = struct {
    simple: *const SimpleVtbl = &simple_vtbl,
    fragment: *const FragmentVtbl = &fragment_vtbl,
    root: *const RootVtbl = &root_vtbl,
    invoke: *const InvokeVtbl = &invoke_vtbl,
    range: *const RangeVtbl = &range_vtbl,
    value: *const ValueVtbl = &value_vtbl,
    scroll: *const ScrollVtbl = &scroll_vtbl,
    scroll_item: *const ScrollItemVtbl = &scroll_item_vtbl,
    toggle: *const ToggleVtbl = &toggle_vtbl,
    expand: *const ExpandVtbl = &expand_vtbl,
    grid: *const GridVtbl = &grid_vtbl,
    grid_item: *const GridItemVtbl = &grid_item_vtbl,
    table: *const TableVtbl = &table_vtbl,
    table_item: *const TableItemVtbl = &table_item_vtbl,
    selection: *const SelectionVtbl = &selection_vtbl,
    selection_item: *const SelectionItemVtbl = &selection_item_vtbl,
    refs: Atomic(u32) = .init(1),
    hub: *Hub,
    id: u64,

    link: std.DoublyLinkedList.Node = .{},

    fn create(hub: *Hub, id: u64) ?*Provider {
        hub.lock.lock();
        defer hub.lock.unlock();
        if (hub.sink == null) return null;
        return createLocked(hub, id);
    }

    fn createLocked(hub: *Hub, id: u64) ?*Provider {
        const p = hub.gpa.create(Provider) catch return null;
        hub.retain();
        p.* = .{ .hub = hub, .id = id };
        hub.providers.append(&p.link);
        return p;
    }

    fn addRef(p: *Provider) u32 {
        return p.refs.fetchAdd(1, .monotonic) + 1;
    }

    fn release(p: *Provider) u32 {
        const hub = p.hub;
        hub.lock.lock();
        const left = p.refs.fetchSub(1, .acq_rel) - 1;
        if (left == 0 and hub.sink != null) hub.providers.remove(&p.link);
        hub.lock.unlock();
        if (left == 0) {
            hub.gpa.destroy(p);
            hub.release();
        }
        return left;
    }

    /// 某个接口的指针（虚表字段的地址；不加引用）
    fn iface(p: *Provider, comptime field: []const u8) *anyopaque {
        return @ptrCast(&@field(p, field));
    }

    /// 接口指针（字段地址）→ 提供者
    fn of(comptime field: []const u8, this: *anyopaque) *Provider {
        const f: *@FieldType(Provider, field) = @ptrCast(@alignCast(this));
        return @fieldParentPtr(field, f);
    }

    /// 某个接口的 IUnknown 三个方法
    fn Unknown(comptime field: []const u8) type {
        return struct {
            fn qi(this: *anyopaque, riid: ?*const win.GUID, out: ?*?*anyopaque) callconv(.winapi) win.HRESULT {
                return of(field, this).queryInterface(riid orelse return E_POINTER, out orelse return E_POINTER);
            }
            fn addRef(this: *anyopaque) callconv(.winapi) u32 {
                return of(field, this).addRef();
            }
            fn release(this: *anyopaque) callconv(.winapi) u32 {
                return of(field, this).release();
            }
        };
    }

    fn queryInterface(p: *Provider, riid: *const win.GUID, out: *?*anyopaque) win.HRESULT {
        const eql = std.meta.eql;
        const ptr = if (eql(riid.*, IID_IUnknown) or eql(riid.*, IID_IRawElementProviderSimple))
            p.iface("simple")
        else if (eql(riid.*, IID_IRawElementProviderFragment))
            p.iface("fragment")
        else if (eql(riid.*, IID_IRawElementProviderFragmentRoot) and p.id == model.root_id)
            p.iface("root")
        else {
            out.* = if (Pattern.forInterface(riid.*)) |pat| p.pattern(pat) else null;
            return if (out.* == null) win.E_NOINTERFACE else win.S_OK;
        };
        _ = p.addRef();
        out.* = ptr;
        return win.S_OK;
    }

    /// 读自己这个节点：节点不在最新的树里就是"元素不可用"。返回的树多拿了一份引用，用完 release
    fn node(p: *Provider) ?struct { tree: *model.Tree, node: *const model.Node } {
        const t = p.hub.snapshot() orelse return null;
        const n = t.get(p.id) orelse {
            t.release();
            return null;
        };
        return .{ .tree = t, .node = n };
    }

    /// 某个模式的接口指针（已加引用）；不支持返回 null
    fn pattern(p: *Provider, id: i32) ?*anyopaque {
        const r = p.node() orelse return null;
        defer r.tree.release();
        const n = r.node;
        const supported = switch (id) {
            Pattern.invoke => n.actions.click,
            Pattern.value => n.value != null,
            Pattern.range_value => n.range != null,
            Pattern.scroll => n.scroll != null,
            Pattern.scroll_item => n.actions.scroll_into_view,
            Pattern.toggle => n.checked != .unset,
            Pattern.expand_collapse => n.expanded != .unset,
            Pattern.grid => n.grid != null,
            Pattern.grid_item => n.grid_cell != null,
            Pattern.table => n.grid != null and n.grid.?.has_headers,
            Pattern.table_item => if (n.grid_cell) |c| r.tree.get(c.owner).?.grid.?.has_headers else false,
            Pattern.selection => selectionContainer(n),
            Pattern.selection_item => n.selected != .unset,
            else => false,
        };
        if (!supported) return null;
        _ = p.addRef();
        return switch (id) {
            Pattern.invoke => p.iface("invoke"),
            Pattern.value => p.iface("value"),
            Pattern.range_value => p.iface("range"),
            Pattern.scroll => p.iface("scroll"),
            Pattern.scroll_item => p.iface("scroll_item"),
            Pattern.toggle => p.iface("toggle"),
            Pattern.expand_collapse => p.iface("expand"),
            Pattern.grid => p.iface("grid"),
            Pattern.grid_item => p.iface("grid_item"),
            Pattern.table => p.iface("table"),
            Pattern.table_item => p.iface("table_item"),
            Pattern.selection => p.iface("selection"),
            Pattern.selection_item => p.iface("selection_item"),
            else => unreachable,
        };
    }

    /// 属性值；不认识或不适用的返回空 VARIANT（系统用默认值）。根的属性由宿主窗口提供
    fn property(p: *Provider, id: i32) VARIANT {
        if (p.id == model.root_id) return .empty;
        const r = p.node() orelse return .empty;
        defer r.tree.release();
        const n = r.node;
        return switch (id) {
            Prop.control_type => .int(controlType(n.role)),
            Prop.landmark_type => if (landmark(n.role)) |l| .int(l.type) else .empty,
            Prop.heading_level => headingLevel(n.level),
            Prop.position_in_set => optInt(n.position_in_set),
            Prop.size_of_set => optInt(n.size_of_set),
            Prop.level => optInt(n.hierarchy_level),
            Prop.localized_landmark_type => if (landmark(n.role)) |l| (if (l.name) |s| .string(s) else .empty) else .empty,
            Prop.name => if (n.name.len > 0) .string(n.name) else .empty,
            Prop.help_text => if (n.description.len > 0) .string(n.description) else .empty,
            Prop.automation_id => blk: {
                var buf: [16]u8 = undefined;
                break :blk .string(std.mem.print(&buf, "{x:0>16}", .{n.id}) catch unreachable); // u64 的十六进制正好 16 位
            },
            Prop.class_name => .string("ZigWorldElement"),
            Prop.framework_id => .string("ZigWorld"),
            Prop.is_enabled => .boolean(!n.disabled),
            Prop.is_keyboard_focusable => .boolean(n.focusable),
            Prop.has_keyboard_focus => .boolean(r.tree.focus == n.id),
            Prop.is_control_element, Prop.is_content_element => .boolean(true),
            Prop.is_password => .boolean(n.password),
            Prop.is_offscreen => .boolean(n.offscreen),
            Prop.is_required_for_form => if (n.role == .textbox or n.required) .boolean(n.required) else .empty,
            Prop.is_data_valid_for_form => if (n.role == .textbox or n.invalid) .boolean(!n.invalid) else .empty,
            Prop.item_status => itemStatus(n.busy),
            Prop.aria_properties => ariaProperties(n.current),
            Prop.value_value => optString(n.value),
            Prop.scroll_available => .boolean(n.scroll != null),
            Prop.horizontal_percent...Prop.vertically_scrollable => scrollProperty(n.scroll, id),
            Prop.range_value => rangeProperty(n.range, "value"),
            Prop.range_readonly => rangeProperty(n.range, "readonly"),
            Prop.range_min => rangeProperty(n.range, "min"),
            Prop.range_max => rangeProperty(n.range, "max"),
            Prop.range_large => rangeProperty(n.range, "large"),
            Prop.range_small => rangeProperty(n.range, "small"),
            Prop.toggle_state => if (toggleState(n)) |s| .int(s) else .empty,
            Prop.selection_can_select_multiple => if (selectionContainer(n)) .boolean(n.multiselectable) else .empty,
            Prop.selection_is_required => if (selectionContainer(n)) .boolean(false) else .empty,
            Prop.selection_item_is_selected => if (n.selected != .unset) .boolean(n.selected == .yes) else .empty,
            Prop.expand_state => if (expandState(n)) |s| .int(s) else .empty,
            // LiveSetting：1 Polite、2 Assertive
            Prop.live_setting => switch (n.live) {
                .polite => .int(1),
                .assertive => .int(2),
                else => .empty,
            },
            else => .empty,
        };
    }

    /// 客户区左上角的屏幕坐标（窗口会动，每次现取）
    fn clientOrigin(p: *Provider) [2]f64 {
        var pt: win.POINT = .{};
        if (p.hub.hwnd()) |h| _ = ClientToScreen(h, &pt);
        return .{ @floatFromInt(pt.x), @floatFromInt(pt.y) };
    }

    fn navigate(p: *Provider, direction: i32) error{Gone}!?u64 {
        const r = p.node() orelse return error.Gone;
        defer r.tree.release();
        const t = r.tree;
        const n = r.node;
        const items = t.nodes.items;
        const target: u32 = switch (direction) {
            Navigate.parent => if (p.id == model.root_id) return null else n.parent,
            Navigate.first_child => n.first_child,
            Navigate.last_child => n.last_child,
            Navigate.next_sibling => if (p.id == model.root_id) return null else n.next_sibling,
            Navigate.previous_sibling => blk: {
                if (p.id == model.root_id) return null;
                var c = items[n.parent].first_child;
                var prev: u32 = model.none;
                while (c != model.none and items[c].id != n.id) : (c = items[c].next_sibling) prev = c;
                break :blk prev;
            },
            else => return null,
        };
        return if (target == model.none) null else items[target].id;
    }

    /// 把读屏请求的操作交给引擎线程；节点要支持这个操作
    fn request(p: *Provider, action: model.Action) win.HRESULT {
        const r = p.node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
        defer r.tree.release();
        const n = r.node;
        if (n.disabled and action != .scroll_into_view) return UIA_E_ELEMENTNOTENABLED;
        const supported = switch (action) {
            .click => n.actions.click,
            .focus => n.actions.focus,
            .set_value => n.actions.set_value,
            .set_range => |v| blk: {
                const range = n.range orelse return UIA_E_NOTSUPPORTED;
                if (range.readonly) return UIA_E_INVALIDOPERATION;
                if (!range.accepts(v)) return E_INVALIDARG;
                break :blk true;
            },
            .set_expanded => n.actions.set_expanded,
            .scroll => |cmd| blk: {
                const scroll = n.scroll orelse return UIA_E_NOTSUPPORTED;
                cmd.validate(scroll.*) catch |err| return switch (err) {
                    error.InvalidPercent => E_INVALIDARG,
                    error.UnavailableAxis => UIA_E_INVALIDOPERATION,
                };
                break :blk true;
            },
            .scroll_into_view => n.actions.scroll_into_view,
            .scroll_to_y => false, // 行定位只从经过校验的 Grid 坐标派发。
        };
        if (!supported) return UIA_E_NOTSUPPORTED;
        p.hub.lock.lock();
        defer p.hub.lock.unlock();
        const s = p.hub.sink orelse return UIA_E_ELEMENTNOTAVAILABLE;
        const e: root.Event = .{ .accessibility_action = .{ .target = p.id, .action = action } };
        switch (action) {
            .set_value => |text| s.emitText(s.ctx, e, text),
            else => s.emit(s.ctx, e),
        }
        return win.S_OK;
    }

    fn outProvider(p: *Provider, id: ?u64, comptime field: []const u8) ?*anyopaque {
        const target = Provider.create(p.hub, id orelse return null) orelse return null;
        return @ptrCast(&@field(target, field));
    }

    // ── IRawElementProviderSimple ──

    fn providerOptions(_: *anyopaque, out: ?*i32) callconv(.winapi) win.HRESULT {
        (out orelse return E_POINTER).* = ProviderOptions_ServerSideProvider;
        return win.S_OK;
    }
    fn patternProvider(this: *anyopaque, id: i32, out: ?*?*anyopaque) callconv(.winapi) win.HRESULT {
        (out orelse return E_POINTER).* = of("simple", this).pattern(id);
        return win.S_OK;
    }
    fn propertyValue(this: *anyopaque, id: i32, out: ?*VARIANT) callconv(.winapi) win.HRESULT {
        (out orelse return E_POINTER).* = of("simple", this).property(id);
        return win.S_OK;
    }
    /// 只有根（窗口的客户区）有宿主窗口提供者，系统借它补上标题、焦点等窗口级的属性
    fn hostProvider(this: *anyopaque, out: ?*?*anyopaque) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        o.* = null;
        const p = of("simple", this);
        if (p.id == model.root_id) if (p.hub.hwnd()) |h| return UiaHostProviderFromHwnd(h, o);
        return win.S_OK;
    }

    // ── IRawElementProviderFragment ──

    fn navigateFn(this: *anyopaque, direction: i32, out: ?*?*anyopaque) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        const p = of("fragment", this);
        const target = p.navigate(direction) catch return UIA_E_ELEMENTNOTAVAILABLE;
        o.* = p.outProvider(target, "fragment");
        return win.S_OK;
    }
    fn runtimeIdFn(this: *anyopaque, out: ?*?*anyopaque) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        const p = of("fragment", this);
        // 根的运行时 id 由宿主窗口决定
        o.* = if (p.id == model.root_id) null else safeArrayI32(&runtimeId(p.id));
        return win.S_OK;
    }
    fn boundingRectangle(this: *anyopaque, out: ?*UiaRect) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        const p = of("fragment", this);
        const r = p.node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
        defer r.tree.release();
        const origin = p.clientOrigin();
        const b = r.node.bounds;
        o.* = .{ .left = origin[0] + b.x, .top = origin[1] + b.y, .width = b.w, .height = b.h };
        return win.S_OK;
    }
    fn embeddedRoots(_: *anyopaque, out: ?*?*anyopaque) callconv(.winapi) win.HRESULT {
        (out orelse return E_POINTER).* = null;
        return win.S_OK;
    }
    fn setFocus(this: *anyopaque) callconv(.winapi) win.HRESULT {
        return of("fragment", this).request(.focus);
    }
    fn fragmentRoot(this: *anyopaque, out: ?*?*anyopaque) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        const p = of("fragment", this);
        p.hub.lock.lock();
        defer p.hub.lock.unlock();
        if (p.hub.closing_root) |root_provider| {
            _ = root_provider.addRef();
            o.* = root_provider.iface("root");
        } else if (p.hub.sink != null) {
            const root_provider = createLocked(p.hub, model.root_id) orelse return E_OUTOFMEMORY;
            o.* = root_provider.iface("root");
        } else {
            o.* = null;
            return UIA_E_ELEMENTNOTAVAILABLE;
        }
        return win.S_OK;
    }

    // ── IRawElementProviderFragmentRoot ──

    fn elementFromPoint(this: *anyopaque, x: f64, y: f64, out: ?*?*anyopaque) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        const p = of("root", this);
        const origin = p.clientOrigin();
        var hit: u64 = model.root_id;
        if (p.hub.snapshot()) |t| {
            defer t.release();
            hit = t.hitTest(@floatCast(x - origin[0]), @floatCast(y - origin[1])) orelse model.root_id;
        }
        o.* = p.outProvider(hit, "fragment");
        return win.S_OK;
    }
    fn getFocus(this: *anyopaque, out: ?*?*anyopaque) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        const p = of("root", this);
        var focus: ?u64 = null;
        if (p.hub.snapshot()) |t| {
            defer t.release();
            focus = t.focus;
        }
        o.* = p.outProvider(focus, "fragment");
        return win.S_OK;
    }

    // ── 模式 ──

    fn invokeFn(this: *anyopaque) callconv(.winapi) win.HRESULT {
        return of("invoke", this).request(.click);
    }

    fn setValue(this: *anyopaque, text: ?[*:0]const u16) callconv(.winapi) win.HRESULT {
        const p = of("value", this);
        const w = std.mem.span(text orelse return E_POINTER);
        const utf8 = std.unicode.utf16LeToUtf8Alloc(p.hub.gpa, w) catch return E_INVALIDARG;
        defer p.hub.gpa.free(utf8);
        return p.request(.{ .set_value = utf8 });
    }
    fn setRangeValue(this: *anyopaque, value: f64) callconv(.winapi) win.HRESULT {
        return of("range", this).request(.{ .set_range = value });
    }

    fn rangeNumber(comptime field: []const u8) OutDoubleFn {
        return struct {
            fn get(this: *anyopaque, out: ?*f64) callconv(.winapi) win.HRESULT {
                const o = out orelse return E_POINTER;
                const r = of("range", this).node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
                defer r.tree.release();
                const range = r.node.range orelse return UIA_E_NOTSUPPORTED;
                const v = @field(range.*, field);
                o.* = if (@TypeOf(v) == ?f64) v orelse std.math.nan(f64) else v;
                return win.S_OK;
            }
        }.get;
    }

    fn rangeReadOnly(this: *anyopaque, out: ?*i32) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        const r = of("range", this).node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
        defer r.tree.release();
        const range = r.node.range orelse return UIA_E_NOTSUPPORTED;
        o.* = @intFromBool(range.readonly);
        return win.S_OK;
    }

    fn getValue(this: *anyopaque, out: ?*?[*]u16) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        const r = of("value", this).node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
        defer r.tree.release();
        o.* = bstr(r.node.value orelse "");
        return win.S_OK;
    }
    fn isReadOnly(this: *anyopaque, out: ?*i32) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        const r = of("value", this).node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
        defer r.tree.release();
        o.* = @intFromBool(!r.node.actions.set_value);
        return win.S_OK;
    }

    fn scrollBy(this: *anyopaque, x: i32, y: i32) callconv(.winapi) win.HRESULT {
        const a = std.enums.fromInt(model.ScrollAmount, x) orelse return E_INVALIDARG;
        const b = std.enums.fromInt(model.ScrollAmount, y) orelse return E_INVALIDARG;
        return of("scroll", this).request(.{ .scroll = .{ .by = .{ a, b } } });
    }

    fn setScrollPercent(this: *anyopaque, x: f64, y: f64) callconv(.winapi) win.HRESULT {
        return of("scroll", this).request(.{ .scroll = .{ .percent = .{ x, y } } });
    }

    fn scrollGetter(comptime field: i32) if (field >= Prop.horizontally_scrollable) OutI32Fn else OutDoubleFn {
        const T = if (field >= Prop.horizontally_scrollable) i32 else f64;
        return struct {
            fn get(this: *anyopaque, out: ?*T) callconv(.winapi) win.HRESULT {
                const o = out orelse return E_POINTER;
                const r = of("scroll", this).node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
                defer r.tree.release();
                const scroll = r.node.scroll orelse return UIA_E_NOTSUPPORTED;
                const value = scrollProperty(scroll, field);
                o.* = if (T == i32) @intFromBool(value.val[0] != 0) else @bitCast(value.val[0]);
                return win.S_OK;
            }
        }.get;
    }

    fn scrollIntoView(this: *anyopaque) callconv(.winapi) win.HRESULT {
        return of("scroll_item", this).request(.scroll_into_view);
    }

    /// 容器里选中的各项（SAFEARRAY 里的提供者拥有引用）
    fn getSelection(this: *anyopaque, out: ?*?*anyopaque) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        o.* = null;
        const p = of("selection", this);
        const r = p.node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
        defer r.tree.release();
        const nodes = r.tree.nodes.items;
        const at = r.tree.index.get(p.id) orelse return UIA_E_ELEMENTNOTAVAILABLE;
        var picked: std.ArrayList(u64) = .empty;
        defer picked.deinit(p.hub.gpa);
        for (nodes) |*n| if (n.selected == .yes and containerOf(nodes, n) == at) picked.append(p.hub.gpa, n.id) catch return E_OUTOFMEMORY;
        const array = SafeArrayCreateVector(VT_UNKNOWN, 0, @intCast(picked.items.len)) orelse return E_OUTOFMEMORY;
        for (picked.items, 0..) |id, k| {
            const item = Provider.create(p.hub, id) orelse {
                _ = SafeArrayDestroy(array);
                return E_OUTOFMEMORY;
            };
            const index: i32 = @intCast(k);
            const hr = SafeArrayPutElement(array, &index, item.iface("simple"));
            _ = item.release();
            if (hr < 0) {
                _ = SafeArrayDestroy(array);
                return hr;
            }
        }
        o.* = array;
        return win.S_OK;
    }
    fn canSelectMultiple(this: *anyopaque, out: ?*i32) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        const r = of("selection", this).node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
        defer r.tree.release();
        o.* = @intFromBool(r.node.multiselectable);
        return win.S_OK;
    }
    fn isSelectionRequired(_: *anyopaque, out: ?*i32) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        o.* = 0;
        return win.S_OK;
    }

    /// 选中这一项：交给引擎点一下（组件点击就是单选它）；已经选中的不动
    fn selectItem(this: *anyopaque) callconv(.winapi) win.HRESULT {
        const p = of("selection_item", this);
        const r = p.node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
        const selected = r.node.selected == .yes;
        r.tree.release();
        return if (selected) win.S_OK else p.request(.click);
    }
    /// 加进选择：没选中的同 Select（引擎没有“加选”的操作，多选的组件用键盘 Ctrl+空格）
    fn addToSelection(this: *anyopaque) callconv(.winapi) win.HRESULT {
        return selectItem(@ptrCast(this));
    }
    /// 从选择里去掉：没选中的不动；选中的拒绝（引擎没有“取消选中一项”的操作）
    fn removeFromSelection(this: *anyopaque) callconv(.winapi) win.HRESULT {
        const r = of("selection_item", this).node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
        defer r.tree.release();
        return if (r.node.selected == .yes) UIA_E_INVALIDOPERATION else win.S_OK;
    }
    fn isSelected(this: *anyopaque, out: ?*i32) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        const r = of("selection_item", this).node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
        defer r.tree.release();
        o.* = @intFromBool(r.node.selected == .yes);
        return win.S_OK;
    }
    /// 所在的选择容器（最近的列表、树、标签列、网格祖先）
    fn selectionContainerOf(this: *anyopaque, out: ?*?*anyopaque) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        o.* = null;
        const p = of("selection_item", this);
        const r = p.node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
        defer r.tree.release();
        const nodes = r.tree.nodes.items;
        const at = containerOf(nodes, r.node);
        if (at == model.none) return win.S_OK;
        const c = Provider.create(p.hub, nodes[at].id) orelse return E_OUTOFMEMORY;
        o.* = c.iface("simple");
        return win.S_OK;
    }

    fn toggleFn(this: *anyopaque) callconv(.winapi) win.HRESULT {
        return of("toggle", this).request(.click);
    }
    fn toggleStateFn(this: *anyopaque, out: ?*i32) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        const r = of("toggle", this).node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
        defer r.tree.release();
        o.* = toggleState(r.node) orelse return UIA_E_NOTSUPPORTED;
        return win.S_OK;
    }

    fn expandFn(this: *anyopaque) callconv(.winapi) win.HRESULT {
        return of("expand", this).request(.{ .set_expanded = true });
    }
    fn collapseFn(this: *anyopaque) callconv(.winapi) win.HRESULT {
        return of("expand", this).request(.{ .set_expanded = false });
    }
    fn expandStateFn(this: *anyopaque, out: ?*i32) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        const r = of("expand", this).node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
        defer r.tree.release();
        o.* = expandState(r.node) orelse return UIA_E_NOTSUPPORTED;
        return win.S_OK;
    }

    // 列表返回的 SAFEARRAY 拥有提供者引用，系统释放数组时归还。
    fn headerList(comptime field: []const u8, comptime role: model.Role) OutPtrFn {
        return struct {
            fn get(this: *anyopaque, out: ?*?*anyopaque) callconv(.winapi) win.HRESULT {
                const o = out orelse return E_POINTER;
                o.* = null;
                const p = of(field, this);
                const r = p.node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
                defer r.tree.release();
                const cell: ?*const model.GridCell = if (comptime std.mem.eql(u8, field, "table_item")) r.node.grid_cell orelse return UIA_E_NOTSUPPORTED else null;
                const container = if (cell) |c| r.tree.get(c.owner) orelse return UIA_E_ELEMENTNOTAVAILABLE else r.node;
                const g = container.grid orelse return UIA_E_NOTSUPPORTED;
                var count: u32 = 0;
                for (g.cells) |header| if (matches(cell, header)) {
                    count += 1;
                };
                const array = SafeArrayCreateVector(VT_UNKNOWN, 0, count) orelse return E_OUTOFMEMORY;
                var index: i32 = 0;
                for (g.cells) |header| {
                    if (!matches(cell, header)) continue;
                    const h = Provider.create(p.hub, header.id) orelse {
                        _ = SafeArrayDestroy(array);
                        return E_OUTOFMEMORY;
                    };
                    const hr = SafeArrayPutElement(array, &index, h.iface("simple"));
                    _ = h.release();
                    if (hr < 0) {
                        _ = SafeArrayDestroy(array);
                        return hr;
                    }
                    index += 1;
                }
                o.* = array;
                return win.S_OK;
            }

            fn matches(cell: ?*const model.GridCell, header: model.GridCell) bool {
                return header.role == role and (if (cell) |c| c.id != header.id and c.range.sharesHeader(header.range, role) else true);
            }
        }.get;
    }

    fn gridNumber(comptime field: []const u8, comptime name: []const u8) OutI32Fn {
        return struct {
            fn get(this: *anyopaque, out: ?*i32) callconv(.winapi) win.HRESULT {
                const o = out orelse return E_POINTER;
                const r = of(field, this).node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
                defer r.tree.release();
                if (comptime std.mem.eql(u8, field, "grid_item")) {
                    const c = r.node.grid_cell orelse return UIA_E_NOTSUPPORTED;
                    o.* = std.math.cast(i32, @field(c.range, name)) orelse return E_INVALIDARG;
                } else {
                    const g = r.node.grid orelse return UIA_E_NOTSUPPORTED;
                    o.* = if (comptime std.mem.eql(u8, name, "major")) 0 else std.math.cast(i32, @field(g, name)) orelse return E_INVALIDARG;
                }
                return win.S_OK;
            }
        }.get;
    }

    fn gridAt(this: *anyopaque, row: i32, col: i32, out: ?*?*anyopaque) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        o.* = null;
        const p = of("grid", this);
        const r = p.node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
        defer r.tree.release();
        const g = r.node.grid orelse return UIA_E_NOTSUPPORTED;
        if (row < 0 or col < 0 or row >= g.rows or col >= g.columns) return E_INVALIDARG;
        var id = g.at(@intCast(row), @intCast(col));
        if (id == null and g.virtual_body != null and !g.hasRow(@intCast(row))) {
            const hr = p.hub.realizeCell(p.id, @intCast(row), @intCast(col), &id);
            if (hr != win.S_OK) return hr;
        }
        if (id) |found| o.* = p.outProvider(found, "simple") orelse return E_OUTOFMEMORY;
        return win.S_OK;
    }

    fn containingGrid(this: *anyopaque, out: ?*?*anyopaque) callconv(.winapi) win.HRESULT {
        const o = out orelse return E_POINTER;
        o.* = null;
        const p = of("grid_item", this);
        const r = p.node() orelse return UIA_E_ELEMENTNOTAVAILABLE;
        defer r.tree.release();
        const cell = r.node.grid_cell orelse return UIA_E_NOTSUPPORTED;
        o.* = p.outProvider(cell.owner, "simple") orelse return E_OUTOFMEMORY;
        return win.S_OK;
    }

    const grid_vtbl: GridVtbl = .{
        .QueryInterface = Unknown("grid").qi,
        .AddRef = Unknown("grid").addRef,
        .Release = Unknown("grid").release,
        .GetItem = gridAt,
        .get_RowCount = gridNumber("grid", "rows"),
        .get_ColumnCount = gridNumber("grid", "columns"),
    };

    const grid_item_vtbl: GridItemVtbl = .{
        .QueryInterface = Unknown("grid_item").qi,
        .AddRef = Unknown("grid_item").addRef,
        .Release = Unknown("grid_item").release,
        .get_Row = gridNumber("grid_item", "row"),
        .get_Column = gridNumber("grid_item", "column"),
        .get_RowSpan = gridNumber("grid_item", "rows"),
        .get_ColumnSpan = gridNumber("grid_item", "columns"),
        .get_ContainingGrid = containingGrid,
    };

    const table_vtbl: TableVtbl = .{
        .QueryInterface = Unknown("table").qi,
        .AddRef = Unknown("table").addRef,
        .Release = Unknown("table").release,
        .GetRowHeaders = headerList("table", .rowheader),
        .GetColumnHeaders = headerList("table", .columnheader),
        .get_RowOrColumnMajor = gridNumber("table", "major"),
    };

    const table_item_vtbl: TableItemVtbl = .{
        .QueryInterface = Unknown("table_item").qi,
        .AddRef = Unknown("table_item").addRef,
        .Release = Unknown("table_item").release,
        .GetRowHeaderItems = headerList("table_item", .rowheader),
        .GetColumnHeaderItems = headerList("table_item", .columnheader),
    };

    const simple_vtbl: SimpleVtbl = .{
        .QueryInterface = Unknown("simple").qi,
        .AddRef = Unknown("simple").addRef,
        .Release = Unknown("simple").release,
        .get_ProviderOptions = providerOptions,
        .GetPatternProvider = patternProvider,
        .GetPropertyValue = propertyValue,
        .get_HostRawElementProvider = hostProvider,
    };
    const fragment_vtbl: FragmentVtbl = .{
        .QueryInterface = Unknown("fragment").qi,
        .AddRef = Unknown("fragment").addRef,
        .Release = Unknown("fragment").release,
        .Navigate = navigateFn,
        .GetRuntimeId = runtimeIdFn,
        .get_BoundingRectangle = boundingRectangle,
        .GetEmbeddedFragmentRoots = embeddedRoots,
        .SetFocus = setFocus,
        .get_FragmentRoot = fragmentRoot,
    };
    const root_vtbl: RootVtbl = .{
        .QueryInterface = Unknown("root").qi,
        .AddRef = Unknown("root").addRef,
        .Release = Unknown("root").release,
        .ElementProviderFromPoint = elementFromPoint,
        .GetFocus = getFocus,
    };
    const invoke_vtbl: InvokeVtbl = .{ .QueryInterface = Unknown("invoke").qi, .AddRef = Unknown("invoke").addRef, .Release = Unknown("invoke").release, .Invoke = invokeFn };
    const range_vtbl: RangeVtbl = .{
        .QueryInterface = Unknown("range").qi,
        .AddRef = Unknown("range").addRef,
        .Release = Unknown("range").release,
        .SetValue = setRangeValue,
        .get_Value = rangeNumber("value"),
        .get_IsReadOnly = rangeReadOnly,
        .get_Maximum = rangeNumber("max"),
        .get_Minimum = rangeNumber("min"),
        .get_LargeChange = rangeNumber("large"),
        .get_SmallChange = rangeNumber("small"),
    };
    const value_vtbl: ValueVtbl = .{ .QueryInterface = Unknown("value").qi, .AddRef = Unknown("value").addRef, .Release = Unknown("value").release, .SetValue = setValue, .get_Value = getValue, .get_IsReadOnly = isReadOnly };
    const scroll_vtbl: ScrollVtbl = .{
        .QueryInterface = Unknown("scroll").qi,
        .AddRef = Unknown("scroll").addRef,
        .Release = Unknown("scroll").release,
        .Scroll = scrollBy,
        .SetScrollPercent = setScrollPercent,
        .get_HorizontalScrollPercent = scrollGetter(Prop.horizontal_percent),
        .get_VerticalScrollPercent = scrollGetter(Prop.vertical_percent),
        .get_HorizontalViewSize = scrollGetter(Prop.horizontal_view),
        .get_VerticalViewSize = scrollGetter(Prop.vertical_view),
        .get_HorizontallyScrollable = scrollGetter(Prop.horizontally_scrollable),
        .get_VerticallyScrollable = scrollGetter(Prop.vertically_scrollable),
    };
    const scroll_item_vtbl: ScrollItemVtbl = .{ .QueryInterface = Unknown("scroll_item").qi, .AddRef = Unknown("scroll_item").addRef, .Release = Unknown("scroll_item").release, .ScrollIntoView = scrollIntoView };
    const toggle_vtbl: ToggleVtbl = .{ .QueryInterface = Unknown("toggle").qi, .AddRef = Unknown("toggle").addRef, .Release = Unknown("toggle").release, .Toggle = toggleFn, .get_ToggleState = toggleStateFn };
    const selection_vtbl: SelectionVtbl = .{ .QueryInterface = Unknown("selection").qi, .AddRef = Unknown("selection").addRef, .Release = Unknown("selection").release, .GetSelection = getSelection, .get_CanSelectMultiple = canSelectMultiple, .get_IsSelectionRequired = isSelectionRequired };
    const selection_item_vtbl: SelectionItemVtbl = .{ .QueryInterface = Unknown("selection_item").qi, .AddRef = Unknown("selection_item").addRef, .Release = Unknown("selection_item").release, .Select = selectItem, .AddToSelection = addToSelection, .RemoveFromSelection = removeFromSelection, .get_IsSelected = isSelected, .get_SelectionContainer = selectionContainerOf };
    const expand_vtbl: ExpandVtbl = .{ .QueryInterface = Unknown("expand").qi, .AddRef = Unknown("expand").addRef, .Release = Unknown("expand").release, .Expand = expandFn, .Collapse = collapseFn, .get_ExpandCollapseState = expandStateFn };
};

// ─── 测试：不经 UIA，直接调提供者的接口 ───

const testing = std.testing;

const Recorder = struct {
    events: std.ArrayList(root.Event) = .empty,
    texts: std.ArrayList([]u8) = .empty,

    fn sink(r: *Recorder) Sink {
        return .{ .ctx = r, .emit = emit, .emitText = emitText, .hwnd = noHwnd };
    }
    fn emit(ctx: *anyopaque, e: root.Event) void {
        const r: *Recorder = @ptrCast(@alignCast(ctx));
        r.events.append(testing.allocator, e) catch {};
    }
    fn emitText(ctx: *anyopaque, e: root.Event, text: []const u8) void {
        const r: *Recorder = @ptrCast(@alignCast(ctx));
        const copy = testing.allocator.dupe(u8, text) catch return;
        r.texts.append(testing.allocator, copy) catch {};
        var ev = e;
        ev.accessibility_action.action = .{ .set_value = copy };
        r.events.append(testing.allocator, ev) catch {};
    }
    fn noHwnd(_: *anyopaque) ?win.HWND {
        return null;
    }
    fn deinit(r: *Recorder) void {
        for (r.texts.items) |t| testing.allocator.free(t);
        r.texts.deinit(testing.allocator);
        r.events.deinit(testing.allocator);
    }
};

fn testTree() !*model.Tree {
    const t = try model.Tree.create(testing.allocator);
    errdefer t.release();
    try t.addRoot(.{ .w = 400, .h = 300 });
    _ = try t.add(0, .{ .id = 10, .role = .button, .name = "保存", .focusable = true, .actions = .{ .click = true, .focus = true }, .bounds = .{ .x = 10, .y = 10, .w = 80, .h = 30 }, .visible = .{ .x = 10, .y = 10, .w = 80, .h = 30 } });
    _ = try t.add(0, .{ .id = 11, .role = .textbox, .name = "名称", .value = "玄武岩", .focusable = true, .actions = .{ .focus = true, .set_value = true }, .bounds = .{ .y = 50, .w = 200, .h = 30 }, .visible = .{ .y = 50, .w = 200, .h = 30 } });
    _ = try t.add(0, .{ .id = 12, .role = .checkbox, .name = "金属", .checked = .yes, .disabled = true, .bounds = .{}, .visible = .{} });
    try t.finish(11);
    return t;
}

fn bstrToUtf8(b: ?[*]u16, buf: []u8) []const u8 {
    const p = b orelse return "";
    var n: usize = 0;
    while (p[n] != 0) n += 1;
    const len = std.unicode.utf16LeToUtf8(buf, p[0..n]) catch return "";
    return buf[0..len];
}

test "选择：列表是选择容器（可多选、列出选中的项），选项报是否选中和所在的容器；选中没选中的项交给引擎点一下" {
    const t = try model.Tree.create(testing.allocator);
    try t.addRoot(.{ .w = 400, .h = 300 });
    const list = try t.add(0, .{ .id = 20, .role = .listbox, .name = "资源", .multiselectable = true, .bounds = .{}, .visible = .{} });
    _ = try t.add(list, .{ .id = 21, .role = .option, .name = "石头", .selected = .yes, .actions = .{ .click = true }, .bounds = .{}, .visible = .{} });
    _ = try t.add(list, .{ .id = 22, .role = .option, .name = "木头", .selected = .no, .actions = .{ .click = true }, .bounds = .{}, .visible = .{} });
    try t.finish(null);
    var rec: Recorder = .{};
    defer rec.deinit();
    const hub = try Hub.create(testing.allocator, rec.sink());
    defer hub.detach();
    hub.update(t);
    var iface: ?*anyopaque = null;
    // 列表：可多选，选中的只有一项
    const lp = Provider.create(hub, 20).?;
    defer _ = lp.release();
    _ = lp.simple.GetPatternProvider(lp.iface("simple"), Pattern.selection, &iface);
    const sel: *const *const SelectionVtbl = @ptrCast(@alignCast(iface.?));
    var multi: i32 = 0;
    _ = sel.*.get_CanSelectMultiple(iface.?, &multi);
    try testing.expectEqual(@as(i32, 1), multi);
    var array: ?*anyopaque = null;
    try testing.expectEqual(win.S_OK, sel.*.GetSelection(iface.?, &array));
    var upper: i32 = -1;
    _ = SafeArrayGetUBound(array.?, 1, &upper);
    try testing.expectEqual(@as(i32, 0), upper);
    _ = SafeArrayDestroy(array.?);
    _ = sel.*.Release(iface.?);
    // 选项：没选中的报 0，容器是列表；Select 交给引擎点一下
    const op = Provider.create(hub, 22).?;
    defer _ = op.release();
    _ = op.simple.GetPatternProvider(op.iface("simple"), Pattern.selection_item, &iface);
    const item: *const *const SelectionItemVtbl = @ptrCast(@alignCast(iface.?));
    var on: i32 = -1;
    _ = item.*.get_IsSelected(iface.?, &on);
    try testing.expectEqual(@as(i32, 0), on);
    var container: ?*anyopaque = null;
    try testing.expectEqual(win.S_OK, item.*.get_SelectionContainer(iface.?, &container));
    try testing.expect(container != null);
    const cp = Provider.of("simple", container.?);
    try testing.expectEqual(@as(u64, 20), cp.id);
    _ = cp.release();
    try testing.expectEqual(win.S_OK, item.*.Select(iface.?));
    try testing.expectEqual(@as(u64, 22), rec.events.items[rec.events.items.len - 1].accessibility_action.target);
    _ = item.*.Release(iface.?);
}

test "离屏取格：排队请求按快照依次完成，筛掉的坐标和关闭的窗口唤醒等待者" {
    const Demo = struct {
        fn tree(visible_row: u32, rows: u32) !*model.Tree {
            const t = try model.Tree.create(testing.allocator);
            errdefer t.release();
            try t.addRoot(.{});
            const id: u64 = 1000 + visible_row;
            const cells = try t.allocator().dupe(model.GridCell, &.{.{ .id = id, .owner = 10, .role = .cell, .range = .{ .row = visible_row, .column = 0 } }});
            const grid = try t.allocator().create(model.Grid);
            grid.* = .{ .rows = rows, .columns = 1, .cells = cells, .virtual_body = .{ .id = 15, .row_height = 20 } };
            const table = try t.add(0, .{ .id = 10, .role = .table, .grid = grid, .bounds = .{}, .visible = .{} });
            _ = try t.add(table, .{ .id = id, .role = .cell, .bounds = .{}, .visible = .{} });
            try t.finish(null);
            return t;
        }
    };
    var rec: Recorder = .{};
    defer rec.deinit();
    const hub = try Hub.create(testing.allocator, rec.sink());
    defer hub.detach();
    hub.update(try Demo.tree(1, 10001));
    const first_event = win.CreateEventW(null, 0, 0, null) orelse return error.NoEvent;
    defer _ = win.CloseHandle(first_event);
    const second_event = win.CreateEventW(null, 0, 0, null) orelse return error.NoEvent;
    defer _ = win.CloseHandle(second_event);
    var first: CellWait = .{ .table = 10, .row = 500, .column = 0, .event = first_event };
    var second: CellWait = .{ .table = 10, .row = 9000, .column = 0, .event = second_event };
    defer hub.disconnectClients();
    hub.pending_cells.append(&first.link);
    hub.pending_cells.append(&second.link);
    hub.dispatchCellsLocked();
    try testing.expectEqual(@as(usize, 1), rec.events.items.len);
    try testing.expectEqual(@as(f32, 9980), rec.events.items[0].accessibility_action.action.scroll_to_y);
    hub.update(try Demo.tree(500, 10001));
    try testing.expectEqual(win.WAIT_OBJECT_0, win.WaitForSingleObject(first_event, 0));
    try testing.expectEqual(@as(?u64, 1500), first.cell);
    try testing.expectEqual(win.S_OK, first.result);
    try testing.expectEqual(@as(usize, 2), rec.events.items.len);
    try testing.expectEqual(win.WAIT_TIMEOUT, win.WaitForSingleObject(second_event, 0));
    hub.update(try Demo.tree(1, 10));
    try testing.expectEqual(win.WAIT_OBJECT_0, win.WaitForSingleObject(second_event, 0));
    try testing.expectEqual(E_INVALIDARG, second.result);
    second = .{ .table = 10, .row = 4, .column = 0, .event = second_event };
    hub.pending_cells.append(&second.link);
    hub.dispatchCellsLocked();
    hub.disconnectClients();
    try testing.expectEqual(win.WAIT_OBJECT_0, win.WaitForSingleObject(second_event, 0));
    try testing.expectEqual(UIA_E_ELEMENTNOTAVAILABLE, second.result);
    try testing.expect(hub.pending_cells.first == null);
}

test "断开一个窗口的读屏提供者后旧引用仍可释放，其他窗口继续提供节点" {
    var rec: Recorder = .{};
    defer rec.deinit();
    const closed = try Hub.create(testing.allocator, rec.sink());
    defer closed.detach();
    const other = try Hub.create(testing.allocator, rec.sink());
    defer other.detach();
    closed.update(try testTree());
    other.update(try testTree());
    const child = Provider.create(closed, 10).?;
    defer _ = child.release();
    const sibling = Provider.create(other, 10).?;
    defer _ = sibling.release();

    closed.disconnectClients();
    try testing.expect(closed.providers.first == null);
    try testing.expect(Provider.create(closed, model.root_id) == null);
    try testing.expect(child.node() == null);
    const live = sibling.node() orelse return error.TestExpectedEqual;
    defer live.tree.release();
    try testing.expectEqual(10, live.node.id);
}

test "UIA 提供者：属性、导航、模式、读屏的操作变成事件；节点没了返回不可用" {
    var rec: Recorder = .{};
    defer rec.deinit();
    const hub = try Hub.create(testing.allocator, rec.sink());
    defer hub.detach();
    hub.update(try testTree());

    // 根 → 第一个孩子是按钮，名字、控件类型、运行时 id
    const rootp = Provider.create(hub, model.root_id).?;
    defer _ = rootp.release();
    var child: ?*anyopaque = null;
    try testing.expectEqual(win.S_OK, rootp.fragment.Navigate(rootp.iface("fragment"), Navigate.first_child, &child));
    const save = Provider.of("fragment", child.?);
    defer _ = save.release();
    try testing.expectEqual(@as(u64, 10), save.id);
    var v: VARIANT = .{};
    _ = save.simple.GetPropertyValue(save.iface("simple"), Prop.name, &v);
    var buf: [64]u8 = undefined;
    try testing.expectEqual(VT_BSTR, v.vt);
    try testing.expectEqualStrings("保存", bstrToUtf8(@ptrFromInt(v.val[0]), &buf));
    _ = VariantClear(&v);
    _ = save.simple.GetPropertyValue(save.iface("simple"), Prop.control_type, &v);
    try testing.expectEqual(ControlType.button, @as(i32, @bitCast(@as(u32, @truncate(v.val[0])))));
    // 下一个兄弟是输入框，再往前回到按钮
    var next: ?*anyopaque = null;
    _ = save.fragment.Navigate(save.iface("fragment"), Navigate.next_sibling, &next);
    const input = Provider.of("fragment", next.?);
    defer _ = input.release();
    try testing.expectEqual(@as(u64, 11), input.id);
    var prev: ?*anyopaque = null;
    _ = input.fragment.Navigate(input.iface("fragment"), Navigate.previous_sibling, &prev);
    try testing.expectEqual(@as(u64, 10), Provider.of("fragment", prev.?).id);
    _ = Provider.of("fragment", prev.?).release();

    // 模式：按钮能 Invoke、不能 Value；输入框有 Value
    var iface: ?*anyopaque = null;
    _ = save.simple.GetPatternProvider(save.iface("simple"), Pattern.invoke, &iface);
    try testing.expect(iface != null);
    const inv: *const *const InvokeVtbl = @ptrCast(@alignCast(iface.?));
    try testing.expectEqual(win.S_OK, inv.*.Invoke(iface.?));
    _ = inv.*.Release(iface.?);
    _ = save.simple.GetPatternProvider(save.iface("simple"), Pattern.value, &iface);
    try testing.expect(iface == null);
    _ = input.simple.GetPatternProvider(input.iface("simple"), Pattern.value, &iface);
    const val: *const *const ValueVtbl = @ptrCast(@alignCast(iface.?));
    var got: ?[*]u16 = null;
    _ = val.*.get_Value(iface.?, &got);
    try testing.expectEqualStrings("玄武岩", bstrToUtf8(got, &buf));
    SysFreeString(got);
    const w = std.unicode.utf8ToUtf16LeStringLiteral("花岗岩");
    try testing.expectEqual(win.S_OK, val.*.SetValue(iface.?, w));
    _ = val.*.Release(iface.?);
    // 焦点
    var focus: ?*anyopaque = null;
    _ = rootp.root.GetFocus(rootp.iface("root"), &focus);
    try testing.expectEqual(@as(u64, 11), Provider.of("fragment", focus.?).id);
    _ = Provider.of("fragment", focus.?).release();

    // 读屏的操作变成事件：点击按钮、给输入框设值
    try testing.expectEqual(@as(usize, 2), rec.events.items.len);
    try testing.expectEqual(@as(u64, 10), rec.events.items[0].accessibility_action.target);
    try testing.expect(rec.events.items[0].accessibility_action.action == .click);
    try testing.expectEqualStrings("花岗岩", rec.events.items[1].accessibility_action.action.set_value);

    // 禁用的勾选框：切换被拒
    const cb = Provider.create(hub, 12).?;
    defer _ = cb.release();
    _ = cb.simple.GetPatternProvider(cb.iface("simple"), Pattern.toggle, &iface);
    const tg: *const *const ToggleVtbl = @ptrCast(@alignCast(iface.?));
    var state: i32 = -1;
    _ = tg.*.get_ToggleState(iface.?, &state);
    try testing.expectEqual(@as(i32, 1), state);
    try testing.expectEqual(UIA_E_ELEMENTNOTENABLED, tg.*.Toggle(iface.?));
    _ = tg.*.Release(iface.?);

    // 新树里按钮没了：旧的提供者返回"不可用"
    const t2 = try model.Tree.create(testing.allocator);
    try t2.addRoot(.{ .w = 400, .h = 300 });
    try t2.finish(null);
    hub.update(t2);
    var r: UiaRect = .{};
    try testing.expectEqual(UIA_E_ELEMENTNOTAVAILABLE, save.fragment.get_BoundingRectangle(save.iface("fragment"), &r));
}

test "RangeValue：数值独立于显示文字，越界、禁用和只读不派发修改" {
    var rec: Recorder = .{};
    defer rec.deinit();
    const hub = try Hub.create(testing.allocator, rec.sink());
    defer hub.detach();
    const t = try model.Tree.create(testing.allocator);
    {
        errdefer t.release();
        try t.addRoot(.{});
        for ([_]u64{ 10, 11, 12 }) |id| {
            const range = try t.allocator().create(model.RangeValue);
            range.* = .{ .value = if (id == 11) null else 0.85, .min = 0, .max = 1, .small = 0.05, .large = 0.5, .readonly = id != 10 };
            _ = try t.add(0, .{ .id = id, .role = .spinbutton, .value = "85%", .range = range, .disabled = id == 12, .bounds = .{}, .visible = .{} });
        }
        try t.finish(null);
    }
    hub.update(t);
    const p = Provider.create(hub, 10).?;
    defer _ = p.release();
    var iface: ?*anyopaque = null;
    try testing.expectEqual(win.S_OK, p.queryInterface(&IID_IRangeValueProvider, &iface));
    const table: *const *const RangeVtbl = @ptrCast(@alignCast(iface.?));
    defer _ = table.*.Release(iface.?);
    var v: f64 = 0;
    try testing.expectEqual(win.S_OK, table.*.get_Value(iface.?, &v));
    try testing.expectEqual(@as(f64, 0.85), v);
    try testing.expectEqual(VT_R8, p.property(Prop.range_value).vt);
    try testing.expectEqual(win.S_OK, table.*.SetValue(iface.?, 0.4));
    try testing.expectEqual(E_INVALIDARG, table.*.SetValue(iface.?, 2));
    try testing.expectEqual(E_INVALIDARG, table.*.SetValue(iface.?, std.math.nan(f64)));
    try testing.expectEqual(E_INVALIDARG, table.*.SetValue(iface.?, std.math.inf(f64)));
    const ro = Provider.create(hub, 11).?;
    defer _ = ro.release();
    try testing.expectEqual(win.S_OK, ro.range.get_Value(ro.iface("range"), &v));
    try testing.expect(std.math.isNan(v));
    try testing.expectEqual(UIA_E_INVALIDOPERATION, ro.range.SetValue(ro.iface("range"), 0.5));
    const off = Provider.create(hub, 12).?;
    defer _ = off.release();
    try testing.expectEqual(UIA_E_ELEMENTNOTENABLED, off.range.SetValue(off.iface("range"), 0.5));
    try testing.expectEqual(@as(usize, 1), rec.events.items.len);
    try testing.expectEqual(@as(f64, 0.4), rec.events.items[0].accessibility_action.action.set_range);
    hub.update(try testTree());
    try testing.expectEqual(UIA_E_NOTSUPPORTED, table.*.get_Value(iface.?, &v));
}

test "Scroll：百分比、视口比例、双轴校验、禁用轴和过期提供者" {
    var rec: Recorder = .{};
    defer rec.deinit();
    const hub = try Hub.create(testing.allocator, rec.sink());
    defer hub.detach();
    const tree = try model.Tree.create(testing.allocator);
    {
        errdefer tree.release();
        try tree.addRoot(.{});
        const axes = try tree.allocator().create(model.Scroll);
        axes.* = .{ .{}, .{ .offset = 100, .max = 400, .view = 100 } };
        for ([_]u64{ 10, 11 }) |id| _ = try tree.add(0, .{ .id = id, .role = .group, .scroll = axes, .disabled = id == 11, .bounds = .{}, .visible = .{} });
        try tree.finish(null);
    }
    hub.update(tree);
    const p = Provider.create(hub, 10).?;
    defer _ = p.release();
    var iface: ?*anyopaque = null;
    try testing.expectEqual(win.S_OK, p.queryInterface(&IID_IScrollProvider, &iface));
    const vt: *const *const ScrollVtbl = @ptrCast(@alignCast(iface.?));
    defer _ = vt.*.Release(iface.?);
    var value: f64 = 0;
    try testing.expectEqual(win.S_OK, vt.*.get_HorizontalScrollPercent(iface.?, &value));
    try testing.expectEqual(@as(f64, -1), value);
    try testing.expectEqual(win.S_OK, vt.*.get_VerticalScrollPercent(iface.?, &value));
    try testing.expectEqual(@as(f64, 25), value);
    try testing.expectEqual(win.S_OK, vt.*.get_VerticalViewSize(iface.?, &value));
    try testing.expectEqual(@as(f64, 20), value);
    try testing.expectEqual(E_POINTER, vt.*.get_VerticalViewSize(iface.?, null));
    try testing.expectEqual(win.S_OK, vt.*.SetScrollPercent(iface.?, -1, 65));
    try testing.expectEqual(win.S_OK, vt.*.Scroll(iface.?, 2, 4));
    try testing.expectEqual(UIA_E_INVALIDOPERATION, vt.*.SetScrollPercent(iface.?, 0, 90));
    try testing.expectEqual(E_INVALIDARG, vt.*.SetScrollPercent(iface.?, -1, std.math.nan(f64)));
    try testing.expectEqual(E_INVALIDARG, vt.*.Scroll(iface.?, 2, 99));
    const off = Provider.create(hub, 11).?;
    defer _ = off.release();
    var allowed: i32 = 0;
    try testing.expectEqual(win.S_OK, off.scroll.get_VerticallyScrollable(off.iface("scroll"), &allowed));
    try testing.expectEqual(@as(i32, 1), allowed);
    try testing.expectEqual(UIA_E_ELEMENTNOTENABLED, off.scroll.Scroll(off.iface("scroll"), 2, 3));
    try testing.expectEqual(2, rec.events.items.len);
    try testing.expectEqual([2]f64{ -1, 65 }, rec.events.items[0].accessibility_action.action.scroll.percent);
    try testing.expectEqual(model.ScrollAmount.line_forward, rec.events.items[1].accessibility_action.action.scroll.by[1]);
    hub.update(try testTree());
    try testing.expectEqual(UIA_E_NOTSUPPORTED, vt.*.get_VerticalViewSize(iface.?, &value));
}

test "UIA：GUID 按头文件的写法解析，VARIANT 是 24 字节" {
    try testing.expectEqual(win.GUID{ .Data1 = 0xd6dd68d1, .Data2 = 0x86fd, .Data3 = 0x4332, .Data4 = .{ 0x86, 0x66, 0x9a, 0xbe, 0xde, 0xa2, 0xd2, 0x4c } }, IID_IRawElementProviderSimple);
    try testing.expectEqual(24, @sizeOf(VARIANT));
}
