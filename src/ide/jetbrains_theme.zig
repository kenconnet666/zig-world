//! JetBrains 主题 → 组件库的主题（kit.LoadedTheme）：界面主题 *.theme.json 换界面的颜色令牌，它指定的编辑器配色方案 *.xml
//! 换 code_* / editor_* 令牌。主题包是 third_party/rider-theme-pack（Rider / ReSharper / Visual Studio / Visual Assist / Melon）。
//! 用户 2026-12-04 要求 IDE 支持这些主题、代码高亮的配色要做好。
//!
//! 自己定的做法：
//! - 界面颜色按 `ui` 里的组件键取（Panel.background、Label.foreground、List.selectionBackground……，每个令牌一串候选），
//!   不按 `colors` 的变量名：老写法（Dark / Light）的变量是 `$panelBackground` 这类语义名，新界面（Day / Night）是 Gray1…Blue13 色阶，
//!   组件键两种都有。值是 `#RRGGBB[AA]` 或变量名（带不带 $），变量可以再指向变量。都没写的令牌留底子（dark → 暗色主题）的值。
//! - 配色方案按 IDEA 的 DEFAULT_* 属性对 code_* 令牌（每个一串候选，属性没写前景色时顺着 baseAttributes 找）；
//!   parent_scheme（Darcula / Default）不在包里，没写的留底子的值。字重 / 斜体（FONT_TYPE）暂不支持：分段只带颜色。
//! - XML 只有 <scheme> 里 colors / attributes 两层 option，自己写了个只认标签和属性的小读取器（不认实体、CDATA，用不到）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const ui = @import("ui");
const kit = @import("kit");
const catalog = @import("rider_themes");

/// 主题文件里有重复的键（同 IDEA 的读法取后一个）
const json_options: std.json.ParseOptions = .{ .ignore_unknown_fields = true, .duplicate_field_behavior = .use_last };

/// 主题包里的一套界面主题
pub const Entry = struct { name: []const u8, dark: bool, index: usize };

/// 主题包里的界面主题（按包里的顺序），名字在 a 里
pub fn list(a: Allocator) ![]Entry {
    const out = try a.alloc(Entry, catalog.themes.len);
    var n: usize = 0;
    for (catalog.themes, 0..) |json, i| {
        const Head = struct { name: []const u8 = "", dark: bool = false };
        const h = std.json.parseFromSliceLeaky(Head, a, json, json_options) catch continue;
        out[n] = .{ .name = h.name, .dark = h.dark, .index = i };
        n += 1;
    }
    return out[0..n];
}

/// 转换包里的第 index 套界面主题（连同它的配色方案）
pub fn load(gpa: Allocator, index: usize) !*kit.LoadedTheme {
    return convert(gpa, catalog.themes[index], &catalog.schemes);
}

/// 一份 theme.json，配色方案从 schemes 里按名字找（editorScheme）
pub fn convert(gpa: Allocator, theme_json: []const u8, schemes: []const []const u8) !*kit.LoadedTheme {
    const self = try gpa.create(kit.LoadedTheme);
    errdefer gpa.destroy(self);
    self.arena = .init(gpa);
    errdefer self.arena.deinit();
    const a = self.arena.allocator();
    const root = try std.json.parseFromSliceLeaky(std.json.Value, a, theme_json, json_options);
    if (root != .object) return error.InvalidTheme;
    const obj = root.object;
    const dark = if (obj.get("dark")) |v| v == .bool and v.bool else false;
    self.name = if (obj.get("name")) |v| (if (v == .string) v.string else "") else "";
    self.scheme = if (dark) .dark else .light;
    self.palette = self.scheme.palette();
    self.metrics = self.scheme.metrics();
    self.components = .{};
    const colors: ?std.json.ObjectMap = if (obj.get("colors")) |v| (if (v == .object) v.object else null) else null;
    if (obj.get("ui")) |u| if (u == .object) {
        for (ui_rules) |r| if (pick(u.object, colors, r[1])) |rgba| self.palette.set(r[0], rgba);
        // 悬停色跟着主色（主题里没有单独的）
        if (pick(u.object, colors, ui_rules[accent_rule][1])) |rgba| self.palette.set(.accent_hover, rgba);
    };
    const editor_scheme = if (obj.get("editorScheme")) |v| (if (v == .string) v.string else "") else "";
    for (schemes) |xml| {
        if (!std.mem.eql(u8, schemeName(xml), editor_scheme)) continue;
        try applyScheme(a, &self.palette, xml);
        break;
    }
    return self;
}

// ───────────── 界面主题 ─────────────

