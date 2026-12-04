//! 手写的 Win32 绑定：只有平台层用到的部分（自己定的，见 plan.md Z2：比整套生成的绑定编得快、好读）。
//! 结构体布局在文件末尾的测试里对照 Windows SDK 头文件的 sizeof（x64）。
const std = @import("std");

pub const BOOL = i32;
pub const UINT = u32;
pub const DWORD = u32;
pub const WORD = u16;
pub const LONG = i32;
pub const WPARAM = usize;
pub const LPARAM = isize;
pub const LRESULT = isize;
pub const ATOM = u16;
pub const HANDLE = *anyopaque;
pub const HWND = *opaque {};
pub const HINSTANCE = *opaque {};
pub const HICON = *opaque {};
pub const HCURSOR = *opaque {};
pub const HBRUSH = *opaque {};
pub const HMENU = *opaque {};
pub const HDC = *opaque {};
pub const HMONITOR = *opaque {};
pub const HIMC = *opaque {};
pub const HGDIOBJ = *anyopaque;
pub const HGLOBAL = *anyopaque;

pub const WNDPROC = *const fn (HWND, UINT, WPARAM, LPARAM) callconv(.winapi) LRESULT;

pub const POINT = extern struct { x: LONG = 0, y: LONG = 0 };
pub const RECT = extern struct { left: LONG = 0, top: LONG = 0, right: LONG = 0, bottom: LONG = 0 };

pub const MSG = extern struct {
    hwnd: ?HWND,
    message: UINT,
    wParam: WPARAM,
    lParam: LPARAM,
    time: DWORD,
    pt: POINT,
    lPrivate: DWORD,
};

pub const WNDCLASSEXW = extern struct {
    cbSize: UINT = @sizeOf(WNDCLASSEXW),
    style: UINT = 0,
    lpfnWndProc: WNDPROC,
    cbClsExtra: i32 = 0,
    cbWndExtra: i32 = 0,
    hInstance: ?HINSTANCE = null,
    hIcon: ?HICON = null,
    hCursor: ?HCURSOR = null,
    hbrBackground: ?HBRUSH = null,
    lpszMenuName: ?[*:0]const u16 = null,
    lpszClassName: [*:0]const u16,
    hIconSm: ?HICON = null,
};

pub const CREATESTRUCTW = extern struct {
    lpCreateParams: ?*anyopaque,
    hInstance: ?HINSTANCE,
    hMenu: ?*anyopaque,
    hwndParent: ?HWND,
    cy: i32,
    cx: i32,
    y: i32,
    x: i32,
    style: LONG,
    lpszName: ?[*:0]const u16,
    lpszClass: ?[*:0]const u16,
    dwExStyle: DWORD,
};

pub const TRACKMOUSEEVENT = extern struct {
    cbSize: DWORD = @sizeOf(TRACKMOUSEEVENT),
    dwFlags: DWORD,
    hwndTrack: HWND,
    dwHoverTime: DWORD = 0,
};

pub const MINMAXINFO = extern struct {
    ptReserved: POINT,
    ptMaxSize: POINT,
    ptMaxPosition: POINT,
    ptMinTrackSize: POINT,
    ptMaxTrackSize: POINT,
};

pub const MONITORINFO = extern struct {
    cbSize: DWORD = @sizeOf(MONITORINFO),
    rcMonitor: RECT = .{},
    rcWork: RECT = .{},
    dwFlags: DWORD = 0,
};

pub const WINDOWPLACEMENT = extern struct {
    length: UINT = @sizeOf(WINDOWPLACEMENT),
    flags: UINT = 0,
    showCmd: UINT = 0,
    ptMinPosition: POINT = .{},
    ptMaxPosition: POINT = .{},
    rcNormalPosition: RECT = .{},
};

pub const NCCALCSIZE_PARAMS = extern struct {
    rgrc: [3]RECT,
    lppos: ?*anyopaque,
};

pub const MARGINS = extern struct { cxLeftWidth: i32, cxRightWidth: i32, cyTopHeight: i32, cyBottomHeight: i32 };

pub const FLASHWINFO = extern struct {
    cbSize: UINT = @sizeOf(FLASHWINFO),
    hwnd: HWND,
    dwFlags: DWORD,
    uCount: UINT,
    dwTimeout: DWORD,
};

pub const COMPOSITIONFORM = extern struct { dwStyle: DWORD, ptCurrentPos: POINT, rcArea: RECT };
pub const CANDIDATEFORM = extern struct { dwIndex: DWORD, dwStyle: DWORD, ptCurrentPos: POINT, rcArea: RECT };

pub const SRWLOCK = extern struct { ptr: ?*anyopaque = null };

// ─── COM ───

pub const HRESULT = i32;
pub const S_OK: HRESULT = 0;
pub const E_NOTIMPL: HRESULT = @bitCast(@as(u32, 0x80004001));
pub const E_NOINTERFACE: HRESULT = @bitCast(@as(u32, 0x80004002));
pub const DV_E_FORMATETC: HRESULT = @bitCast(@as(u32, 0x80040064));
pub const GUID = extern struct { Data1: u32, Data2: u16, Data3: u16, Data4: [8]u8 };

/// COM 对象的开头：第一个字段是虚表指针
pub fn IUnknownHeader(comptime Vtbl: type) type {
    return extern struct { vtbl: *const Vtbl };
}

