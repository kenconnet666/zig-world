//! 平台层：窗口、输入、输入法、剪贴板、系统设置。上层（界面内核、组件库、图形层）只看这里的类型，不碰操作系统接口。
//! 实现编译期选定（plan.md §3.1），现在只有 Windows（`windows/`）。移植自 world_engine `world-platform-api` / `world-platform`。
//!
//! 每个窗口有自己的**窗口线程**跑系统消息循环，引擎线程用 `Window.poll` 取事件、调方法改窗口：
//! 拖动窗口边框时（Windows 进入阻塞的模态循环）引擎照样出帧。
const std = @import("std");
const builtin = @import("builtin");

pub const Os = enum { windows };
pub const os: Os = switch (builtin.os.tag) {
    .windows => .windows,
    else => @compileError("平台层只实现了 Windows"),
};

const impl = switch (os) {
    .windows => @import("windows/root.zig"),
};

// 实现要提供的类型和函数（新平台缺一个就编译报错）
comptime {
    for (.{ "Window", "waitEvents", "wake", "systemSettings", "localDate", "monitorWorkAreas", "Collator", "FileWatcher", "systemFonts", "DynLib", "spawnDaemon", "lastSpawnError", "processRunning", "killProcessTree", "processTreeCpu", "copyFile", "longPath" }) |name| {
        if (!@hasDecl(impl, name)) @compileError("平台实现缺少 " ++ name);
    }
    for (.{ "create", "destroy", "poll", "size", "scaleFactor", "status", "position", "setTitle", "setCursor", "setImeArea", "setImeEnabled", "setVisible", "minimize", "maximize", "restore", "toggleMaximize", "setFullscreen", "setAlwaysOnTop", "setSize", "setPosition", "setMinSize", "focus", "requestAttention", "requestClose", "setChrome", "clipboardGet", "clipboardSet", "openUrl", "requestSavePath", "requestOpenPaths", "setDropEffect" }) |name| {
        if (!@hasDecl(impl.Window, name)) @compileError("平台实现的 Window 缺少 " ++ name);
    }
}

pub const Window = impl.Window;
/// 引擎线程没事做时睡觉：有事件到、有人调了 `wake`、或者过了 `timeout_ns`（纳秒，亚毫秒精度；null 是一直等）就醒。
/// 睡之前来的唤醒不会漏掉
pub const waitEvents: fn (?u64) void = impl.waitEvents;
/// 叫醒正在 `waitEvents` 里睡的引擎线程（后台线程做完事想让界面更新时调）
pub const wake = impl.wake;
/// 系统设置的当前值（之后的变化以 `Event.settings_changed` 送来）
pub const systemSettings: fn () SystemSettings = impl.systemSettings;
/// 本地日期（系统时区的今天）：宿主每帧问一次，作为界面的 `Input.today`
pub const localDate: fn () LocalDate = impl.localDate;
pub const LocalDate = struct { year: u16, month: u8, day: u8 };
/// 所有显示器的工作区（屏幕物理像素，去掉任务栏），调用方释放；恢复上次的窗口位置时用来确认还在屏幕上
pub const monitorWorkAreas: fn (std.mem.Allocator) error{OutOfMemory}![]PhysicalRect = impl.monitorWorkAreas;
/// 按语言排序和搜索（中文按拼音、数字按数值、忽略大小写和重音）：`init(locale)`、`sortKey`、`order`、`contains`
pub const Collator = impl.Collator;
/// 文件监视：`create`、`add(目录, .{ .recursive })`、`remove`、`poll`、`destroy`；有新事件时叫醒 `waitEvents`
pub const FileWatcher = impl.FileWatcher;
/// 系统装了哪些字体文件（名字 + 完整路径），调用方 deinit
pub const systemFonts: fn (std.mem.Allocator) error{OutOfMemory}!FontList = impl.systemFonts;
/// 动态库（热重载的插件）：`open(gpa, path)`、`lookup(T, name)`；没有 close，旧库不卸
pub const DynLib = impl.DynLib;
/// 常驻进程（热重载的后台构建，跨程序重启活着）：`spawnDaemon(gpa, argv, 日志路径)` 起在自己的进程组里、输出写日志，
/// 返回进程号；`processRunning(pid, 程序文件名)`；`killProcessTree(gpa, io, pid)` 连同子进程结束
pub const spawnDaemon = impl.spawnDaemon;
/// 本线程最近一次 spawnDaemon 失败的系统错误码（报错用）
pub const lastSpawnError = impl.lastSpawnError;
pub const processRunning = impl.processRunning;
pub const killProcessTree = impl.killProcessTree;
/// 进程和它全部子孙用过的 CPU 时间（100 ns），进程没了是 null：看常驻的后台构建在不在忙
pub const processTreeCpu: fn (u32) ?u64 = impl.processTreeCpu;
/// 复制文件（系统的快速复制；`std.Io.Dir.copyFile` 在 Windows 上很慢）
pub const copyFile = impl.copyFile;
/// 路径的标准写法（Windows：8.3 短名展开成长名），写进 buf；文件不存在时 null。同一个文件不开两个标签用
pub const longPath: fn ([]u8, []const u8) ?[]const u8 = impl.longPath;
pub const keys = @import("keys.zig");
pub const Key = keys.Key;
/// 无障碍树的数据模型（界面建、读屏接口读）
pub const a11y = @import("a11y.zig");
pub const files = @import("files.zig");