const UiRule = struct { ui.Color, []const []const u8 };

/// 令牌 ← ui 里的组件键（按顺序取第一个写了的）
const ui_rules = [_]UiRule{
    .{ .background, &.{ "Panel.background", "*.background" } },
    .{ .surface, &.{ "ToolWindow.background", "Tree.background", "List.background", "Panel.background", "*.background" } },
    .{ .surface_alt, &.{ "Panel.background", "*.background" } },
    .{ .surface_raised, &.{ "Popup.background", "PopupMenu.background", "Panel.background", "*.background" } },
    .{ .fill, &.{ "Button.startBackground", "TextField.background", "Button.background" } },
    .{ .fill_hover, &.{ "ActionButton.hoverBackground", "*.hoverBackground", "Tree.hoverBackground" } },
    .{ .border, &.{ "Borders.color", "*.borderColor", "Component.borderColor" } },
    .{ .border_muted, &.{ "Separator.separatorColor", "*.separatorColor", "Borders.color" } },
    .{ .border_strong, &.{ "Component.borderColor", "Button.startBorderColor", "Popup.borderColor" } },
    .{ .selection, &.{ "*.selectionBackground", "List.selectionBackground" } },
    .{ .highlight, &.{ "SearchMatch.startBackground" } },
    .{ .text, &.{ "Label.foreground", "Panel.foreground", "*.foreground" } },
    .{ .text_muted, &.{ "Label.infoForeground", "Component.infoForeground", "*.infoForeground" } },
    .{ .inverse_surface, &.{ "ToolTip.background" } },
    .{ .inverse_text, &.{ "ToolTip.foreground" } },
    .{ .accent, &.{ "Button.default.startBackground", "*.focusColor" } },
    .{ .accent_contrast, &.{ "Button.default.foreground" } },
    .{ .accent_text, &.{ "Link.activeForeground", "Link.hoverForeground" } },
    .{ .accent_border, &.{ "EditorTabs.underlineColor", "*.underlineColor" } },
    .{ .accent_soft, &.{ "Tree.hoverBackground", "*.hoverBackground" } },
    .{ .danger, &.{ "Component.errorFocusColor" } },
    .{ .danger_soft, &.{ "ValidationTooltip.errorBackground" } },
    .{ .danger_border, &.{ "ValidationTooltip.errorBorderColor" } },
    .{ .warning, &.{ "Component.warningFocusColor" } },
    .{ .warning_soft, &.{ "ValidationTooltip.warningBackground" } },
    .{ .warning_border, &.{ "ValidationTooltip.warningBorderColor" } },
};
const accent_rule = for (ui_rules, 0..) |r, i| {
    if (r[0] == .accent) break i;
} else unreachable;

/// 一串候选键里第一个能解出颜色的
fn pick(u: std.json.ObjectMap, colors: ?std.json.ObjectMap, paths: []const []const u8) ?ui.Rgba {
    for (paths) |p| if (lookup(u, p)) |s| if (resolve(colors, s, 0)) |c| return c;
    return null;
}

/// 带点的键在嵌套对象里找："Button.default.startBackground" 可能写成 Button → default → startBackground，
/// 也可能是 Button → "default.startBackground"；每个点都试着切开
fn lookup(obj: std.json.ObjectMap, path: []const u8) ?[]const u8 {
    if (obj.get(path)) |v| return if (v == .string) v.string else null;
    var i: usize = 0;
    while (std.mem.findScalarPos(u8, path, i, '.')) |dot| : (i = dot + 1) {
        if (obj.get(path[0..dot])) |sub| if (sub == .object) if (lookup(sub.object, path[dot + 1 ..])) |s| return s;
    }
    return null;
}

/// 颜色值：#RRGGBB、#RRGGBBAA，或者 colors 里的变量名（`$x` 或 `x`，可以一层层引用）
fn resolve(colors: ?std.json.ObjectMap, s: []const u8, depth: u8) ?ui.Rgba {
    if (s.len > 0 and s[0] == '#') return hex(s[1..]);
    if (depth > 8) return null;
    const vars = colors orelse return null;
    const v = vars.get(s) orelse (if (s.len > 0 and s[0] == '$') vars.get(s[1..]) else vars.get(s)) orelse return null;
    return if (v == .string) resolve(colors, v.string, depth + 1) else null;
}

/// 十六进制颜色：6 位（或更短：IDEA 的 XML 省掉开头的 0，"ff00" 是 #00ff00）是不透明的 RGB，8 位是 RGBA
fn hex(digits: []const u8) ?ui.Rgba {
    const d = std.mem.trim(u8, digits, " #");
    if (d.len == 0 or d.len > 8) return null;
    const v = std.fmt.parseInt(u32, d, 16) catch return null;
    return if (d.len == 8) v else (v << 8) | 0xFF;
}