pub const POINTL = extern struct { x: i32, y: i32 };
pub const FORMATETC = extern struct {
    cfFormat: u16,
    ptd: ?*anyopaque = null,
    dwAspect: DWORD = DVASPECT_CONTENT,
    lindex: i32 = -1,
    tymed: DWORD = TYMED_HGLOBAL,
};
pub const STGMEDIUM = extern struct {
    tymed: DWORD = 0,
    hGlobal: ?HGLOBAL = null,
    pUnkForRelease: ?*anyopaque = null,
};
pub const DVASPECT_CONTENT: DWORD = 1;
pub const TYMED_HGLOBAL: DWORD = 1;
pub const CF_HDROP: u16 = 15;
pub const DROPEFFECT_NONE: DWORD = 0;
pub const DROPEFFECT_COPY: DWORD = 1;
pub const DROPEFFECT_MOVE: DWORD = 2;
pub const DROPEFFECT_LINK: DWORD = 4;

pub const IDropTargetVtbl = extern struct {
    QueryInterface: *const fn (*anyopaque, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
    AddRef: *const fn (*anyopaque) callconv(.winapi) u32,
    Release: *const fn (*anyopaque) callconv(.winapi) u32,
    DragEnter: *const fn (*anyopaque, *IDataObject, DWORD, POINTL, *DWORD) callconv(.winapi) HRESULT,
    DragOver: *const fn (*anyopaque, DWORD, POINTL, *DWORD) callconv(.winapi) HRESULT,
    DragLeave: *const fn (*anyopaque) callconv(.winapi) HRESULT,
    Drop: *const fn (*anyopaque, *IDataObject, DWORD, POINTL, *DWORD) callconv(.winapi) HRESULT,
};

pub const IDataObject = extern struct { vtbl: *const IDataObjectVtbl };
/// 只声明用到的方法的签名，其余的槽位占位
const unused_slot: ?*const anyopaque = null;
pub const IDataObjectVtbl = extern struct {
    QueryInterface: *const fn (*IDataObject, *const GUID, *?*anyopaque) callconv(.winapi) HRESULT,
    AddRef: *const fn (*IDataObject) callconv(.winapi) u32,
    Release: *const fn (*IDataObject) callconv(.winapi) u32,
    GetData: *const fn (*IDataObject, *const FORMATETC, *STGMEDIUM) callconv(.winapi) HRESULT,
    GetDataHere: ?*const anyopaque = unused_slot,
    QueryGetData: *const fn (*IDataObject, *const FORMATETC) callconv(.winapi) HRESULT,
    GetCanonicalFormatEtc: ?*const anyopaque = unused_slot,
    SetData: ?*const anyopaque = unused_slot,
    EnumFormatEtc: ?*const anyopaque = unused_slot,
    DAdvise: ?*const anyopaque = unused_slot,
    DUnadvise: ?*const anyopaque = unused_slot,
    EnumDAdvise: ?*const anyopaque = unused_slot,
};

pub const HGESTUREINFO = *opaque {};
pub const POINTS = extern struct { x: i16 = 0, y: i16 = 0 };
pub const GESTUREINFO = extern struct {
    cbSize: UINT = @sizeOf(GESTUREINFO),
    dwFlags: DWORD = 0,
    dwID: DWORD = 0,
    hwndTarget: ?HWND = null,
    ptsLocation: POINTS = .{},
    dwInstanceID: DWORD = 0,
    dwSequenceID: DWORD = 0,
    ullArguments: u64 = 0,
    cbExtraArgs: UINT = 0,
};

pub const SHELLEXECUTEINFOW = extern struct {
    cbSize: DWORD = @sizeOf(SHELLEXECUTEINFOW),
    fMask: u32 = 0,
    hwnd: ?HWND = null,
    lpVerb: ?[*:0]const u16 = null,
    lpFile: ?[*:0]const u16 = null,
    lpParameters: ?[*:0]const u16 = null,
    lpDirectory: ?[*:0]const u16 = null,
    nShow: i32 = 0,
    hInstApp: ?*anyopaque = null,
    lpIDList: ?*anyopaque = null,
    lpClass: ?[*:0]const u16 = null,
    hkeyClass: ?*anyopaque = null,
    dwHotKey: DWORD = 0,
    hIconOrMonitor: ?*anyopaque = null,
    hProcess: ?HANDLE = null,
};

pub const OPENFILENAMEW = extern struct {
    lStructSize: DWORD = @sizeOf(OPENFILENAMEW),
    hwndOwner: ?HWND = null,
    hInstance: ?*anyopaque = null,
    lpstrFilter: ?[*]const u16 = null,
    lpstrCustomFilter: ?[*]u16 = null,
    nMaxCustFilter: DWORD = 0,
    nFilterIndex: DWORD = 0,
    lpstrFile: ?[*]u16 = null,
    nMaxFile: DWORD = 0,
    lpstrFileTitle: ?[*]u16 = null,
    nMaxFileTitle: DWORD = 0,
    lpstrInitialDir: ?[*:0]const u16 = null,
    lpstrTitle: ?[*:0]const u16 = null,
    Flags: DWORD = 0,
    nFileOffset: WORD = 0,
    nFileExtension: WORD = 0,
    lpstrDefExt: ?[*:0]const u16 = null,
    lCustData: LPARAM = 0,
    lpfnHook: ?*anyopaque = null,
    lpTemplateName: ?[*:0]const u16 = null,
    pvReserved: ?*anyopaque = null,
    dwReserved: DWORD = 0,
    FlagsEx: DWORD = 0,
};

pub const OVERLAPPED = extern struct {
    Internal: usize = 0,
    InternalHigh: usize = 0,
    Offset: DWORD = 0,
    OffsetHigh: DWORD = 0,
    hEvent: ?HANDLE = null,
};

/// 变长：文件名从 FileName 开始，长 FileNameLength 字节，不以 0 结尾
pub const FILE_NOTIFY_INFORMATION = extern struct {
    NextEntryOffset: DWORD,
    Action: DWORD,
    FileNameLength: DWORD,
    FileName: [1]u16,
};

pub const HIGHCONTRASTW = extern struct {
    cbSize: UINT = @sizeOf(HIGHCONTRASTW),
    dwFlags: DWORD = 0,
    lpszDefaultScheme: ?[*:0]u16 = null,
};

// ─── 常量 ───

pub const CS_OWNDC: UINT = 0x0020;
pub const CW_USEDEFAULT: i32 = @bitCast(@as(u32, 0x80000000));

pub const WS_OVERLAPPED: DWORD = 0x00000000;
pub const WS_CAPTION: DWORD = 0x00C00000;
pub const WS_SYSMENU: DWORD = 0x00080000;
pub const WS_THICKFRAME: DWORD = 0x00040000;
pub const WS_MINIMIZEBOX: DWORD = 0x00020000;
pub const WS_MAXIMIZEBOX: DWORD = 0x00010000;
pub const WS_POPUP: DWORD = 0x80000000;
pub const WS_VISIBLE: DWORD = 0x10000000;
pub const WS_OVERLAPPEDWINDOW: DWORD = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_THICKFRAME | WS_MINIMIZEBOX | WS_MAXIMIZEBOX;
pub const WS_EX_APPWINDOW: DWORD = 0x00040000;
pub const WS_EX_TOPMOST: DWORD = 0x00000008;

pub const GWL_STYLE: i32 = -16;
pub const GWL_EXSTYLE: i32 = -20;
pub const GWLP_USERDATA: i32 = -21;

pub const SW_HIDE: i32 = 0;
pub const SW_SHOWNORMAL: i32 = 1;
pub const SW_MAXIMIZE: i32 = 3;
pub const SW_SHOW: i32 = 5;
pub const SW_MINIMIZE: i32 = 6;
pub const SW_RESTORE: i32 = 9;

pub const SWP_NOSIZE: UINT = 0x0001;
pub const SWP_NOMOVE: UINT = 0x0002;
pub const SWP_NOZORDER: UINT = 0x0004;
pub const SWP_NOACTIVATE: UINT = 0x0010;
pub const SWP_FRAMECHANGED: UINT = 0x0020;
pub const SWP_NOOWNERZORDER: UINT = 0x0200;
pub const HWND_TOP: ?HWND = null;
pub fn hwndTopmost() HWND {
    return @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));
}
pub fn hwndNoTopmost() HWND {
    return @ptrFromInt(@as(usize, @bitCast(@as(isize, -2))));
}

