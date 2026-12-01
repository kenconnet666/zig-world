//! 主题文件（jsonc）：名字、token 覆盖（`ui.TokenOverrides`）、组件定制（`Theme`）。
//! 读出来叠在基础取值（默认亮色主题）上；改了文件重新读、换上去不用编译（热改，见 tools/demos/ui）。
//!
//! ```jsonc
//! {
//!   "$schema": "theme.schema.json",
//!   "name": "plum",
//!   "tokens": { "colors": { "accent": "#8e4ec6" }, "radius": { "md": 0.6 } },
//!   "components": { "button": { "radius": "full" }, "card": { "shadow": "md" } }
//! }
//! ```
//! 不认识的键、写错的档位名报错，错误带路径和行列号；JSON Schema 由类型生成（`writeSchema`），编辑器里有补全和悬停说明。
const std = @import("std");
const ui = @import("ui");
const core = @import("core");
const Theme = @import("root.zig").Theme;

pub const ThemeFile = struct {
    @"$schema": []const u8 = "",
    name: []const u8 = "",
    scheme: ui.Scheme = .light,
    tokens: ui.TokenOverrides = .{},
    components: Theme = .{},

    pub const description = "界面主题：token 覆盖 + 组件定制";
    pub const docs = .{
        .@"$schema" = "这个文件的 JSON Schema（编辑器用）",
        .name = "主题名（调试、日志用）",
        .scheme = "以哪一套为底：light 亮色、dark 暗色（颜色和阴影不同）",
        .tokens = "在底子（scheme）的 token 取值上改其中几个",
        .components = "各组件的定制：和代码里调用组件时写的参数是同一种东西",
    };
};

/// 基础取值：主题文件里没写的 token 用这里的。不给时按文件里的 scheme 取亮色或暗色的
pub const Base = struct {
    palette: ui.Palette = ui.light_palette,
    metrics: ui.Metrics = .{},

    pub fn of(s: ui.Scheme) Base {
        return .{ .palette = s.palette(), .metrics = s.metrics() };
    }
};

/// 读好的一套主题：取值表和组件定制都在自己的 arena 里（文字直接切 arena 里的原文副本）
pub const LoadedTheme = struct {
    arena: std.heap.ArenaAllocator,
    name: []const u8,
    scheme: ui.Scheme,
    palette: ui.Palette,
    metrics: ui.Metrics,
    components: Theme,

    /// 从 jsonc 文本读（文本复制一份，调用方的可以马上释放）。出错时 `diag` 里有行列号和带路径的说明
    pub fn parse(gpa: std.mem.Allocator, text: []const u8, base_override: ?Base, diag: *core.jsonc.Diagnostic) !*LoadedTheme {
        const self = try gpa.create(LoadedTheme);
        errdefer gpa.destroy(self);
        self.arena = .init(gpa);
        errdefer self.arena.deinit();
        const a = self.arena.allocator();
        const owned = try a.dupe(u8, text);
        const file = try core.typed.parseAs(ThemeFile, a, owned, diag);
        self.name = file.name;
        const base = base_override orelse Base.of(file.scheme);
        self.scheme = file.scheme;
        self.palette = base.palette;
        self.metrics = base.metrics;
        self.components = file.components;
        try file.tokens.apply(a, &self.palette, &self.metrics);
        return self;
    }

    pub fn destroy(self: *LoadedTheme) void {
        const gpa = self.arena.child_allocator;
        self.arena.deinit();
        gpa.destroy(self);
    }
};

/// 主题文件的 JSON Schema
pub fn writeSchema(w: *std.Io.Writer) !void {
    try core.typed.writeSchema(ThemeFile, w, .{ .title = "zig-world 界面主题", .indent = 2 });
}

test "主题文件：token 覆盖叠在基础取值上，组件定制进 Theme；写错的档位报出路径和行号" {
    const gpa = std.testing.allocator;
    var diag: core.jsonc.Diagnostic = .{};
    const lt = try LoadedTheme.parse(gpa,
        \\{
        \\  "$schema": "theme.schema.json",
        \\  "name": "plum",
        \\  "tokens": { "colors": { "accent": "#8e4ec6" } },
        \\  "components": {
        \\    "button": { "radius": "full", "layout": { "padding": { "x": "lg" } } },
        \\    "text_field": { "placeholder": "请输入", "parts": { "clear": { "tone": "danger" } } },
        \\  },
        \\}
    , null, &diag);
    defer lt.destroy();
    try std.testing.expectEqualStrings("plum", lt.name);
    try std.testing.expectEqual(@as(ui.Rgba, 0x8e4ec6ff), lt.palette.get(.accent));
    try std.testing.expectEqual(ui.light_palette.get(.danger), lt.palette.get(.danger));
    try std.testing.expectEqual(ui.Radius.full, lt.components.button.radius.?);
    try std.testing.expectEqual(ui.Space.lg, lt.components.button.layout.padding.x);
    try std.testing.expectEqualStrings("请输入", lt.components.text_field.placeholder.?);
    try std.testing.expectEqual(@as(?@TypeOf(lt.components.text_field.parts.?.clear.tone), .danger), lt.components.text_field.parts.?.clear.tone);

    try std.testing.expectError(error.InvalidValue, LoadedTheme.parse(gpa, "{\n  \"components\": { \"button\": { \"radius\": \"round\" } }\n}", null, &diag));
    // scheme: dark 以暗色为底，覆盖照样叠上去
    const dk = try LoadedTheme.parse(gpa, "{ \"scheme\": \"dark\", \"tokens\": { \"colors\": { \"accent\": \"#8e4ec6\" } } }", null, &diag);
    defer dk.destroy();
    try std.testing.expectEqual(ui.dark_palette.get(.background), dk.palette.get(.background));
    try std.testing.expectEqual(@as(ui.Rgba, 0x8e4ec6ff), dk.palette.get(.accent));
    try std.testing.expectEqual(@as(u32, 2), diag.line);
    try std.testing.expect(std.mem.indexOf(u8, diag.message(), "components.button.radius") != null);
}

test "主题文件：读出来再写回（只写改过的），写回的再读一遍结果不变" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: core.jsonc.Diagnostic = .{};
    const file = try core.typed.parseAs(ThemeFile, a,
        \\{ "name": "plum", "tokens": { "colors": { "accent": "#8e4ec6", "border": "#00000020" } },
        \\  "components": { "button": { "radius": "full", "parts": { "icon": { "look": { "foreground": "danger_text" } } } } } }
    , &diag);
    var out: std.Io.Writer.Allocating = .init(a);
    try core.typed.encode(&out.writer, file, .{ .indent = 0, .skip_defaults = true });
    const first = try a.dupe(u8, out.written());
    try std.testing.expectEqualStrings(
        \\{"name":"plum","tokens":{"colors":{"border":"#00000020","accent":"#8e4ec6"}},"components":{"button":{"radius":"full","parts":{"icon":{"look":{"foreground":"danger_text"}}}}}}
    , first);
    const back = try core.typed.parseAs(ThemeFile, a, first, &diag);
    out.clearRetainingCapacity();
    try core.typed.encode(&out.writer, back, .{ .indent = 0, .skip_defaults = true });
    try std.testing.expectEqualStrings(first, out.written());
}

test "主题文件：JSON Schema 能生成，带组件和 token 的键" {
    var buf: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer buf.deinit();
    try writeSchema(&buf.writer);
    const s = buf.written();
    try std.testing.expect(std.mem.indexOf(u8, s, "\"text_field\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, s, "\"accent_hover\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, s, "#([0-9a-fA-F]{6}|[0-9a-fA-F]{8})") != null);
}