// ───────────── 编辑器配色方案（IDEA 的 XML） ─────────────

const AttrRule = struct { ui.Color, []const []const u8 };

/// 代码令牌 ← 配色方案的属性（按顺序取第一个有前景色的）
const attr_rules = [_]AttrRule{
    .{ .code_text, &.{"TEXT"} },
    .{ .code_keyword, &.{"DEFAULT_KEYWORD"} },
    .{ .code_string, &.{"DEFAULT_STRING"} },
    .{ .code_number, &.{"DEFAULT_NUMBER"} },
    .{ .code_function, &.{ "DEFAULT_FUNCTION_DECLARATION", "DEFAULT_FUNCTION_CALL" } },
    .{ .code_type, &.{ "DEFAULT_CLASS_NAME", "DEFAULT_CLASS_REFERENCE" } },
    .{ .code_comment, &.{ "DEFAULT_LINE_COMMENT", "DEFAULT_BLOCK_COMMENT" } },
    .{ .code_doc_comment, &.{ "DEFAULT_DOC_COMMENT", "DEFAULT_LINE_COMMENT" } },
    .{ .code_escape, &.{"DEFAULT_VALID_STRING_ESCAPE"} },
    .{ .code_constant, &.{ "DEFAULT_CONSTANT", "DEFAULT_NUMBER" } },
    .{ .code_parameter, &.{ "DEFAULT_PARAMETER", "DEFAULT_IDENTIFIER", "TEXT" } },
    .{ .code_local, &.{ "DEFAULT_LOCAL_VARIABLE", "DEFAULT_IDENTIFIER", "TEXT" } },
    .{ .code_field, &.{"DEFAULT_INSTANCE_FIELD"} },
    .{ .code_global, &.{ "DEFAULT_GLOBAL_VARIABLE", "DEFAULT_IDENTIFIER", "TEXT" } },
    .{ .code_namespace, &.{ "ReSharper.NAMESPACE_IDENTIFIER", "DEFAULT_CLASS_NAME" } },
    .{ .code_enum_member, &.{ "DEFAULT_CONSTANT", "DEFAULT_STATIC_FIELD" } },
    .{ .code_builtin, &.{ "DEFAULT_METADATA", "DEFAULT_PREDEFINED_SYMBOL" } },
    .{ .code_label, &.{ "DEFAULT_LABEL", "DEFAULT_KEYWORD" } },
    .{ .code_operator, &.{ "DEFAULT_OPERATION_SIGN", "TEXT" } },
    .{ .code_punctuation, &.{ "DEFAULT_BRACES", "DEFAULT_PARENTHS", "TEXT" } },
    .{ .code_tag, &.{"DEFAULT_TAG"} },
    .{ .code_attribute, &.{"DEFAULT_ATTRIBUTE"} },
};

/// 编辑器令牌 ← 配色方案的 colors
const color_rules = [_]struct { ui.Color, []const u8 }{
    .{ .editor_caret_row, "CARET_ROW_COLOR" },
    .{ .editor_gutter, "GUTTER_BACKGROUND" },
    .{ .editor_line_number, "LINE_NUMBERS_COLOR" },
    .{ .editor_line_number_current, "LINE_NUMBER_ON_CARET_ROW_COLOR" },
    .{ .editor_vcs_added, "ADDED_LINES_COLOR" },
    .{ .editor_vcs_modified, "MODIFIED_LINES_COLOR" },
    .{ .editor_vcs_deleted, "DELETED_LINES_COLOR" },
    .{ .selection, "SELECTION_BACKGROUND" },
};

/// 编辑器令牌 ← 配色方案属性的背景色
const background_rules = [_]struct { ui.Color, []const u8 }{
    .{ .editor_usage, "IDENTIFIER_UNDER_CARET_ATTRIBUTES" },
    .{ .editor_usage_write, "WRITE_IDENTIFIER_UNDER_CARET_ATTRIBUTES" },
};

const Attr = struct { fg: ?ui.Rgba = null, bg: ?ui.Rgba = null, base: ?[]const u8 = null };

const Scheme = struct {
    colors: std.StringHashMapUnmanaged(ui.Rgba) = .empty,
    attrs: std.StringHashMapUnmanaged(Attr) = .empty,

    /// 属性的前景色：自己没写就顺着 baseAttributes 找
    fn foreground(s: *const Scheme, name: []const u8) ?ui.Rgba {
        var cur = name;
        for (0..8) |_| {
            const at = s.attrs.get(cur) orelse return null;
            if (at.fg) |c| return c;
            cur = at.base orelse return null;
        }
        return null;
    }
};