// ─── 指针锁定：原始输入（相对移动）和把光标关在一点 ───
pub const WM_INPUT: UINT = 0x00FF;
pub const RID_INPUT: UINT = 0x10000003;
pub const RIM_TYPEMOUSE: u32 = 0;
pub const RIDEV_REMOVE: u32 = 0x00000001;
pub const MOUSE_MOVE_ABSOLUTE: u16 = 0x01;
pub const RAWINPUTDEVICE = extern struct { usUsagePage: u16, usUsage: u16, dwFlags: u32, hwndTarget: ?HWND };
pub const RAWINPUTHEADER = extern struct { dwType: u32, dwSize: u32, hDevice: ?HANDLE, wParam: WPARAM };
/// usFlags 后面的联合有 ULONG，按 4 字节对齐（先补 2 字节）；共 24 字节
pub const RAWMOUSE = extern struct { usFlags: u16, _pad: u16 = 0, usButtonFlags: u16, usButtonData: u16, ulRawButtons: u32, lLastX: i32, lLastY: i32, ulExtraInformation: u32 };
pub const RAWINPUT = extern struct { header: RAWINPUTHEADER, mouse: RAWMOUSE };
pub extern "user32" fn RegisterRawInputDevices(devices: [*]const RAWINPUTDEVICE, count: UINT, size: UINT) callconv(.winapi) BOOL;
pub extern "user32" fn GetRawInputData(input: ?HANDLE, command: UINT, data: ?*anyopaque, size: *UINT, header_size: UINT) callconv(.winapi) UINT;
pub extern "user32" fn ClipCursor(rect: ?*const RECT) callconv(.winapi) BOOL;
pub extern "user32" fn GetCursorPos(point: *POINT) callconv(.winapi) BOOL;

