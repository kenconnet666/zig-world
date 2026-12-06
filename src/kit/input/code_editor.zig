//! 代码编辑器：外壳同输入框（边框、悬停、焦点环），里面是行号、语法高亮、当前行底色的多行编辑区。
//! 对照 vue-tsx-pro code-editor/CodeEditor（对面包的是 CodeMirror 6）。
//!
//!   const r = g.codeEditor("代码", &source, .{ .lang = .typescript });
//!   if (r.changed) app.dirty = true;
//!   if (jump) |p| r.goTo(p.line, p.column);          // 编译错误列表点一条跳过去：光标移到那里、滚到中间、聚焦
//!   _ = g.codeEditor("字段清单", &manifest, .{ .lang = .json, .readonly = true, .height_px = 192 });
//!
//! 编辑：键位同多行文本框（←→ 按字、Ctrl 按词，Shift 选区，退格 / Delete，Ctrl+A / C / X / V，Ctrl+Z 撤销、Ctrl+Shift+Z 重做）；
//! ↑↓ 按列移到上一行 / 下一行（连续按时保持最初的列），PageUp / PageDown 翻一屏，Home 先到本行第一个非空白字符、再按到行首
//!（同 CodeMirror），End 到行尾，Ctrl+Home / End 到开头 / 末尾；Enter 换行并沿用本行的缩进。点击定位、拖动选择（拖出上下边时跟着滚）、
//! 双击选词、三击选一行。高亮按语言（typescript 默认、json、zig、plain；分词器在 base/code_block.zig），颜色取主题的 code* token，
//! 括号和分隔符用注释色（同对面）；文字变了才重新分词（按内容散列缓存每行的分段）。只建看得见的行，几万行的文件也只有几十个节点。
//!
//! 外观同对面：外壳 320 高（20rem）、左右不留内边距；字号 sm、等宽、行高 1.6；内容上下各留 12px，每行左 6px、右 2px；
//! 行号在左（注释色、右对齐、至少 20px，左 5px 右 3px），后面是折叠栏占的 0.74em；当前行和它的行号浅底（editor_caret_row，默认同 surface_alt）、行号正文色。
//! 底色、行号、当前行用 editor_* 令牌，文字用 code_*：编辑器配色方案（Rider 主题包）可以单独换，默认值和输入框一致。
//! `tokens` 是语言插件给的语义着色，盖在词法高亮上。
//! 只读：能选中、复制，不能改；在 Field 里时沿用它的只读、不可用、出错。
//! 括号配对（聚焦时，同对面 bracketMatching）：光标前一个（没有就后一个）字符是括号时，它和配对的那个各描一圈品牌色细框（按嵌套找、最多扫 1 万字符）。
//!
//! 和 vue-tsx-pro 的不同：没有 CodeMirror，编辑和高亮自己做、同步出结果；Tab 移焦点、不缩进（内核的 Tab 走焦点，
//! 同 CodeMirror 按 Esc 之后的 tab-focus 模式）；句柄的 goTo / undo / redo 在下一帧生效（这一帧的节点借着文字）。
//! 和对面的不同还有：配对的括号只描框不铺底色（行是一个文字叶子，底色会盖住字）。
//! 选中一个完整的词时，可见行里同名的词铺高亮底色（同对面 highlightSelectionMatches）；多行选区里的行底色铺到右边；
//! 输入法正在组的字画在光标处（带下划线）；↑↓ 按等宽的格数保持列（中文两格，上下对得齐）；横向滚动范围按整篇最宽的一行。
//! Ctrl+F 打开搜索面板（同 CodeMirror：编辑区下面一条，查找 / 替换、区分大小写、整词，命中铺高亮，Esc 关掉）。
//! 补全（同对面 autocompletion）：打字时弹出列表（浮在那个词的左下角），↑↓ 选、Enter 接受（不换行）、Esc 关掉、点一项接受，
//! Ctrl+空格叫出来；来源是 `completion`（IDE 的语言插件接这里），不给时是关键字加文档里的词；前缀优先、再模糊匹配。
//! 折叠（同对面 foldGutter）：行尾是开括号、配对的收尾在后面行上的行，折叠栏里有 ⌄ / ›，点了藏掉中间的行（收尾行还在）、
//! 行后面出“…”占位（点了展开）；↑↓ 跳过藏着的行，光标进去就展开。JSX 标签名、属性名各自上色。
//! IDE 用（语言插件、调试器接这些）：`diagnostics` 画成下划线、指针停在上面时浮层里写说明；指针停 0.5 秒 `Result.hover_at`
//! 报告那里的字节，插件要来信息后给 `hover`；F12 或 Ctrl+点击 `Result.definition_at`；`markers` 是行号栏的断点和程序停在的行，
//! 给了就能点行号（`Result.gutter_clicked`）。诊断先是直的下划线（波浪线要内核画路径，自己定的：以后再换）。
//! 编辑辅助（同 IDEA，部分参考 ZigBrains）：Ctrl+/ 切换行注释（Zig / TS 的 `//`，加在共同的缩进处，没有选区时光标下移一行）；
//! Ctrl+- / Ctrl+=（IDEA）、Ctrl+Shift+[ / ]（CodeMirror）折叠 / 展开光标所在的段；Enter 在开括号后多缩进一级、在一对括号中间
//! 时收尾的另起一行、在 Zig 的 `\\` 多行字符串里接着写 `\\`。行号栏：折叠标记是矢量的 ⌄ / ›，展开着的只在指针停在行号栏上时显示；
//! 标记按行号栏量出来的行距摆（和行号对齐）。编辑器这一帧自己改了字时不用语言插件给的语义着色和诊断（那是对着旧文字的），
//! 分段和下划线的边界对齐到字符（偏移不对也不会把一个字切开，排版要合法的 UTF-8）。
//! 行编辑（IDEA 的 Windows 默认键位）：Ctrl+D 复制行 / 选区、Ctrl+Y 删行（所以重做只认 Ctrl+Shift+Z）、Alt+Shift+↑↓ 上下移行、
//! Ctrl+Shift+J 合并行、Ctrl+Shift+U 切换大小写、Shift+Enter / Ctrl+Alt+Enter 在下面 / 上面另起一行、Ctrl+W / Ctrl+Shift+W
//! 扩大 / 缩小选区（词 → 引号 → 括号里 / 连括号 → 行 → 整篇；自己定的：没有语法树，按字符找，调用表达式这类不单独成一级）。
//! 代码辅助（同 IDEA，语言插件接）：`signature` 是参数信息（Ctrl+P，浮在调用那一行上面、当前参数加粗）；`usages` 是光标所在
//! 标识符的用法（铺底色，写入处另一种底色）；Alt+Enter 报 `Result.actions_at`，插件要来动作后给 `actions`，列表浮在光标下面，
//! ↑↓ 选、Enter 或点一项报 `Result.action_picked`。这些（和钩住的快速文档）开着时 Esc 报 `Result.dismissed`，插件关掉它们。
//! 未做（记下）：正则查找、补全项的类型图标、多光标。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const text_field = @import("text_field.zig");
const field_mod = @import("field.zig");
const code_block = @import("../base/code_block.zig");

pub const Part = enum {
    root,
    /// 滚动区（纵向），也是能聚焦的编辑区（读屏的 textbox）
    body,
    /// 行号栏和代码列（上下的内边距替看不见的行占位）
    content,
    gutter,
    number,
    /// 代码列（横向滚动）
    code,
    /// 一行代码：可编辑的文字叶子，分段上色
    line,
    /// 光标旁的括号和它配对的那个：描一圈品牌色的框
    bracket,
    /// 搜索面板（Ctrl+F，在编辑区下面）、它的一行、命中计数
    search,
    search_row,
    search_count,
    /// 折叠栏里的折叠标记（⌄ 展开着、› 折着）、折着的行后面的占位（…，点了展开）
    fold_marker,
    fold_placeholder,
    /// 补全列表（浮在光标下面）、一项、项里的名字和说明
    completion,
    completion_item,
    completion_label,
    completion_detail,
    /// 行号栏里的标记（断点的圆点、程序停在的行的箭头）
    gutter_marker,
    /// 行号栏里的版本控制标记（新增 / 修改的色条、删除的横条）
    change_marker,
    /// 指针停在代码上时的浮层：诊断的说明、语言插件给的悬停信息
    hover_card,
    /// 浮层里的一行签名（等宽、按语言高亮）和它的分段
    hover_code,
    hover_seg,
    /// 签名和说明之间的分隔线、说明的一段、底下的位置行（图标 + 文件）
    hover_rule,
    hover_doc,
    hover_location,
    hover_location_icon,
    /// 参数信息的浮层（调用那一行上面）；签名用 hover_code / hover_seg，说明用 hover_rule / hover_doc
    signature,
    /// 动作列表（Alt+Enter，浮在光标下面）；一项用 completion_item / completion_label
    actions,
    pub const component = "code_editor";
};

pub const Lang = code_block.Lang;
pub const Look = struct { radius: ui.Radius = .md, invalid: bool = false };

/// 补全的来源（同 CodeMirror 的 CompletionSource）：给上下文（文字、光标、光标前那个词的起点、语言、是不是 Ctrl+空格叫出来的），
/// 返回候选（放在给的分配器里，帧 arena）；编辑器按光标前的词筛、排序、去重。IDE 的语言插件接它（Zig 的语义补全）；
/// 不给时是语言的关键字、内置类型、常量加文档里出现过的词（同对面 javascript 的默认补全加 completeAnyWord）
pub const Completion = struct {
    ptr: ?*anyopaque = null,
    source: *const fn (ptr: ?*anyopaque, a: std.mem.Allocator, ctx: Context) []const Item,

    pub const Context = struct { text: []const u8, caret: u32, from: u32, lang: Lang, explicit: bool };
    pub const Item = struct {
        label: []const u8,
        /// 接受时插入的字；不写用 label
        insert: ?[]const u8 = null,
        /// 右边的说明（类型、签名）
        detail: ?[]const u8 = null,
        kind: Kind = .text,
    };
    pub const Kind = enum { text, keyword, variable, function, type, property, constant, module, snippet };

    // 是函数，只能在代码里给：主题文件里写了报错，写出去是 null，Schema 里只允许 null
    const typed = @import("core").typed;
    pub const description = "补全的来源（函数）：只能在代码里给";
    pub fn jsoncDecode(d: *typed.Decoder, v: @import("core").jsonc.Value) typed.DecodeError!Completion {
        return d.fail(v, "completion is a function and can only be given in code", .{});
    }
    pub fn jsoncEncode(_: Completion, e: *typed.Encoder) typed.Encoder.Error!void {
        try e.s.write(null);
    }
    pub fn jsoncSchema(sw: *typed.SchemaWriter) typed.SchemaWriter.Error!void {
        try sw.s.objectField("type");
        try sw.s.write("null");
    }
};

/// 诊断的严重程度：下划线的颜色（错误危险色、警告警示色、其他品牌色）
pub const Severity = enum { err, warning, info };
/// 一条诊断（语言插件给）：[start, end) 字节偏移；空的范围画成一个字符
pub const Diagnostic = struct { start: u32, end: u32, severity: Severity = .err, message: []const u8 };
/// 行号栏的标记（调试器、语言插件给）：line 从 0 起。run 是这一行能运行（测试、main，同 IDEA 的运行标记）：
/// 绿色的 ▶，点了弹出“运行 / 调试”，选了由 Result.run_clicked 报告；那一行有断点或程序停在那里时不画
pub const Marker = struct {
    line: u32,
    kind: Kind,
    pub const Kind = enum { breakpoint, current, run };
};
/// 行号栏的运行标记选了哪一项：第 line 行（从 0 起），运行还是调试
pub const RunClick = struct { line: u32, debug: bool };
/// 悬停信息（语言插件按 Result.hover_at 要来的）：at 和编辑器这一帧的 hover_at 一样时显示。
/// text 是签名（等宽、按行显示），doc 是说明（正文字体、折行，和签名之间一条分隔线；同 IntelliJ IDEA 的快速文档）
/// pinned：不管指针在哪都显示（快速文档 Ctrl+Q，光标处）
/// location：定义在哪个文件（语言插件给，写成给人看的路径），画在底下（同 IDEA 快速文档底部的文件行）
pub const Hover = struct { at: u32, text: []const u8, doc: []const u8 = "", location: []const u8 = "", pinned: bool = false };
/// 参数信息（语言插件给，同 IDEA 的 Ctrl+P）：浮在 at 这一行上面、从 at 起；text 是签名（按语言高亮），
/// active 是当前参数在 text 里的 [start, end)（加粗、下划线），doc 是说明（正文字体，分隔线下面）
pub const Signature = struct { at: u32, text: []const u8, active: ?[2]u32 = null, doc: []const u8 = "" };
/// 光标所在标识符的一处用法（语言插件给，同 IDEA 的用法高亮）：[start, end) 字节偏移；write 是写入处（editor_usage_write 底色）
pub const Usage = struct { start: u32, end: u32, write: bool = false };
/// 光标处能做的动作（同 IDEA 的 Alt+Enter）：at 是要动作时光标在哪（Result.actions_at），光标还在那里时列表浮在光标下面；
/// ↑↓ 选、Enter 或点一项由 Result.action_picked 报告（items 的下标）；items 是空的时写“没有可用的动作”
pub const Actions = struct { at: u32, items: []const []const u8 };
/// 行号栏的版本控制标记（Git 插件给，同 IDEA）：从第 line 行（从 0 起）开始 count 行新增 / 修改；
/// deleted 时 count 是 0，标在 line 这一行的上边（那里删了行）
pub const LineChange = struct {
    line: u32,
    count: u32 = 1,
    kind: Kind,
    pub const Kind = enum { added, modified, deleted };
};
/// 语义着色的一段（语言插件给，LSP 的语义标记映射成颜色令牌）：[start, end) 字节偏移，按位置排好、不重叠
pub const Token = struct { start: u32, end: u32, color: ui.Color };

pub const Own = struct {
    lang: ?Lang = null,
    readonly: ?bool = null,
    disabled: ?bool = null,
    invalid: ?bool = null,
    /// 左边的行号（默认显示）
    line_numbers: ?bool = null,
    /// 高度（逻辑像素），默认 320
    height_px: ?f32 = null,
    /// 撑满父级剩下的高（IDE 的编辑区），不用固定高度
    fill: ?bool = null,
    radius: ?ui.Radius = null,
    /// 打字时弹出补全（可编辑时默认开）；Ctrl+空格总能叫出来
    autocomplete: ?bool = null,
    /// 补全的来源；不写时是关键字加文档里的词
    completion: ?Completion = null,
    /// 诊断：画成下划线，指针停在上面时显示说明
    diagnostics: ?[]const Diagnostic = null,
    /// 行号栏的标记（断点、程序停在的行）；给了就能点行号（Result.gutter_clicked）
    markers: ?[]const Marker = null,
    /// 悬停信息（at 等于这一帧的 hover_at 时显示）
    hover: ?Hover = null,
    /// 参数信息（Ctrl+P）：浮在调用那一行上面
    signature: ?Signature = null,
    /// 光标所在标识符的用法：铺底色（没有选中整词、搜索面板没在找时；必须是对着这一帧的文字算的）
    usages: ?[]const Usage = null,
    /// 光标处能做的动作（按 Result.actions_at 要来的）
    actions: ?Actions = null,
    /// 语义着色：盖在词法高亮上（必须是对着这一帧的文字算的；文字变了、新的还没回来时不给，先显示词法的）
    tokens: ?[]const Token = null,
    /// 行号栏的版本控制标记：新增、修改的行是行号右边一条细色条，删除的位置是一小段横条
    line_changes: ?[]const LineChange = null,
    /// 这一帧把整篇文字换成它（外面改的：agent 的修改），当作一步用户修改：进撤销历史、这一帧 changed
    replace_with: ?[]const u8 = null,
};

pub const docs = .{
    .lang = "语言：typescript（默认，也用于 JavaScript）、json、zig、plain",
    .readonly = "只读：能选中、复制，不能改",
    .disabled = "不可用：不能聚焦和编辑",
    .invalid = "校验未通过：危险色描边和焦点环",
    .line_numbers = "左边的行号，默认显示",
    .height_px = "高度（逻辑像素），默认 320（同对面的 20rem）",
    .fill = "撑满父级剩下的高（IDE 的编辑区），不用固定高度；给了 height_px 时以它为准",
    .radius = "圆角，默认 md",
    .autocomplete = "打字时弹出补全列表（可编辑时默认开）；↑↓ 选、Enter 接受、Esc 关掉，Ctrl+空格总能叫出来",
    .completion = "补全的来源（上下文 → 候选，编辑器按光标前的词筛选排序）；不写时是语言的关键字、内置类型、常量加文档里出现过的词",
    .diagnostics = "诊断（字节范围、严重程度、说明）：画成下划线（错误危险色、警告警示色、其他品牌色），指针停在上面时显示说明",
    .markers = "行号栏的标记：断点（红点）、程序停在的行（箭头，整行警示色浅底）、能运行的行（绿色 ▶，点了弹出运行 / 调试，Result.run_clicked）；给了就能点行号（Result.gutter_clicked，调试器拿来开关断点）",
    .line_changes = "行号栏的版本控制标记（同 IDEA）：新增（editor_vcs_added）、修改（editor_vcs_modified）的行在行号右边一条 3px 的色条，删除的位置是一小段横条（editor_vcs_deleted）；要有行号",
    .tokens = "语义着色（字节范围和颜色令牌，排好、不重叠）：盖在词法高亮上，语言插件把 LSP 的语义标记映射成 code_* 令牌传进来；必须对应这一帧的文字",
    .replace_with = "这一帧把整篇文字换成它（外面改的，如 agent 的修改）：当作一步用户修改，进撤销历史（Ctrl+Z 能撤回）、Result.changed；光标尽量留在原处；只给一帧",
    .hover = "悬停信息：指针停在代码上 0.5 秒后 Result.hover_at 报告那里的字节偏移，语言插件要来信息后按 { at, text } 传回来，显示在那里",
    .signature = "参数信息（同 IDEA 的 Ctrl+P）：签名浮在 at 这一行上面，active 范围（当前参数）加粗、下划线，doc 写在分隔线下面；聚焦时才显示",
    .usages = "光标所在标识符的用法（同 IDEA）：字节范围铺 editor_usage 底色，写入处 editor_usage_write；选中了整词或搜索面板在找时让给同名 / 搜索高亮",
    .actions = "光标处能做的动作（同 IDEA 的 Alt+Enter）：Alt+Enter 报 Result.actions_at，插件按 { at, items } 传回来，光标还在 at 时列表浮在光标下面，↑↓ 选、Enter 或点一项报 Result.action_picked",
};

pub const managed = .{ .body = .{ .a11y = .{ .role, .label, .value_text } } };
pub const Props = ui.PropsOf(@This());

const tf = text_field.recipe;
/// 折叠栏占的宽（CodeMirror 的折叠标记列，13px 时 9.6px）
const fold_em = 0.74;
/// 内容上下的留白（同对面 .cm-content 的 paddingBlock）
const pad_y = 12;

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 外壳：同输入框，改成整块、左右不留内边距（同对面的 styles.root）；等宽 sm、不折行
        .root = blk: {
            var d = tf.base.root;
            d.layout.direction = .column;
            d.layout.align_items = .stretch;
            d.layout.padding = .{};
            d.layout.overflow = .clip;
            d.text.family = .mono;
            d.text.size = .sm;
            d.text.wrap = .off;
            // 编辑器自己的底色和文字色（默认同输入框；编辑器配色方案可以单独换）
            d.look.background = .editor_background;
            d.look.foreground = .code_text;
            break :blk d;
        },
        .body = .{
            .layout = .{ .direction = .column, .grow = .on, .min_height = .none, .overflow = .scroll },
            .input = .{ .focusable = .on, .cursor = .text },
            .a11y = .{ .role = .textbox },
            .look = .{ .scrollbar = .hover },
        },
        // 至少滚动区宽、长行超出时按内容宽（同 CodeMirror 的 max-content）：行号栏粘在左边时不会被它带走
        .content = .{ .layout = .{ .direction = .row, .align_items = .start, .shrink = .off, .align_self = .start, .min_width = .fill } },
        // 行号栏横向滚动时粘在起始边（同 CodeMirror），不透明的底：代码从它下面过去
        .gutter = .{ .layout = .{ .direction = .column, .shrink = .off }, .look = .{ .foreground = .editor_line_number, .background = .editor_gutter }, .raw = .{ .padding_right_em = fold_em, .sticky_left = true } },
        // 行高 1.5 加上下各 0.05em 是 1.6（同对面）
        .number = .{ .text = .{ .@"align" = .end }, .raw = .{ .min_width_px = 20, .padding_px = .{ 0, 3, 0, 5 }, .padding_y_em = 0.05 } },
        .code = .{ .layout = .{ .direction = .column, .grow = .on, .shrink = .off } },
        .line = .{ .raw = .{ .padding_px = .{ 0, 2, 0, 6 }, .padding_y_em = 0.05 } },
        // 配对的括号：品牌色细框（同对面 .cm-matchingBracket 的 outline）；不铺底色：行是一个文字叶子，底色会盖住字
        .bracket = .{ .layout = .{ .position = .absolute }, .look = .{ .border = .{ .width = .xxs, .color = .accent_border } }, .input = .{ .passthrough = .on }, .a11y = .{ .hidden = .on } },
        // 搜索面板：编辑区下面一条（同 CodeMirror 的 search panel），上边一条边框色的线、浅底；正文字体（不用等宽）
        .search = .{
            .layout = .{ .direction = .column, .gap = .xs, .padding = .{ .x = .sm, .y = .xs }, .shrink = .off },
            .look = .{ .background = .surface_alt, .border = .{ .width = .xxs, .color = .border, .sides = .top } },
            .text = .{ .family = .ui, .size = .sm },
            .a11y = .{ .role = .group },
        },
        .search_row = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs } },
        .search_count = .{ .look = .{ .foreground = .text_muted }, .text = .{ .size = .xs, .tabular = .on }, .raw = .{ .min_width_px = 40 } },
        // 折叠标记：贴着行号栏的结束边（占折叠栏 0.74em），和行一样高、字居中；按下焦点不动（同 CodeMirror 的 foldGutter：⌄ / ›）
        .fold_marker = .{
            .layout = .{ .position = .absolute, .justify = .center, .align_items = .center },
            .look = .{ .foreground = .code_comment },
            .text = .{ .@"align" = .center, .line_height = .none },
            .input = .{ .cursor = .pointer, .focus_on_press = .off },
            .states = .{ .hover = .{ .foreground = .text } },
            .a11y = .{ .hidden = .on },
            .raw = .{ .left_pct = 100, .top_pct = 0, .width_em = fold_em },
        },
        // 折着的行后面的占位：浅底小块写“…”（同对面 .cm-foldPlaceholder），点了展开
        .fold_placeholder = .{
            .layout = .{ .position = .absolute, .padding = .{ .x = .xxs } },
            .look = .{ .background = .fill, .foreground = .text_muted, .radius = .{ .all = .xs }, .border = .{ .width = .xxs, .color = .border_muted } },
            .text = .{ .line_height = .tight },
            .input = .{ .cursor = .pointer, .focus_on_press = .off },
            .raw = .{ .left_pct = 0, .top_pct = 0 },
        },
        // 补全列表：浮层（表面色、细边、圆角、阴影），等宽、一项一行；按在项上焦点留在编辑区（同对面 .cm-tooltip-autocomplete）
        .completion = .{
            .layout = .{ .direction = .column, .padding = .{ .y = .xxs }, .min_width = .none },
            .look = .{ .background = .surface, .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .sm }, .shadow = .md },
            .text = .{ .family = .mono, .size = .sm, .wrap = .off },
            .input = .{ .focus_on_press = .off },
            .a11y = .{ .role = .listbox },
            .raw = .{ .min_width_px = 160, .max_width_px = 480 },
        },
        .completion_item = .{
            .layout = .{ .direction = .row, .align_items = .center, .gap = .md, .padding = .{ .x = .sm } },
            .states = .{ .hover = .{ .background = .fill_hover } },
            .input = .{ .cursor = .pointer, .focus_on_press = .off },
            .a11y = .{ .role = .option },
            .raw = .{ .height_px = 22 },
        },
        // 版本控制标记：贴着行号的结束边（折叠栏的起点），位置和大小按行高算
    .change_marker = .{
        .layout = .{ .position = .absolute },
        .input = .{ .passthrough = .on },
        .a11y = .{ .hidden = .on },
        .raw = .{ .left_pct = 100, .top_pct = 0 },
    },
        // 行号栏的标记：行号左边一列（宽一个行高），尺寸和位置按行高算（见 codeEditor 里画标记的地方）
    .gutter_marker = .{
        .layout = .{ .position = .absolute },
        .input = .{ .passthrough = .on },
        .a11y = .{ .hidden = .on },
        .raw = .{ .left_pct = 0, .top_pct = 0 },
    },
    // 悬停浮层：浮起的表面、折行、最宽 40em，不接收指针（指针一动就消失，同 CodeMirror 的 hoverTooltip）。
    // 排版同 IDEA 的快速文档：高亮的签名、一条分隔线、正文字体的说明、底下是定义所在的文件
    .hover_card = .{
        .layout = .{ .layer = .overlay, .direction = .column, .gap = .xs, .padding = .{ .x = .md, .y = .sm }, .placement = .bottom_start },
        .look = .{ .background = .surface_raised, .foreground = .text, .radius = .{ .all = .md }, .shadow = .md, .border = .{ .width = .xxs, .color = .border } },
        .text = .{ .wrap = .on, .size = .sm },
        .input = .{ .passthrough = .on },
        .a11y = .{ .role = .tooltip },
        .raw = .{ .max_width_em = 40 },
    },
    .completion_label = .{ .layout = .{ .grow = .on }, .text = .{ .truncate = .on }, .input = .{ .follow_parent = .on } },
        .completion_detail = .{ .look = .{ .foreground = .text_muted }, .text = .{ .size = .xs, .truncate = .on }, .input = .{ .follow_parent = .on } },
        // 一行签名：同色的段串成一个段落（同 code_block 的 .code），太长折行
        .hover_code = .{ .layout = .{ .inline_flow = .on, .min_width = .none }, .text = .{ .family = .mono, .wrap = .on } },
        .hover_seg = .{},
        // 分隔线：横贯浮层内边距之间、边框色，上下留一点空
        .hover_rule = .{ .layout = .{ .width = .fill, .margin = .{ .y = .xxs } }, .look = .{ .background = .border }, .raw = .{ .height_px = 1 } },
        .hover_doc = .{ .text = .{ .family = .ui, .wrap = .on } },
        .hover_location = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs, .margin = .{ .top = .xxs } }, .look = .{ .foreground = .text_muted }, .text = .{ .family = .ui, .size = .xs, .truncate = .on } },
        .hover_location_icon = .{ .layout = .{ .width = .xs, .height = .xs, .shrink = .off }, .look = .{ .foreground = .accent_text } },
        // 参数信息：同悬停浮层，浮在调用那一行上面（同 IDEA 的 Parameter Info）
        .signature = .{
            .layout = .{ .layer = .overlay, .direction = .column, .gap = .xs, .padding = .{ .x = .md, .y = .xs }, .placement = .top_start },
            .look = .{ .background = .surface_raised, .foreground = .text, .radius = .{ .all = .md }, .shadow = .md, .border = .{ .width = .xxs, .color = .border } },
            .text = .{ .wrap = .on, .size = .sm },
            .input = .{ .passthrough = .on },
            .a11y = .{ .role = .tooltip },
            .raw = .{ .max_width_em = 60 },
        },
        // 动作列表：同补全列表，正文字体（动作的名字是句子）
        .actions = .{
            .layout = .{ .layer = .overlay, .direction = .column, .padding = .{ .y = .xxs }, .min_width = .none, .placement = .bottom_start },
            .look = .{ .background = .surface, .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .sm }, .shadow = .md },
            .text = .{ .family = .ui, .size = .sm, .wrap = .off },
            .input = .{ .focus_on_press = .off },
            .a11y = .{ .role = .listbox },
            .raw = .{ .min_width_px = 200, .max_width_px = 560 },
        },
    },
    .variants = .{
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
        .invalid = .{ .true = .{ .root = tf.variants.invalid.true.root } },
    },
};

