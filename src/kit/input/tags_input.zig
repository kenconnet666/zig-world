//! 标签输入（多选的组合框）：输入框里排着已选的 Tag，输入文字后回车（或输入逗号）加一个，可以从建议列表里选。
//! 关键词、收件人、话题、资源标签。对照 vue-tsx-pro input/text/TagsInput。
//!
//!   var keywords: kit.TagList = .{};                       // 应用里存着；deinit(gpa) 释放
//!   _ = g.tagsInput("关键词", &keywords, &[_][]const u8{}, .{ .max = 6, .clearable = true });     自由输入
//!   _ = g.tagsInput("抄送", &cc, &team, .{ .allow_custom_value = false });                      只能从建议里选
//!
//! - 回车、输入分隔符（默认 , ， ; ；）把文字加成标签；粘贴时按分隔符和换行拆成多个；重复的不加；到了 max 不再加。
//! - 输入框空着时按退格删掉最后一个标签；每个标签有移除按钮（在 Tab 顺序里）。
//! - 有建议（items）时边输入边过滤（同 Combobox），↓ 打开，↑↓ 移动，回车加入或移除高亮的项（已选的打勾），Esc 关闭；
//!   允许自己输入时打字不高亮（回车加的是打的字，要选建议按 ↓），只能从建议里选时高亮第一条。
//!   异步取建议：给 input_text、filter = false 与 loading，按返回值的 text_changed 请求。
//! - 失焦时把还没确认的文字加成标签（accept_on_blur，默认开）。
//! 外观同对面：外壳是输入框（样式、尺寸、圆角、只读、出错、不可用同 TextField），标签多了换行（行距 xs、上下内边距 xs），
//! 标签是 surface 样式的 Tag，输入区至少 6em 宽、放不下时换到下一行；弹层同 Combobox。在 Field 里时沿用它的出错、不可用、只读。
//!
//! 和 vue-tsx-pro 的不同：值是 `kit.TagList`（组件替调用方复制、释放文字）；建议是 `kit.ListOption([]const u8)`
//!（值是字符串）或字符串切片；没有表单提交（name）、自定义过滤函数和自定义建议内容。
//! 标签增删时其余的平移补位（内核 motion.layout，同对面 useLayoutAnimation）。
//! 未做（记下）：异步建议换了 items 之后已选的仍按之前的文字显示。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const button = @import("../base/button.zig");
const tag_mod = @import("../base/tag.zig");
const text_field = @import("text_field.zig");
const field_mod = @import("field.zig");
const options = @import("options.zig");
const placement = @import("../overlay/placement.zig");
const listbox = @import("listbox.zig");
const Option = options.Option([]const u8);

/// 已选的标签：文字由列表持有（加的时候复制、移除时释放）
pub const TagList = struct {
    items: std.ArrayList([]u8) = .empty,

    pub fn deinit(t: *TagList, gpa: std.mem.Allocator) void {
        for (t.items.items) |s| gpa.free(s);
        t.items.deinit(gpa);
    }

    /// 复制一份加到末尾
    pub fn append(t: *TagList, gpa: std.mem.Allocator, s: []const u8) !void {
        const copy = try gpa.dupe(u8, s);
        errdefer gpa.free(copy);
        try t.items.append(gpa, copy);
    }

    pub fn orderedRemove(t: *TagList, gpa: std.mem.Allocator, i: usize) void {
        gpa.free(t.items.orderedRemove(i));
    }

    pub fn clear(t: *TagList, gpa: std.mem.Allocator) void {
        for (t.items.items) |s| gpa.free(s);
        t.items.clearRetainingCapacity();
    }

    pub fn indexOf(t: *const TagList, s: []const u8) ?usize {
        for (t.items.items, 0..) |x, i| if (std.mem.eql(u8, x, s)) return i;
        return null;
    }

    pub fn len(t: *const TagList) usize {
        return t.items.items.len;
    }

    pub fn slice(t: *const TagList) []const []const u8 {
        return t.items.items;
    }
};

pub const Part = enum {
    root,
    icon,
    tag,
    input,
    clear,
    panel,
    pub const component = "tags_input";
};

pub const Variant = text_field.Variant;
pub const Size = text_field.Size;
pub const Look = struct { variant: Variant = .surface, size: Size = .inherit, radius: ui.Radius = .md, readonly: bool = false, invalid: bool = false };