pub const WM_NULL: UINT = 0x0000;
pub const WM_CREATE: UINT = 0x0001;
pub const WM_DESTROY: UINT = 0x0002;
pub const WM_MOVE: UINT = 0x0003;
pub const WM_SIZE: UINT = 0x0005;
pub const WM_SETFOCUS: UINT = 0x0007;
pub const WM_KILLFOCUS: UINT = 0x0008;
pub const WM_CLOSE: UINT = 0x0010;
pub const WM_QUIT: UINT = 0x0012;
pub const WM_ERASEBKGND: UINT = 0x0014;
pub const WM_SYSCOLORCHANGE: UINT = 0x0015;
pub const WM_SETTINGCHANGE: UINT = 0x001A;
pub const WM_SETCURSOR: UINT = 0x0020;
pub const WM_GETMINMAXINFO: UINT = 0x0024;
pub const WM_GETOBJECT: UINT = 0x003D;
pub const WM_NCCREATE: UINT = 0x0081;
pub const WM_NCCALCSIZE: UINT = 0x0083;
pub const WM_NCHITTEST: UINT = 0x0084;
pub const WM_NCMOUSEMOVE: UINT = 0x00A0;
pub const WM_NCLBUTTONDOWN: UINT = 0x00A1;
pub const WM_NCLBUTTONUP: UINT = 0x00A2;
pub const WM_NCLBUTTONDBLCLK: UINT = 0x00A3;
pub const WM_NCRBUTTONDOWN: UINT = 0x00A4;
pub const WM_NCRBUTTONUP: UINT = 0x00A5;
pub const WM_CAPTURECHANGED: UINT = 0x0215;
pub const WM_CANCELMODE: UINT = 0x001F;
pub const WM_KEYDOWN: UINT = 0x0100;
pub const WM_KEYUP: UINT = 0x0101;
pub const WM_CHAR: UINT = 0x0102;
pub const WM_SYSKEYDOWN: UINT = 0x0104;
pub const WM_SYSKEYUP: UINT = 0x0105;
pub const WM_SYSCHAR: UINT = 0x0106;
pub const WM_IME_STARTCOMPOSITION: UINT = 0x010D;
pub const WM_IME_ENDCOMPOSITION: UINT = 0x010E;
pub const WM_IME_COMPOSITION: UINT = 0x010F;
pub const WM_SYSCOMMAND: UINT = 0x0112;
pub const WM_MOUSEMOVE: UINT = 0x0200;
pub const WM_LBUTTONDOWN: UINT = 0x0201;
pub const WM_LBUTTONUP: UINT = 0x0202;
pub const WM_RBUTTONDOWN: UINT = 0x0204;
pub const WM_RBUTTONUP: UINT = 0x0205;
pub const WM_MBUTTONDOWN: UINT = 0x0207;
pub const WM_MBUTTONUP: UINT = 0x0208;
pub const WM_MOUSEWHEEL: UINT = 0x020A;
pub const WM_XBUTTONDOWN: UINT = 0x020B;
pub const WM_XBUTTONUP: UINT = 0x020C;
pub const WM_MOUSEHWHEEL: UINT = 0x020E;
pub const WM_IME_SETCONTEXT: UINT = 0x0281;
pub const WM_NCMOUSELEAVE: UINT = 0x02A2;
pub const WM_MOUSELEAVE: UINT = 0x02A3;
pub const WM_DPICHANGED: UINT = 0x02E0;
pub const WM_THEMECHANGED: UINT = 0x031A;
pub const WM_APP: UINT = 0x8000;

pub const SIZE_MINIMIZED: WPARAM = 1;
pub const SC_KEYMENU: WPARAM = 0xF100;
pub const SC_SIZE: UINT = 0xF000;
pub const SC_MOVE: UINT = 0xF010;
pub const SC_MAXIMIZE: UINT = 0xF030;
pub const SC_RESTORE: UINT = 0xF120;
pub const TPM_RIGHTBUTTON: UINT = 0x0002;
pub const TPM_RETURNCMD: UINT = 0x0100;
pub const MF_GRAYED: UINT = 0x0001;
pub const WHEEL_DELTA: f32 = 120;
pub const XBUTTON1: u16 = 0x0001;

pub const HTCLIENT: LRESULT = 1;
pub const HTCAPTION: LRESULT = 2;
pub const HTMAXBUTTON: LRESULT = 9;
pub const HTLEFT: LRESULT = 10;
pub const HTRIGHT: LRESULT = 11;
pub const HTTOP: LRESULT = 12;
pub const HTTOPLEFT: LRESULT = 13;
pub const HTTOPRIGHT: LRESULT = 14;
pub const HTBOTTOM: LRESULT = 15;
pub const HTBOTTOMLEFT: LRESULT = 16;
pub const HTBOTTOMRIGHT: LRESULT = 17;

pub const TME_LEAVE: DWORD = 0x00000002;
pub const TME_NONCLIENT: DWORD = 0x00000010;

pub const VK_SHIFT: i32 = 0x10;
pub const VK_CONTROL: i32 = 0x11;
pub const VK_MENU: i32 = 0x12;
pub const VK_LWIN: i32 = 0x5B;
pub const VK_RWIN: i32 = 0x5C;
pub const MAPVK_VSC_TO_VK_EX: UINT = 3;

pub const IDC_ARROW: usize = 32512;
pub const IDC_IBEAM: usize = 32513;
pub const IDC_WAIT: usize = 32514;
pub const IDC_CROSS: usize = 32515;
pub const IDC_UPARROW: usize = 32516;
pub const IDC_SIZENWSE: usize = 32642;
pub const IDC_SIZENESW: usize = 32643;
pub const IDC_SIZEWE: usize = 32644;
pub const IDC_SIZENS: usize = 32645;
pub const IDC_SIZEALL: usize = 32646;
pub const IDC_NO: usize = 32648;
pub const IDC_HAND: usize = 32649;
pub const IDC_APPSTARTING: usize = 32650;
pub const IDC_HELP: usize = 32651;

pub const MONITOR_DEFAULTTONEAREST: DWORD = 2;
pub const DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2: isize = -4;

pub const FLASHW_ALL: DWORD = 3;
pub const FLASHW_TIMERNOFG: DWORD = 12;

pub const GCS_COMPSTR: DWORD = 0x0008;
pub const GCS_CURSORPOS: DWORD = 0x0080;
pub const GCS_RESULTSTR: DWORD = 0x0800;
pub const CFS_POINT: DWORD = 0x0002;
pub const CFS_EXCLUDE: DWORD = 0x0080;
pub const IACE_DEFAULT: DWORD = 0x0010;
pub const ISC_SHOWUICOMPOSITIONWINDOW: LPARAM = @bitCast(@as(usize, 0x80000000));

pub const SM_CXCURSOR: i32 = 13;
pub const SM_CXSIZEFRAME: i32 = 32;
pub const SM_CXPADDEDBORDER: i32 = 92;