const active_line: ui.KitDiv = .{ .look = .{ .background = .editor_caret_row } };
const active_number: ui.KitDiv = .{ .look = .{ .background = .editor_caret_row, .foreground = .editor_line_number_current } };

/// 光标闪烁：亮 0.53 秒、灭 0.53 秒（同文本框）
const blink = 0.53;
/// 指针停多久算悬停（秒，同 CodeMirror hoverTooltip 的 300～600 ms）
const hover_delay = 0.5;
const current_line: ui.KitDiv = .{ .look = .{ .background = .warning_soft } };
/// 外面换掉整篇文字（agent 的修改）后，改到的行闪一下：品牌色浅底淡入、停 flash_hold 秒、再淡出（颜色过渡 slow，300 ms）
const flash_line: ui.KitDiv = .{ .look = .{ .background = .accent_soft }, .motion = .{ .transition = .colors, .duration = .slow } };
const flash_fade: ui.KitDiv = .{ .look = .{ .background = .transparent }, .motion = .{ .transition = .colors, .duration = .slow } };
const flash_hold = 0.8;
const flash_fade_s = 0.35;
/// 可见行上下多建几行，滚动时不闪
const overscan = 2;

/// 句柄上的操作：等到下一帧开头再做（这一帧的节点借着文字）
const Op = union(enum) { goto: [2]usize, undo, redo, insert: []u8, find: i2, replace_one, replace_all, accept: usize };

/// 补全列表一次显示几项（更多的随选中项往下滚）、最多留几个候选
const completion_rows = 8;
const completion_max = 50;

/// 跨帧：光标和选区、撤销历史、上一帧的各个 id、建了哪些行、量到的行高、缓存的高亮
pub const State = struct {
    edit: ui.text_edit.Edit = .{},
    history: ui.text_edit.History = .{},
    active_at: f64 = 0,
    focused: bool = false,
    body: u64 = 0,
    gutter: u64 = 0,
    /// 上一帧建了的行：第一行的序号和每行叶子的 id（点击按 x 定位、横向滚到光标处用）
    first: usize = 0,
    line_ids: std.ArrayList(u64) = .empty,
    /// 和 line_ids 对应：那一行的字节数和格数（量一格的宽用）、是第几行（折叠后建了的行不连续）
    line_meta: std.ArrayList([2]u32) = .empty,
    line_of: std.ArrayList(u32) = .empty,
    /// 上一帧行号栏里第一个、最后一个行号的 id 和行数：量行号栏的行距（标记按它摆）
    num_first: u64 = 0,
    num_last: u64 = 0,
    num_rows: usize = 0,
    /// 上一帧指针在行号栏上：展开着的折叠标记只在这时显示（同 IDEA）
    gutter_hover: bool = false,
    /// 折叠：折着的段的起始行（从小到大）；能折叠的段（文字变了才重算）
    folds: std.ArrayList(u32) = .empty,
    fold_ranges: std.ArrayList(FoldRange) = .empty,
    fold_hash: ?u64 = null,
    /// 一行的高（逻辑像素）：按上一帧量的，第一帧估 13 × 1.6
    line_px: f32 = 20.8,
    /// 连续 ↑↓ 时保持的列（等宽的格数，中文两格）
    goal: ?usize = null,
    /// 一格的宽（逻辑像素）：按上一帧画出来的一行量，第一帧估 13 × 0.6
    cell_px: f32 = 7.8,
    /// 最宽的一行有几格（文字变了才重算）：横向滚动范围按它，不按只建了的可见行
    widest: usize = 0,
    widest_hash: ?u64 = null,
    /// 把光标所在的行滚进视野（center：goTo 滚到中间）；纵向当帧做，横向等那一行画过再做
    reveal: enum { none, nearest, center } = .none,
    reveal_x: bool = false,
    pending: std.ArrayList(Op) = .empty,
    /// 高亮缓存：文字和语言的散列、所有行的分段（行内偏移）、每行第一段在哪里
    hl_hash: ?u64 = null,
    runs: std.ArrayList(ui.ColorRun) = .empty,
    run_start: std.ArrayList(u32) = .empty,
    /// 搜索面板：开没开、要找的和替换成的字、区分大小写 / 整词；所有命中的起点（文字和条件变了才重找）
    search_open: bool = false,
    search_focus: bool = false,
    search_query: std.ArrayList(u8) = .empty,
    search_replace: std.ArrayList(u8) = .empty,
    search_case: bool = false,
    search_word: bool = false,
    matches: std.ArrayList(u32) = .empty,
    match_key: ?u64 = null,
    /// 补全列表：开没开、光标前那个词的起点、选中第几项、是不是 Ctrl+空格叫出来的（那时词是空的也开着）
    cmp_open: bool = false,
    cmp_from: u32 = 0,
    cmp_selected: usize = 0,
    cmp_explicit: bool = false,
    /// 这一帧 ↑↓ 要挪的项数（画列表时按候选个数绕着算）、列表显示从第几项开始
    cmp_move: isize = 0,
    cmp_top: usize = 0,
    /// 悬停：指针上次动的位置和时刻、停够久之后指着的字节（动了就是 null）
    hover_point: [2]f32 = .{ -1, -1 },
    hover_since: f64 = 0,
    hover_at: ?u32 = null,
    /// 动作列表：选中第几项、这一帧 ↑↓ 要挪的项数、列表对应的 at（换了就从第一项起）
    act_selected: usize = 0,
    act_move: isize = 0,
    act_at: ?u32 = null,
    /// Ctrl+W 扩大选区前的选区（Ctrl+Shift+W 按原路缩回去）和最后一次扩大的结果：选区被别的操作改了就作废
    extend_stack: std.ArrayList([2]u32) = .empty,
    extend_last: [2]u32 = .{ 0, 0 },
    /// 外面换掉文字时改到的行（从 0 起，含两头）和换的时刻：这些行闪一下
    flash: [2]u32 = .{ 0, 0 },
    flash_at: f64 = -1e9,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.extend_stack.deinit(gpa);
        s.search_query.deinit(gpa);
        s.search_replace.deinit(gpa);
        s.matches.deinit(gpa);
        s.history.deinit(gpa);
        s.line_ids.deinit(gpa);
        s.line_meta.deinit(gpa);
        s.line_of.deinit(gpa);
        s.folds.deinit(gpa);
        s.fold_ranges.deinit(gpa);
        for (s.pending.items) |op| if (op == .insert) gpa.free(op.insert);
        s.pending.deinit(gpa);
        s.runs.deinit(gpa);
        s.run_start.deinit(gpa);
    }

    fn runsOf(s: *const State, line: usize) []const ui.ColorRun {
        if (line + 1 >= s.run_start.items.len) return &.{};
        return s.runs.items[s.run_start.items[line]..s.run_start.items[line + 1]];
    }
};

/// codeEditor 的结果，也是句柄：goTo / undo / redo 在下一帧生效
pub const Result = struct {
    g: *Gui,
    state: *State,
    id: u64,
    /// 这一帧文字改了
    changed: bool,
    focused: bool,
    /// 一共几行；光标在第几行、第几列（都从 1 起，列按码点数）
    lines: usize,
    line: usize,
    column: usize,
    /// 指针在代码上停了 0.5 秒：那里的字节偏移（语言插件按它要悬停信息，给 Own.hover）；动了是 null
    hover_at: ?u32 = null,
    /// 这一帧要跳到定义（F12、Ctrl+点击）：那里的字节偏移
    definition_at: ?u32 = null,
    /// 这一帧点了第几行的行号（从 0 起；给了 markers 时才有，调试器拿来开关断点）
    gutter_clicked: ?u32 = null,
    /// 这一帧在运行标记的菜单里选了运行 / 调试
    run_clicked: ?RunClick = null,
    /// 这一帧按了 Alt+Enter：光标的字节偏移（语言插件按它要动作，给 Own.actions）
    actions_at: ?u32 = null,
    /// 这一帧在动作列表里选了第几项（Own.actions.items 的下标）
    action_picked: ?usize = null,
    /// 这一帧按了 Esc，而要关的是语言插件给的浮层（参数信息、动作列表、钉住的快速文档）：插件把它们清掉
    dismissed: bool = false,

    /// 光标移到第 line 行第 column 列（都从 1 起，超出时取最近的）、滚到中间并聚焦
    pub fn goTo(r: Result, line: usize, column: usize) void {
        r.push(.{ .goto = .{ line, column } });
    }
    /// 撤销一步（外面的“撤销”按钮）
    pub fn undo(r: Result) void {
        r.push(.undo);
    }
    pub fn redo(r: Result) void {
        r.push(.redo);
    }
    /// 在光标处插入一段（有选区时替换它）并聚焦，当作用户的修改：进撤销历史、这一帧 changed（同对面的 edit）
    pub fn insert(r: Result, s: []const u8) void {
        r.push(.{ .insert = r.g.gpa().dupe(u8, s) catch @panic("OOM") });
    }
    /// 还有没有可撤销 / 可重做的（按钮的不可用状态）
    pub fn canUndo(r: Result) bool {
        return r.state.history.undo_stack.items.len > 0;
    }
    pub fn canRedo(r: Result) bool {
        return r.state.history.redo_stack.items.len > 0;
    }

    fn push(r: Result, op: Op) void {
        r.state.pending.append(r.g.gpa(), op) catch @panic("OOM");
        r.g.core.wakeAt(r.g.input().time);
    }
};

fn readonlyKey(p: ui.text_edit.Press) bool {
    return switch (p.key) {
        .left, .right, .up, .down, .home, .end, .select_all, .copy => true,
        else => false,
    };
}