pub const Own = struct {
    placeholder: ?[]const u8 = null,
    clearable: ?bool = null,
    disabled: ?bool = null,
    readonly: ?bool = null,
    invalid: ?bool = null,
    variant: ?Variant = null,
    size: ?Size = null,
    radius: ?ui.Radius = null,
    /// 前置图标
    icon: ?*const ui.Vector = null,
    /// 允许加入不在建议里的文字，默认 true
    allow_custom_value: ?bool = null,
    /// 失焦时把输入框里还没确认的文字加成标签，默认 true
    accept_on_blur: ?bool = null,
    /// 把输入拆成标签的分隔符（每个字节或 UTF-8 字符一个），默认 , ， ; ；；回车与粘贴里的换行总是分隔
    delimiters: ?[]const []const u8 = null,
    /// 最多几个标签；到了上限不再加入
    max: ?usize = null,
    /// 按输入本地过滤建议（默认开）；false 时调用方按文字换建议（异步）
    filter: ?bool = null,
    /// 正在取建议：列表里是几行骨架
    loading: ?bool = null,
    /// 输入框里的文字放在这里（异步取建议时调用方要读）；不给时组件自己存
    input_text: ?*std.ArrayList(u8) = null,
    /// 自定义匹配（建议的文字、说明、输入的字 → 留不留）；不写时文字或说明包含输入的字（忽略大小写和重音）
    match: ?options.MatchFn = null,
    /// 自定义建议行的内容（在行里画：头像加名字、颜色点）；不写时是图标、文字、说明、勾
    render_option: ?*const fn (g: *Gui, option: kit.ListOption([]const u8), selected: bool) void = null,
};

pub const docs = .{
    .placeholder = "空的时候显示的提示",
    .clearable = "有标签时显示清空按钮",
    .disabled = "不可用",
    .readonly = "只读：标签不能移除，不能输入",
    .invalid = "校验未通过：危险色描边和焦点环",
    .variant = "样式：surface 表面色加描边（默认），soft 浅色底没有描边",
    .size = "字号档位；inherit 跟着上下文",
    .radius = "圆角，默认 md",
    .icon = "前置图标",
    .allow_custom_value = "允许加入不在建议里的文字，默认 true；false 时只能从建议里选",
    .accept_on_blur = "失焦时把还没确认的文字加成标签，默认 true；false 时文字留在框里",
    .delimiters = "把输入拆成标签的分隔符，默认 , ， ; ；；回车与粘贴里的换行总是分隔",
    .max = "最多几个标签；到了上限不再加入",
    .filter = "按输入本地过滤建议（默认开）；false 时调用方按文字换建议（异步）",
    .loading = "正在取建议：列表里是几行骨架",
    .input_text = "输入框里的文字放在这里（异步取建议时调用方要读）；不给时组件自己存",
    .match = "自定义匹配（建议的文字、说明、输入的字 → 留不留）；不写时文字或说明包含输入的字（忽略大小写和重音）",
    .render_option = "自定义建议行的内容（在行里画，读屏名称仍是建议的文字）；不写时是图标、文字、说明、勾",
};

pub const managed = .{ .input = .{ .a11y = .{ .role, .label, .value_text, .expanded } } };
pub const sub = .{ .tag = tag_mod, .clear = button };
pub const Props = ui.PropsOf(@This());

const tf = text_field.recipe;

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        // 标签多了换行，行与行之间留出间距
        .root = blk: {
            var d = tf.base.root;
            d.layout.wrap = .on;
            d.layout.row_gap = .xs;
            d.layout.padding.y = .xs;
            break :blk d;
        },
        .icon = tf.base.icon,
        .tag = .{},
        // 输入区至少留出几个字的位置，放不下时换到下一行
        .input = blk: {
            var d = tf.base.input;
            d.raw.width_em = 6;
            break :blk d;
        },
        .clear = tf.base.clear,
        .panel = kit.select.recipe.base.panel,
    },
    .variants = .{
        .variant = .{ .surface = .{}, .soft = .{ .root = tf.variants.variant.soft.root } },
        .size = ui.axisTable(Part, .root, "text", "size", Size),
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
        .readonly = .{ .@"true" = .{ .root = tf.variants.readonly.@"true".root } },
        .invalid = .{ .@"true" = .{ .root = tf.variants.invalid.@"true".root } },
    },
};