/// 物理像素尺寸
pub const PhysicalSize = struct { width: u32 = 0, height: u32 = 0 };

/// 客户区物理像素坐标下的矩形（输入法候选框的位置等）
pub const PhysicalRect = struct { x: f32 = 0, y: f32 = 0, width: f32 = 0, height: f32 = 0 };

/// 鼠标光标的样式，命名照 CSS 的 `cursor`
pub const Cursor = enum {
    arrow,
    /// 可点击（手形）
    pointer,
    /// 文字输入（I 形）
    text,
    /// 等待（整个应用被阻塞）
    wait,
    /// 后台在忙但还能操作
    progress,
    help,
    /// 不可用
    not_allowed,
    /// 十字（视口、画布里精确点选）
    crosshair,
    move,
    up_arrow,
    resize_horizontal,
    resize_vertical,
    resize_nwse,
    resize_nesw,
    // 下面几个系统没有，平台层自己画（按 DPI 出大小）
    /// 可拖动（张开的手）
    grab,
    /// 拖动中（握拳）
    grabbing,
    zoom_in,
    zoom_out,
    /// 拖放会复制（箭头加小加号）
    copy,
    /// 拖放会建链接 / 快捷方式
    alias,
    /// 竖排文字输入
    vertical_text,
    hidden,
};

pub const WindowOptions = struct {
    title: []const u8 = "zig-world",
    /// 客户区的逻辑尺寸（96 DPI 为 1 倍）
    logical_width: u32 = 1600,
    logical_height: u32 = 900,
    resizable: bool = true,
    visible: bool = true,
    /// 窗口背景色（sRGB）：图形后端第一次呈现之前和改大小时露出的部分显示它，设成界面底色就不会先闪白
    background: [3]u8 = .{ 0, 0, 0 },
    /// 系统的标题栏和边框；关掉是无边框窗口（标题栏由界面画，拖动区域经 `setChrome` 告诉系统）。
    /// 桌面宿主（src/host）一律关掉、自绘标题栏（用户 2026-12-04 定）：每个平台的实现都要支持无边框 + setChrome
    /// （拖动区、最大化按钮位置、边缘调大小）和 minimize / toggleMaximize / requestClose；系统标题栏只留给工具和测试。
    decorations: bool = true,
    /// 整个窗口左上角的屏幕位置（物理像素）；null 让系统挑
    position: ?[2]i32 = null,
    maximized: bool = false,
    always_on_top: bool = false,
    /// 客户区最小的逻辑尺寸
    min_logical_size: ?[2]u32 = null,
};

/// 无边框窗口里告诉系统的区域（客户区物理像素）：系统据此决定鼠标点在哪里算"拖动标题栏"、哪里是"最大化按钮"
/// （Windows 11 悬停它会弹出贴靠布局）
pub const Chrome = struct {
    /// 拖动这些区域移动窗口，双击最大化，右键出系统菜单。不要把按钮、输入框盖在里面（点击会被系统吃掉）
    drag: []const PhysicalRect = &.{},
    /// 最大化按钮所在的区域：鼠标在上面时照样发 pointer_moved / pointer_button，松开时平台层自己切换最大化
    maximize_button: ?PhysicalRect = null,
};