pub fn codeEditor(g: *Gui, label: []const u8, text: *std.ArrayList(u8), o: Props) Result {
    var m = g.resolve(@This(), o);
    const disabled, const readonly = field_mod.inherit(g, &m);
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    el.setDisabled(disabled);
    if ((m.fill orelse false) and m.height_px == null)
        el.patchRoot(&.{ .layout = .{ .grow = .on, .min_height = .none } })
    else
        el.patchRoot(&.{ .raw = .{ .height_px = m.height_px orelse 320 } });
    const s = g.state(State, el.id() ^ 0xC0DE_ED00, .{});
    const in = g.input();
    const now = in.time;
    const gpa = g.gpa();
    const arena = g.core.arena();
    const scale = g.core.media.scale;
    const editable = !disabled and !readonly;
    const focused = in.focused == s.body and s.body != 0 and !disabled;
    const lang = m.lang orelse .typescript;
    const source: Completion = m.completion orelse .{ .source = defaultSource };
    const autocomplete = editable and (m.autocomplete orelse true);
    var changed = false;
    s.edit.alignToText(text.items);
    if (!focused or in.press_started) s.history.last_typing = -1;
    if (focused and !s.focused) s.active_at = now;
    // 行高按上一帧画出来的一行量（字号跟主题和上下文）
    if (s.line_ids.items.len > 0) if (g.core.lastRect(s.line_ids.items[0])) |r| if (r[3] > 0) {
        s.line_px = r[3] / scale;
    };
    const lh = s.line_px;
    // 行号栏的行距：按上一帧第一个和最后一个行号量。标记按它摆才和行号对齐（代码行的高 lh 和排版后的行距会差零点几像素，
    // 按 lh 摆时越往下偏得越多，一屏底下差到小半行）
    var pitch = lh;
    if (s.num_rows > 1) if (g.core.lastRect(s.num_first)) |r0| if (g.core.lastRect(s.num_last)) |r1| {
        const p = (r1[1] - r0[1]) / scale / @as(f32, @floatFromInt(s.num_rows - 1));
        if (p > 0) pitch = p;
    };
    // 一格的宽：按上一帧画出来的一行量（两端光标位置之差 ÷ 格数）
    for (s.line_ids.items, s.line_meta.items) |lid, meta| {
        if (meta[1] == 0) continue;
        const c0 = g.core.caretRect(lid, 0) orelse continue;
        const c1 = g.core.caretRect(lid, meta[0]) orelse continue;
        if (c1[0] <= c0[0]) continue;
        s.cell_px = (c1[0] - c0[0]) / scale / @as(f32, @floatFromInt(meta[1]));
        break;
    }
    var starts = lineStarts(arena, text.items);
    refreshFolds(s, gpa, arena, text.items);
    var rows = visibleRows(arena, s, starts, lineOf(starts, s.edit.caret));

    // 外面换掉的整篇文字：一步可撤销的修改，光标留在原来的字节位置（超出就到末尾）
    if (m.replace_with) |new| if (!std.mem.eql(u8, new, text.items)) {
        const before = arena.dupe(u8, text.items) catch @panic("OOM");
        const before_edit = s.edit;
        text.clearRetainingCapacity();
        text.appendSlice(gpa, new) catch @panic("OOM");
        s.edit.collapse(@intCast(@min(s.edit.caret, text.items.len)));
        s.edit.alignToText(text.items);
        s.history.record(gpa, before, before_edit, s.edit.caret, false, now) catch @panic("OOM");
        changed = true;
        starts = lineStarts(arena, text.items);
        refreshFolds(s, gpa, arena, text.items);
        rows = visibleRows(arena, s, starts, lineOf(starts, s.edit.caret));
        s.flash = changedLines(before, text.items, starts);
        s.flash_at = now;
    };
    // 句柄上一帧留下的操作
    for (s.pending.items) |op| switch (op) {
        .goto => |p| {
            const li = std.math.clamp(p[0], 1, starts.len) - 1;
            const ls = starts[li];
            const line_text = text.items[ls..lineEnd(starts, text.items, li)];
            s.edit.collapse(@intCast(ls + byteOfColumn(line_text, p[1] -| 1)));
            s.goal = null;
            s.reveal = .center;
            s.active_at = now;
            if (s.body != 0) g.core.requestFocus(s.body);
        },
        .undo, .redo => if (editable) {
            const did = (if (op == .undo) s.history.undo(gpa, text, &s.edit) else s.history.redo(gpa, text, &s.edit)) catch @panic("OOM");
            if (did) {
                changed = true;
                s.reveal = .nearest;
                starts = lineStarts(arena, text.items);
            }
        },
        .insert => |ins| {
            defer gpa.free(ins);
            if (!editable) continue;
            const before = arena.dupe(u8, text.items) catch @panic("OOM");
            const before_edit = s.edit;
            const res = ui.text_edit.applyWith(&s.edit, gpa, arena, text, &.{}, ins, "", .{ .multiline = true }) catch @panic("OOM");
            if (res.changed) {
                s.history.record(gpa, before, before_edit, s.edit.caret, false, now) catch @panic("OOM");
                changed = true;
                starts = lineStarts(arena, text.items);
            }
            s.reveal = .nearest;
            s.active_at = now;
            if (s.body != 0) g.core.requestFocus(s.body);
        },
        // 搜索面板：到下一个 / 上一个命中（选中它、滚进视野），替换当前选中的命中再到下一个，全部替换（各算一步撤销）
        .find => |dir| {
            refreshMatches(s, gpa, text.items);
            if (pickMatch(s, dir)) |at| selectMatch(s, at, now);
        },
        .replace_one => if (editable) {
            refreshMatches(s, gpa, text.items);
            const q = s.search_query.items.len;
            const lo = s.edit.start();
            if (q > 0 and s.edit.end() - lo == q and std.mem.findScalar(u32, s.matches.items, lo) != null) {
                const before = arena.dupe(u8, text.items) catch @panic("OOM");
                const before_edit = s.edit;
                text.replaceRange(gpa, lo, q, s.search_replace.items) catch @panic("OOM");
                s.edit.collapse(@intCast(lo + s.search_replace.items.len));
                s.history.record(gpa, before, before_edit, s.edit.caret, false, now) catch @panic("OOM");
                changed = true;
                starts = lineStarts(arena, text.items);
                refreshMatches(s, gpa, text.items);
            }
            if (pickMatch(s, 1)) |at| selectMatch(s, at, now);
        },
        // 点了补全列表里的一项
        .accept => |k| if (editable and s.cmp_open) {
            const items = candidates(arena, s, source, text.items, s.edit.caret, lang);
            if (k < items.len) {
                acceptCompletion(gpa, arena, s, text, items[k], now);
                changed = true;
                starts = lineStarts(arena, text.items);
            }
        },
        .replace_all => if (editable) {
            refreshMatches(s, gpa, text.items);
            if (s.matches.items.len > 0) {
                const before = arena.dupe(u8, text.items) catch @panic("OOM");
                const before_edit = s.edit;
                const q = s.search_query.items.len;
                var out: std.ArrayList(u8) = .empty;
                var from: usize = 0;
                for (s.matches.items) |at| {
                    out.appendSlice(arena, before[from..at]) catch @panic("OOM");
                    out.appendSlice(arena, s.search_replace.items) catch @panic("OOM");
                    from = at + q;
                }
                out.appendSlice(arena, before[from..]) catch @panic("OOM");
                text.replaceRange(gpa, 0, text.items.len, out.items) catch @panic("OOM");
                s.edit.collapse(@intCast(@min(s.edit.caret, text.items.len)));
                s.history.record(gpa, before, before_edit, s.edit.caret, false, now) catch @panic("OOM");
                changed = true;
                starts = lineStarts(arena, text.items);
            }
        },
    };
    s.pending.clearRetainingCapacity();

    // 点在编辑区上：按 y 选行、按那一行上一帧的字符位置选列；按着拖动扩展选区（拖出上下边时滚过去）
    var definition_at: ?u32 = null;
    var gutter_clicked: ?u32 = null;
    var run_clicked: ?RunClick = null;
    if (s.body != 0 and in.pressed == s.body and !disabled) if (pointerByte(g, s, starts, rows, text.items, lh, in.pointer)) |hit| {
        const idx = hit.at;
        const ls = starts[hit.line];
        const le = lineEnd(starts, text.items, hit.line);
        // Ctrl+点击：跳到定义（语言插件按 Result.definition_at 去问）
        if (in.press_started and in.ctrl) definition_at = idx;
        if (in.press_started) {
            if (in.shift) s.edit.caret = idx else switch (in.click_count) {
                2 => {
                    const w = ui.text_edit.wordAt(text.items, idx);
                    s.edit.anchor = w[0];
                    s.edit.caret = w[1];
                },
                3 => {
                    s.edit.anchor = ls;
                    s.edit.caret = @intCast(if (le < text.items.len) le + 1 else le);
                },
                else => s.edit.collapse(idx),
            }
        } else if (in.click_count == 1) s.edit.caret = idx;
        s.active_at = now;
        s.goal = null;
        s.reveal = .nearest;
    };
    // F12：跳到光标处的定义
    if (focused and g.core.hotkey(.{ .key = ui.Hotkey.f(12) })) definition_at = s.edit.caret;

    // 指针停在代码上 0.5 秒：报告那里的字节（语言插件按它要悬停信息）；动了、按下了就重来
    if (s.body != 0 and in.hovered == s.body and !in.press_started and in.pressed == 0) {
        const moved = @abs(in.pointer[0] - s.hover_point[0]) > 2 * scale or @abs(in.pointer[1] - s.hover_point[1]) > 2 * scale;
        if (moved) {
            s.hover_point = in.pointer;
            s.hover_since = now;
            s.hover_at = null;
        }
        if (s.hover_at == null) {
            if (now - s.hover_since >= hover_delay) {
                if (pointerByte(g, s, starts, rows, text.items, lh, in.pointer)) |hit| s.hover_at = hit.at;
            } else g.core.wakeAt(s.hover_since + hover_delay);
        }
    } else {
        s.hover_at = null;
        s.hover_point = .{ -1, -1 };
    }

    // Ctrl+F：打开搜索面板、焦点到查找框（选区在一行里时拿它当要找的字，同 CodeMirror）
    if (focused and g.core.hotkey(.{ .key = 'F', .ctrl = true })) {
        const sel = text.items[s.edit.start()..s.edit.end()];
        if (sel.len > 0 and std.mem.findScalar(u8, sel, '\n') == null) {
            s.search_query.clearRetainingCapacity();
            s.search_query.appendSlice(gpa, sel) catch @panic("OOM");
        }
        s.search_open = true;
        s.search_focus = true;
        g.core.wakeAt(now);
    }
    // Ctrl+/：切换行注释（同 IDEA 的 Comment with Line Comment）
    if (focused and editable) if (lineComment(lang)) |prefix| if (g.core.hotkey(.{ .key = '/', .ctrl = true })) {
        const before = arena.dupe(u8, text.items) catch @panic("OOM");
        const before_edit = s.edit;
        toggleComment(gpa, arena, text, &s.edit, prefix) catch @panic("OOM");
        s.history.record(gpa, before, before_edit, s.edit.caret, false, now) catch @panic("OOM");
        changed = true;
        starts = lineStarts(arena, text.items);
        s.goal = null;
        s.active_at = now;
        s.reveal = .nearest;
    };
    // 行编辑（IDEA 的 Windows 默认键位）：Ctrl+D 复制、Ctrl+Y 删行、Ctrl+Shift+J 合并行、Ctrl+Shift+U 切换大小写
    if (focused and editable) {
        const op: ?LineOp = if (g.core.hotkey(.{ .key = 'D', .ctrl = true }))
            .duplicate
        else if (g.core.hotkey(.{ .key = 'Y', .ctrl = true }))
            .delete_line
        else if (g.core.hotkey(.{ .key = 'J', .ctrl = true, .shift = true }))
            .join
        else if (g.core.hotkey(.{ .key = 'U', .ctrl = true, .shift = true }))
            .toggle_case
        else
            null;
        if (op) |line_op| {
            runLineOp(g, s, text, line_op, lang, now);
            changed = true;
            starts = lineStarts(arena, text.items);
        }
    }
    // Ctrl+W 扩大选区、Ctrl+Shift+W 按原路缩回去（只读时也能用）
    if (focused) {
        const cur: [2]u32 = .{ s.edit.start(), s.edit.end() };
        if (s.extend_stack.items.len > 0 and !std.mem.eql(u32, &cur, &s.extend_last)) s.extend_stack.clearRetainingCapacity();
        if (g.core.hotkey(.{ .key = 'W', .ctrl = true })) if (extendRange(text.items, cur[0], cur[1])) |r| {
            s.extend_stack.append(gpa, cur) catch @panic("OOM");
            s.edit.anchor = r[0];
            s.edit.caret = r[1];
            s.extend_last = r;
            s.reveal = .nearest;
        };
        if (g.core.hotkey(.{ .key = 'W', .ctrl = true, .shift = true })) if (s.extend_stack.pop()) |prev| {
            s.edit.anchor = prev[0];
            s.edit.caret = prev[1];
            s.extend_last = prev;
            s.reveal = .nearest;
        };
    }
    // 折叠 / 展开光标所在的段：IDEA 的 Ctrl+- / Ctrl+=，CodeMirror 的 Ctrl+Shift+[ / ]
    if (focused) {
        const fold = g.core.hotkey(.{ .key = '-', .ctrl = true }) or g.core.hotkey(.{ .key = '[', .ctrl = true, .shift = true });
        const unfold = g.core.hotkey(.{ .key = '=', .ctrl = true }) or g.core.hotkey(.{ .key = ']', .ctrl = true, .shift = true });
        if (fold or unfold) {
            refreshFolds(s, gpa, arena, text.items);
            const li: u32 = @intCast(lineOf(starts, s.edit.caret));
            if (foldTarget(s, li, unfold)) |r| {
                // 折起来时光标在藏掉的行里就移到起始行的行尾（不然下面算可见行时又放开了）
                if (fold and li > r.start and li < r.end) s.edit.collapse(lineEnd(starts, text.items, r.start));
                toggleFold(s, gpa, r.start);
                s.reveal = .nearest;
            }
        }
    }
    // 动作列表（Alt+Enter 要来的）：光标还在要时的位置就开着；换了一份从第一项起
    const act_open = focused and !s.cmp_open and if (m.actions) |ac| ac.at == s.edit.caret and !s.edit.hasSelection() else false;
    if (m.actions) |ac| if (s.act_at == null or s.act_at.? != ac.at) {
        s.act_at = ac.at;
        s.act_selected = 0;
    };
    var actions_at: ?u32 = null;
    var action_picked: ?usize = null;
    if (focused) {
        const keys = arena.alloc(ui.text_edit.Press, in.edits.len) catch @panic("OOM");
        var n: usize = 0;
        for (in.edits) |p| {
            if (!(editable or readonlyKey(p))) continue;
            // 动作列表、补全列表开着时 ↑↓ 换选中项，不动光标
            if (act_open and (p.key == .up or p.key == .down) and !p.shift) {
                s.act_move += if (p.key == .up) -1 else 1;
                continue;
            }
            if (s.cmp_open and (p.key == .up or p.key == .down) and !p.shift) {
                s.cmp_move += if (p.key == .up) -1 else 1;
                continue;
            }
            switch (p.key) {
                .up, .down => {
                    // Alt+Shift+↑↓：把盖到的行上移 / 下移一行（IDEA 的 Move Line Up / Down）
                    if (p.shift and in.alt) {
                        if (editable) {
                            runLineOp(g, s, text, if (p.key == .up) .move_up else .move_down, lang, now);
                            changed = true;
                            starts = lineStarts(arena, text.items);
                            rows = visibleRows(arena, s, starts, lineOf(starts, s.edit.caret));
                        }
                        continue;
                    }
                    moveLines(s, text.items, starts, rows, if (p.key == .up) -1 else 1, p.shift);
                    continue;
                },
                // Home：先到缩进后的第一个字符，已经在那里就到行首；End 到行尾；带 Ctrl 是整篇的开头 / 末尾
                .home, .end => {
                    const li = lineOf(starts, s.edit.caret);
                    const ls = starts[li];
                    const le = lineEnd(starts, text.items, li);
                    const indent: u32 = @intCast(ls + leadingSpace(text.items[ls..le]).len);
                    s.edit.caret = if (p.word)
                        (if (p.key == .home) 0 else @intCast(text.items.len))
                    else if (p.key == .end)
                        @intCast(le)
                    else if (s.edit.caret != indent) indent else @intCast(ls);
                    if (!p.shift) s.edit.anchor = s.edit.caret;
                    s.goal = null;
                    s.active_at = now;
                    s.reveal = .nearest;
                    continue;
                },
                .undo, .redo => continue,
                // Ctrl+Alt+← / → 是 IDE 的后退 / 前进（同 IDEA），带 Alt 的左右键不移光标
                .left, .right => if (in.alt) continue,
                else => {},
            }
            s.goal = null;
            keys[n] = p;
            n += 1;
        }
        // PageUp / PageDown：翻一屏（按上一帧的视口高）
        if (in.page != 0) {
            const view = if (g.core.lastRect(s.body)) |r| r[3] / scale else m.height_px orelse 320;
            const per: isize = @max(1, @as(isize, @intFromFloat(view / lh)) - 1);
            moveLines(s, text.items, starts, rows, per * in.page, in.shift);
        }
        // 重做只认 Ctrl+Shift+Z（带 shift）：Ctrl+Y 在这里是删行（同 IDEA）
        if (editable) for (in.edits) |p| if (p.key == .undo or (p.key == .redo and p.shift)) {
            const did = (if (p.key == .undo) s.history.undo(gpa, text, &s.edit) else s.history.redo(gpa, text, &s.edit)) catch @panic("OOM");
            if (did) {
                changed = true;
                s.active_at = now;
                s.reveal = .nearest;
            }
        };
        // 补全列表开着时 Enter 接受选中的一项（不换行，同对面 completionKeymap）
        var enter = in.enter;
        // Alt+Enter：要光标处能做的动作（同 IDEA，不换行）；动作列表开着时 Enter 选中那一项
        if (enter and in.alt and !in.ctrl and !in.shift) {
            actions_at = s.edit.caret;
            enter = false;
        }
        if (enter and act_open and !in.ctrl and !in.shift) {
            if (m.actions.?.items.len > 0) action_picked = @min(s.act_selected, m.actions.?.items.len - 1);
            enter = false;
        }
        // Shift+Enter 在这行下面、Ctrl+Alt+Enter 在这行上面另起一行（不管光标在行里哪，同 IDEA）
        if (editable and enter and !s.cmp_open and ((in.shift and !in.ctrl) or (in.ctrl and in.alt))) {
            runLineOp(g, s, text, if (in.shift) .line_after else .line_before, lang, now);
            changed = true;
            starts = lineStarts(arena, text.items);
            enter = false;
        }
        if (editable and enter and !in.ctrl and s.cmp_open) {
            const items = candidates(arena, s, source, text.items, s.edit.caret, lang);
            if (items.len > 0) {
                acceptCompletion(gpa, arena, s, text, items[@min(s.cmp_selected, items.len - 1)], now);
                changed = true;
                starts = lineStarts(arena, text.items);
                enter = false;
            }
        }
        // Enter：换行并沿用本行（光标之前）的缩进；开括号后面多缩进一级，光标在一对括号中间时收尾的另起一行；
        // Zig 的 `\\` 多行字符串里接着写 `\\`（同 ZigBrains 的 EnterInTextBlockHandler）
        var typed: []const u8 = if (editable) in.typed else "";
        var back: usize = 0;
        if (editable and enter and !in.ctrl) {
            const nl = newlineFor(arena, lang, text.items, s.edit.start(), s.edit.end());
            typed = std.mem.concat(arena, u8, &.{ nl.text, typed }) catch @panic("OOM");
            back = nl.back;
        }
        // 括号、引号自动闭合；空的一对里退格两个一起删（同 CodeMirror closeBrackets）
        if (editable and in.paste.len == 0 and !enter and ((n == 0 and typed.len == 1) or (n == 1 and typed.len == 0 and keys[0].key == .backspace and !keys[0].word))) {
            const b0 = arena.dupe(u8, text.items) catch @panic("OOM");
            const e0 = s.edit;
            const did = if (n == 0) autoClose(gpa, text, &s.edit, typed[0]) catch @panic("OOM") else deletePair(text, &s.edit);
            if (did) {
                s.history.record(gpa, b0, e0, s.edit.caret, n == 0, now) catch @panic("OOM");
                changed = true;
                s.active_at = now;
                s.reveal = .nearest;
                typed = "";
                n = 0;
            }
        }
        const before: ?[]const u8 = if (editable and ui.text_edit.mayChange(keys[0..n], typed)) arena.dupe(u8, text.items) catch @panic("OOM") else null;
        const before_edit = s.edit;
        const res = ui.text_edit.applyWith(&s.edit, gpa, arena, text, keys[0..n], typed, if (editable) in.paste else "", .{ .multiline = true }) catch @panic("OOM");
        // 括号中间换行：光标留在中间那行（收尾的已经在下一行）
        if (res.changed and back > 0) s.edit.collapse(@intCast(s.edit.caret - back));
        if (res.changed) if (before) |b| s.history.record(gpa, b, before_edit, s.edit.caret, n == 0 and !enter, now) catch @panic("OOM");
        // 打字时弹出补全：这一帧打进的全是标识符字符；Ctrl+空格总能叫出来（词是空的也开着）
        if (autocomplete) {
            const typed_word = res.changed and typed.len > 0 and allWord(typed);
            const explicit = g.core.hotkey(.{ .key = ' ', .ctrl = true });
            if (typed_word or explicit) {
                const from = wordStart(text.items, s.edit.caret);
                if (!s.cmp_open or from != s.cmp_from) s.cmp_explicit = false;
                s.cmp_open = true;
                s.cmp_from = from;
                s.cmp_selected = 0;
                s.cmp_top = 0;
                if (explicit) s.cmp_explicit = true;
            }
        }
        if (res.moved and !res.changed) s.history.last_typing = -1;
        if (res.copied) |c| g.core.copyText(c);
        if (res.changed) changed = true;
        if (res.changed or res.moved) {
            s.active_at = now;
            s.reveal = .nearest;
        }
    }
    if (editable and in.assign.target == s.body and s.body != 0) {
        if (!std.mem.eql(u8, text.items, in.assign.text)) {
            text.replaceRange(gpa, 0, text.items.len, in.assign.text) catch @panic("OOM");
            s.history.reset(gpa);
        }
        s.edit.collapse(@intCast(text.items.len));
        changed = true;
    }
    // 补全列表关掉：失焦、有了选区、光标走出了那个词（打了空格、点到别处）、词删空了（Ctrl+空格叫出来的不算）
    if (s.cmp_open and (!focused or s.edit.hasSelection() or wordStart(text.items, s.edit.caret) != s.cmp_from or (s.edit.caret == s.cmp_from and !s.cmp_explicit))) s.cmp_open = false;
    // 失焦时收起选区；搜索面板开着时留着（焦点在查找框里，选中的是当前命中，同 CodeMirror）
    if (!focused and s.reveal != .center and !s.search_open) s.edit.anchor = s.edit.caret;
    s.focused = focused;
    if (changed) starts = lineStarts(arena, text.items);
    const caret_line = lineOf(starts, s.edit.caret);
    // 文字变了重算能折叠的段；光标走进藏着的行时放开那一段
    refreshFolds(s, gpa, arena, text.items);
    rows = visibleRows(arena, s, starts, caret_line);

    // 滚到光标：纵向按它是第几个看得见的行算（当帧），横向按那一行上一帧画出来的光标位置（等它画过）
    if (s.reveal != .none and s.body != 0) if (g.core.lastRect(s.body)) |box| {
        const top = (pad_y + @as(f32, @floatFromInt(rows.rowOf(caret_line))) * lh) * scale;
        const h = lh * scale;
        const off = g.core.scrollOffset(s.body)[1];
        const target: ?f32 = switch (s.reveal) {
            .center => top - (box[3] - h) / 2,
            .nearest => if (top - pad_y * scale < off) top - pad_y * scale else if (top + h + pad_y * scale > off + box[3]) top + h + pad_y * scale - box[3] else null,
            .none => null,
        };
        if (target) |t| g.core.scrollTo(s.body, 1, @max(0, t));
        s.reveal = .none;
        s.reveal_x = true;
    };
    if (s.reveal_x and s.reveal == .none and s.body != 0) {
        const cr = if (builtIndex(s, caret_line)) |b| g.core.caretRect(s.line_ids.items[b], s.edit.caret - starts[caret_line]) else null;
        if (cr) |c| {
            // 看得见的代码区：滚动区去掉粘在左边的行号栏
            if (g.core.lastRect(s.body)) |box| {
                const gutter_w = if (s.gutter != 0) (if (g.core.lastRect(s.gutter)) |r| r[2] else 0) else 0;
                const left = box[0] + gutter_w;
                const pad = 8 * scale;
                if (c[0] < left + pad) g.core.scrollBy(s.body, c[0] - left - pad, 0) else if (c[0] > box[0] + box[2] - pad) g.core.scrollBy(s.body, c[0] - (box[0] + box[2] - pad), 0);
            }
            s.reveal_x = false;
        } else g.core.wakeAt(now);
    }

    // ─── 节点 ───
    // 这一帧编辑器自己改了文字（打字、Ctrl+/、replace_with）：语言插件给的语义着色和诊断是对着改之前的文字算的，这一帧不用
    refreshHighlight(s, gpa, arena, text.items, starts, m.lang orelse .typescript, if (changed) &.{} else m.tokens orelse &.{});
    const diagnostics: ?[]const Diagnostic = if (changed) null else m.diagnostics;
    const count = rows.count();
    const view = if (s.body != 0) (if (g.core.lastRect(s.body)) |r| r[3] / scale else m.height_px orelse 320) else m.height_px orelse 320;
    const off = if (s.body != 0) g.core.scrollOffset(s.body)[1] / scale else 0;
    const first: usize = @min(count, @as(usize, @intFromFloat(@max(0, @floor((off - pad_y) / lh)))) -| overscan);
    const stop: usize = @min(count, @as(usize, @intFromFloat(@max(0, @ceil((off + view - pad_y) / lh)))) + overscan);

    // 搜索面板开着时可见行里的命中铺高亮（同对面 .cm-searchMatch）
    if (s.search_open) refreshMatches(s, gpa, text.items);
    {
    _ = g.core.key(0xB0D7);
    const body = el.child(.body, "");
    defer body.close();
    var patch: ui.KitDiv = .{ .a11y = .{ .label = label, .value_text = text.items } };
    field_mod.stateOf(g).describe(&patch, m.invalid);
    body.patchRoot(&patch);
    body.setDisabled(disabled);
    body.node().value_writable = editable;
    s.body = body.id();
    const content = el.child(.content, "");
    defer content.close();
    // 看不见的行用上下内边距占位
    const fl: f32 = @floatFromInt(first);
    const rest: f32 = @floatFromInt(count - stop);
    content.patchRoot(&.{ .raw = .{ .padding_px = .{ pad_y + fl * lh, 0, pad_y + rest * lh, 0 } } });
    s.gutter = 0;
    if (m.line_numbers orelse true) {
        _ = g.core.key(0x6077);
        const gutter = el.child(.gutter, "");
        defer gutter.close();
        s.gutter = gutter.id();
        // 有标记（调试）时：行号栏左边留出标记的位置，行号能点（开关断点）
        const markers = m.markers;
        if (markers != null) gutter.patchRoot(&.{ .raw = .{ .padding_px = .{ 0, 0, 0, lh } } });
        // 行号按最大的位数左补空格（等宽）：滚动时栏宽不跟着可见行变
        const digits = std.fmt.count("{d}", .{starts.len});
        for (first..stop) |k| {
            const i = rows.line(k);
            _ = g.core.key(i);
            const num = arena.alloc(u8, digits) catch @panic("OOM");
            @memset(num, ' ');
            const d = std.mem.print(num[digits - std.fmt.count("{d}", .{i + 1}) ..], "{d}", .{i + 1}) catch unreachable;
            _ = d;
            var np: ui.KitDiv = if (i == caret_line) active_number else .{};
            if (markers != null) np.input = .{ .cursor = .pointer, .focus_on_press = .off };
            const nid = gutter.leafId(.number, num, &np);
            if (k == first) s.num_first = nid;
            s.num_last = nid;
            if (markers != null and in.clicked == nid) gutter_clicked = @intCast(i);
        }
        s.num_rows = stop - first;
        // 标记（同 IntelliJ IDEA）：断点是实心红圆（行高的 0.6），程序停在的行是警示色的箭头（行高的 0.8，和断点在同一行时叠在它上面），
        // 都在标记列里居中
        if (markers) |list| for (first..stop) |k| {
            const i: u32 = @intCast(rows.line(k));
            const top = @as(f32, @floatFromInt(k - first)) * pitch;
            // 运行标记：同一行没有断点和箭头时画，点了弹出“运行 / 调试”
            var has: [3]bool = .{ false, false, false };
            for (list) |mk| if (mk.line == i) {
                has[@intFromEnum(mk.kind)] = true;
            };
            if (has[@intFromEnum(Marker.Kind.run)] and !has[@intFromEnum(Marker.Kind.breakpoint)] and !has[@intFromEnum(Marker.Kind.current)]) {
                _ = g.core.key(0x3A4C_0000_0000 + @as(u64, i) * 3 + @intFromEnum(Marker.Kind.run));
                const size = lh * 0.6;
                // 实心的绿色三角（同 IDEA 的运行标记）
                const rid = gutter.vectorLeafId(.gutter_marker, &kit.lucide.play, &.{
                    .look = .{ .foreground = .success },
                    .input = .{ .passthrough = .off, .cursor = .pointer, .focus_on_press = .off },
                    .raw = .{ .translate_px = .{ (lh - size) / 2, top + (pitch - size) / 2 }, .width_px = size, .height_px = size, .fill_vector = true },
                });
                if (g.menu(.{ .id = rid, .clicked = in.clicked == rid }, .{})) |menu| {
                    defer menu.end();
                    if (menu.item("运行", .{ .icon = &kit.lucide.play })) run_clicked = .{ .line = i, .debug = false };
                    if (menu.item("调试", .{ .icon = &kit.lucide.bug })) run_clicked = .{ .line = i, .debug = true };
                }
            }
            for ([_]Marker.Kind{ .breakpoint, .current }) |kind| for (list) |mk| if (mk.line == i and mk.kind == kind) {
                _ = g.core.key(0x3A4C_0000_0000 + @as(u64, i) * 3 + @intFromEnum(mk.kind));
                const size = lh * @as(f32, if (kind == .breakpoint) 0.6 else 0.8);
                const at: [2]f32 = .{ (lh - size) / 2, top + (pitch - size) / 2 };
                if (kind == .breakpoint) {
                    gutter.leafWith(.gutter_marker, "", &.{ .look = .{ .background = .danger, .radius = .{ .all = .full } }, .raw = .{ .translate_px = at, .width_px = size, .height_px = size } });
                } else {
                    gutter.vectorLeaf(.gutter_marker, &kit.lucide.arrow_right, &.{ .look = .{ .foreground = .warning }, .raw = .{ .translate_px = at, .width_px = size, .height_px = size } });
                }
                break;
            };
        };
        // 版本控制标记（同 IDEA）：新增 / 修改的行一条 3px 的色条，删除的位置在下一行顶上一小段横条
        if (m.line_changes) |changes| for (first..stop) |k| {
            const i: u32 = @intCast(rows.line(k));
            const top = @as(f32, @floatFromInt(k - first)) * pitch;
            for (changes) |ch| {
                const hit = if (ch.kind == .deleted) ch.line == i else i >= ch.line and i < ch.line + ch.count;
                if (!hit) continue;
                _ = g.core.key(0xC4A6_0000_0000 + @as(u64, i));
                const d: ui.KitDiv = switch (ch.kind) {
                    .added => .{ .look = .{ .background = .editor_vcs_added }, .raw = .{ .translate_px = .{ 1, top }, .width_px = 3, .height_px = pitch } },
                    .modified => .{ .look = .{ .background = .editor_vcs_modified }, .raw = .{ .translate_px = .{ 1, top }, .width_px = 3, .height_px = pitch } },
                    .deleted => .{ .look = .{ .background = .editor_vcs_deleted }, .raw = .{ .translate_px = .{ 0, top - 1.5 }, .width_px = 8, .height_px = 3 } },
                };
                gutter.leafWith(.change_marker, "", &d);
                break;
            }
        };
        // 折叠标记（同 IDEA 新界面）：矢量的 ⌄（展开着）/ ›（折着），在行号和代码之间的折叠栏里、行里竖直居中，点了切换。
        // 折着的一直显示；展开着的只在指针停在行号栏上时显示（按上一帧：这一帧标记还没建，指针正好在标记上时问不出来）
        const w = fold_em * lh / 1.6;
        for (first..stop) |k| {
            const i: u32 = @intCast(rows.line(k));
            const r = rangeAt(s, i) orelse continue;
            const closed = folded(s, i);
            if (!closed and !s.gutter_hover) continue;
            _ = g.core.key(0xF01D_0000_0000 + @as(u64, i));
            const mid = gutter.vectorLeafId(.fold_marker, if (closed) &kit.lucide.chevron_right else &kit.lucide.chevron_down, &.{ .raw = .{ .translate_px = .{ -w, @as(f32, @floatFromInt(k - first)) * pitch + (pitch - w) / 2 }, .width_px = w, .height_px = w } });
            if (in.clicked == mid) foldToggle(g, s, text.items, starts, r);
        }
        const hover = gutter.hoverWithin();
        if (hover != s.gutter_hover) {
            s.gutter_hover = hover;
            g.core.wakeAt(now);
        }
    }
    {
        _ = g.core.key(0xC0DE);
        // 横向滚动范围按整篇最宽的一行（只建了可见行，按它们算会跟着滚动跳）；文字变了才重算
        const th = std.hash.Wyhash.hash(0x31DE, text.items);
        if (s.widest_hash != th) {
            s.widest = 0;
            for (0..count) |i| s.widest = @max(s.widest, cells(text.items[starts[i]..lineEnd(starts, text.items, i)]));
            s.widest_hash = th;
        }
        const code = el.childWith(.code, "", &.{ .raw = .{ .min_width_px = @as(f32, @floatFromInt(s.widest)) * s.cell_px + 8 } });
        defer code.close();
        s.first = first;
        s.line_ids.clearRetainingCapacity();
        s.line_meta.clearRetainingCapacity();
        s.line_of.clearRetainingCapacity();
        const lo = s.edit.start();
        const hi = s.edit.end();
        const phase = @mod(now - s.active_at, 2 * blink);
        // 选中的是一个完整的词：可见行里同名的词铺高亮底色（同对面 highlightSelectionMatches）
        const word = selectedWord(text.items, lo, hi);
        for (first..stop) |k| {
            const i = rows.line(k);
            const ls = starts[i];
            const le = lineEnd(starts, text.items, i);
            _ = g.core.key(i);
            const stopped = if (m.markers) |list| for (list) |mk| {
                if (mk.kind == .current and mk.line == i) break true;
            } else false else false;
            const flashing = i >= s.flash[0] and i <= s.flash[1];
            const since = now - s.flash_at;
            const look: ?*const ui.KitDiv = if (stopped) &current_line else if (flashing and since < flash_hold) &flash_line else if (flashing and since < flash_hold + flash_fade_s) &flash_fade else if (i == caret_line) &active_line else null;
            const id = code.leafId(.line, text.items[ls..le], look);
            s.line_ids.append(gpa, id) catch @panic("OOM");
            s.line_of.append(gpa, @intCast(i)) catch @panic("OOM");
            // 只拿纯 ASCII 的行量格宽（中文在回退字体里未必正好两格）：其余的格数记 0
            const line_text = text.items[ls..le];
            const ascii = for (line_text) |c| {
                if (c >= 0x80) break false;
            } else true;
            s.line_meta.append(gpa, .{ le - ls, if (ascii) @intCast(line_text.len) else 0 }) catch @panic("OOM");
            // 光标只在它那一行；选区按行切成各行里的一段
            var mark: ui.EditMark = .{ .caret = 0, .anchor = 0, .runs = s.runsOf(i) };
            if (i == caret_line) {
                mark.caret = s.edit.caret - ls;
                mark.anchor = std.math.clamp(s.edit.anchor, ls, le) - ls;
                mark.caret_visible = focused and phase < blink;
                // 输入法正在组的字画在光标处（焦点在编辑区上，不在行叶子上）
                if (focused) mark.preedit = in.preedit;
            } else if (hi > lo and hi > ls and lo <= le) {
                mark.anchor = @max(lo, ls) - ls;
                mark.caret = @min(hi, le) - ls;
            }
            // 多行选区盖住了这一行的换行：底色铺到行的右边（同 CodeMirror）
            mark.select_eol = hi > lo and lo <= le and hi > le and le < text.items.len;
            // 搜索面板有要找的字时只铺搜索命中（同名高亮是同一种底色，叠在一起不对）
            if (s.search_open and s.search_query.items.len > 0)
                mark.marks = searchMarks(arena, s, ls, le, &.{})
            else if (word) |w|
                mark.marks = wordMatches(arena, text.items[ls..le], w)
            else if (!changed) if (m.usages) |us| {
                mark.marks = usageMarks(arena, us, text.items, ls, le);
            };
            if (diagnostics) |ds| mark.marks = diagnosticMarks(arena, ds, text.items, ls, le, mark.marks);
            g.core.nodes.items[g.core.nodes.items.len - 1].edit = mark;
        }
        // 折着的行后面放“…”占位（按等宽格数算 x），点了展开
        for (first..stop) |k| {
            const i: u32 = @intCast(rows.line(k));
            if (!folded(s, i)) continue;
            const r = rangeAt(s, i) orelse continue;
            const x = 6 + @as(f32, @floatFromInt(cells(text.items[starts[i]..lineEnd(starts, text.items, i)]))) * s.cell_px + 4;
            _ = g.core.key(0xF01E_0000_0000 + @as(u64, i));
            const pid = code.leafId(.fold_placeholder, "…", &.{ .raw = .{ .translate_px = .{ x, @as(f32, @floatFromInt(k - first)) * lh + 2 } } });
            if (in.clicked == pid) foldToggle(g, s, text.items, starts, r);
        }
        if (focused) g.core.wakeAt(now + (if (phase < blink) blink - phase else 2 * blink - phase));
        // 闪一下的行：停够了换成淡出，淡出完了恢复（过渡途中的帧由动画自己要）
        {
            const since = now - s.flash_at;
            if (since < flash_hold) g.core.wakeAt(s.flash_at + flash_hold) else if (since < flash_hold + flash_fade_s) g.core.wakeAt(s.flash_at + flash_hold + flash_fade_s);
        }
        // 配对的括号（聚焦时，同对面）：按上一帧这两个字符的位置在代码列里描框
        if (focused and !s.edit.hasSelection()) if (matchBracket(text.items, s.edit.caret)) |pair| if (g.core.lastRect(code.id())) |box| for (pair) |pos| {
            const li = lineOf(starts, pos);
            const b = builtIndex(s, li) orelse continue;
            const line_id = s.line_ids.items[b];
            const col = pos - starts[li];
            const a0 = g.core.caretRect(line_id, col) orelse continue;
            const a1 = g.core.caretRect(line_id, col + 1) orelse continue;
            _ = g.core.key(0xB2AC_0000_0000 + @as(u64, pos));
            code.leafWith(.bracket, "", &.{ .raw = .{
                .left_pct = 0,
                .top_pct = 0,
                .translate_px = .{ (a0[0] - box[0]) / scale, (a0[1] - box[1]) / scale },
                .width_px = (a1[0] - a0[0]) / scale,
                .height_px = a0[2] / scale,
            } });
        };
    }
    }
    if (s.cmp_open) completionList(g, el, s, candidates(arena, s, source, text.items, s.edit.caret, lang), text.items, starts);
    if (s.search_open) searchPanel(g, el, s, editable);
    const hover_lang = m.lang orelse .typescript;
    // 语言插件给的浮层：动作列表（光标动了就不画）、参数信息（聚焦时）
    const show_actions = focused and !s.cmp_open and if (m.actions) |ac| ac.at == s.edit.caret and !s.edit.hasSelection() else false;
    if (show_actions) if (actionList(g, el, s, m.actions.?, text.items, starts)) |k| {
        action_picked = k;
    };
    if (m.signature) |sg| if (focused and sg.at <= text.items.len) signatureCard(g, el, s, sg, text.items, starts, hover_lang);
    // Esc 一次关一层：补全列表开着时先关它，否则让插件关它给的浮层（在搜索面板之后问：后问的拿到这次 Esc）
    var dismissed = false;
    const plugin_popup = show_actions or (focused and m.signature != null) or (if (m.hover) |h| h.pinned else false);
    if (s.cmp_open) {
        if (g.core.takeEscape(s.body)) s.cmp_open = false;
    } else if (plugin_popup) dismissed = g.core.takeEscape(s.body);
    if (s.hover_at) |at| hoverCard(g, el, s, m, at, text.items, starts, hover_lang) else if (m.hover) |h| if (h.pinned and h.at <= text.items.len) hoverCard(g, el, s, m, h.at, text.items, starts, hover_lang);
    const caret_col = std.unicode.utf8CountCodepoints(text.items[starts[caret_line]..s.edit.caret]) catch 0;
    return .{ .g = g, .state = s, .id = el.id(), .changed = changed, .focused = focused, .lines = starts.len, .line = caret_line + 1, .column = caret_col + 1, .hover_at = s.hover_at, .definition_at = definition_at, .gutter_clicked = gutter_clicked, .run_clicked = run_clicked, .actions_at = actions_at, .action_picked = action_picked, .dismissed = dismissed };
}