/// <scheme name="…"> 的名字（找 editorScheme 用，不整篇解析）
fn schemeName(xml: []const u8) []const u8 {
    var x: Xml = .{ .s = xml };
    while (x.next()) |t| if (!t.close and std.mem.eql(u8, t.name, "scheme")) return Xml.attr(t.attrs, "name") orelse "";
    return "";
}

fn parseScheme(a: Allocator, xml: []const u8) !Scheme {
    var s: Scheme = .{};
    var x: Xml = .{ .s = xml };
    var stack: [8][]const u8 = undefined;
    var depth: usize = 0;
    var current: ?[]const u8 = null;
    while (x.next()) |t| {
        if (t.close) {
            depth -|= 1;
            continue;
        }
        if (std.mem.eql(u8, t.name, "option")) {
            const name = Xml.attr(t.attrs, "name") orelse "";
            const value = Xml.attr(t.attrs, "value");
            if (depth == 2 and std.mem.eql(u8, stack[1], "colors")) {
                if (value) |v| if (hex(v)) |c| try s.colors.put(a, name, c);
            } else if (depth == 2 and std.mem.eql(u8, stack[1], "attributes")) {
                current = name;
                try s.attrs.put(a, name, .{ .base = Xml.attr(t.attrs, "baseAttributes") });
            } else if (depth == 4 and std.mem.eql(u8, stack[3], "value")) if (current) |cur| if (s.attrs.getPtr(cur)) |at| if (value) |v| {
                if (std.mem.eql(u8, name, "FOREGROUND")) at.fg = hex(v);
                if (std.mem.eql(u8, name, "BACKGROUND")) at.bg = hex(v);
            };
        }
        if (!t.self_close and depth < stack.len) {
            stack[depth] = t.name;
            depth += 1;
        }
    }
    return s;
}

fn applyScheme(a: Allocator, palette: *ui.Palette, xml: []const u8) !void {
    const s = try parseScheme(a, xml);
    for (attr_rules) |r| for (r[1]) |name| if (s.foreground(name)) |c| {
        palette.set(r[0], c);
        break;
    };
    if (s.attrs.get("TEXT")) |text| if (text.bg) |bg| {
        palette.set(.editor_background, bg);
        palette.set(.editor_gutter, bg);
    };
    for (color_rules) |r| if (s.colors.get(r[1])) |c| palette.set(r[0], c);
    for (background_rules) |r| if (s.attrs.get(r[1])) |at| if (at.bg) |c| palette.set(r[0], c);
}

/// 只认标签和属性的 XML 读取：一个个吐出开标签、闭标签（注释、<?xml?> 跳过；属性值里可以有 >）
const Xml = struct {
    s: []const u8,
    i: usize = 0,

    const Tag = struct { name: []const u8, attrs: []const u8, close: bool, self_close: bool };

    fn next(x: *Xml) ?Tag {
        while (true) {
            const lt = std.mem.findScalarPos(u8, x.s, x.i, '<') orelse return null;
            const rest = x.s[lt..];
            if (std.mem.startsWith(u8, rest, "<!--")) {
                x.i = (std.mem.findPos(u8, x.s, lt, "-->") orelse return null) + 3;
                continue;
            }
            if (std.mem.startsWith(u8, rest, "<?") or std.mem.startsWith(u8, rest, "<!")) {
                x.i = (std.mem.findScalarPos(u8, x.s, lt, '>') orelse return null) + 1;
                continue;
            }
            // 找配对的 >（跳过引号里的）
            var j = lt + 1;
            var quote: u8 = 0;
            while (j < x.s.len) : (j += 1) {
                const c = x.s[j];
                if (quote != 0) {
                    if (c == quote) quote = 0;
                } else if (c == '"' or c == '\'') quote = c else if (c == '>') break;
            }
            if (j >= x.s.len) return null;
            x.i = j + 1;
            var body = x.s[lt + 1 .. j];
            const close = body.len > 0 and body[0] == '/';
            if (close) body = body[1..];
            const self_close = body.len > 0 and body[body.len - 1] == '/';
            if (self_close) body = body[0 .. body.len - 1];
            const name_end = std.mem.findAny(u8, body, " \t\r\n") orelse body.len;
            return .{ .name = body[0..name_end], .attrs = body[name_end..], .close = close, .self_close = self_close };
        }
    }

    /// 属性值（不解实体，配色方案里用不到）
    fn attr(attrs: []const u8, key: []const u8) ?[]const u8 {
        var i: usize = 0;
        while (i < attrs.len) {
            while (i < attrs.len and std.ascii.isWhitespace(attrs[i])) i += 1;
            const eq = std.mem.findScalarPos(u8, attrs, i, '=') orelse return null;
            const name = std.mem.trim(u8, attrs[i..eq], " \t\r\n");
            var q = eq + 1;
            while (q < attrs.len and std.ascii.isWhitespace(attrs[q])) q += 1;
            if (q >= attrs.len) return null;
            const quote = attrs[q];
            const end = std.mem.findScalarPos(u8, attrs, q + 1, quote) orelse return null;
            if (std.mem.eql(u8, name, key)) return attrs[q + 1 .. end];
            i = end + 1;
        }
        return null;
    }
};