pub const WindowStatus = struct {
    maximized: bool = false,
    /// 最小化时客户区是 0×0
    minimized: bool = false,
    fullscreen: bool = false,
};

pub const Modifiers = packed struct(u8) {
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    /// Windows 键
    meta: bool = false,
    _pad: u4 = 0,
};

pub const PointerButton = enum { left, right, middle, back, forward };

pub const ScrollDelta = union(enum) {
    /// 按行（普通滚轮一格是 1）
    lines: [2]f32,
    /// 按像素（触控板平滑滚动）
    pixels: [2]f32,
};

pub const ImeEvent = union(enum) {
    start,
    /// 组字中的文字（还没确定）；cursor 是光标位置（UTF-8 字节）
    preedit: struct { text: []const u8, cursor: usize },
    /// 确定输入的文字
    commit: []const u8,
    /// 组字结束（确定或取消）
    end,
};

/// 系统里和无障碍、舒适度有关的设置
pub const SystemSettings = struct {
    /// 用户关掉了"显示动画"
    reduce_motion: bool = false,
    /// 文字光标闪烁半个周期的毫秒数；null 是不闪
    caret_blink_ms: ?u32 = default_caret_blink_ms,
    /// "辅助功能 > 文字大小"的倍数（1.0～2.25），只放大文字
    text_scale: f32 = 1,
    /// "键入时隐藏指针"
    mouse_vanish: bool = false,
    /// 开着高对比度时的系统配色
    high_contrast: ?SystemColors = null,
    /// 应用用深色（Windows「个性化 > 颜色 > 默认应用模式」，同 CSS 的 prefers-color-scheme: dark）；主题「跟随系统」按它选
    prefers_dark: bool = false,

    pub const default_caret_blink_ms: u32 = 530;
};

/// 高对比度下系统给的配色（sRGB），和 Windows 的 COLOR_* 一一对应
pub const SystemColors = struct {
    window: [3]u8,
    window_text: [3]u8,
    gray_text: [3]u8,
    highlight: [3]u8,
    highlight_text: [3]u8,
    hot_light: [3]u8,
};

/// 窗口事件。坐标是客户区物理像素；里面的文字切片只活到下一次 `poll`。
pub const Event = union(enum) {
    /// 用户点了关闭；窗口不会自己关，引擎决定
    close_requested,
    /// 客户区尺寸变了（最小化时 0×0）
    resized: PhysicalSize,
    /// 缩放倍数变了（拖到 DPI 不同的屏幕）
    scale_changed: f32,
    /// 系统设置变了（只在值真的变了时发）
    settings_changed: SystemSettings,
    status_changed: WindowStatus,
    /// 窗口左上角的屏幕坐标
    moved: [2]i32,
    focused: bool,
    pointer_moved: [2]f32,
    /// 指针锁定中的相对移动（设备的原始计数，和光标加速无关）：见 Window.setPointerLock
    pointer_delta: [2]f32,
    /// 窗口失去焦点、系统收回了指针锁定
    pointer_lock_lost,
    pointer_left,
    pointer_button: struct { button: PointerButton, pressed: bool, x: f32, y: f32 },
    scroll: ScrollDelta,
    /// 按键；repeat 是按住不放时的重复
    key: struct { key: Key, pressed: bool, repeat: bool, modifiers: Modifiers, scan: u16 = 0, vk: u16 = 0 },
    /// 输入的文字（已经过键盘布局和死键；不含控制字符）
    text: []const u8,
    ime: ImeEvent,
    /// 触摸屏捏合：这一步的缩放倍数（精确式触控板的捏合系统翻成 Ctrl+滚轮，走 `scroll`）
    pinch: struct { x: f32, y: f32, factor: f32 },
    /// `requestSavePath` 的结果
    save_path: struct { tag: u32, result: SaveDialogResult },
    /// 选择器的一次结果，选中路径以换行分隔，生命周期同 dropped 事件。
    open_paths: struct { tag: u64, directory: bool, result: PathDialogResult },
    /// `openUrl` 没打开（系统不弹错误框，界面自己提示）
    open_url_failed,
    /// 别的程序把文件或文字拖进了窗口。界面要接就调 `setDropEffect`（不调就是不接，光标显示禁止）
    drag_entered: struct { x: f32, y: f32, kind: DragKind },
    drag_moved: [2]f32,
    /// 拖出去了、取消了、或者放在了不接的地方
    drag_left,
    dropped: struct { x: f32, y: f32, data: DropData },
    /// 读屏等无障碍客户端第一次来要界面：界面从此每帧建无障碍树交给 `setAccessibilityTree`
    accessibility_requested,
    /// 读屏请求的操作（点击、聚焦、设值……），界面当普通输入处理
    accessibility_action: a11y.ActionRequest,
};