const default_delimiters = [_][]const u8{ ",", "，", ";", "；" };

const State = struct {
    editor: text_field.Editor = .{},
    own_text: std.ArrayList(u8) = .empty,
    open: bool = false,
    /// 高亮的项（items 里的下标）
    active: ?usize = null,
    pointer: [2]f32 = .{ -1, -1 },
    clear: u64 = 0,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.own_text.deinit(gpa);
    }
};

pub const Result = struct {
    id: u64,
    /// 标签变了
    changed: bool = false,
    /// 用户改了输入的文字（异步取建议时按它请求）
    text_changed: bool = false,
};

/// 这一帧的上下文：加、删标签都经它（检查只读、上限、重复）
const Ctx = struct {
    g: *Gui,
    tags: *TagList,
    items: []const Option,
    allow_custom: bool,
    max: ?usize,
    locked: bool,
    changed: bool = false,

    /// 一段文字变成值：是建议的值或文字时取建议的值，否则（允许时）原样
    fn resolve(c: *const Ctx, text: []const u8) ?[]const u8 {
        const t = std.mem.trim(u8, text, " \t");
        if (t.len == 0) return null;
        for (c.items) |it| if (std.mem.eql(u8, it.value, t) or std.mem.eql(u8, it.label, t)) return it.value;
        return if (c.allow_custom) t else null;
    }

    /// 加一段文字；返回加进去了没有
    fn add(c: *Ctx, text: []const u8) bool {
        if (c.locked) return false;
        const v = c.resolve(text) orelse return false;
        if (c.tags.indexOf(v) != null) return false;
        if (c.max) |mx| if (c.tags.len() >= mx) return false;
        c.tags.append(c.g.gpa(), v) catch @panic("OOM");
        c.changed = true;
        return true;
    }

    fn remove(c: *Ctx, i: usize) void {
        c.tags.orderedRemove(c.g.gpa(), i);
        c.changed = true;
    }

    /// 建议的一项：没选就加、选了就去掉
    fn toggle(c: *Ctx, value: []const u8) void {
        if (c.tags.indexOf(value)) |i| c.remove(i) else _ = c.add(value);
    }
};

/// 按分隔符和换行拆开（分隔符可以是多字节的 UTF-8 字符）；最后一段（还没打完的）放进 rest
fn splitParts(text: []const u8, delims: []const []const u8, out: *std.ArrayList([]const u8), a: std.mem.Allocator) []const u8 {
    var start: usize = 0;
    var i: usize = 0;
    outer: while (i < text.len) {
        if (text[i] == '\n' or text[i] == '\r' or text[i] == '\t') {
            out.append(a, text[start..i]) catch @panic("OOM");
            i += 1;
            start = i;
            continue;
        }
        for (delims) |d| if (d.len > 0 and std.mem.startsWith(u8, text[i..], d)) {
            out.append(a, text[start..i]) catch @panic("OOM");
            i += d.len;
            start = i;
            continue :outer;
        };
        i += 1;
    }
    return text[start..];
}