// ───────────── 测试 ─────────────

const testing = std.testing;

test "JetBrains 主题：包里 20 套都能转换；Rider Dark 的界面色、代码色、编辑器色对上原文件" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const entries = try list(arena.allocator());
    try testing.expectEqual(@as(usize, 20), entries.len);
    for (entries) |e| {
        const t = try load(testing.allocator, e.index);
        defer t.destroy();
        try testing.expectEqualStrings(e.name, t.name);
        try testing.expectEqual(if (e.dark) ui.Scheme.dark else ui.Scheme.light, t.scheme);
    }
    const idx = for (entries) |e| {
        if (std.mem.eql(u8, e.name, "Rider Dark")) break e.index;
    } else return error.TestExpectedEqual;
    const t = try load(testing.allocator, idx);
    defer t.destroy();
    // 界面：Panel.background = $panelBackground = #3B3B3B，Label.foreground = $regularForeground = #c0c0c6
    try testing.expectEqual(@as(ui.Rgba, 0x3B3B3BFF), t.palette.get(.background));
    try testing.expectEqual(@as(ui.Rgba, 0xc0c0c6FF), t.palette.get(.text));
    // 代码：关键字 6C95EB、字符串 C9A26D、字段 66C3CC、类型 C191FF；编辑区底色 TEXT 的 262626、当前行 202424
    try testing.expectEqual(@as(ui.Rgba, 0x6C95EBFF), t.palette.get(.code_keyword));
    try testing.expectEqual(@as(ui.Rgba, 0xC9A26DFF), t.palette.get(.code_string));
    try testing.expectEqual(@as(ui.Rgba, 0x66C3CCFF), t.palette.get(.code_field));
    try testing.expectEqual(@as(ui.Rgba, 0xC191FFFF), t.palette.get(.code_type));
    try testing.expectEqual(@as(ui.Rgba, 0x262626FF), t.palette.get(.editor_background));
    try testing.expectEqual(@as(ui.Rgba, 0x202424FF), t.palette.get(.editor_caret_row));
}

test "JetBrains 主题：变量一层层引用、嵌套和带点的键、XML 省掉开头 0 的颜色、baseAttributes 继承" {
    const json =
        \\{ "name": "T", "dark": false, "editorScheme": "S",
        \\  "colors": { "base": "#112233", "alias": "base", "$sem": "alias" },
        \\  "ui": { "Panel": { "background": "$sem" }, "Button": { "default.startBackground": "#445566cc" } } }
    ;
    const xml =
        \\<?xml version="1.0"?>
        \\<scheme name="S" parent_scheme="Default">
        \\  <!-- 注释 -->
        \\  <colors><option name="CARET_ROW_COLOR" value="ff00" /></colors>
        \\  <attributes>
        \\    <option name="DEFAULT_KEYWORD"><value><option name="FOREGROUND" value="#0000ff" /></value></option>
        \\    <option name="DEFAULT_LABEL" baseAttributes="DEFAULT_KEYWORD" />
        \\  </attributes>
        \\</scheme>
    ;
    const t = try convert(testing.allocator, json, &.{xml});
    defer t.destroy();
    try testing.expectEqual(@as(ui.Rgba, 0x112233FF), t.palette.get(.background));
    try testing.expectEqual(@as(ui.Rgba, 0x445566cc), t.palette.get(.accent));
    try testing.expectEqual(@as(ui.Rgba, 0x00ff00FF), t.palette.get(.editor_caret_row));
    try testing.expectEqual(@as(ui.Rgba, 0x0000ffFF), t.palette.get(.code_label));
    // 没写的留底子（亮色）的值
    try testing.expectEqual(ui.light_palette.get(.danger), t.palette.get(.danger));
}