pub const DragKind = enum { files, text };

/// 拖放时界面的决定（系统据此显示光标，并告诉拖出的程序是复制还是移动）
pub const DropEffect = enum(u8) { none, copy, move, link };

pub const DropData = union(DragKind) {
    /// 完整路径（WTF-8），多个用 `\n` 隔开（Windows 文件名不能有换行）；用 `paths()` 逐个取
    files: []const u8,
    /// 换行统一是 `\n`
    text: []const u8,

    pub fn paths(d: DropData) std.mem.SplitIterator(u8, .scalar) {
        return std.mem.splitScalar(u8, switch (d) {
            .files => |f| f,
            .text => "",
        }, '\n');
    }
};

pub const OpenOptions = struct { multiple: bool = false, directory: bool = false, accept: []const u8 = "" };

pub const SaveDialogResult = PathDialogResult;
pub const PathDialogResult = union(enum) {
    /// 系统返回的完整路径（WTF-8）；多选结果以换行分隔。
    chosen: []const u8,
    cancelled,
    failed,
};

/// 窗口的原生句柄（给图形后端建表面）
pub const RawWindow = union(Os) {
    windows: struct { hinstance: *anyopaque, hwnd: *anyopaque },
};

pub const Error = error{ OutOfMemory, SystemResources, WindowCreationFailed, ThreadSpawnFailed };

/// 文件监视里一个被监视的目录
pub const WatchId = enum(u32) { _ };

pub const FileEventKind = enum {
    added,
    removed,
    modified,
    /// 改名：先来一条旧名字，紧接着一条新名字
    renamed_from,
    renamed_to,
    /// 短时间改了太多文件、事件丢了：上层重新扫描这个目录（path 是空的）
    overflow,
    /// 目录本身被删、权限没了等，这个监视停了（path 是空的）
    failed,
};

/// 文件变化。path 相对被监视的目录、分隔符是 `/`（WTF-8），只活到下一次 `poll`
pub const FileEvent = struct { watch: WatchId, kind: FileEventKind, path: []const u8 };

pub const WatchError = error{ OutOfMemory, SystemResources, InvalidUtf8, FileNotFound, AccessDenied, NotDir };

/// 一个系统字体文件
pub const SystemFont = struct {
    /// 系统登记的名字（Windows 是注册表里的原样，如 "Microsoft YaHei & Microsoft YaHei UI (TrueType)"）
    name: []const u8,
    /// 完整路径
    path: []const u8,
};

/// `systemFonts` 的结果：名字和路径都在自己的 arena 里
pub const FontList = struct {
    arena: std.heap.ArenaAllocator,
    items: []const SystemFont = &.{},

    pub fn deinit(l: *FontList) void {
        l.arena.deinit();
    }

    /// 按文件名找（不分大小写，只比路径的最后一段）
    pub fn find(l: *const FontList, file_name: []const u8) ?SystemFont {
        for (l.items) |f| if (std.ascii.eqlIgnoreCase(std.Io.Dir.path.basename(f.path), file_name)) return f;
        return null;
    }

    /// 列表里没有的字体按家族名（英文）向系统现查（Windows：DirectWrite 的系统字体集合，含应用包随带的共享字体），
    /// 优先文件名是 file_name 的；结果分配在列表的 arena 里
    pub fn findFamily(l: *FontList, family: []const u8, file_name: []const u8) error{OutOfMemory}!?SystemFont {
        return impl.lookupFamily(l.arena.allocator(), family, file_name);
    }
};

pub const CollationError = error{ OutOfMemory, InvalidUtf8, InvalidLocale, CollationFailed };

pub const ClipboardError = error{
    OutOfMemory,
    /// 别的程序一直占着剪贴板，或者系统调用失败
    ClipboardUnavailable,
    /// 剪贴板里没有文字
    ClipboardEmpty,
    InvalidUtf8,
};

test {
    _ = keys;
    _ = impl;
    _ = a11y;
    _ = files;
}