/// items 是 `[]const kit.ListOption([]const u8)` 或字符串切片
pub fn tagsInput(g: *Gui, label: []const u8, tags: *TagList, items: anytype, o: Props) Result {
    const E = std.meta.Elem(@TypeOf(items));
    const opts: []const Option = if (E == []const u8) blk: {
        const out = g.core.arena().alloc(Option, items.len) catch @panic("OOM");
        for (items, out) |it, *op| op.* = .{ .value = it, .label = it };
        break :blk out;
    } else items;
    var m = g.resolve(@This(), o);
    const disabled, const readonly = field_mod.inherit(g, &m);
    const locked = disabled or readonly;
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    el.setDisabled(disabled);
    const root = el.response();
    var res: Result = .{ .id = root.id };
    const s = g.state(State, root.id ^ 0x7A65_0000, .{});
    const text = m.input_text orelse &s.own_text;
    const in = g.input();
    const a = g.core.arena();
    const filter = m.filter orelse true;
    const allow_custom = m.allow_custom_value orelse true;
    const delims = m.delimiters orelse &default_delimiters;
    // 有建议列表：给了建议，或者在异步取（filter = false）
    const suggestions = opts.len > 0 or !filter;
    var c: Ctx = .{ .g = g, .tags = tags, .items = opts, .allow_custom = allow_custom, .max = m.max, .locked = locked };
    if (locked) s.open = false;

    const focused_before = in.focused == s.editor.input and s.editor.input != 0;
    // 输入框空着时退格：删掉最后一个标签（编辑器处理之前看：它对空文字什么都不做）
    if (focused_before and !locked and text.items.len == 0 and tags.len() > 0) {
        for (in.edits) |e| if (e.key == .backspace) {
            c.remove(tags.len() - 1);
            break;
        };
    }
    // 粘贴多段（有分隔符、换行）时拆开加入；只有一段时照常粘贴
    var paste_split = false;
    if (focused_before and !locked and in.paste.len > 0) {
        var parts: std.ArrayList([]const u8) = .empty;
        const rest = splitParts(in.paste, delims, &parts, a);
        if (parts.items.len > 0) {
            paste_split = true;
            for (parts.items) |p| _ = c.add(p);
            _ = c.add(rest);
        }
    }
    const f = s.editor.update(g, text, .{ .disabled = disabled, .readonly = readonly, .up_down = false, .paste = !paste_split });
    if (f.changed) {
        res.text_changed = true;
        // 输入了分隔符：分隔符前的部分加成标签，剩下的留在输入框里
        var parts: std.ArrayList([]const u8) = .empty;
        const rest = splitParts(text.items, delims, &parts, a);
        if (parts.items.len > 0) {
            for (parts.items) |p| _ = c.add(p);
            const keep = a.dupe(u8, rest) catch @panic("OOM");
            s.editor.set(g, text, keep);
        }
    }
    const order = options.displayOrderMatch([]const u8, a, opts, if (filter) std.mem.trim(u8, text.items, " ") else "", true, m.match);
    if (f.changed and suggestions and text.items.len > 0 and !readonly and f.focused) {
        s.open = true;
        // 只能从建议里选时高亮第一条（回车就选它）；允许自己输入时不高亮（回车加的是打的字）
        s.active = if (allow_custom) null else if (options.nearestEnabled([]const u8, opts, order, 0, 1)) |p| order[p] else null;
    }

    var enter_done = false;
    if (f.focused and !locked) {
        if (s.open and suggestions) {
            if (options.stepActive([]const u8, opts, order, s.active, @as(isize, in.arrow[1]) + @as(isize, in.page) * 8)) |i| s.active = i;
            if (f.enter) if (s.active) |i| {
                c.toggle(opts[i].value);
                s.editor.set(g, text, "");
                enter_done = true;
            };
        } else if (in.arrow[1] > 0 and suggestions) {
            s.open = true;
            s.active = if (options.nearestEnabled([]const u8, opts, order, 0, 1)) |p| order[p] else null;
        }
        if (f.enter and !enter_done and std.mem.trim(u8, text.items, " ").len > 0) {
            if (c.add(text.items)) s.editor.set(g, text, "");
        }
    }
    // 清空：去掉全部标签
    if (!locked and in.clicked == s.clear and s.clear != 0) {
        tags.clear(g.gpa());
        c.changed = true;
        g.core.requestFocus(s.editor.input);
    }
    // 点在外壳的空白处：焦点交给输入区
    if (root.clicked and !f.focused and s.editor.input != 0) g.core.requestFocus(s.editor.input);
    // 失焦：关闭；还没确认的文字加成标签
    if (f.lost) {
        s.open = false;
        if ((m.accept_on_blur orelse true) and !readonly and c.add(text.items)) s.editor.set(g, text, "");
    }
    if (s.open and g.core.pressedOutside(&.{root.id})) s.open = false;
    const shown = s.open and suggestions;

    // ─── 外壳 ───
    if (m.icon) |v| el.vectorLeaf(.icon, v, null);
    var remove_at: ?usize = null;
    for (tags.slice(), 0..) |t, i| {
        _ = g.core.key(std.hash.Wyhash.hash(0x7A6, t));
        const shown_label = for (opts) |it| {
            if (std.mem.eql(u8, it.value, t)) break it.label;
        } else t;
        // 标签增删时其余的平移补位（同对面 useLayoutAnimation）
        if (g.tag(shown_label, el.sub(.tag, .{ .variant = .surface, .removable = !locked, .motion = .{ .layout = .on } })).removed) remove_at = i;
    }
    // 固定的键：前面的标签增减时输入区的 id 不变（焦点跟着 id 走）
    _ = g.core.key(0x1A9E);
    s.editor.leaf(g, el, .input, text.items, .{
        .placeholder = m.placeholder orelse "",
        .label = label,
        .invalid = m.invalid,
        .extra = .{ .a11y = .{ .role = if (suggestions) .combobox else .textbox, .expanded = if (!suggestions) .unset else if (shown) .yes else .no } },
    });
    s.clear = 0;
    if ((m.clearable orelse false) and tags.len() > 0 and !locked) {
        _ = g.core.key(0xC1EA);
        s.clear = g.clearButton(el.sub(.clear, .{ .size = .sm, .radius = .full })).id;
    }

    // ─── 建议 ───
    if (shown) {
        const panel = placement.openDropdown(g, el, label, root.id);
        defer panel.close();
        if (g.core.takeEscape(panel.id())) s.open = false;
        const list = listbox.embedded(g, label);
        defer list.close();
        if (m.loading orelse false) {
            kit.skeleton.listRows(g, 3, 10.5);
        } else if (order.len == 0) {
            g.empty(.{ .size = .sm, .no_icon = true, .title = if (text.items.len > 0) g.t(.select_no_match) else g.t(.empty) }).end();
        } else {
            const moved = in.pointer[0] != s.pointer[0] or in.pointer[1] != s.pointer[1];
            for (order) |i| {
                const it = opts[i];
                _ = g.core.key(@as(u64, i) + 1);
                const picked = tags.indexOf(it.value) != null;
                const opt = listbox.optionRow(list, []const u8, it, picked, s.active != null and s.active.? == i, m.render_option == null);
                defer opt.close();
                if (m.render_option) |draw| draw(g, it, picked);
                if (!it.disabled and moved and in.hovered == opt.id()) s.active = i;
                if (!it.disabled and opt.response().clicked) {
                    c.toggle(it.value);
                    s.editor.set(g, text, "");
                    g.core.requestFocus(s.editor.input);
                }
            }
        }
    }
    s.pointer = in.pointer;
    // 标签都建完了再删（删的时候不再引用它的文字）
    if (remove_at) |i| c.remove(i);
    el.reflectChildren();
    res.changed = c.changed;
    return res;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "标签输入：回车、逗号加标签，重复的不加，空着时退格删最后一个，粘贴按分隔符拆开，max 封顶，失焦加入，移除按钮" {
    const D = struct {
        tags: TagList = .{},
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
            defer col.end();
            _ = g.tagsInput("关键词", &d.tags, &[_][]const u8{}, .{ .max = 4 });
            _ = g.button("别处", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.tags.deinit(testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 400 });
    try h.frame();
    try h.click(.{ .component = "tags_input", .part = "input" });
    try h.typeText("Vue");
    try h.press(.enter);
    try h.typeText("TSX，Vue,");
    try h.frame();
    try testing.expectEqual(@as(usize, 2), d.tags.len());
    try testing.expectEqualStrings("TSX", d.tags.slice()[1]);
    try testing.expectEqual(@as(usize, 2), h.count(.{ .component = "tag", .part = "root" }));
    // 空着时退格：删掉最后一个
    try h.press(.backspace);
    try h.frame();
    try testing.expectEqual(@as(usize, 1), d.tags.len());
    // 粘贴多段：拆开加入，到 4 个封顶
    try h.paste("a\nb;c,d");
    try h.frame();
    try testing.expectEqual(@as(usize, 4), d.tags.len());
    try testing.expectEqualStrings("c", d.tags.slice()[3]);
    // 移除按钮
    try h.click(.{ .component = "button", .text = "移除 a" });
    try h.advance(0.2);
    try h.frame();
    try testing.expectEqual(@as(usize, 3), d.tags.len());
    // 失焦：没确认的文字加成标签
    try h.click(.{ .component = "tags_input", .part = "input" });
    try h.typeText("zig");
    try h.press(.tab);
    try h.frame();
    try testing.expectEqual(@as(usize, 4), d.tags.len());
    try testing.expectEqualStrings("zig", d.tags.slice()[3]);
}

test "标签输入：自定义匹配（按开头）和自定义建议行的内容" {
    const Custom = struct {
        fn prefix(label: []const u8, _: ?[]const u8, q: []const u8) bool {
            return std.mem.startsWith(u8, label, q);
        }
        fn row(g: *Gui, op: kit.ListOption([]const u8), selected: bool) void {
            _ = g.text(g.core.fmt("#{s}{s}", .{ op.label, if (selected) " ✓" else "" }), .{});
        }
    };
    const D = struct {
        tags: TagList = .{},
        fn build(g: *Gui, d: *@This()) void {
            _ = g.tagsInput("话题", &d.tags, &[_][]const u8{ "zig", "vue", "vulkan", "zlib" }, .{ .match = Custom.prefix, .render_option = Custom.row });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.tags.deinit(testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 400 });
    try h.frame();
    try h.click(.{ .component = "tags_input", .part = "input" });
    // “l”在默认的包含里会留 vulkan、zlib；按开头一个都没有；“v”留 vue、vulkan，行里是自己画的
    try h.typeText("v");
    try h.frame();
    try testing.expectEqual(@as(usize, 2), h.count(.{ .component = "listbox", .part = "option" }));
    _ = try h.get(.{ .component = "text", .text = "#vue" });
    try testing.expectEqual(@as(usize, 0), h.count(.{ .component = "listbox", .part = "option_label" }));
}

test "标签输入：删掉一个标签后后面的从原位置平移补位（带绘制跑）" {
    const D = struct {
        tags: TagList = .{},
        fn build(g: *Gui, d: *@This()) void {
            _ = g.tagsInput("关键词", &d.tags, &[_][]const u8{}, .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.tags.deinit(testing.allocator);
    try d.tags.append(testing.allocator, "设计");
    try d.tags.append(testing.allocator, "开发");
    var canvas: ui.Canvas = .init(testing.allocator);
    defer canvas.deinit();
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 200, .paint = .{ .canvas = &canvas, .palette = &ui.light_palette } });
    try h.frame();
    try h.frame();
    const second = (try h.get(.{ .component = "tag", .part = "root", .text = "开发" })).id();
    try testing.expectEqual([2]f32{ 0, 0 }, g.core.motion.entries.get(second).?.shift.?.from);
    // 点第一个的移除：淡出后移掉，第二个往左挪，画的时候先加上向右的偏移
    try h.click(.{ .component = "button", .part = "root", .text = "移除 设计" });
    try h.advance(0.2);
    try h.frame();
    try h.frame();
    try testing.expectEqual(@as(usize, 1), d.tags.len());
    try testing.expect(g.core.motion.entries.get(second).?.shift.?.from[0] > 20);
}

test "标签输入：只能从建议里选——打字过滤并高亮第一条，回车加入，再选去掉；不在建议里的不加；↓ 打开" {
    const team = [_]Option{
        .{ .value = "yihang@example.com", .label = "周一航" },
        .{ .value = "xiaoman@example.com", .label = "林小满" },
        .{ .value = "chenmo@example.com", .label = "陈默" },
    };
    const D = struct {
        tags: TagList = .{},
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
            defer col.end();
            _ = g.tagsInput("抄送", &d.tags, &team, .{ .allow_custom_value = false });
            _ = g.button("别处", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    defer d.tags.deinit(testing.allocator);
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 500 });
    try h.frame();
    try h.click(.{ .component = "tags_input", .part = "input" });
    try h.typeText("小满");
    try h.frame();
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "listbox", .part = "option" }));
    try h.press(.enter);
    try h.frame();
    try testing.expectEqual(@as(usize, 1), d.tags.len());
    try testing.expectEqualStrings("xiaoman@example.com", d.tags.slice()[0]);
    // 标签显示建议的文字
    try testing.expectEqual(@as(usize, 1), h.count(.{ .component = "tag", .part = "label", .text = "林小满" }));
    // 不在建议里的：回车不加
    try h.typeText("陌生人");
    try h.press(.enter);
    try h.frame();
    try testing.expectEqual(@as(usize, 1), d.tags.len());
    try h.press(.select_all);
    try h.press(.backspace);
    // ↓ 打开全部，已选的打勾；回车去掉它
    try h.press(.down);
    try h.frame();
    try testing.expectEqual(@as(usize, 3), h.count(.{ .component = "listbox", .part = "option" }));
    try h.press(.down);
    try h.press(.enter);
    try h.frame();
    try testing.expectEqual(@as(usize, 0), d.tags.len());
}