pub const SPI_GETHIGHCONTRAST: UINT = 0x0042;
pub const SPI_GETMOUSEVANISH: UINT = 0x1020;
pub const SPI_GETCLIENTAREAANIMATION: UINT = 0x1042;
pub const HCF_HIGHCONTRASTON: DWORD = 0x1;
pub const COLOR_WINDOW: i32 = 5;
pub const COLOR_WINDOWTEXT: i32 = 8;
pub const COLOR_HIGHLIGHT: i32 = 13;
pub const COLOR_HIGHLIGHTTEXT: i32 = 14;
pub const COLOR_GRAYTEXT: i32 = 17;
pub const COLOR_HOTLIGHT: i32 = 26;
pub const HKEY = *opaque {};
pub const HKEY_CURRENT_USER: HKEY = @ptrFromInt(0xFFFFFFFF80000001);
pub const HKEY_LOCAL_MACHINE: HKEY = @ptrFromInt(0xFFFFFFFF80000002);
pub const KEY_READ: DWORD = 0x20019;
pub const REG_SZ: DWORD = 1;
pub const REG_EXPAND_SZ: DWORD = 2;
pub const ERROR_NO_MORE_ITEMS: LONG = 259;
pub const RRF_RT_REG_DWORD: DWORD = 0x00000010;

pub const LOCALE_NAME_MAX_LENGTH = 85;
pub const NORM_IGNORECASE: DWORD = 0x00000001;
pub const NORM_IGNORENONSPACE: DWORD = 0x00000002;
pub const SORT_DIGITSASNUMBERS: DWORD = 0x00000008;
pub const LCMAP_SORTKEY: DWORD = 0x00000400;
pub const FIND_STARTSWITH: DWORD = 0x00100000;
pub const FIND_FROMSTART: DWORD = 0x00400000;
pub const CSTR_LESS_THAN: i32 = 1;
pub const CSTR_EQUAL: i32 = 2;
pub const CSTR_GREATER_THAN: i32 = 3;

pub const CF_UNICODETEXT: UINT = 13;
pub const GMEM_MOVEABLE: UINT = 0x0002;

pub const WM_GESTURE: UINT = 0x0119;
pub const GID_ZOOM: DWORD = 3;
pub const GF_BEGIN: DWORD = 1;
pub const GF_END: DWORD = 4;
pub const SEE_MASK_FLAG_NO_UI: u32 = 0x00000400;
pub const OFN_OVERWRITEPROMPT: DWORD = 0x00000002;
pub const OFN_NOCHANGEDIR: DWORD = 0x00000008;
pub const OFN_PATHMUSTEXIST: DWORD = 0x00000800;
pub const OFN_EXPLORER: DWORD = 0x00080000;

pub const INVALID_HANDLE_VALUE: HANDLE = @ptrFromInt(std.math.maxInt(usize));
pub const INVALID_FILE_ATTRIBUTES: DWORD = 0xFFFFFFFF;
pub const FILE_ATTRIBUTE_DIRECTORY: DWORD = 0x10;
pub const FILE_LIST_DIRECTORY: DWORD = 0x0001;
pub const FILE_SHARE_READ: DWORD = 0x1;
pub const FILE_SHARE_WRITE: DWORD = 0x2;
pub const FILE_SHARE_DELETE: DWORD = 0x4;
pub const OPEN_EXISTING: DWORD = 3;
pub const FILE_FLAG_BACKUP_SEMANTICS: DWORD = 0x02000000;
pub const FILE_FLAG_OVERLAPPED: DWORD = 0x40000000;
pub const FILE_NOTIFY_CHANGE_FILE_NAME: DWORD = 0x001;
pub const FILE_NOTIFY_CHANGE_DIR_NAME: DWORD = 0x002;
pub const FILE_NOTIFY_CHANGE_SIZE: DWORD = 0x008;
pub const FILE_NOTIFY_CHANGE_LAST_WRITE: DWORD = 0x010;
pub const FILE_NOTIFY_CHANGE_CREATION: DWORD = 0x040;
pub const FILE_ACTION_ADDED: DWORD = 1;
pub const FILE_ACTION_REMOVED: DWORD = 2;
pub const FILE_ACTION_MODIFIED: DWORD = 3;
pub const FILE_ACTION_RENAMED_OLD_NAME: DWORD = 4;
pub const FILE_ACTION_RENAMED_NEW_NAME: DWORD = 5;
pub const ERROR_ACCESS_DENIED: DWORD = 5;
pub const ERROR_NOTIFY_ENUM_DIR: DWORD = 1022;

pub const CREATE_WAITABLE_TIMER_HIGH_RESOLUTION: DWORD = 0x00000002;
pub const TIMER_ALL_ACCESS: DWORD = 0x001F0003;

pub const INFINITE: DWORD = 0xFFFFFFFF;
pub const WAIT_OBJECT_0: DWORD = 0;
pub const WAIT_TIMEOUT: DWORD = 258;

// ─── 函数 ───