/// 搜索面板（同 CodeMirror 的 search panel，在编辑区下面）：查找框（Enter 下一个、Shift+Enter 上一个）、命中计数、上一个 / 下一个、
/// 区分大小写、整词、关闭；可编辑时第二行是替换框和替换、全部替换。Esc 关掉、焦点回到编辑区。改文字的操作等下一帧做
///（这一帧的行节点借着文字）
fn searchPanel(g: *Gui, el: ui.El(@This()), s: *State, editable: bool) void {
    const in = g.input();
    const L = kit.lucide;
    _ = g.core.key(0x5EA2C);
    const panel = el.child(.search, "");
    defer panel.close();
    panel.patchRoot(&.{ .a11y = .{ .label = g.t(.code_find) } });
    if (g.core.takeEscape(panel.id())) {
        s.search_open = false;
        if (s.body != 0) g.core.requestFocus(s.body);
        g.core.wakeAt(in.time);
    }
    {
        _ = g.core.key(0x5EA2D);
        const row = panel.child(.search_row, "");
        defer row.close();
        const q = g.textField(g.t(.code_find), &s.search_query, .{ .size = .sm, .placeholder = g.t(.code_find), .raw = .{ .width_px = 200 } });
        if (s.search_focus) {
            text_field.focusForEditing(g, q, true);
            s.search_focus = false;
        }
        if (q.committed) pushOp(g, s, .{ .find = if (in.shift) -1 else 1 });
        // 命中计数：当前选中的是第几个 / 一共几个
        const total = s.matches.items.len;
        const cur: usize = if (std.mem.findScalar(u32, s.matches.items, s.edit.start())) |k| (if (s.edit.end() - s.edit.start() == s.search_query.items.len) k + 1 else 0) else 0;
        _ = g.core.key(0x5EA2E);
        row.leaf(.search_count, if (s.search_query.items.len == 0) "" else g.core.fmt("{d}/{d}", .{ cur, total }));
        if (g.iconButton(g.t(.code_find_previous), &L.chevron_up, .{ .size = .sm, .variant = .ghost, .disabled = total == 0 }).clicked) pushOp(g, s, .{ .find = -1 });
        if (g.iconButton(g.t(.code_find_next), &L.chevron_down, .{ .size = .sm, .variant = .ghost, .disabled = total == 0 }).clicked) pushOp(g, s, .{ .find = 1 });
        // 区分大小写、整词：按下状态的开关按钮（改了条件就重找）
        inline for (.{ .{ "search_case", &L.case_sensitive, .code_match_case }, .{ "search_word", &L.whole_word, .code_whole_word } }) |t| {
            const on = @field(s, t[0]);
            if (g.iconButton(g.t(t[2]), t[1], .{ .size = .sm, .variant = if (on) .soft else .ghost, .a11y = .{ .checked = if (on) .yes else .no } }).clicked) {
                @field(s, t[0]) = !on;
                s.match_key = null;
            }
        }
        _ = g.core.key(0x5EA2F);
        const spacer = row.child(.search_count, "");
        spacer.patchRoot(&.{ .layout = .{ .grow = .on }, .raw = .{ .min_width_px = 0 } });
        spacer.close();
        if (g.iconButton(g.t(.code_find_close), &L.x, .{ .size = .sm, .variant = .ghost }).clicked) {
            s.search_open = false;
            if (s.body != 0) g.core.requestFocus(s.body);
        }
    }
    if (!editable) return;
    _ = g.core.key(0x5EA30);
    const row = panel.child(.search_row, "");
    defer row.close();
    _ = g.textField(g.t(.code_replace), &s.search_replace, .{ .size = .sm, .placeholder = g.t(.code_replace), .raw = .{ .width_px = 200 } });
    const none = s.matches.items.len == 0;
    if (g.button(g.t(.code_replace_one), .{ .size = .sm, .variant = .outline, .tone = .neutral, .disabled = none }).clicked) pushOp(g, s, .replace_one);
    if (g.button(g.t(.code_replace_all), .{ .size = .sm, .variant = .outline, .tone = .neutral, .disabled = none }).clicked) pushOp(g, s, .replace_all);
}

fn pushOp(g: *Gui, s: *State, op: Op) void {
    s.pending.append(g.gpa(), op) catch @panic("OOM");
    g.core.wakeAt(g.input().time);
}

/// 按当前的查找条件找出所有命中的起点（文字、要找的字、条件都没变就不重找）；区分大小写之外按 ASCII 忽略大小写
fn refreshMatches(s: *State, gpa: std.mem.Allocator, t: []const u8) void {
    var h = std.hash.Wyhash.init(@intFromBool(s.search_case) | (@as(u64, @intFromBool(s.search_word)) << 1));
    h.update(s.search_query.items);
    h.update(&.{0});
    h.update(t);
    const key = h.final();
    if (s.match_key == key) return;
    s.match_key = key;
    s.matches.clearRetainingCapacity();
    const q = s.search_query.items;
    if (q.len == 0) return;
    var from: usize = 0;
    while (from + q.len <= t.len) {
        const at = (if (s.search_case) std.mem.findPos(u8, t, from, q) else std.ascii.findIgnoreCasePos(t, from, q)) orelse break;
        const end = at + q.len;
        const ok = !s.search_word or ((at == 0 or !wordByte(t[at - 1])) and (end == t.len or !wordByte(t[end])));
        if (ok) {
            s.matches.append(gpa, @intCast(at)) catch @panic("OOM");
            from = end;
        } else from = at + 1;
    }
}

/// 下一个（dir 1）/ 上一个（-1）命中的起点：从选区之后 / 之前找，到头了绕到另一头（同 CodeMirror）
fn pickMatch(s: *const State, dir: i2) ?u32 {
    const ms = s.matches.items;
    if (ms.len == 0) return null;
    if (dir > 0) {
        for (ms) |at| if (at >= s.edit.end() and !(at == s.edit.start() and s.edit.end() > s.edit.start())) return at;
        return ms[0];
    }
    var k = ms.len;
    while (k > 0) {
        k -= 1;
        if (ms[k] < s.edit.start()) return ms[k];
    }
    return ms[ms.len - 1];
}

fn selectMatch(s: *State, at: u32, now: f64) void {
    s.edit.anchor = at;
    s.edit.caret = at + @as(u32, @intCast(s.search_query.items.len));
    s.goal = null;
    s.reveal = .nearest;
    s.active_at = now;
}

/// 一行里的搜索命中（高亮底色），接在已有的标记后面
fn searchMarks(a: std.mem.Allocator, s: *const State, ls: u32, le: u32, existing: []const ui.TextMark) []const ui.TextMark {
    const q: u32 = @intCast(s.search_query.items.len);
    const ms = s.matches.items;
    // 第一个起点不小于行首的命中（二分）
    var lo: usize = 0;
    var hi: usize = ms.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (ms[mid] < ls) lo = mid + 1 else hi = mid;
    }
    var out: std.ArrayList(ui.TextMark) = .empty;
    out.appendSlice(a, existing) catch @panic("OOM");
    for (ms[lo..]) |at| {
        if (at >= le) break;
        out.append(a, .{ .start = at - ls, .end = @min(at + q, le) - ls, .background = .highlight }) catch @panic("OOM");
    }
    return out.items;
}

// ───────────── 补全 ─────────────

fn allWord(s: []const u8) bool {
    for (s) |c| if (!wordByte(c)) return false;
    return true;
}

/// 光标前那个词的起点（光标前不是标识符字符时就是光标）
fn wordStart(t: []const u8, caret: u32) u32 {
    var i = @min(caret, t.len);
    while (i > 0 and wordByte(t[i - 1])) i -= 1;
    return @intCast(i);
}

/// 默认的补全来源：语言的关键字、内置类型、常量，加文档里出现过的词（至少两个字符，不含正在打的这个）
fn defaultSource(_: ?*anyopaque, a: std.mem.Allocator, ctx: Completion.Context) []const Completion.Item {
    var out: std.ArrayList(Completion.Item) = .empty;
    for (code_block.wordSets(ctx.lang)) |set| for (set) |w| out.append(a, .{ .label = w, .kind = .keyword }) catch @panic("OOM");
    var i: usize = 0;
    const t = ctx.text;
    while (i < t.len) {
        if (!wordByte(t[i]) or std.ascii.isDigit(t[i])) {
            i += 1;
            continue;
        }
        const start = i;
        while (i < t.len and wordByte(t[i])) i += 1;
        if (start == ctx.from or i - start < 2) continue;
        out.append(a, .{ .label = t[start..i], .kind = .variable }) catch @panic("OOM");
    }
    return out.items;
}

/// 候选的得分：按大小写一致的前缀 0、忽略大小写的前缀 1、按顺序含有这些字符 2（同 CodeMirror 的模糊匹配）；对不上是 null
fn matchScore(label: []const u8, prefix: []const u8) ?u8 {
    if (prefix.len == 0) return 0;
    if (std.mem.startsWith(u8, label, prefix)) return 0;
    if (label.len >= prefix.len and std.ascii.eqlIgnoreCase(label[0..prefix.len], prefix)) return 1;
    var k: usize = 0;
    for (label) |c| {
        if (k < prefix.len and std.ascii.toLower(c) == std.ascii.toLower(prefix[k])) k += 1;
    }
    return if (k == prefix.len) 2 else null;
}

/// 这一帧的候选：问来源，按光标前的词筛、去重（和词一样的不要）、按得分 / 长度 / 字母排，最多 completion_max 个
fn candidates(a: std.mem.Allocator, s: *const State, src: Completion, t: []const u8, caret: u32, lang: Lang) []const Completion.Item {
    const from = @min(s.cmp_from, caret);
    const prefix = t[from..caret];
    const raw = src.source(src.ptr, a, .{ .text = t, .caret = caret, .from = from, .lang = lang, .explicit = s.cmp_explicit });
    const Scored = struct { item: Completion.Item, score: u8 };
    var list: std.ArrayList(Scored) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (raw) |it| {
        if (std.mem.eql(u8, it.label, prefix)) continue;
        const score = matchScore(it.label, prefix) orelse continue;
        const gop = seen.getOrPut(a, it.label) catch @panic("OOM");
        if (gop.found_existing) continue;
        list.append(a, .{ .item = it, .score = score }) catch @panic("OOM");
    }
    std.mem.sort(Scored, list.items, {}, struct {
        fn lt(_: void, x: Scored, y: Scored) bool {
            if (x.score != y.score) return x.score < y.score;
            if (x.item.label.len != y.item.label.len) return x.item.label.len < y.item.label.len;
            return std.mem.lessThan(u8, x.item.label, y.item.label);
        }
    }.lt);
    const n = @min(list.items.len, completion_max);
    const out = a.alloc(Completion.Item, n) catch @panic("OOM");
    for (list.items[0..n], out) |sc, *o| o.* = sc.item;
    return out;
}

/// 接受一项：把光标前那个词换成它（算一步撤销），关掉列表
fn acceptCompletion(gpa: std.mem.Allocator, arena: std.mem.Allocator, s: *State, text: *std.ArrayList(u8), item: Completion.Item, now: f64) void {
    const before = arena.dupe(u8, text.items) catch @panic("OOM");
    const before_edit = s.edit;
    // 先拷一份：默认来源的候选指着文字里的词，改文字时缓冲会搬家
    const ins = arena.dupe(u8, item.insert orelse item.label) catch @panic("OOM");
    const to = @max(s.edit.caret, s.cmp_from);
    text.replaceRange(gpa, s.cmp_from, to - s.cmp_from, ins) catch @panic("OOM");
    s.edit.collapse(@intCast(s.cmp_from + ins.len));
    s.history.record(gpa, before, before_edit, s.edit.caret, false, now) catch @panic("OOM");
    s.cmp_open = false;
    s.goal = null;
    s.reveal = .nearest;
    s.active_at = now;
}

/// 指针处是哪一行、哪个字节：按 y 选行（夹在看得见的行里）、按那一行上一帧的字符位置选列（落在字素簇中间时取它前面）
fn pointerByte(g: *Gui, s: *const State, starts: []const u32, rows: Rows, t: []const u8, lh: f32, point: [2]f32) ?struct { line: usize, at: u32 } {
    const box = g.core.lastRect(s.body) orelse return null;
    const scale = g.core.media.scale;
    const y = (point[1] - box[1] + g.core.scrollOffset(s.body)[1]) / scale - pad_y;
    const row: usize = @intFromFloat(std.math.clamp(@floor(y / lh), 0, @as(f32, @floatFromInt(rows.count() - 1))));
    const li = rows.line(row);
    const ls = starts[li];
    const le = lineEnd(starts, t, li);
    var col: u32 = 0;
    if (builtIndex(s, li)) |b| if (g.core.textIndexAt(s.line_ids.items[b], point[0])) |at| {
        col = at;
    };
    return .{ .line = li, .at = @intCast(ui.text_edit.Graphemes.floor(t, ls + @min(col, le - ls))) };
}

/// 悬停浮层：盖着这个字节的诊断说明在前、语言插件给的悬停信息在后；都没有就不画。浮在那个字符的左下角
fn hoverCard(g: *Gui, el: ui.El(@This()), s: *State, m: anytype, at: u32, t: []const u8, starts: []const u32, lang: Lang) void {
    var diag: ?Diagnostic = null;
    if (m.diagnostics) |ds| for (ds) |d| if (at >= d.start and at < @max(d.end, d.start + 1)) {
        diag = d;
        break;
    };
    const info: ?Hover = if (m.hover) |h| (if (h.at == at and (h.text.len > 0 or h.doc.len > 0)) h else null) else null;
    if (diag == null and info == null) return;
    const cr = charRect(g, s, t, starts, at) orelse return;
    _ = g.core.key(0x40_7E3C);
    const card = el.child(.hover_card, "");
    defer card.close();
    card.anchorAt(.{ cr[0], cr[1] + cr[2] });
    if (diag) |d| card.leafWith(.completion_label, d.message, &.{ .look = .{ .foreground = switch (d.severity) {
        .err => .danger_text,
        .warning => .warning_text,
        .info => .text,
    } }, .text = .{ .family = .ui, .wrap = .on } });
    const h = info orelse return;
    // 签名：按编辑器的语言高亮（和代码里一样的配色），一行一个段落。先复制到这一帧的 arena：分段是它的切片、节点借着它，
    // 调用方的缓冲（语言插件的 hover_text）在下一个答复来时会清掉（实测过排版时读到已释放的内存）
    const sig = g.core.arena().dupe(u8, std.mem.trim(u8, h.text, "\n")) catch @panic("OOM");
    const lines = code_block.highlight(g.core.arena(), sig, lang) catch &.{};
    for (lines, 0..) |segs, i| {
        _ = g.core.key(0x40_7E00 + @as(u64, i));
        const para = card.child(.hover_code, "");
        defer para.close();
        if (segs.len == 0) para.leaf(.hover_seg, " ");
        for (segs, 0..) |seg, j| {
            _ = g.core.key(j);
            const d: ui.KitDiv = .{ .look = .{ .foreground = seg.color } };
            para.leafWith(.hover_seg, seg.text, if (seg.color != .unset) &d else null);
        }
    }
    docParagraphs(g, card, h.doc, sig.len > 0);
    // 定义在哪个文件
    if (h.location.len > 0) {
        _ = g.core.key(0x40_7C00);
        const row = card.child(.hover_location, "");
        defer row.close();
        row.vectorLeaf(.hover_location_icon, &kit.lucide.file_code, null);
        row.leaf(.completion_label, g.core.arena().dupe(u8, h.location) catch @panic("OOM"));
    }
}