pub extern "user32" fn RegisterClassExW(*const WNDCLASSEXW) callconv(.winapi) ATOM;
pub extern "user32" fn CreateWindowExW(ex_style: DWORD, class: [*:0]const u16, name: [*:0]const u16, style: DWORD, x: i32, y: i32, w: i32, h: i32, parent: ?HWND, menu: ?*anyopaque, instance: ?HINSTANCE, param: ?*anyopaque) callconv(.winapi) ?HWND;
pub extern "user32" fn DestroyWindow(HWND) callconv(.winapi) BOOL;
pub extern "user32" fn DefWindowProcW(HWND, UINT, WPARAM, LPARAM) callconv(.winapi) LRESULT;
pub extern "user32" fn ShowWindow(HWND, i32) callconv(.winapi) BOOL;
pub extern "user32" fn GetMessageW(*MSG, ?HWND, UINT, UINT) callconv(.winapi) BOOL;
pub extern "user32" fn PeekMessageW(*MSG, ?HWND, UINT, UINT, UINT) callconv(.winapi) BOOL;
pub extern "user32" fn TranslateMessage(*const MSG) callconv(.winapi) BOOL;
pub extern "user32" fn DispatchMessageW(*const MSG) callconv(.winapi) LRESULT;
pub extern "user32" fn PostMessageW(?HWND, UINT, WPARAM, LPARAM) callconv(.winapi) BOOL;
pub extern "user32" fn SendMessageW(HWND, UINT, WPARAM, LPARAM) callconv(.winapi) LRESULT;
pub extern "user32" fn PostQuitMessage(i32) callconv(.winapi) void;
pub extern "user32" fn SetWindowLongPtrW(HWND, i32, isize) callconv(.winapi) isize;
pub extern "user32" fn GetWindowLongPtrW(HWND, i32) callconv(.winapi) isize;
pub extern "user32" fn GetClientRect(HWND, *RECT) callconv(.winapi) BOOL;
pub extern "user32" fn GetWindowRect(HWND, *RECT) callconv(.winapi) BOOL;
pub extern "user32" fn SetWindowTextW(HWND, [*:0]const u16) callconv(.winapi) BOOL;
pub extern "user32" fn SetWindowPos(HWND, ?HWND, i32, i32, i32, i32, UINT) callconv(.winapi) BOOL;
pub extern "user32" fn GetWindowPlacement(HWND, *WINDOWPLACEMENT) callconv(.winapi) BOOL;
pub extern "user32" fn SetWindowPlacement(HWND, *const WINDOWPLACEMENT) callconv(.winapi) BOOL;
pub extern "user32" fn AdjustWindowRectExForDpi(*RECT, DWORD, BOOL, DWORD, UINT) callconv(.winapi) BOOL;
pub extern "user32" fn GetDpiForWindow(HWND) callconv(.winapi) UINT;
pub extern "user32" fn GetDpiForSystem() callconv(.winapi) UINT;
pub extern "user32" fn GetSystemMetricsForDpi(i32, UINT) callconv(.winapi) i32;
pub extern "user32" fn SetProcessDpiAwarenessContext(isize) callconv(.winapi) BOOL;
pub extern "user32" fn LoadCursorW(?HINSTANCE, usize) callconv(.winapi) ?HCURSOR;
pub extern "user32" fn SetCursor(?HCURSOR) callconv(.winapi) ?HCURSOR;
pub extern "user32" fn TrackMouseEvent(*TRACKMOUSEEVENT) callconv(.winapi) BOOL;
pub extern "user32" fn SetCapture(HWND) callconv(.winapi) ?HWND;
pub extern "user32" fn ReleaseCapture() callconv(.winapi) BOOL;
pub extern "user32" fn GetKeyState(i32) callconv(.winapi) i16;
pub extern "user32" fn MapVirtualKeyW(UINT, UINT) callconv(.winapi) UINT;
pub extern "user32" fn IsZoomed(HWND) callconv(.winapi) BOOL;
pub extern "user32" fn IsIconic(HWND) callconv(.winapi) BOOL;
pub extern "user32" fn FillRect(HDC, *const RECT, HBRUSH) callconv(.winapi) i32;
pub extern "user32" fn GetSystemMenu(HWND, BOOL) callconv(.winapi) ?HMENU;
pub extern "user32" fn EnableMenuItem(HMENU, UINT, UINT) callconv(.winapi) BOOL;
pub extern "user32" fn TrackPopupMenuEx(HMENU, UINT, i32, i32, HWND, ?*anyopaque) callconv(.winapi) BOOL;
pub extern "user32" fn SetForegroundWindow(HWND) callconv(.winapi) BOOL;
pub extern "user32" fn FlashWindowEx(*const FLASHWINFO) callconv(.winapi) BOOL;
pub extern "user32" fn ScreenToClient(HWND, *POINT) callconv(.winapi) BOOL;
pub extern "user32" fn MonitorFromWindow(HWND, DWORD) callconv(.winapi) ?HMONITOR;
pub extern "user32" fn GetMonitorInfoW(HMONITOR, *MONITORINFO) callconv(.winapi) BOOL;
pub extern "user32" fn CreateIconFromResourceEx(bits: [*]const u8, size: DWORD, icon: BOOL, version: DWORD, cx: i32, cy: i32, flags: UINT) callconv(.winapi) ?HICON;
pub extern "user32" fn GetGestureInfo(HGESTUREINFO, *GESTUREINFO) callconv(.winapi) BOOL;
pub extern "user32" fn CloseGestureInfoHandle(HGESTUREINFO) callconv(.winapi) BOOL;
pub extern "user32" fn SystemParametersInfoW(action: UINT, param: UINT, data: ?*anyopaque, win_ini: UINT) callconv(.winapi) BOOL;
pub extern "user32" fn GetCaretBlinkTime() callconv(.winapi) UINT;
/// 返回 COLORREF：0x00BBGGRR
pub extern "user32" fn GetSysColor(i32) callconv(.winapi) DWORD;
pub extern "user32" fn OpenClipboard(?HWND) callconv(.winapi) BOOL;
pub extern "user32" fn CloseClipboard() callconv(.winapi) BOOL;
pub extern "user32" fn EmptyClipboard() callconv(.winapi) BOOL;
pub extern "user32" fn GetClipboardData(UINT) callconv(.winapi) ?HANDLE;
pub extern "user32" fn SetClipboardData(UINT, HANDLE) callconv(.winapi) ?HANDLE;
pub extern "user32" fn EnumDisplayMonitors(?HDC, ?*const RECT, *const fn (HMONITOR, ?HDC, ?*RECT, LPARAM) callconv(.winapi) BOOL, LPARAM) callconv(.winapi) BOOL;

pub extern "gdi32" fn CreateSolidBrush(DWORD) callconv(.winapi) ?HBRUSH;
pub extern "gdi32" fn DeleteObject(HGDIOBJ) callconv(.winapi) BOOL;

pub extern "kernel32" fn GetModuleHandleW(?[*:0]const u16) callconv(.winapi) ?HINSTANCE;
pub extern "kernel32" fn GetLastError() callconv(.winapi) DWORD;
pub extern "kernel32" fn CreateEventW(?*anyopaque, manual_reset: BOOL, initial: BOOL, name: ?[*:0]const u16) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn SetEvent(HANDLE) callconv(.winapi) BOOL;
pub extern "kernel32" fn WaitForSingleObject(HANDLE, DWORD) callconv(.winapi) DWORD;
pub extern "kernel32" fn CloseHandle(HANDLE) callconv(.winapi) BOOL;
pub extern "kernel32" fn Sleep(DWORD) callconv(.winapi) void;
pub extern "kernel32" fn GetWindowsDirectoryW([*]u16, UINT) callconv(.winapi) UINT;
pub extern "kernel32" fn GetFileAttributesW([*:0]const u16) callconv(.winapi) DWORD;
pub extern "kernel32" fn CreateFileW(name: [*:0]const u16, access: DWORD, share: DWORD, security: ?*anyopaque, disposition: DWORD, flags: DWORD, template: ?HANDLE) callconv(.winapi) HANDLE;
pub extern "kernel32" fn CreateIoCompletionPort(file: HANDLE, existing: ?HANDLE, key: usize, threads: DWORD) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn GetQueuedCompletionStatus(port: HANDLE, bytes: *DWORD, key: *usize, overlapped: *?*OVERLAPPED, ms: DWORD) callconv(.winapi) BOOL;
pub extern "kernel32" fn PostQueuedCompletionStatus(port: HANDLE, bytes: DWORD, key: usize, overlapped: ?*OVERLAPPED) callconv(.winapi) BOOL;
pub extern "kernel32" fn ReadDirectoryChangesW(dir: HANDLE, buffer: *anyopaque, len: DWORD, subtree: BOOL, filter: DWORD, bytes: ?*DWORD, overlapped: ?*OVERLAPPED, routine: ?*anyopaque) callconv(.winapi) BOOL;
pub extern "kernel32" fn CancelIoEx(HANDLE, ?*OVERLAPPED) callconv(.winapi) BOOL;
pub extern "kernel32" fn WaitForMultipleObjects(count: DWORD, handles: [*]const HANDLE, wait_all: BOOL, ms: DWORD) callconv(.winapi) DWORD;
pub extern "kernel32" fn CreateWaitableTimerExW(attributes: ?*anyopaque, name: ?[*:0]const u16, flags: DWORD, access: DWORD) callconv(.winapi) ?HANDLE;
pub extern "kernel32" fn SetWaitableTimer(timer: HANDLE, due: *const i64, period: i32, routine: ?*anyopaque, arg: ?*anyopaque, resume_system: BOOL) callconv(.winapi) BOOL;
pub extern "kernel32" fn IsValidLocaleName([*:0]const u16) callconv(.winapi) BOOL;
pub extern "kernel32" fn LCMapStringEx(locale: ?[*:0]const u16, flags: DWORD, src: [*]const u16, src_len: i32, dest: ?*anyopaque, dest_len: i32, version: ?*anyopaque, reserved: ?*anyopaque, handle: LPARAM) callconv(.winapi) i32;
pub extern "kernel32" fn CompareStringEx(locale: ?[*:0]const u16, flags: DWORD, a: [*]const u16, a_len: i32, b: [*]const u16, b_len: i32, version: ?*anyopaque, reserved: ?*anyopaque, handle: LPARAM) callconv(.winapi) i32;
pub extern "kernel32" fn FindNLSStringEx(locale: ?[*:0]const u16, flags: DWORD, src: [*]const u16, src_len: i32, value: [*]const u16, value_len: i32, found_len: ?*i32, version: ?*anyopaque, reserved: ?*anyopaque, handle: LPARAM) callconv(.winapi) i32;
pub extern "kernel32" fn GlobalAlloc(UINT, usize) callconv(.winapi) ?HGLOBAL;
pub extern "kernel32" fn GlobalSize(HGLOBAL) callconv(.winapi) usize;
pub extern "kernel32" fn GlobalLock(HGLOBAL) callconv(.winapi) ?*anyopaque;
pub extern "kernel32" fn GlobalUnlock(HGLOBAL) callconv(.winapi) BOOL;
pub extern "kernel32" fn GlobalFree(HGLOBAL) callconv(.winapi) ?HGLOBAL;
pub extern "kernel32" fn AcquireSRWLockExclusive(*SRWLOCK) callconv(.winapi) void;
pub extern "kernel32" fn ReleaseSRWLockExclusive(*SRWLOCK) callconv(.winapi) void;