/// 说明（悬停浮层、参数信息）：和上面的签名之间一条分隔线（rule），空行分段、段内的换行合成空格
///（文档注释按行折的，浮层自己折行）。文字复制到这一帧的 arena（调用方的缓冲会被清掉）
fn docParagraphs(g: *Gui, card: anytype, doc_in: []const u8, rule: bool) void {
    const doc = std.mem.trim(u8, doc_in, "\n ");
    if (doc.len == 0) return;
    _ = g.core.key(0x40_7EFF);
    if (rule) card.leaf(.hover_rule, "");
    var paras = std.mem.splitSequence(u8, doc, "\n\n");
    var k: u64 = 0;
    while (paras.next()) |p| : (k += 1) {
        const para = std.mem.trim(u8, p, " \r\n");
        if (para.len == 0) continue;
        _ = g.core.key(0x40_7D00 + k);
        // 每行去掉两头的空白再用一个空格接起来（文档注释去掉 /// 后行首还有空格）
        var joined: std.ArrayList(u8) = .empty;
        var lines = std.mem.splitScalar(u8, para, '\n');
        while (lines.next()) |l| {
            const line = std.mem.trim(u8, l, " \t\r");
            if (line.len == 0) continue;
            if (joined.items.len > 0) joined.append(g.core.arena(), ' ') catch @panic("OOM");
            joined.appendSlice(g.core.arena(), line) catch @panic("OOM");
        }
        card.leaf(.hover_doc, joined.items);
    }
}

/// 第 at 个字节的字符在屏幕上的位置（物理像素：x、行顶、行高）：按上一帧画出来的；那一行还没有字符位置（刚打的）
/// 时按行的盒子加格数 × 格宽估；那一行没建或还没画过是 null
fn charRect(g: *Gui, s: *State, t: []const u8, starts: []const u32, at: u32) ?[3]f32 {
    const li = lineOf(starts, at);
    const b = builtIndex(s, li) orelse return null;
    const line_id = s.line_ids.items[b];
    if (g.core.caretRect(line_id, at - starts[li])) |cr| return cr;
    const r = g.core.lastRect(line_id) orelse return null;
    const x = r[0] + (6 + @as(f32, @floatFromInt(cells(t[starts[li]..at]))) * s.cell_px) * g.core.media.scale;
    return .{ x, r[1], r[3] };
}

/// 参数信息（同 IDEA 的 Parameter Info）：浮在 sg.at 那一行上面、从那个字符起；签名按语言高亮，当前参数加粗带下划线，说明在分隔线下面
fn signatureCard(g: *Gui, el: ui.El(@This()), s: *State, sg: Signature, t: []const u8, starts: []const u32, lang: Lang) void {
    const cr = charRect(g, s, t, starts, sg.at) orelse return;
    const a = g.core.arena();
    // 先复制到这一帧的 arena：分段是它的切片、节点借着它（同悬停浮层）
    const sig = a.dupe(u8, sg.text) catch @panic("OOM");
    const act = sg.active orelse .{ 0, 0 };
    _ = g.core.key(0x5164_0000);
    const card = el.child(.signature, "");
    defer card.close();
    card.anchorAt(.{ cr[0], cr[1] });
    const lines = code_block.highlight(a, sig, lang) catch &.{};
    for (lines, 0..) |segs, i| {
        _ = g.core.key(0x5164_0100 + @as(u64, i));
        const para = card.child(.hover_code, "");
        defer para.close();
        if (segs.len == 0) para.leaf(.hover_seg, " ");
        var k: u64 = 0;
        for (segs) |seg| {
            // 按当前参数的边界把一段切成三段：中间那段加粗、带下划线
            const lo: u32 = @intCast(seg.text.ptr - sig.ptr);
            const hi: u32 = lo + @as(u32, @intCast(seg.text.len));
            const cuts = [4]u32{ lo, std.math.clamp(act[0], lo, hi), std.math.clamp(@max(act[0], act[1]), lo, hi), hi };
            for (0..3) |p| if (cuts[p + 1] > cuts[p]) {
                _ = g.core.key(k);
                k += 1;
                var d: ui.KitDiv = .{ .look = .{ .foreground = seg.color } };
                if (p == 1) {
                    d.text.weight = .bold;
                    d.look.decoration = .underline;
                }
                para.leafWith(.hover_seg, sig[cuts[p]..cuts[p + 1]], &d);
            };
        }
    }
    docParagraphs(g, card, sg.doc, sig.len > 0);
}

/// 动作列表（Alt+Enter）：浮在光标下面，选中项品牌色浅底（↑↓ 按项数绕着换）；返回这一帧点了的一项。
/// 没有动作时写一行“没有可用的动作”
fn actionList(g: *Gui, el: ui.El(@This()), s: *State, ac: Actions, t: []const u8, starts: []const u32) ?usize {
    if (ac.items.len > 0) {
        const n: isize = @intCast(ac.items.len);
        s.act_selected = @intCast(@mod(@as(isize, @intCast(@min(s.act_selected, ac.items.len - 1))) + s.act_move, n));
    }
    s.act_move = 0;
    const cr = charRect(g, s, t, starts, ac.at) orelse return null;
    _ = g.core.key(0xAC7_0000);
    const panel = el.child(.actions, "");
    defer panel.close();
    panel.anchorAt(.{ cr[0], cr[1] + cr[2] });
    if (ac.items.len == 0) {
        panel.leafWith(.completion_detail, g.t(.code_no_actions), &.{ .layout = .{ .padding = .{ .x = .sm, .y = .xxs } } });
        return null;
    }
    const in = g.input();
    var picked: ?usize = null;
    for (ac.items, 0..) |label, k| {
        _ = g.core.key(0xAC7_0001_0000 + @as(u64, k));
        const on = k == s.act_selected;
        var d: ui.KitDiv = .{ .a11y = .{ .selected = if (on) .yes else .no } };
        if (on) {
            d.look.background = .accent_soft;
            d.states.hover.background = .accent_soft_hover;
        }
        const row = panel.childWith(.completion_item, label, &d);
        row.leaf(.completion_label, label);
        if (in.clicked == row.id()) picked = k;
        row.close();
    }
    return picked;
}

/// 一行里的用法底色（光标所在标识符，语言插件给的）：读是 editor_usage、写是 editor_usage_write；两端对齐到字符边界
fn usageMarks(a: std.mem.Allocator, usages: []const Usage, t: []const u8, ls: u32, le: u32) []const ui.TextMark {
    var out: std.ArrayList(ui.TextMark) = .empty;
    for (usages) |u| {
        if (u.end <= ls or u.start >= le or u.end <= u.start) continue;
        var s0 = @max(u.start, ls) - ls;
        var e0 = @min(u.end, le) - ls;
        const line = t[ls..le];
        while (s0 > 0 and line[s0] & 0xC0 == 0x80) s0 -= 1;
        while (e0 < line.len and line[e0] & 0xC0 == 0x80) e0 += 1;
        out.append(a, .{ .start = s0, .end = e0, .background = if (u.write) .editor_usage_write else .editor_usage }) catch @panic("OOM");
    }
    return out.items;
}

/// 一行里的诊断下划线，接在已有的标记后面；空的范围画成一个字符（在行尾时画最后一个）。两端对齐到字符边界
fn diagnosticMarks(a: std.mem.Allocator, diags: []const Diagnostic, t: []const u8, ls: u32, le: u32, existing: []const ui.TextMark) []const ui.TextMark {
    if (le == ls) return existing;
    var out: std.ArrayList(ui.TextMark) = .empty;
    out.appendSlice(a, existing) catch @panic("OOM");
    for (diags) |d| {
        if (d.start > le or @max(d.end, d.start + 1) <= ls) continue;
        var s0 = std.math.clamp(d.start, ls, le) - ls;
        var e0 = std.math.clamp(@max(d.end, d.start + 1), ls, le) - ls;
        if (e0 <= s0) {
            s0 = @min(s0, le - ls - 1);
            e0 = s0 + 1;
        }
        const line = t[ls..le];
        while (s0 > 0 and line[s0] & 0xC0 == 0x80) s0 -= 1;
        while (e0 < line.len and line[e0] & 0xC0 == 0x80) e0 += 1;
        out.append(a, .{ .start = s0, .end = e0, .underline = switch (d.severity) {
            .err => .danger,
            .warning => .warning,
            .info => .accent,
        } }) catch @panic("OOM");
    }
    return out.items;
}

/// 补全列表：浮在那个词的左下角（按上一帧的字符位置），一次显示 completion_rows 项、选中项品牌色浅底；
/// 点一项就接受它（下一帧做，焦点留在编辑区）。没有候选时关掉
fn completionList(g: *Gui, el: ui.El(@This()), s: *State, items: []const Completion.Item, text: []const u8, starts: []const u32) void {
    if (items.len == 0) {
        s.cmp_open = false;
        return;
    }
    const n: isize = @intCast(items.len);
    s.cmp_selected = @intCast(@mod(@as(isize, @intCast(@min(s.cmp_selected, items.len - 1))) + s.cmp_move, n));
    s.cmp_move = 0;
    if (s.cmp_selected < s.cmp_top) s.cmp_top = s.cmp_selected;
    if (s.cmp_selected >= s.cmp_top + completion_rows) s.cmp_top = s.cmp_selected + 1 - completion_rows;
    s.cmp_top = @min(s.cmp_top, items.len -| completion_rows);
    // 按上一帧那个字符的位置；那一行建了但还没画过（刚打的行）时下一帧再来
    const cr = charRect(g, s, text, starts, s.cmp_from) orelse {
        if (builtIndex(s, lineOf(starts, s.cmp_from)) != null) g.core.wakeAt(g.input().time);
        return;
    };
    _ = g.core.key(0xC0_3B1E);
    const panel = el.childWith(.completion, "", &.{ .layout = .{ .placement = .bottom_start } });
    defer panel.close();
    panel.anchorAt(.{ cr[0], cr[1] + cr[2] });
    const in = g.input();
    const stop = @min(items.len, s.cmp_top + completion_rows);
    for (items[s.cmp_top..stop], s.cmp_top..) |it, k| {
        _ = g.core.key(0xC0_3B1F_0000 + @as(u64, k));
        const on = k == s.cmp_selected;
        var d: ui.KitDiv = .{ .a11y = .{ .selected = if (on) .yes else .no } };
        if (on) {
            d.look.background = .accent_soft;
            d.states.hover.background = .accent_soft_hover;
        }
        const row = panel.childWith(.completion_item, it.label, &d);
        row.leaf(.completion_label, it.label);
        if (it.detail) |dt| row.leaf(.completion_detail, dt);
        if (in.clicked == row.id()) pushOp(g, s, .{ .accept = k });
        row.close();
    }
}

/// 标识符里的字节（字母数字、下划线、$、非 ASCII）
fn wordByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '$' or c >= 0x80;
}

/// 选区正好是一行里的一个完整的词（两边不是标识符字符）时返回它
fn selectedWord(t: []const u8, lo: u32, hi: u32) ?[]const u8 {
    if (hi <= lo or hi > t.len) return null;
    const w = t[lo..hi];
    for (w) |c| if (!wordByte(c)) return null;
    if (lo > 0 and wordByte(t[lo - 1])) return null;
    if (hi < t.len and wordByte(t[hi])) return null;
    return w;
}

/// 一行里和 word 同名的完整的词：高亮底色的标记
fn wordMatches(a: std.mem.Allocator, line: []const u8, word: []const u8) []const ui.TextMark {
    var out: std.ArrayList(ui.TextMark) = .empty;
    var from: usize = 0;
    while (std.mem.findPos(u8, line, from, word)) |at| {
        const end = at + word.len;
        const left_ok = at == 0 or !wordByte(line[at - 1]);
        const right_ok = end == line.len or !wordByte(line[end]);
        if (left_ok and right_ok) out.append(a, .{ .start = @intCast(at), .end = @intCast(end), .background = .highlight }) catch @panic("OOM");
        from = end;
    }
    return out.items;
}

/// 缩进一级（Zig、TypeScript 都是 4 个空格；zig fmt 的风格）
const indent_unit = "    ";

/// 语言的行注释前缀（没有行注释的语言是 null：JSON、Markdown、纯文本）
fn lineComment(lang: Lang) ?[]const u8 {
    return switch (lang) {
        .zig, .typescript => "//",
        else => null,
    };
}

// ───────────── 行编辑（IDEA 的 Windows 默认键位） ─────────────

/// 一步行编辑：复制行 / 选区（Ctrl+D）、删行（Ctrl+Y）、合并行（Ctrl+Shift+J）、切换大小写（Ctrl+Shift+U）、
/// 上移 / 下移行（Alt+Shift+↑↓）、在下面 / 上面另起一行（Shift+Enter / Ctrl+Alt+Enter）
const LineOp = enum { duplicate, delete_line, join, toggle_case, move_up, move_down, line_after, line_before };

/// 做一步行编辑：记进撤销历史、光标闪烁重来、滚到光标
fn runLineOp(g: *Gui, s: *State, text: *std.ArrayList(u8), op: LineOp, lang: Lang, now: f64) void {
    const gpa = g.gpa();
    const arena = g.core.arena();
    const before = arena.dupe(u8, text.items) catch @panic("OOM");
    const before_edit = s.edit;
    lineOp(gpa, arena, text, &s.edit, op, lang) catch @panic("OOM");
    s.history.record(gpa, before, before_edit, s.edit.caret, false, now) catch @panic("OOM");
    s.goal = null;
    s.active_at = now;
    s.reveal = .nearest;
}

/// 选区（没有就是光标）盖到的行：选区正好止于一行行首时那行不算（同 IDEA）
fn coveredLines(starts: []const u32, e: ui.text_edit.Edit) [2]usize {
    const first = lineOf(starts, e.start());
    var last = lineOf(starts, e.end());
    if (e.hasSelection() and last > first and starts[last] == e.end()) last -= 1;
    return .{ first, last };
}

fn lineOp(gpa: std.mem.Allocator, arena: std.mem.Allocator, text: *std.ArrayList(u8), e: *ui.text_edit.Edit, op: LineOp, lang: Lang) !void {
    const t = text.items;
    const starts = lineStarts(arena, t);
    const lines = coveredLines(starts, e.*);
    const caret_line = lineOf(starts, e.caret);
    const col = e.caret - starts[caret_line];
    switch (op) {
        // 有选区：紧跟着再来一份、选中新的那份；没有：光标那行复制到下面，光标跟到新行同一列
        .duplicate => if (e.hasSelection()) {
            const lo = e.start();
            const hi = e.end();
            const copy = try arena.dupe(u8, t[lo..hi]);
            try text.insertSlice(gpa, hi, copy);
            e.anchor = hi;
            e.caret = hi + @as(u32, @intCast(copy.len));
        } else {
            const ls = starts[caret_line];
            const le = lineEnd(starts, t, caret_line);
            const copy = try std.mem.concat(arena, u8, &.{ "\n", t[ls..le] });
            try text.insertSlice(gpa, le, copy);
            e.collapse(le + 1 + col);
        },
        // 删掉盖到的整行（连同换行；最后一行删前面那个换行），光标留在原来的列（行短了就到行尾）
        .delete_line => {
            var from: usize = starts[lines[0]];
            var to: usize = if (lines[1] + 1 < starts.len) starts[lines[1] + 1] else t.len;
            if (lines[1] + 1 >= starts.len and from > 0) from -= 1;
            if (from == to) return;
            to = @min(to, t.len);
            text.replaceRangeAssumeCapacity(from, to - from, &.{});
            const after = lineStarts(arena, text.items);
            const li = @min(lines[0], after.len - 1);
            const len = lineEnd(after, text.items, li) - after[li];
            e.collapse(after[li] + @min(col, len));
        },
        // 和下一行合成一行（有选区时把盖到的行合成一行）：去掉换行和下一行的缩进，两边都有字时中间一个空格；光标在接缝处
        .join => {
            const times = @max(1, lines[1] - lines[0]);
            var joint: usize = 0;
            for (0..times) |_| {
                const s2 = lineStarts(arena, text.items);
                if (lines[0] + 1 >= s2.len) break;
                const le = lineEnd(s2, text.items, lines[0]);
                const next_end = lineEnd(s2, text.items, lines[0] + 1);
                const next = text.items[le + 1 .. next_end];
                const indent = leadingSpace(next).len;
                const left = std.mem.trimEnd(u8, text.items[s2[lines[0]]..le], " \t");
                const keep = s2[lines[0]] + left.len;
                const glue: []const u8 = if (left.len > 0 and next.len > indent) " " else "";
                try text.replaceRange(gpa, keep, le + 1 + indent - keep, glue);
                joint = keep;
            }
            e.collapse(@intCast(joint));
        },
        // 选区（没有就是光标处的词）里有小写就全变大写，否则全变小写（ASCII）；选中改过的那段
        .toggle_case => {
            const range: [2]u32 = if (e.hasSelection()) .{ e.start(), e.end() } else ui.text_edit.wordAt(t, e.caret);
            const seg = text.items[range[0]..range[1]];
            const upper = for (seg) |c| {
                if (std.ascii.isLower(c)) break true;
            } else false;
            for (seg) |*c| c.* = if (upper) std.ascii.toUpper(c.*) else std.ascii.toLower(c.*);
            e.anchor = range[0];
            e.caret = range[1];
        },
        // 盖到的行和上一行 / 下一行换位置，选区跟着走；到头了不动（不换到文件末尾那个空行后面）
        .move_up, .move_down => {
            const up = op == .move_up;
            if (up and lines[0] == 0) return;
            if (!up and lines[1] + 1 >= starts.len) return;
            const other_line = if (up) lines[0] - 1 else lines[1] + 1;
            if (!up and other_line == starts.len - 1 and starts[other_line] == t.len) return;
            const block = try arena.dupe(u8, t[starts[lines[0]]..lineEnd(starts, t, lines[1])]);
            const other = try arena.dupe(u8, t[starts[other_line]..lineEnd(starts, t, other_line)]);
            const from = starts[@min(lines[0], other_line)];
            const to = lineEnd(starts, t, @max(lines[1], other_line));
            const swapped = if (up) try std.mem.concat(arena, u8, &.{ block, "\n", other }) else try std.mem.concat(arena, u8, &.{ other, "\n", block });
            text.replaceRangeAssumeCapacity(from, to - from, swapped);
            const shift: u32 = @intCast(other.len + 1);
            if (up) {
                e.caret -= shift;
                e.anchor -= shift;
            } else {
                e.caret += shift;
                e.anchor += shift;
            }
        },
        // Shift+Enter：不管光标在哪，在这行下面另起一行（缩进同在行尾按 Enter）
        .line_after => {
            const le = lineEnd(starts, t, caret_line);
            const nl = newlineFor(arena, lang, t, le, le);
            try text.insertSlice(gpa, le, nl.text);
            e.collapse(@intCast(le + nl.text.len - nl.back));
        },
        // Ctrl+Alt+Enter：在这行上面另起一行，缩进同这行
        .line_before => {
            const ls = starts[caret_line];
            const indent = leadingSpace(t[ls..lineEnd(starts, t, caret_line)]);
            const ins = try std.mem.concat(arena, u8, &.{ indent, "\n" });
            try text.insertSlice(gpa, ls, ins);
            e.collapse(@intCast(ls + indent.len));
        },
    }
}

/// Ctrl+W：把选区扩大到下一级语法单位（同 IDEA 的 Extend Selection）：词 → 引号里 → 连引号 → 括号里（去掉两头空白）
/// → 括号里 → 连括号 → …… → 整行 → 整篇。没有语法树，按字符找：候选里取严格包住当前选区的最小的一个
fn extendRange(t: []const u8, lo: u32, hi: u32) ?[2]u32 {
    var best: ?[2]u32 = null;
    const Pick = struct {
        fn consider(b: *?[2]u32, c: [2]u32, l: u32, h: u32) void {
            if (c[0] > l or c[1] < h or c[1] - c[0] <= h - l) return;
            if (b.* == null or c[1] - c[0] < b.*.?[1] - b.*.?[0]) b.* = c;
        }
    };
    // 词
    const w = ui.text_edit.wordAt(t, lo);
    Pick.consider(&best, w, lo, hi);
    // 同一行里的字符串（双引号、单引号，认反斜杠转义）
    const ls: u32 = if (std.mem.findScalarLast(u8, t[0..lo], '\n')) |i| @intCast(i + 1) else 0;
    const le: u32 = if (std.mem.findScalarPos(u8, t, hi, '\n')) |i| @intCast(i) else @intCast(t.len);
    var i: u32 = ls;
    while (i < le) : (i += 1) if (t[i] == '"' or t[i] == '\'') {
        const q = t[i];
        var j = i + 1;
        while (j < le and t[j] != q) : (j += 1) if (t[j] == '\\') {
            j += 1;
        };
        if (j >= le) break;
        Pick.consider(&best, .{ i + 1, j }, lo, hi);
        Pick.consider(&best, .{ i, j + 1 }, lo, hi);
        i = j;
    };
    // 包住选区的那对括号：从选区前面往左找没配上的开括号，再从选区后面往右找它的收尾
    if (enclosingPair(t, lo, hi)) |p| {
        var a = p[0] + 1;
        var b = p[1];
        while (a < b and std.ascii.isWhitespace(t[a])) a += 1;
        while (b > a and std.ascii.isWhitespace(t[b - 1])) b -= 1;
        Pick.consider(&best, .{ a, b }, lo, hi);
        Pick.consider(&best, .{ p[0] + 1, p[1] }, lo, hi);
        Pick.consider(&best, .{ p[0], p[1] + 1 }, lo, hi);
    }
    // 这一行（去掉缩进和行尾空白）、盖到的整行、整篇
    var a = ls;
    while (a < le and (t[a] == ' ' or t[a] == '\t')) a += 1;
    var b = le;
    while (b > a and (t[b - 1] == ' ' or t[b - 1] == '\t' or t[b - 1] == '\r')) b -= 1;
    Pick.consider(&best, .{ a, b }, lo, hi);
    Pick.consider(&best, .{ ls, le }, lo, hi);
    Pick.consider(&best, .{ 0, @intCast(t.len) }, lo, hi);
    return best;
}

/// [lo, hi) 外面最近的一对括号（开括号和收尾的下标）；按嵌套计数，不管字符串里的括号（自己定的：没有语法树，够用）
fn enclosingPair(t: []const u8, lo: u32, hi: u32) ?[2]u32 {
    var depth: [3]i32 = .{ 0, 0, 0 };
    var i = lo;
    const open = while (i > 0) {
        i -= 1;
        const k = std.mem.findScalar(u8, "([{", t[i]) orelse ((std.mem.findScalar(u8, ")]}", t[i]) orelse continue) + 3);
        if (k >= 3) {
            depth[k - 3] += 1;
            continue;
        }
        if (depth[k] > 0) depth[k] -= 1 else break i;
    } else return null;
    const kind = std.mem.findScalar(u8, "([{", t[open]).?;
    var d: i32 = 0;
    var j = hi;
    while (j < t.len) : (j += 1) {
        if (t[j] == "([{"[kind]) d += 1 else if (t[j] == ")]}"[kind]) {
            if (d == 0) return .{ open, j };
            d -= 1;
        }
    }
    return null;
}