pub extern "imm32" fn ImmGetContext(HWND) callconv(.winapi) ?HIMC;
pub extern "imm32" fn ImmReleaseContext(HWND, HIMC) callconv(.winapi) BOOL;
pub extern "imm32" fn ImmGetCompositionStringW(HIMC, DWORD, ?*anyopaque, DWORD) callconv(.winapi) LONG;
pub extern "imm32" fn ImmSetCompositionWindow(HIMC, *const COMPOSITIONFORM) callconv(.winapi) BOOL;
pub extern "imm32" fn ImmSetCandidateWindow(HIMC, *const CANDIDATEFORM) callconv(.winapi) BOOL;
pub extern "imm32" fn ImmAssociateContextEx(HWND, ?HIMC, DWORD) callconv(.winapi) BOOL;

pub extern "dwmapi" fn DwmExtendFrameIntoClientArea(HWND, *const MARGINS) callconv(.winapi) i32;

pub extern "shell32" fn ShellExecuteExW(*SHELLEXECUTEINFOW) callconv(.winapi) BOOL;
pub extern "ole32" fn OleInitialize(?*anyopaque) callconv(.winapi) i32;
pub extern "ole32" fn OleUninitialize() callconv(.winapi) void;
pub extern "ole32" fn RegisterDragDrop(HWND, *anyopaque) callconv(.winapi) HRESULT;
pub extern "ole32" fn RevokeDragDrop(HWND) callconv(.winapi) HRESULT;
pub extern "ole32" fn ReleaseStgMedium(*STGMEDIUM) callconv(.winapi) void;
pub extern "shell32" fn DragQueryFileW(HGLOBAL, UINT, ?[*]u16, UINT) callconv(.winapi) UINT;
pub extern "comdlg32" fn GetSaveFileNameW(*OPENFILENAMEW) callconv(.winapi) BOOL;
pub extern "comdlg32" fn CommDlgExtendedError() callconv(.winapi) DWORD;

pub extern "advapi32" fn RegOpenKeyExW(HKEY, ?[*:0]const u16, DWORD, DWORD, *?HKEY) callconv(.winapi) LONG;
pub extern "advapi32" fn RegEnumValueW(HKEY, DWORD, [*]u16, *DWORD, ?*DWORD, ?*DWORD, ?[*]u8, ?*DWORD) callconv(.winapi) LONG;
pub extern "advapi32" fn RegCloseKey(HKEY) callconv(.winapi) LONG;
pub extern "advapi32" fn RegGetValueW(HKEY, sub_key: ?[*:0]const u16, value: ?[*:0]const u16, flags: DWORD, kind: ?*DWORD, data: ?*anyopaque, len: ?*DWORD) callconv(.winapi) LONG;

// ─── 小工具 ───

pub fn loword(v: anytype) u16 {
    return @truncate(@as(usize, @bitCast(@as(isize, @intCast(v)))));
}
pub fn hiword(v: anytype) u16 {
    return @truncate(@as(usize, @bitCast(@as(isize, @intCast(v)))) >> 16);
}
/// 坐标在 LPARAM 里是有符号的 16 位（多显示器时可能是负的）
pub fn xFromLparam(l: LPARAM) i32 {
    return @as(i16, @bitCast(loword(l)));
}
pub fn yFromLparam(l: LPARAM) i32 {
    return @as(i16, @bitCast(hiword(l)));
}

/// 进程里一把锁（SRWLOCK，零初始化即可用）
pub const Lock = struct {
    srw: SRWLOCK = .{},
    pub fn lock(l: *Lock) void {
        AcquireSRWLockExclusive(&l.srw);
    }
    pub fn unlock(l: *Lock) void {
        ReleaseSRWLockExclusive(&l.srw);
    }
};

test "Win32 结构体布局和 SDK（x64）一致" {
    try std.testing.expectEqual(48, @sizeOf(MSG));
    try std.testing.expectEqual(80, @sizeOf(WNDCLASSEXW));
    try std.testing.expectEqual(80, @sizeOf(CREATESTRUCTW));
    try std.testing.expectEqual(24, @sizeOf(TRACKMOUSEEVENT));
    try std.testing.expectEqual(40, @sizeOf(MINMAXINFO));
    try std.testing.expectEqual(40, @sizeOf(MONITORINFO));
    try std.testing.expectEqual(44, @sizeOf(WINDOWPLACEMENT));
    try std.testing.expectEqual(56, @sizeOf(NCCALCSIZE_PARAMS));
    try std.testing.expectEqual(32, @sizeOf(FLASHWINFO));
    try std.testing.expectEqual(28, @sizeOf(COMPOSITIONFORM));
    try std.testing.expectEqual(32, @sizeOf(CANDIDATEFORM));
    try std.testing.expectEqual(16, @sizeOf(HIGHCONTRASTW));
    try std.testing.expectEqual(32, @sizeOf(OVERLAPPED));
    try std.testing.expectEqual(56, @sizeOf(GESTUREINFO));
    try std.testing.expectEqual(32, @sizeOf(FORMATETC));
    try std.testing.expectEqual(24, @sizeOf(STGMEDIUM));
    try std.testing.expectEqual(12 * 8, @sizeOf(IDataObjectVtbl));
    try std.testing.expectEqual(40, @offsetOf(GESTUREINFO, "ullArguments"));
    try std.testing.expectEqual(112, @sizeOf(SHELLEXECUTEINFOW));
    try std.testing.expectEqual(152, @sizeOf(OPENFILENAMEW));
    try std.testing.expectEqual(12, @offsetOf(FILE_NOTIFY_INFORMATION, "FileName"));
    try std.testing.expectEqual(@offsetOf(CREATESTRUCTW, "lpCreateParams"), 0);
    try std.testing.expectEqual(32, @offsetOf(CREATESTRUCTW, "cy"));
}