/// Ctrl+/：切换选中的行（没有选区是光标那行）的行注释。不空的行都已经注释了就去掉（连同后面的一个空格），
/// 否则在这些行共同的缩进处加 `// `（自己定的：IDEA 默认加在第 0 列，放在缩进处对齐得住、zig fmt 也不改它）；空行不动。
/// 没有选区时光标移到下一行同一列（同 IDEA，连按一行行往下），有选区时选中这些整行
fn toggleComment(gpa: std.mem.Allocator, arena: std.mem.Allocator, text: *std.ArrayList(u8), e: *ui.text_edit.Edit, prefix: []const u8) !void {
    const t = text.items;
    const starts = lineStarts(arena, t);
    const first = lineOf(starts, e.start());
    var last = lineOf(starts, e.end());
    // 选区止于下一行行首时不算那一行
    if (e.hasSelection() and last > first and e.end() == starts[last]) last -= 1;
    var all = true;
    var any = false;
    var indent: usize = std.math.maxInt(usize);
    for (first..last + 1) |li| {
        const line = t[starts[li]..lineEnd(starts, t, li)];
        const lead = leadingSpace(line);
        if (lead.len == line.len) continue;
        any = true;
        indent = @min(indent, lead.len);
        if (!std.mem.startsWith(u8, line[lead.len..], prefix)) all = false;
    }
    if (!any) {
        // 只有空行：照样加上（在它的缩进处）
        all = false;
        indent = leadingSpace(t[starts[first]..lineEnd(starts, t, first)]).len;
    }
    var out: std.ArrayList(u8) = .empty;
    for (first..last + 1) |li| {
        const line = t[starts[li]..lineEnd(starts, t, li)];
        const lead = leadingSpace(line);
        if (li > first) try out.append(arena, '\n');
        if (any and lead.len == line.len) {
            try out.appendSlice(arena, line);
        } else if (all) {
            var rest = line[lead.len + prefix.len ..];
            if (std.mem.startsWith(u8, rest, " ")) rest = rest[1..];
            try out.appendSlice(arena, lead);
            try out.appendSlice(arena, rest);
        } else {
            const at = @min(indent, line.len);
            try out.appendSlice(arena, line[0..at]);
            try out.appendSlice(arena, prefix);
            try out.append(arena, ' ');
            try out.appendSlice(arena, line[at..]);
        }
    }
    const from = starts[first];
    const to = lineEnd(starts, t, last);
    const col = e.caret - starts[lineOf(starts, e.caret)];
    const selected = e.hasSelection();
    try text.replaceRange(gpa, from, to - from, out.items);
    if (selected) {
        e.anchor = from;
        e.caret = @intCast(from + out.items.len);
        return;
    }
    const ns = lineStarts(arena, text.items);
    if (first + 1 < ns.len) {
        e.collapse(@min(ns[first + 1] + col, lineEnd(ns, text.items, first + 1)));
    } else e.collapse(lineEnd(ns, text.items, first));
}

/// Enter 插入的字（换行和新行的缩进），和插完以后光标要往回退几个字节（一对括号中间换行时，收尾的另起一行）。
/// lo..hi 是选区（会被换掉）
fn newlineFor(arena: std.mem.Allocator, lang: Lang, t: []const u8, lo: u32, hi: u32) struct { text: []const u8, back: usize } {
    var ls: usize = lo;
    while (ls > 0 and t[ls - 1] != '\n') ls -= 1;
    const indent = leadingSpace(t[ls..lo]);
    const head = t[ls + indent.len .. lo];
    // Zig 的多行字符串：这行以 `\\` 开头、光标在它后面
    if (lang == .zig and std.mem.startsWith(u8, head, "\\\\"))
        return .{ .text = std.mem.concat(arena, u8, &.{ "\n", indent, "\\\\" }) catch @panic("OOM"), .back = 0 };
    if (lang == .plain or lang == .markdown) return .{ .text = std.mem.concat(arena, u8, &.{ "\n", indent }) catch @panic("OOM"), .back = 0 };
    const before = std.mem.trimEnd(u8, head, " \t");
    const opener: ?u8 = if (before.len > 0 and (before[before.len - 1] == '{' or before[before.len - 1] == '(' or before[before.len - 1] == '[')) before[before.len - 1] else null;
    const o = opener orelse return .{ .text = std.mem.concat(arena, u8, &.{ "\n", indent }) catch @panic("OOM"), .back = 0 };
    const inner = std.mem.concat(arena, u8, &.{ "\n", indent, indent_unit }) catch @panic("OOM");
    // 后面（跳过空格）正好是配对的收尾：它另起一行，光标留在中间那行
    var j: usize = hi;
    while (j < t.len and (t[j] == ' ' or t[j] == '\t')) j += 1;
    if (j < t.len and t[j] == closerOf(o).?) {
        const tail = std.mem.concat(arena, u8, &.{ "\n", indent }) catch @panic("OOM");
        return .{ .text = std.mem.concat(arena, u8, &.{ inner, tail }) catch @panic("OOM"), .back = tail.len };
    }
    return .{ .text = inner, .back = 0 };
}

/// 折叠快捷键的目标：包着第 li 行（起始行到收尾行）的段里最里层的——折叠时取还展开着的，展开时取折着的
fn foldTarget(s: *const State, li: u32, want_folded: bool) ?FoldRange {
    var best: ?FoldRange = null;
    for (s.fold_ranges.items) |r| {
        if (r.start > li) break;
        if (li > r.end or folded(s, r.start) != want_folded) continue;
        if (best == null or r.start >= best.?.start) best = r;
    }
    return best;
}

/// 打开的符号对应的收尾符号（括号、引号）
fn closerOf(ch: u8) ?u8 {
    return switch (ch) {
        '(' => ')',
        '[' => ']',
        '{' => '}',
        '"', '\'', '`' => ch,
        else => null,
    };
}

/// 打一个字符时的自动闭合（同 CodeMirror closeBrackets），做了返回真：
/// - 有选区时打括号、引号：用这一对包起来，选区留在里面；
/// - 后面正好是同一个收尾的括号、引号：跳过去不插；
/// - 打开的括号、引号，后面是空白、行尾或 `)]}:;>` 时补上收尾的那个，光标在中间（引号前面是字母数字时不补：don't）
fn autoClose(gpa: std.mem.Allocator, text: *std.ArrayList(u8), e: *ui.text_edit.Edit, ch: u8) !bool {
    const t = text.items;
    const quote = ch == '"' or ch == '\'' or ch == '`';
    if (e.hasSelection()) {
        const c = closerOf(ch) orelse return false;
        const s0 = e.start();
        const s1 = e.end();
        try text.insert(gpa, s1, c);
        try text.insert(gpa, s0, ch);
        e.anchor = s0 + 1;
        e.caret = s1 + 1;
        return true;
    }
    const at = e.caret;
    const next: ?u8 = if (at < t.len) t[at] else null;
    if ((quote or ch == ')' or ch == ']' or ch == '}') and next == ch) {
        e.collapse(at + 1);
        return true;
    }
    const c = closerOf(ch) orelse return false;
    if (next) |nx| if (!std.ascii.isWhitespace(nx) and std.mem.findScalar(u8, ")]}:;>", nx) == null) return false;
    if (quote and at > 0 and (std.ascii.isAlphanumeric(t[at - 1]) or t[at - 1] == '_')) return false;
    try text.insertSlice(gpa, at, &.{ ch, c });
    e.collapse(at + 1);
    return true;
}

/// 光标在空的一对括号、引号中间时退格：两个一起删，做了返回真
fn deletePair(text: *std.ArrayList(u8), e: *ui.text_edit.Edit) bool {
    if (e.hasSelection()) return false;
    const at = e.caret;
    if (at == 0 or at >= text.items.len) return false;
    if (closerOf(text.items[at - 1]) != text.items[at]) return false;
    _ = text.orderedRemove(at);
    _ = text.orderedRemove(at - 1);
    e.collapse(at - 1);
    return true;
}

/// 光标旁的括号和它配对的那个（字节偏移，前小后大）：先看光标前一个字符、再看光标后的（同 CodeMirror），
/// 按嵌套层数找配对的，最多扫 10000 个字符（同它的 maxScanDistance）；配不上的不标
fn matchBracket(t: []const u8, caret: u32) ?[2]u32 {
    const pairs = "()[]{}";
    const before: ?u32 = if (caret > 0) caret - 1 else null;
    const after: ?u32 = if (caret < t.len) caret else null;
    for ([_]?u32{ before, after }) |at| {
        const pos = at orelse continue;
        const k = std.mem.findScalar(u8, pairs, t[pos]) orelse continue;
        const open = k % 2 == 0;
        const self = pairs[k];
        const mate = pairs[if (open) k + 1 else k - 1];
        var depth: usize = 0;
        var i: usize = pos;
        var scanned: usize = 0;
        while (scanned < 10000) : (scanned += 1) {
            if (open) {
                i += 1;
                if (i >= t.len) break;
            } else {
                if (i == 0) break;
                i -= 1;
            }
            if (t[i] == self) depth += 1 else if (t[i] == mate) {
                if (depth == 0) return if (open) .{ pos, @intCast(i) } else .{ @intCast(i), pos };
                depth -= 1;
            }
        }
        return null;
    }
    return null;
}

// ───────────── 折叠 ─────────────

/// 能折叠的一段：start 行的最后一个非空白字符是开括号，配对的收尾在 end 行（end > start）；折起来藏掉中间的行，
/// 收尾那行还在（自己定的：CodeMirror 把收尾接在占位后面；这边不拼行，`} else {` 这类行也不丢内容）
const FoldRange = struct { start: u32, end: u32 };

/// 文字变了时重算能折叠的段（一遍扫括号，不管字符串和注释里的），折着的段对不上的放开
fn refreshFolds(s: *State, gpa: std.mem.Allocator, arena: std.mem.Allocator, t: []const u8) void {
    const h = std.hash.Wyhash.hash(0xF01D, t);
    if (s.fold_hash == h) return;
    s.fold_hash = h;
    s.fold_ranges.clearRetainingCapacity();
    const Open = struct { line: u32, eol: bool };
    var stack: std.ArrayList(Open) = .empty;
    var line: u32 = 0;
    for (t, 0..) |c, i| switch (c) {
        '\n' => line += 1,
        '{', '[', '(' => {
            // 后面到行尾都是空白：这是一段的开头
            var j = i + 1;
            while (j < t.len and (t[j] == ' ' or t[j] == '\t' or t[j] == '\r')) j += 1;
            stack.append(arena, .{ .line = line, .eol = j == t.len or t[j] == '\n' }) catch @panic("OOM");
        },
        '}', ']', ')' => if (stack.pop()) |o| if (o.eol and line > o.line + 1) {
            s.fold_ranges.append(gpa, .{ .start = o.line, .end = line }) catch @panic("OOM");
        },
        else => {},
    };
    std.mem.sort(FoldRange, s.fold_ranges.items, {}, struct {
        fn lt(_: void, a: FoldRange, b: FoldRange) bool {
            return a.start < b.start;
        }
    }.lt);
    var keep: usize = 0;
    for (s.folds.items) |f| if (rangeAt(s, f) != null) {
        s.folds.items[keep] = f;
        keep += 1;
    };
    s.folds.shrinkRetainingCapacity(keep);
}

/// 从第 line 行开始的能折叠的段（一行开头的只有一个：取最外层的）
fn rangeAt(s: *const State, line: u32) ?FoldRange {
    var best: ?FoldRange = null;
    for (s.fold_ranges.items) |r| {
        if (r.start > line) break;
        if (r.start == line and (best == null or r.end > best.?.end)) best = r;
    }
    return best;
}

fn folded(s: *const State, line: u32) bool {
    return std.mem.findScalar(u32, s.folds.items, line) != null;
}

/// 切换一段的折叠（start 是它的起始行）
fn toggleFold(s: *State, gpa: std.mem.Allocator, start: u32) void {
    if (std.mem.findScalar(u32, s.folds.items, start)) |k| {
        _ = s.folds.orderedRemove(k);
        return;
    }
    var at: usize = 0;
    while (at < s.folds.items.len and s.folds.items[at] < start) at += 1;
    s.folds.insert(gpa, at, start) catch @panic("OOM");
}

/// 看得见的行：没有折叠时就是第 k 行；有时是没藏的行的列表（从小到大）
const Rows = struct {
    map: ?[]const u32,
    lines: usize,

    fn count(r: Rows) usize {
        return if (r.map) |m| m.len else r.lines;
    }
    fn line(r: Rows, k: usize) usize {
        return if (r.map) |m| m[k] else k;
    }
    /// 第 li 行是第几个看得见的行（藏着的取它前面那个）
    fn rowOf(r: Rows, li: usize) usize {
        const m = r.map orelse return li;
        var lo: usize = 0;
        var hi: usize = m.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            if (m[mid] <= li) lo = mid + 1 else hi = mid;
        }
        return lo -| 1;
    }
};

/// 按折着的段算看得见的行；光标落在藏着的行里时先把那一段放开（同 CodeMirror）
fn visibleRows(arena: std.mem.Allocator, s: *State, starts: []const u32, caret_line: usize) Rows {
    var k: usize = 0;
    while (k < s.folds.items.len) {
        const r = rangeAt(s, s.folds.items[k]) orelse {
            k += 1;
            continue;
        };
        if (caret_line > r.start and caret_line < r.end) _ = s.folds.orderedRemove(k) else k += 1;
    }
    if (s.folds.items.len == 0) return .{ .map = null, .lines = starts.len };
    var out: std.ArrayList(u32) = .empty;
    out.ensureTotalCapacity(arena, starts.len) catch @panic("OOM");
    var skip_to: usize = 0;
    for (0..starts.len) |li| {
        if (li < skip_to) continue;
        out.appendAssumeCapacity(@intCast(li));
        if (folded(s, @intCast(li))) if (rangeAt(s, @intCast(li))) |r| {
            skip_to = r.end;
        };
    }
    return .{ .map = out.items, .lines = starts.len };
}

/// 点了折叠标记 / 占位：切换这一段；折起来时光标在藏掉的行里就移到起始行的行尾（同 CodeMirror）。下一帧生效
fn foldToggle(g: *Gui, s: *State, t: []const u8, starts: []const u32, r: FoldRange) void {
    const li = lineOf(starts, s.edit.caret);
    if (!folded(s, r.start) and li > r.start and li < r.end) s.edit.collapse(lineEnd(starts, t, r.start));
    toggleFold(s, g.gpa(), r.start);
    g.core.wakeAt(g.input().time);
}

/// 这一帧建了的行里第 li 行是第几个（没建是 null）
fn builtIndex(s: *const State, li: usize) ?usize {
    return std.mem.findScalar(u32, s.line_of.items, @intCast(li));
}

/// 每行开头的字节偏移（至少一行；末尾的换行后面还有一个空行）
fn lineStarts(a: std.mem.Allocator, t: []const u8) []const u32 {
    var list: std.ArrayList(u32) = .empty;
    list.append(a, 0) catch @panic("OOM");
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, t, i, '\n')) |nl| {
        list.append(a, @intCast(nl + 1)) catch @panic("OOM");
        i = nl + 1;
    }
    return list.items;
}

/// 整篇从 before 换成 after 时改到的行（after 里的，从 0 起、含两头）：去掉相同的开头和结尾，中间那段跨的行；
/// 只删不加时是删的位置那一行。starts 是 after 的行首
fn changedLines(before: []const u8, after: []const u8, starts: []const u32) [2]u32 {
    const n = @min(before.len, after.len);
    const prefix = std.mem.findDiff(u8, before, after) orelse n;
    var suffix: usize = 0;
    while (suffix < n - prefix and before[before.len - 1 - suffix] == after[after.len - 1 - suffix]) suffix += 1;
    const end = after.len - suffix; // after 里改动段是 [prefix, end)
    const first = lineOf(starts, @intCast(prefix));
    const last = if (end > prefix) lineOf(starts, @intCast(end - 1)) else first;
    return .{ @intCast(first), @intCast(last) };
}

/// 偏移在第几行
fn lineOf(starts: []const u32, offset: u32) usize {
    var lo: usize = 0;
    var hi: usize = starts.len;
    while (hi - lo > 1) {
        const mid = (lo + hi) / 2;
        if (starts[mid] <= offset) lo = mid else hi = mid;
    }
    return lo;
}

/// 第 i 行的结束（不含换行）
fn lineEnd(starts: []const u32, t: []const u8, i: usize) u32 {
    return if (i + 1 < starts.len) starts[i + 1] - 1 else @intCast(t.len);
}

/// 开头的空格和制表符
fn leadingSpace(line: []const u8) []const u8 {
    var i: usize = 0;
    while (i < line.len and (line[i] == ' ' or line[i] == '\t')) i += 1;
    return line[0..i];
}

/// 一行里第 col 个码点的字节偏移（超出时是行尾）
fn byteOfColumn(line: []const u8, col: usize) usize {
    var it: std.unicode.Utf8Iterator = .{ .bytes = line, .i = 0 };
    var k: usize = 0;
    while (k < col) : (k += 1) if (it.nextCodepointSlice() == null) break;
    return it.i;
}

/// 等宽字体里一个码点占几格：东亚宽字符（中日韩、全角）两格，其余一格（同终端的 wcwidth 粗分）
fn cellWidth(cp: u21) u8 {
    const wide = (cp >= 0x1100 and cp <= 0x115F) or (cp >= 0x2E80 and cp <= 0xA4CF and cp != 0x303F) or (cp >= 0xAC00 and cp <= 0xD7A3) or
        (cp >= 0xF900 and cp <= 0xFAFF) or (cp >= 0xFE30 and cp <= 0xFE4F) or (cp >= 0xFF00 and cp <= 0xFF60) or (cp >= 0xFFE0 and cp <= 0xFFE6) or
        (cp >= 0x1F300 and cp <= 0x1FAFF) or (cp >= 0x20000 and cp <= 0x3FFFD);
    return if (wide) 2 else 1;
}

/// 一段文字占几格
pub fn cells(s: []const u8) usize {
    var it = std.unicode.Utf8Iterator{ .bytes = s, .i = 0 };
    var n: usize = 0;
    while (it.nextCodepoint()) |cp| n += cellWidth(cp);
    return n;
}

/// 一行里第 col 格处的字节偏移；落在宽字符中间时取它前面，超出行尾取行尾
fn byteOfCell(line: []const u8, col: usize) usize {
    var it = std.unicode.Utf8Iterator{ .bytes = line, .i = 0 };
    var n: usize = 0;
    while (true) {
        const before = it.i;
        const cp = it.nextCodepoint() orelse return line.len;
        n += cellWidth(cp);
        if (n > col) return before;
    }
}

/// 光标上下移 delta 行，按最初的列（按等宽的格数：中文占两格，上下对得齐）；已经在第一行 / 最后一行时到开头 / 末尾（同浏览器）
fn moveLines(s: *State, t: []const u8, starts: []const u32, rows: Rows, delta: isize, extend: bool) void {
    const li = lineOf(starts, s.edit.caret);
    const ls = starts[li];
    if (s.goal == null) s.goal = cells(t[ls..s.edit.caret]);
    // 按看得见的行移：折着的段里藏着的行跳过
    const last: isize = @intCast(rows.count() - 1);
    const want = @as(isize, @intCast(rows.rowOf(li))) + delta;
    if (want < 0) s.edit.caret = 0 else if (want > last) s.edit.caret = @intCast(t.len) else {
        const to: usize = rows.line(@intCast(want));
        const line_text = t[starts[to]..lineEnd(starts, t, to)];
        s.edit.caret = @intCast(starts[to] + byteOfCell(line_text, s.goal.?));
    }
    if (!extend) s.edit.anchor = s.edit.caret;
    s.reveal = .nearest;
}

/// 文字、语言或语义着色变了才重新分词：把每行的分段换成行内偏移存在状态里（缓冲会搬家，不存指针）。
/// 有语义着色时先把词法的颜色摊到每个字节、盖上语义的，再按行合并成分段（一个字节一个颜色令牌，只在变了时做）
fn refreshHighlight(s: *State, gpa: std.mem.Allocator, arena: std.mem.Allocator, t: []const u8, starts: []const u32, lang: Lang, tokens: []const Token) void {
    var hasher = std.hash.Wyhash.init(@intFromEnum(lang));
    hasher.update(t);
    hasher.update(std.mem.sliceAsBytes(tokens));
    const h = hasher.final();
    if (s.hl_hash == h) return;
    s.hl_hash = h;
    s.runs.clearRetainingCapacity();
    s.run_start.clearRetainingCapacity();
    const lines = code_block.highlight(arena, t, lang) catch &.{};
    if (tokens.len == 0) {
        for (starts, 0..) |ls, i| {
            s.run_start.append(gpa, @intCast(s.runs.items.len)) catch @panic("OOM");
            if (i >= lines.len) continue;
            for (lines[i]) |seg| {
                const end = @intFromPtr(seg.text.ptr) + seg.text.len - @intFromPtr(t.ptr) - ls;
                s.runs.append(gpa, .{ .end = @intCast(end), .color = seg.color }) catch @panic("OOM");
            }
        }
        s.run_start.append(gpa, @intCast(s.runs.items.len)) catch @panic("OOM");
        return;
    }
    const colors = arena.alloc(ui.Color, t.len) catch @panic("OOM");
    @memset(colors, .unset);
    for (lines) |line| for (line) |seg| {
        const from = @intFromPtr(seg.text.ptr) - @intFromPtr(t.ptr);
        @memset(colors[from..][0..seg.text.len], seg.color);
    };
    for (tokens) |tk| if (tk.start < tk.end and tk.end <= t.len) @memset(colors[tk.start..tk.end], tk.color);
    // 分段只在字符边界上切：偏移不对的标记（按 UTF-16 算的、对着旧文字的）不能把一个字切成两段（排版要合法的 UTF-8）
    for (1..t.len) |i| if (t[i] & 0xC0 == 0x80) {
        colors[i] = colors[i - 1];
    };
    for (starts, 0..) |ls, i| {
        s.run_start.append(gpa, @intCast(s.runs.items.len)) catch @panic("OOM");
        const le = lineEnd(starts, t, i);
        var at: usize = ls;
        while (at < le) {
            const c = colors[at];
            var end = at + 1;
            while (end < le and colors[end] == c) end += 1;
            s.runs.append(gpa, .{ .end = @intCast(end - ls), .color = c }) catch @panic("OOM");
            at = end;
        }
    }
    s.run_start.append(gpa, @intCast(s.runs.items.len)) catch @panic("OOM");
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "代码编辑器：行编辑（复制 / 删行 / 合并 / 大小写 / 上下移 / 上下另起一行，同 IDEA）" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var t: std.ArrayList(u8) = .empty;
    defer t.deinit(gpa);
    const Case = struct { text: []const u8, edit: ui.text_edit.Edit, op: LineOp, want: []const u8, caret: u32, anchor: ?u32 = null };
    const cases = [_]Case{
        // Ctrl+D 没有选区：复制这行到下面，光标到新行同一列
        .{ .text = "ab\ncd\n", .edit = .{ .caret = 1, .anchor = 1 }, .op = .duplicate, .want = "ab\nab\ncd\n", .caret = 4 },
        // Ctrl+D 有选区：紧跟着再来一份、选中新的
        .{ .text = "xyz", .edit = .{ .anchor = 0, .caret = 2 }, .op = .duplicate, .want = "xyxyz", .caret = 4, .anchor = 2 },
        // Ctrl+Y：删掉这行，光标留在原来的列；最后一行连前面的换行一起删
        .{ .text = "aaa\nbbbb\nc", .edit = .{ .caret = 6, .anchor = 6 }, .op = .delete_line, .want = "aaa\nc", .caret = 5 },
        .{ .text = "aaa\nbbb", .edit = .{ .caret = 5, .anchor = 5 }, .op = .delete_line, .want = "aaa", .caret = 1 },
        // 选区止于下一行行首时那行不算
        .{ .text = "a\nb\nc\n", .edit = .{ .anchor = 0, .caret = 4 }, .op = .delete_line, .want = "c\n", .caret = 0 },
        // Ctrl+Shift+J：去掉换行和下一行的缩进，中间一个空格，光标在接缝
        .{ .text = "if (x) {\n    y();\n}", .edit = .{ .caret = 2, .anchor = 2 }, .op = .join, .want = "if (x) { y();\n}", .caret = 8 },
        // Ctrl+Shift+U：词里有小写就变大写、选中它；再按变回小写
        .{ .text = "let fooBar = 1", .edit = .{ .caret = 6, .anchor = 6 }, .op = .toggle_case, .want = "let FOOBAR = 1", .caret = 10, .anchor = 4 },
        .{ .text = "FOO", .edit = .{ .anchor = 0, .caret = 3 }, .op = .toggle_case, .want = "foo", .caret = 3, .anchor = 0 },
        // Alt+Shift+↑↓：和上一行 / 下一行换位置，光标跟着走；第一行不再上移、不移到末尾的空行后面
        .{ .text = "a\nbb\nc\n", .edit = .{ .caret = 3, .anchor = 3 }, .op = .move_up, .want = "bb\na\nc\n", .caret = 1 },
        .{ .text = "a\nbb\nc\n", .edit = .{ .caret = 3, .anchor = 3 }, .op = .move_down, .want = "a\nc\nbb\n", .caret = 5 },
        .{ .text = "a\nb", .edit = .{ .caret = 0, .anchor = 0 }, .op = .move_up, .want = "a\nb", .caret = 0 },
        .{ .text = "a\nb\n", .edit = .{ .caret = 2, .anchor = 2 }, .op = .move_down, .want = "a\nb\n", .caret = 2 },
        // Shift+Enter：在这行下面另起一行（开括号后多缩进一级）；Ctrl+Alt+Enter：上面另起一行、缩进同这行
        .{ .text = "fn f() {", .edit = .{ .caret = 2, .anchor = 2 }, .op = .line_after, .want = "fn f() {\n    ", .caret = 13 },
        .{ .text = "    x;", .edit = .{ .caret = 5, .anchor = 5 }, .op = .line_before, .want = "    \n    x;", .caret = 4 },
    };
    for (cases) |c| {
        t.clearRetainingCapacity();
        try t.appendSlice(gpa, c.text);
        var e = c.edit;
        try lineOp(gpa, a, &t, &e, c.op, .zig);
        testing.expectEqualStrings(c.want, t.items) catch |err| {
            std.debug.print("{t}\n", .{c.op});
            return err;
        };
        try testing.expectEqual(c.caret, e.caret);
        try testing.expectEqual(c.anchor orelse c.caret, e.anchor);
    }
}

test "代码编辑器：Ctrl+W 一级级扩大选区（词 → 引号里 → 连引号 → 括号里 → 连括号 → 整行 → 整篇）" {
    const t = "    f(a, \"bc d\");\nx";
    var r: [2]u32 = .{ 11, 11 }; // “bc d” 里的 c
    const want = [_][]const u8{ "bc", "bc d", "\"bc d\"", "a, \"bc d\"", "(a, \"bc d\")", "f(a, \"bc d\");", "    f(a, \"bc d\");", t };
    for (want) |w| {
        r = extendRange(t, r[0], r[1]) orelse return error.TestExpectedEqual;
        try testing.expectEqualStrings(w, t[r[0]..r[1]]);
    }
    try testing.expect(extendRange(t, 0, @intCast(t.len)) == null);
}

test "代码编辑器：外面换掉文字时算出改到的行（闪一下用）" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { before: []const u8, after: []const u8, want: [2]u32 }{
        .{ .before = "a\nb\nc\n", .after = "a\nB\nc\n", .want = .{ 1, 1 } },
        .{ .before = "a\nb\nc\n", .after = "a\nb\nx\ny\nc\n", .want = .{ 2, 3 } },
        .{ .before = "a\nb\nc\n", .after = "a\nc\n", .want = .{ 1, 1 } },
        .{ .before = "", .after = "x\ny", .want = .{ 0, 1 } },
        .{ .before = "a\nb\n", .after = "Z\nb\nQ\n", .want = .{ 0, 2 } },
    };
    for (cases) |c| try testing.expectEqual(c.want, changedLines(c.before, c.after, lineStarts(a, c.after)));
}

test "代码编辑器：选中一个词时可见行里同名的词铺高亮；多行选区的行尾底色铺到右边；输入法预编辑画在光标行；↑↓ 按等宽格数对齐中文；横向范围按最宽的行" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        r: ?Result = null,
        fn build(g: *Gui, d: *@This()) void {
            d.r = g.codeEditor("代码", &d.text, .{ .height_px = 200, .lang = .plain });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    const long_line: [120]u8 = @splat('x');
    try d.text.appendSlice(testing.allocator, "let total = 1;\nconst subtotal = total + total;\n中文中文ab\nabcdefgh\n" ++ long_line);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    for (0..2) |_| try h.frame();
    // 选中第一行的 total：第二行两个完整的 total 铺高亮，subtotal 里的不算
    const s = d.r.?.state;
    // 没聚焦时选区收起来：先聚焦
    g.core.requestFocus(s.body);
    try h.frame();
    s.edit.anchor = 4;
    s.edit.caret = 9;
    try h.frame();
    var lines = try h.all(.{ .component = "code_editor", .part = "line" });
    const marks = lines[1].node.edit.?.marks;
    try testing.expectEqual(@as(usize, 2), marks.len);
    try testing.expectEqual(ui.Color.highlight, marks[0].background);
    try testing.expectEqualStrings("total", lines[1].node.text[marks[0].start..marks[0].end]);
    try testing.expectEqual(@as(u32, 17), marks[0].start);
    // 从第一行选到第二行中间：第一行的换行也选了，第二行没有
    s.edit.anchor = 2;
    s.edit.caret = 20;
    try h.frame();
    lines = try h.all(.{ .component = "code_editor", .part = "line" });
    try testing.expect(lines[0].node.edit.?.select_eol);
    try testing.expect(!lines[1].node.edit.?.select_eol);
    // 聚焦后输入法组字：光标行带上预编辑的字
    s.edit.collapse(8);
    try h.frameWith(.{ .preedit = "zhong" });
    lines = try h.all(.{ .component = "code_editor", .part = "line" });
    try testing.expectEqualStrings("zhong", lines[0].node.edit.?.preedit);
    try testing.expectEqualStrings("", lines[1].node.edit.?.preedit);
    // 第 4 行第 6 格（abcdef|）按 ↑：到第 3 行的第 6 格，即“中文中”之后（字节 9）
    const l4: u32 = @intCast(std.mem.find(u8, d.text.items, "abcdefgh").?);
    const l3: u32 = @intCast(std.mem.find(u8, d.text.items, "中文").?);
    s.edit.collapse(l4 + 6);
    s.goal = null;
    try h.press(.up);
    try testing.expectEqual(l3 + 9, s.edit.caret);
    // 横向：代码列至少有最宽的一行（120 格）宽，不管它建没建
    try testing.expectEqual(@as(usize, 120), s.widest);
    try h.frame();
    const code = try h.get(.{ .component = "code_editor", .part = "code" });
    try testing.expect(code.box.w >= 120 * s.cell_px);
}

test "代码编辑器：行尾是开括号的行有折叠标记，点了藏掉中间的行（收尾行还在、行号跳过）、后面出…占位；↓ 跳过藏着的行；光标进去就展开" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        r: ?Result = null,
        fn build(g: *Gui, d: *@This()) void {
            d.r = g.codeEditor("代码", &d.text, .{ .height_px = 240 });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    try d.text.appendSlice(testing.allocator, "function f() {\n  const a = 1;\n  const b = 2;\n}\nf();");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    for (0..2) |_| try h.frame();
    // 展开着的折叠标记只在指针停在行号栏上时显示；只有第一行能折叠
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "code_editor", .part = "fold_marker" }));
    try h.hover(.{ .component = "code_editor", .part = "gutter" });
    for (0..2) |_| try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "code_editor", .part = "fold_marker" }));
    try h.click(.{ .component = "code_editor", .part = "fold_marker" });
    for (0..2) |_| try h.frame();
    try testing.expectEqual(&kit.lucide.chevron_right, (try h.get(.{ .component = "code_editor", .part = "fold_marker" })).node.vector.?);
    // 中间两行藏掉：剩 3 行，行号 1、4、5
    try testing.expectEqual(@as(usize, 3), h.count(.{ .component = "code_editor", .part = "line" }));
    _ = try h.get(.{ .component = "code_editor", .part = "number", .text = "4" });
    try testing.expect(h.find(.{ .component = "code_editor", .part = "number", .text = "2" }) == null);
    _ = try h.get(.{ .component = "code_editor", .part = "fold_placeholder", .text = "…" });
    // 光标在第一行按 ↓：到第 4 行（}）
    const s = d.r.?.state;
    g.core.requestFocus(s.body);
    try h.frame();
    s.edit.collapse(3);
    try h.press(.down);
    try h.frame();
    try testing.expectEqual(@as(usize, 4), d.r.?.line);
    // 程序把光标放进藏着的第 2 行：那一段展开
    d.r.?.goTo(2, 3);
    for (0..2) |_| try h.frame();
    try testing.expectEqual(@as(usize, 5), h.count(.{ .component = "code_editor", .part = "line" }));
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "code_editor", .part = "fold_placeholder" }));
}

test "代码编辑器：打字弹出补全（关键字和文档里的词，前缀优先），↑↓ 选、Enter 接受不换行，空格关掉；自定义来源、点一项接受" {
    const Src = struct {
        fn complete(_: ?*anyopaque, a: std.mem.Allocator, ctx: Completion.Context) []const Completion.Item {
            _ = ctx;
            const items = a.alloc(Completion.Item, 2) catch @panic("OOM");
            items[0] = .{ .label = "println", .detail = "fn(fmt) void", .kind = .function };
            items[1] = .{ .label = "print", .insert = "print()", .kind = .function };
            return items;
        }
    };
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        r: ?Result = null,
        custom: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            d.r = g.codeEditor("代码", &d.text, .{ .height_px = 240, .completion = if (d.custom) .{ .source = Src.complete } else null });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    try d.text.appendSlice(testing.allocator, "let total = 1;\nlet tower = 2;\n");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 700, .height = 400 });
    for (0..2) |_| try h.frame();
    const s = d.r.?.state;
    g.core.requestFocus(s.body);
    try h.frame();
    s.edit.collapse(@intCast(d.text.items.len));
    try h.typeText("t");
    try h.typeText("o");
    try h.frame();
    try testing.expect(s.cmp_open);
    const items = try h.all(.{ .component = "code_editor", .part = "completion_item" });
    // 前缀对上的 total、tower 在前（一样长按字母），第一项选中
    try testing.expectEqualStrings("total", items[0].node.text);
    try testing.expectEqualStrings("tower", items[1].node.text);
    try testing.expect(items[0].node.props.a11y.selected == .yes);
    try h.press(.down);
    try h.press(.enter);
    try h.frame();
    try testing.expectEqualStrings("let total = 1;\nlet tower = 2;\ntower", d.text.items);
    try testing.expect(!s.cmp_open);
    // 再打一个字弹出来，打空格就关掉
    try h.typeText(" ");
    try h.typeText("l");
    try h.frame();
    try testing.expect(s.cmp_open);
    try h.typeText(" ");
    try h.frame();
    try testing.expect(!s.cmp_open);
    // 自定义来源：筛出两项，短的在前；点 println 接受，右边是说明
    d.custom = true;
    try h.typeText("pr");
    try h.frame();
    _ = try h.get(.{ .component = "code_editor", .part = "completion_detail", .text = "fn(fmt) void" });
    const listed = try h.all(.{ .component = "code_editor", .part = "completion_item" });
    try testing.expectEqualStrings("print", listed[0].node.text);
    try h.click(.{ .component = "code_editor", .part = "completion_item", .text = "println" });
    for (0..2) |_| try h.frame();
    try testing.expect(std.mem.endsWith(u8, d.text.items, " println"));
    try testing.expectEqual(s.body, g.core.input.focused);
}

test "代码编辑器：Ctrl+F 打开搜索面板（选区当要找的字），命中铺高亮、计数；Enter 到下一个并绕回；替换、全部替换各一步撤销；Esc 关掉" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        r: ?Result = null,
        fn build(g: *Gui, d: *@This()) void {
            d.r = g.codeEditor("代码", &d.text, .{ .height_px = 240, .lang = .plain });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    try d.text.appendSlice(testing.allocator, "foo bar\nFoo foo\nfood");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 700, .height = 400 });
    for (0..2) |_| try h.frame();
    const s = d.r.?.state;
    g.core.requestFocus(s.body);
    try h.frame();
    s.edit.anchor = 0;
    s.edit.caret = 3;
    try h.frameWith(.{ .hotkeys = &.{.{ .key = 'F', .ctrl = true }} });
    for (0..2) |_| try h.frame();
    try testing.expect(s.search_open);
    try testing.expectEqualStrings("foo", s.search_query.items);
    // 不区分大小写：foo、Foo、foo、food 里的 foo 四个；第二行两个高亮
    try testing.expectEqual(@as(usize, 4), s.matches.items.len);
    const lines = try h.all(.{ .component = "code_editor", .part = "line" });
    try testing.expectEqual(@as(usize, 2), lines[1].node.edit.?.marks.len);
    _ = try h.get(.{ .component = "code_editor", .part = "search_count", .text = "1/4" });
    // 整词：food 不算
    s.search_word = true;
    s.match_key = null;
    try h.frame();
    try testing.expectEqual(@as(usize, 3), s.matches.items.len);
    // 下一个：第二行的 Foo；再两次绕回第一个
    for ([_]u32{ 8, 12, 0 }) |want| {
        pushOp(&g, s, .{ .find = 1 });
        try h.frame();
        try testing.expectEqual(want, s.edit.start());
    }
    // 替换当前选中的（第一个 foo）再到下一个；全部替换；各一步撤销
    try s.search_replace.appendSlice(testing.allocator, "qux");
    pushOp(&g, s, .replace_one);
    try h.frame();
    try testing.expectEqualStrings("qux bar\nFoo foo\nfood", d.text.items);
    pushOp(&g, s, .replace_all);
    try h.frame();
    try testing.expectEqualStrings("qux bar\nqux qux\nfood", d.text.items);
    d.r.?.undo();
    try h.frame();
    try testing.expectEqualStrings("qux bar\nFoo foo\nfood", d.text.items);
    // Esc 关掉面板
    try h.frameWith(.{ .escape = true });
    try h.frame();
    try testing.expect(!s.search_open);
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "code_editor", .part = "search" }));
}

test "代码编辑器：版本控制标记——新增 / 修改的行是行号右边的色条（一行一段），删除的位置是横条" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.codeEditor("代码", &d.text, .{ .height_px = 200, .line_changes = &.{ .{ .line = 0, .count = 2, .kind = .added }, .{ .line = 3, .kind = .modified }, .{ .line = 4, .count = 0, .kind = .deleted } } });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    try d.text.appendSlice(testing.allocator, "a\nb\nc\nd\ne\nf");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    try h.frame();
    const marks = try h.all(.{ .component = "code_editor", .part = "change_marker" });
    try testing.expectEqual(@as(usize, 4), marks.len);
    try testing.expectEqual(ui.Color.editor_vcs_added, marks[0].node.props.look.background);
    try testing.expectEqual(ui.Color.editor_vcs_modified, marks[2].node.props.look.background);
    try testing.expectEqual(ui.Color.editor_vcs_deleted, marks[3].node.props.look.background);
    // 色条和行一样高、贴着行号的结束边；横条扁
    const num = try h.get(.{ .component = "code_editor", .part = "number", .text = "1" });
    try testing.expectApproxEqAbs(num.box.h, marks[0].box.h, 0.5);
    try testing.expect(marks[3].box.h < 4);
}

test "代码编辑器：语义着色盖在词法高亮上，没盖到的字沿用词法的颜色；去掉后恢复" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        tokens: []const Token = &.{},
        fn build(g: *Gui, d: *@This()) void {
            _ = g.codeEditor("代码", &d.text, .{ .height_px = 200, .lang = .zig, .tokens = d.tokens });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    try d.text.appendSlice(testing.allocator, "fn f(count: u8) u8 {\n    return count;\n}");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    try h.frame();
    const Find = struct {
        fn color(hh: anytype, line: []const u8, at: u32) !ui.Color {
            const n = try hh.get(.{ .component = "code_editor", .part = "line", .text = line });
            for (n.node.edit.?.runs) |r| if (at < r.end) return r.color;
            return error.NotFound;
        }
    };
    // 词法：count 不上色
    try testing.expectEqual(ui.Color.unset, try Find.color(&h, "fn f(count: u8) u8 {", 5));
    // 语义：参数 count（两处）、函数名 f
    d.tokens = &.{ .{ .start = 3, .end = 4, .color = .code_function }, .{ .start = 5, .end = 10, .color = .code_parameter }, .{ .start = 32, .end = 37, .color = .code_parameter } };
    try h.frame();
    try testing.expectEqual(ui.Color.code_parameter, try Find.color(&h, "fn f(count: u8) u8 {", 5));
    try testing.expectEqual(ui.Color.code_parameter, try Find.color(&h, "    return count;", 11));
    try testing.expectEqual(ui.Color.code_keyword, try Find.color(&h, "fn f(count: u8) u8 {", 0));
    try testing.expectEqual(ui.Color.code_type, try Find.color(&h, "fn f(count: u8) u8 {", 12));
    d.tokens = &.{};
    try h.frame();
    try testing.expectEqual(ui.Color.unset, try Find.color(&h, "fn f(count: u8) u8 {", 5));
}

test "代码编辑器：行号、当前行底色、按语言分段上色；只建看得见的行；Enter 沿用缩进，↑↓ 保持列，Home 先到缩进" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        r: ?Result = null,
        fn build(g: *Gui, d: *@This()) void {
            d.r = g.codeEditor("代码", &d.text, .{ .height_px = 200 });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    try d.text.appendSlice(testing.allocator, "function total(items: Item[]) {\n  return 0;\n}");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 3), h.count(.{ .component = "code_editor", .part = "line" }));
    try testing.expectEqual(@as(usize, 3), h.count(.{ .component = "code_editor", .part = "number" }));
    // 第一行：关键字、函数名、括号各自一段；光标在开头，它是当前行
    const line0 = try h.get(.{ .component = "code_editor", .part = "line", .text = "function total(items: Item[]) {" });
    const runs = line0.node.edit.?.runs;
    try testing.expectEqual(ui.Color.code_keyword, runs[0].color);
    try testing.expect(for (runs) |r| {
        if (r.color == .code_function) break true;
    } else false);
    try testing.expectEqual(ui.Color.editor_caret_row, line0.node.props.look.background);
    // 行高 1.6 倍字号
    const font = h.arranged.?.font_px[line0.index];
    try testing.expectApproxEqAbs(font * 1.6, line0.box.h, 0.5);
    const num = try h.get(.{ .component = "code_editor", .part = "number", .text = "1" });
    try testing.expectEqual(ui.Color.editor_line_number_current, num.node.props.look.foreground);
    try testing.expectApproxEqAbs(line0.box.y, num.box.y, 0.5);

    // 点第二行、End、Enter：新行沿用两个空格的缩进
    try h.click(.{ .component = "code_editor", .part = "line", .text = "  return 0;" });
    try testing.expectEqual(@as(usize, 2), d.r.?.line);
    try h.press(.end);
    try h.press(.enter);
    try h.typeText("x");
    try testing.expectEqualStrings("function total(items: Item[]) {\n  return 0;\n  x\n}", d.text.items);
    // Home 先到缩进后，再按到行首
    try h.press(.home);
    try h.frame();
    try testing.expectEqual(@as(usize, 3), d.r.?.column);
    try h.press(.home);
    try h.frame();
    try testing.expectEqual(@as(usize, 1), d.r.?.column);
    // ↑ 到上一行同一列，再 ↑ 到第一行
    try h.press(.end);
    try h.press(.up);
    try h.frame();
    try testing.expectEqual(@as(usize, 2), d.r.?.line);
    try testing.expectEqual(@as(usize, 4), d.r.?.column);
    try h.press(.up);
    try h.frame();
    try testing.expectEqual(@as(usize, 1), d.r.?.line);
    try testing.expectEqual(@as(usize, 4), d.r.?.column);
    // 撤销回到打字之前
    try h.frameWith(.{ .edits = &.{.{ .key = .undo }} });
    try h.frameWith(.{ .edits = &.{.{ .key = .undo }} });
    try testing.expectEqualStrings("function total(items: Item[]) {\n  return 0;\n}", d.text.items);
}

test "代码编辑器：外面换掉整篇文字（replace_with）是一步可撤销的修改" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        replace: ?[]const u8 = null,
        r: ?Result = null,
        fn build(g: *Gui, d: *@This()) void {
            d.r = g.codeEditor("代码", &d.text, .{ .height_px = 200, .replace_with = d.replace });
            d.replace = null;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    try d.text.appendSlice(testing.allocator, "const a = 1;\n");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    try h.frame();
    d.replace = "const b = 2;\nconst c = 3;\n";
    try h.frame();
    try testing.expect(d.r.?.changed);
    try testing.expectEqualStrings("const b = 2;\nconst c = 3;\n", d.text.items);
    try testing.expect(d.r.?.canUndo());
    d.r.?.undo();
    try h.frame();
    try testing.expectEqualStrings("const a = 1;\n", d.text.items);
}

test "代码编辑器：Ctrl+/ 切换行注释（共同缩进处加、都注释了就去掉、空行不动），没有选区时光标到下一行" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var t: std.ArrayList(u8) = .empty;
    defer t.deinit(gpa);
    try t.appendSlice(gpa, "fn f() void {\n    a();\n\n        b();\n}\n");
    // 选中中间三行（到第 5 行行首，不算那行）
    var e: ui.text_edit.Edit = .{ .anchor = 14, .caret = 37 };
    try toggleComment(gpa, a, &t, &e, "//");
    try testing.expectEqualStrings("fn f() void {\n    // a();\n\n    //     b();\n}\n", t.items);
    try testing.expectEqualStrings("    // a();\n\n    //     b();", t.items[e.start()..e.end()]);
    try toggleComment(gpa, a, &t, &e, "//");
    try testing.expectEqualStrings("fn f() void {\n    a();\n\n        b();\n}\n", t.items);
    // 没有选区：注释光标那行，光标到下一行同一列
    e = .{ .anchor = 2, .caret = 2 };
    try toggleComment(gpa, a, &t, &e, "//");
    try testing.expectEqualStrings("// fn f() void {\n    a();\n\n        b();\n}\n", t.items);
    try testing.expectEqual(@as(u32, 17 + 2), e.caret);
}

test "代码编辑器：Enter 的缩进（开括号后多一级、括号中间收尾另起一行、Zig 多行字符串接着写 \\\\）" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const plain = newlineFor(a, .zig, "    x = 1;", 10, 10);
    try testing.expectEqualStrings("\n    ", plain.text);
    const open = newlineFor(a, .zig, "    if (x) {", 12, 12);
    try testing.expectEqualStrings("\n        ", open.text);
    const pair = newlineFor(a, .zig, "  f({})", 5, 5);
    try testing.expectEqualStrings("\n      \n  ", pair.text);
    try testing.expectEqual(@as(usize, 3), pair.back);
    const str = newlineFor(a, .zig, "    \\\\abc", 9, 9);
    try testing.expectEqualStrings("\n    \\\\", str.text);
    // Markdown 不管括号
    try testing.expectEqualStrings("\n", newlineFor(a, .markdown, "[a](", 4, 4).text);
}

test "代码编辑器：IDEA 的行编辑快捷键接在按键上（Ctrl+D / Ctrl+Y 删行、Ctrl+Shift+Z 重做、Ctrl+W、Alt+Shift+↓）" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        r: ?Result = null,
        fn build(g: *Gui, d: *@This()) void {
            d.r = g.codeEditor("代码", &d.text, .{ .lang = .zig, .height_px = 200 });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    try d.text.appendSlice(testing.allocator, "a();\nb();\n");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    for (0..2) |_| try h.frame();
    const s = d.r.?.state;
    g.core.requestFocus(s.body);
    try h.frame();
    s.edit.collapse(1);
    try h.frameWith(.{ .hotkeys = &.{.{ .key = 'D', .ctrl = true }} });
    try testing.expectEqualStrings("a();\na();\nb();\n", d.text.items);
    // Ctrl+Y 删行（它同时会带一个不带 shift 的重做键，编辑器不认）
    try h.frameWith(.{ .hotkeys = &.{.{ .key = 'Y', .ctrl = true }}, .edits = &.{.{ .key = .redo }} });
    try testing.expectEqualStrings("a();\nb();\n", d.text.items);
    // 撤销删行，Ctrl+Shift+Z 重做
    try h.frameWith(.{ .edits = &.{.{ .key = .undo }} });
    try testing.expectEqualStrings("a();\na();\nb();\n", d.text.items);
    try h.frameWith(.{ .edits = &.{.{ .key = .redo, .shift = true }} });
    try testing.expectEqualStrings("a();\nb();\n", d.text.items);
    // Ctrl+W 选中词、再按选中整行；Ctrl+Shift+W 缩回去
    s.edit.collapse(5);
    try h.frameWith(.{ .hotkeys = &.{.{ .key = 'W', .ctrl = true }} });
    try testing.expectEqualStrings("b", d.text.items[s.edit.start()..s.edit.end()]);
    try h.frameWith(.{ .hotkeys = &.{.{ .key = 'W', .ctrl = true }} });
    try testing.expectEqualStrings("b();", d.text.items[s.edit.start()..s.edit.end()]);
    try h.frameWith(.{ .hotkeys = &.{.{ .key = 'W', .ctrl = true, .shift = true }} });
    try testing.expectEqualStrings("b", d.text.items[s.edit.start()..s.edit.end()]);
    // Alt+Shift+↑：这行上移
    s.edit.collapse(5);
    try h.frameWith(.{ .edits = &.{.{ .key = .up, .shift = true }}, .alt = true });
    try testing.expectEqualStrings("b();\na();\n", d.text.items);
}

test "代码编辑器：按键切换注释（Ctrl+/）、括号中间回车、折叠快捷键（Ctrl+- / Ctrl+=）" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        r: ?Result = null,
        fn build(g: *Gui, d: *@This()) void {
            d.r = g.codeEditor("代码", &d.text, .{ .lang = .zig, .height_px = 200 });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    try d.text.appendSlice(testing.allocator, "fn f() void {\n    a();\n}\n");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    for (0..2) |_| try h.frame();
    const s = d.r.?.state;
    g.core.requestFocus(s.body);
    try h.frame();
    s.edit.collapse(0);
    try h.frameWith(.{ .hotkeys = &.{.{ .key = '/', .ctrl = true }} });
    try testing.expectEqualStrings("// fn f() void {\n    a();\n}\n", d.text.items);
    d.r.?.undo();
    try h.frame();
    try testing.expectEqualStrings("fn f() void {\n    a();\n}\n", d.text.items);
    // 折起光标所在的段（第 1～3 行），再展开
    s.edit.collapse(0);
    try h.frameWith(.{ .hotkeys = &.{.{ .key = '-', .ctrl = true }} });
    try testing.expectEqualSlices(u32, &.{0}, s.folds.items);
    try h.frameWith(.{ .hotkeys = &.{.{ .key = '=', .ctrl = true }} });
    try testing.expectEqual(@as(usize, 0), s.folds.items.len);
    // 开括号后面回车：新行多缩进一级
    s.edit.collapse(13);
    try h.press(.enter);
    try h.frame();
    try testing.expectEqualStrings("fn f() void {\n    \n    a();\n}\n", d.text.items);
    try testing.expectEqual(@as(u32, 18), s.edit.caret);
}

test "代码编辑器：这一帧自己改了字就不用对着旧文字的语义着色；分段和诊断下划线不把中文切成两半" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        r: ?Result = null,
        fn build(g: *Gui, d: *@This()) void {
            // 语义着色和诊断按改之前的文字算（插件在编辑器改字之前就给了）：字符串从第 5 个字节起
            d.r = g.codeEditor("代码", &d.text, .{ .lang = .zig, .height_px = 200, .tokens = &.{.{ .start = 5, .end = 20, .color = .code_string }}, .diagnostics = &.{.{ .start = 7, .end = 9, .message = "x" }} });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    try d.text.appendSlice(testing.allocator, "test \"构建图：读\" {}\n");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    for (0..2) |_| try h.frame();
    const s = d.r.?.state;
    g.core.requestFocus(s.body);
    try h.frame();
    s.edit.collapse(0);
    try h.frameWith(.{ .hotkeys = &.{.{ .key = '/', .ctrl = true }} });
    const t = d.text.items;
    try testing.expect(std.mem.startsWith(u8, t, "// test"));
    // 这一帧没用旧的着色和诊断
    const line = (try h.all(.{ .component = "code_editor", .part = "line" }))[0];
    try testing.expectEqual(@as(usize, 0), line.node.edit.?.marks.len);
    // 下一帧还是旧的偏移（插件没更新）：分段和下划线的边界都在字符上
    try h.frame();
    const ls: usize = 0;
    for (s.runs.items[s.run_start.items[0]..s.run_start.items[1]]) |run| try testing.expect(run.end >= t.len or t[ls + run.end] & 0xC0 != 0x80);
    const l2 = (try h.all(.{ .component = "code_editor", .part = "line" }))[0];
    for (l2.node.edit.?.marks) |mk| {
        try testing.expect(l2.node.text[mk.start] & 0xC0 != 0x80);
        try testing.expect(mk.end >= l2.node.text.len or l2.node.text[mk.end] & 0xC0 != 0x80);
    }
}

test "代码编辑器：行号栏的运行标记（有断点的行不画），点了弹出运行 / 调试，选了报告哪一行" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        r: ?Result = null,
        fn build(g: *Gui, d: *@This()) void {
            d.r = g.codeEditor("代码", &d.text, .{ .lang = .zig, .height_px = 200, .markers = &.{ .{ .line = 0, .kind = .run }, .{ .line = 2, .kind = .run }, .{ .line = 2, .kind = .breakpoint } } });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    try d.text.appendSlice(testing.allocator, "test \"a\" {}\n\ntest \"b\" {}\n");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    for (0..2) |_| try h.frame();
    // 第 1 行一个 ▶，第 3 行只有断点
    try testing.expectEqual(@as(usize, 2), h.count(.{ .component = "code_editor", .part = "gutter_marker" }));
    // 标记和行号在一行里对齐（竖直居中）
    {
        const mk = (try h.get(.{ .component = "code_editor", .part = "gutter_marker" })).box;
        const num = (try h.get(.{ .component = "code_editor", .part = "number" })).box;
        try testing.expectApproxEqAbs(num.y + num.h / 2, mk.y + mk.h / 2, 0.5);
    }
    try h.click(.{ .component = "code_editor", .part = "gutter_marker", .nth = 0 });
    try h.frame();
    try h.click(.{ .text = "调试" });
    try testing.expectEqual(@as(?RunClick, .{ .line = 0, .debug = true }), d.r.?.run_clicked);
    try h.frame();
    try testing.expectEqual(@as(?RunClick, null), d.r.?.run_clicked);
}

test "代码编辑器：括号引号自动闭合、跳过收尾的、包住选区，空的一对里退格两个一起删" {
    const gpa = testing.allocator;
    var t: std.ArrayList(u8) = .empty;
    defer t.deinit(gpa);
    try t.appendSlice(gpa, "f");
    var e: ui.text_edit.Edit = .{ .caret = 1, .anchor = 1 };
    try testing.expect(try autoClose(gpa, &t, &e, '('));
    try testing.expectEqualStrings("f()", t.items);
    try testing.expectEqual(@as(u32, 2), e.caret);
    try testing.expect(try autoClose(gpa, &t, &e, '"'));
    try testing.expectEqualStrings("f(\"\")", t.items);
    try testing.expect(try autoClose(gpa, &t, &e, '"')); // 跳过收尾的引号
    try testing.expectEqualStrings("f(\"\")", t.items);
    try testing.expectEqual(@as(u32, 4), e.caret);
    try testing.expect(try autoClose(gpa, &t, &e, ')')); // 跳过收尾的括号
    try testing.expectEqual(@as(u32, 5), e.caret);
    // 后面紧跟着字母时不补；字母后面的引号不补
    t.clearRetainingCapacity();
    try t.appendSlice(gpa, "ab");
    e = .{ .caret = 0, .anchor = 0 };
    try testing.expect(!try autoClose(gpa, &t, &e, '['));
    e = .{ .caret = 2, .anchor = 2 };
    try testing.expect(!try autoClose(gpa, &t, &e, '\''));
    // 有选区：包起来，选区留在里面
    e = .{ .caret = 2, .anchor = 0 };
    try testing.expect(try autoClose(gpa, &t, &e, '{'));
    try testing.expectEqualStrings("{ab}", t.items);
    try testing.expectEqual([2]u32{ 1, 3 }, [2]u32{ e.start(), e.end() });
    // 空的一对里退格
    t.clearRetainingCapacity();
    try t.appendSlice(gpa, "x[]");
    e = .{ .caret = 2, .anchor = 2 };
    try testing.expect(deletePair(&t, &e));
    try testing.expectEqualStrings("x", t.items);
    e = .{ .caret = 1, .anchor = 1 };
    try testing.expect(!deletePair(&t, &e));
}

test "代码编辑器：光标旁的括号和配对的那个描框（跨行、按嵌套），配不上的不标" {
    try testing.expectEqual([2]u32{ 4, 9 }, matchBracket("f(a)(b[1])", 5).?);
    try testing.expectEqual([2]u32{ 4, 9 }, matchBracket("f(a)(b[1])", 10).?);
    try testing.expectEqual([2]u32{ 6, 8 }, matchBracket("f(a)(b[1])", 7).?);
    try testing.expect(matchBracket("f(a", 2) == null);
    try testing.expect(matchBracket("abc", 1) == null);
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.codeEditor("代码", &d.text, .{ .height_px = 200 });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    try d.text.appendSlice(testing.allocator, "if (x) {\n  y();\n}");
    // 框按上一帧画出的字符位置放：要画
    var canvas: ui.Canvas = .init(testing.allocator);
    defer canvas.deinit();
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400, .paint = .{ .canvas = &canvas, .palette = &ui.light_palette } });
    try h.frame();
    // 点第一行、End：光标在 { 后面，配对的是第三行的 }
    try h.click(.{ .component = "code_editor", .part = "line", .text = "if (x) {" });
    try h.press(.end);
    for (0..2) |_| try h.frame();
    const marks = try h.all(.{ .component = "code_editor", .part = "bracket" });
    try testing.expectEqual(@as(usize, 2), marks.len);
    const l1 = try h.get(.{ .component = "code_editor", .part = "line", .text = "if (x) {" });
    const l3 = try h.get(.{ .component = "code_editor", .part = "line", .text = "}" });
    try testing.expectApproxEqAbs(l1.box.y + l1.box.h / 2, marks[0].box.y + marks[0].box.h / 2, 1);
    try testing.expectApproxEqAbs(l3.box.y + l3.box.h / 2, marks[1].box.y + marks[1].box.h / 2, 1);
    // 一个字符宽
    try testing.expect(marks[0].box.w > 4 and marks[0].box.w < 12);
    // 光标挪到没有括号的地方：不标
    try h.press(.home);
    for (0..2) |_| try h.frame();
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "code_editor", .part = "bracket" }));
}

test "代码编辑器：长行横向滚动时行号栏粘在左边、代码从它下面过去；光标到行尾时横向滚过去" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        fn build(g: *Gui, d: *@This()) void {
            _ = g.codeEditor("代码", &d.text, .{ .lang = .plain, .height_px = 120, .raw = .{ .width_px = 300 } });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    // 横向滚到光标处按上一帧画出来的字符位置：每帧都画
    var canvas: ui.Canvas = .init(testing.allocator);
    defer canvas.deinit();
    try d.text.appendSlice(testing.allocator, "short\n0123456789abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400, .paint = .{ .canvas = &canvas, .palette = &ui.light_palette } });
    try h.frame();
    try h.frame();
    const body = try h.get(.{ .component = "code_editor", .part = "body" });
    const gutter0 = try h.get(.{ .component = "code_editor", .part = "gutter" });
    // 点第二行、End：光标到行尾，滚动区横向滚过去
    // 点在行的开头附近（长行的中心在视口外面）
    const l0 = try h.get(.{ .component = "code_editor", .part = "line", .nth = 1 });
    h.pointer.x = l0.box.x + 20;
    h.pointer.y = l0.box.y + l0.box.h / 2;
    h.pointer.down = true;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try h.press(.end);
    for (0..3) |_| try h.frame();
    try testing.expect(g.core.scrollOffset(body.id())[0] > 0);
    const gutter = try h.get(.{ .component = "code_editor", .part = "gutter" });
    try testing.expectApproxEqAbs(gutter0.box.x, gutter.box.x, 0.5);
    const line = try h.get(.{ .component = "code_editor", .part = "line", .nth = 1 });
    try testing.expect(line.box.x < gutter.box.x);
}

test "代码编辑器：一万行只建可见的几十行；goTo 把光标移过去、滚到中间、聚焦；只读打字不改" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        r: ?Result = null,
        readonly: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            d.r = g.codeEditor("日志", &d.text, .{ .lang = .plain, .height_px = 240, .readonly = d.readonly });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    for (0..10000) |i| {
        var buf: [32]u8 = undefined;
        try d.text.appendSlice(testing.allocator, try std.mem.print(&buf, "line {d}\n", .{i + 1}));
    }
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 10001), d.r.?.lines);
    try testing.expect(h.count(.{ .component = "code_editor", .part = "line" }) < 20);
    d.r.?.goTo(5000, 3);
    try h.frame();
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 5000), d.r.?.line);
    try testing.expectEqual(@as(usize, 3), d.r.?.column);
    try testing.expect(d.r.?.focused);
    // 第 5000 行建了、在视口中间附近
    const body = try h.get(.{ .component = "code_editor", .part = "body" });
    const target = try h.get(.{ .component = "code_editor", .part = "line", .text = "line 5000" });
    try testing.expectApproxEqAbs(body.box.y + body.box.h / 2, target.box.y + target.box.h / 2, target.box.h);
    try testing.expect(h.count(.{ .component = "code_editor", .part = "line" }) < 20);
    // 只读：打字不改，光标还能动
    d.readonly = true;
    const len = d.text.items.len;
    try h.typeText("zz");
    try h.press(.down);
    try h.frame();
    try testing.expectEqual(len, d.text.items.len);
    try testing.expectEqual(@as(usize, 5001), d.r.?.line);
}

test "代码编辑器（IDE 用）：诊断画成下划线；指针停 0.5 秒报 hover_at、给了 hover 就显示浮层；行号栏标记和停住的行、点行号；F12 / Ctrl+点击报 definition_at" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        r: ?Result = null,
        hover: ?Hover = null,
        fn build(g: *Gui, d: *@This()) void {
            d.r = g.codeEditor("代码", &d.text, .{
                .lang = .zig,
                .diagnostics = &.{.{ .start = 23, .end = 24, .severity = .err, .message = "expected expression" }},
                .markers = &.{ .{ .line = 0, .kind = .breakpoint }, .{ .line = 1, .kind = .current } },
                .hover = d.hover,
            });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    try d.text.appendSlice(testing.allocator, "const a = 1;\nconst b = ;\n");
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    try h.frame();
    try h.frame();
    // 第 2 行的分号下有危险色下划线；停住的行警示色浅底
    const lines = try h.all(.{ .component = "code_editor", .part = "line" });
    const marks = lines[1].node.edit.?.marks;
    try testing.expectEqual(@as(usize, 1), marks.len);
    try testing.expectEqual(ui.Color.danger, marks[0].underline);
    try testing.expectEqualStrings(";", lines[1].node.text[marks[0].start..marks[0].end]);
    try testing.expectEqual(ui.Color.warning_soft, lines[1].node.props.look.background);
    // 行号栏：断点和箭头两个标记；点第 1 行的行号
    try testing.expectEqual(@as(usize, 2), h.count(.{ .component = "code_editor", .part = "gutter_marker" }));
    try h.click(.{ .component = "code_editor", .part = "number", .nth = 0 });
    try testing.expectEqual(@as(?u32, 0), d.r.?.gutter_clicked);
    try h.frame();
    try testing.expectEqual(@as(?u32, null), d.r.?.gutter_clicked);
    // 悬停：指针停在第 2 行上，0.5 秒后报告（无头没有字符位置，落在行首），还没有信息时不画浮层
    const l2 = lines[1].box;
    h.pointer.x, h.pointer.y = .{ l2.x + 4, l2.y + l2.h / 2 };
    try h.frame();
    try testing.expectEqual(@as(?u32, null), d.r.?.hover_at);
    try h.advance(0.6);
    try testing.expectEqual(@as(?u32, 13), d.r.?.hover_at);
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "code_editor", .part = "hover_card" }));
    d.hover = .{ .at = 13, .text = "const b: comptime_int", .doc = "第一段\n 还是第一段\n\n第二段", .location = "Zig 标准库/mem.zig" };
    try h.frame();
    // 签名按语言高亮成几段（关键字有自己的颜色）、一条分隔线、说明按空行分段（段内换行合成空格）、底下是文件
    const kw = try h.get(.{ .component = "code_editor", .part = "hover_seg", .text = "comptime_int" });
    try testing.expect(kw.node.props.look.foreground != .unset);
    _ = try h.get(.{ .component = "code_editor", .part = "hover_rule" });
    _ = try h.get(.{ .component = "code_editor", .part = "hover_doc", .text = "第一段 还是第一段" });
    _ = try h.get(.{ .component = "code_editor", .part = "hover_doc", .text = "第二段" });
    _ = try h.get(.{ .component = "code_editor", .part = "completion_label", .text = "Zig 标准库/mem.zig" });
    // 指针动了：浮层没了
    h.pointer.x += 30;
    try h.frame();
    try testing.expectEqual(@as(?u32, null), d.r.?.hover_at);
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "code_editor", .part = "hover_card" }));
    // F12：光标处
    try h.click(.{ .component = "code_editor", .part = "line", .nth = 0 });
    try h.frameWith(.{ .hotkeys = &.{.parse("F12")} });
    try testing.expect(d.r.?.definition_at != null);
}

test "代码编辑器（IDE 用）：用法铺底色（写入另一种）；参数信息当前参数加粗、Esc 报 dismissed；Alt+Enter 报 actions_at、动作列表 ↑↓ Enter / 点一项选、光标动了就收" {
    const D = struct {
        text: std.ArrayList(u8) = .empty,
        r: ?Result = null,
        usages: ?[]const Usage = null,
        signature: ?Signature = null,
        actions: ?Actions = null,
        fn build(g: *Gui, d: *@This()) void {
            d.r = g.codeEditor("代码", &d.text, .{ .lang = .zig, .usages = d.usages, .signature = d.signature, .actions = d.actions });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.text.deinit(testing.allocator);
    // 第 2 行从 27 起：“var x = f(1, 2);”
    try d.text.appendSlice(testing.allocator, "fn f(a: u8, b: u8) void {}\nvar x = f(1, 2);\nx = 3;\n");
    d.usages = &.{ .{ .start = 31, .end = 32 }, .{ .start = 44, .end = 45, .write = true } };
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 400 });
    try h.frame();
    try h.frame();
    const lines = try h.all(.{ .component = "code_editor", .part = "line" });
    try testing.expectEqual(ui.Color.editor_usage, lines[1].node.edit.?.marks[0].background);
    try testing.expectEqualStrings("x", lines[1].node.text[lines[1].node.edit.?.marks[0].start..lines[1].node.edit.?.marks[0].end]);
    try testing.expectEqual(ui.Color.editor_usage_write, lines[2].node.edit.?.marks[0].background);
    d.usages = null;
    // 参数信息：聚焦后显示，当前参数（b: u8）加粗、其余不加粗，说明在分隔线下面
    try h.click(.{ .component = "code_editor", .part = "line", .nth = 1 });
    const caret = d.r.?.state.edit.caret;
    d.signature = .{ .at = caret, .text = "fn f(a: u8, b: u8) void", .active = .{ 12, 17 }, .doc = "说明" };
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "code_editor", .part = "signature" }));
    var bold: std.ArrayList(u8) = .empty;
    defer bold.deinit(testing.allocator);
    for (try h.all(.{ .component = "code_editor", .part = "hover_seg" })) |seg| if (seg.node.props.text.weight == .bold) try bold.appendSlice(testing.allocator, seg.node.text);
    try testing.expectEqualStrings("b: u8", bold.items);
    _ = try h.get(.{ .component = "code_editor", .part = "hover_doc", .text = "说明" });
    try h.frameWith(.{ .escape = true });
    try testing.expect(d.r.?.dismissed);
    d.signature = null;
    try h.frame();
    try testing.expect(!d.r.?.dismissed);
    // Alt+Enter：报光标处、不换行
    const before = try testing.allocator.dupe(u8, d.text.items);
    defer testing.allocator.free(before);
    try h.frameWith(.{ .enter = true, .alt = true });
    try testing.expectEqual(@as(?u32, caret), d.r.?.actions_at);
    try testing.expectEqualStrings(before, d.text.items);
    // 给了动作：第一项选中；↓ 换到第二项（光标不动），Enter 选它（不换行）
    d.actions = .{ .at = caret, .items = &.{ "丢掉这个值", "整理导入" } };
    try h.frame();
    // 动作列表是浮层（不占编辑器的文档流，贴着光标放）
    try testing.expectEqual(ui.Layer.overlay, (try h.get(.{ .component = "code_editor", .part = "actions" })).node.props.layout.layer);
    try testing.expectEqual(ui.Color.accent_soft, (try h.get(.{ .component = "code_editor", .part = "completion_item", .text = "丢掉这个值" })).node.props.look.background);
    try h.frameWith(.{ .edits = &.{.{ .key = .down }} });
    try testing.expectEqual(caret, d.r.?.state.edit.caret);
    try h.frameWith(.{ .enter = true });
    try testing.expectEqual(@as(?usize, 1), d.r.?.action_picked);
    try testing.expectEqualStrings(before, d.text.items);
    try h.click(.{ .component = "code_editor", .part = "completion_item", .text = "丢掉这个值" });
    try testing.expectEqual(@as(?usize, 0), d.r.?.action_picked);
    // 没有动作：写一行提示；光标动了列表就不画
    d.actions = .{ .at = caret, .items = &.{} };
    try h.frame();
    _ = try h.get(.{ .component = "code_editor", .part = "completion_detail", .text = "这里没有可用的动作" });
    try h.frameWith(.{ .edits = &.{.{ .key = .right }} });
    try h.frame();
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "code_editor", .part = "actions" }));
}
