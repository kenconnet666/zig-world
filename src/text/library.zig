//! 字体库和回退链。用户定只用系统字体、做好回退链（环境见 docs/environment.md「字体」）。
//!
//! 设计（自己定的）：
//! - 字体库只登记路径，第一次用到才映射文件（只读、不预读页）并解析表：大多数文字只碰回退链前一两个字体，
//!   微软雅黑这种 20 MB 的文件不用读进内存；
//! - 回退链的一项是"文件名 + 可选的族名"：字体集（.ttc）里按族名挑（界面用"Microsoft YaHei UI"，不是"Microsoft YaHei"）；
//! - 文字层不依赖平台层：文件名 → 完整路径由调用方给（`platform.systemFonts()` 的 `find`），缺的字体跳过并记日志；
//! - 选字：按码点逐个字体查 cmap，第一个有这个字的胜出；都没有就用链首字体的 .notdef（字形 0）。
//!   要按表情显示的字（Emoji_Presentation，或跟着 U+FE0F；由分段那一步判断）先问标了 emoji 的字体：
//!   实测 Segoe UI Symbol 也有 😀 的单色字形，只按链的顺序会拿到它；把表情字体挑到前面又会让 ★ 这类默认文字样式的符号变彩色。
//! 不是线程安全的（排版在一个线程里做）。
const std = @import("std");
const sfnt = @import("font/sfnt.zig");
const metrics = @import("font/metrics.zig");
const Cmap = @import("font/cmap.zig").Cmap;
const name = @import("font/name.zig");

const log = std.log.scoped(.text);

pub const FaceId = enum(u16) { _ };

pub const Face = struct {
    path: []const u8,
    /// 字体集里按这个族名挑（null 取第 0 个）
    family: ?[]const u8,
    state: enum { unloaded, ready, failed } = .unloaded,
    /// 字体集里的第几个（整形用的字体要按它再打开一遍）
    index: u32 = 0,
    file: ?std.Io.File = null,
    map: ?std.Io.File.MemoryMap = null,
    font: sfnt.Font = undefined,
    metrics: metrics.Metrics = undefined,
    hmetrics: metrics.HMetrics = undefined,
    cmap: Cmap = undefined,

    /// 文件的全部字节（映射的内存）
    pub fn bytes(f: *const Face) []const u8 {
        return f.font.data;
    }
};

pub const ChainEntry = struct {
    file: []const u8,
    family: ?[]const u8 = null,
    /// 文件不在系统字体列表里时，按这个家族名向系统现查（应用包随带的共享字体，如 Windows Terminal 的 Cascadia Code）；
    /// resolver 有 `findFamily(family, file)` 时才查
    system_family: ?[]const u8 = null,
    /// 彩色表情字体：按表情显示的字先问它
    emoji: bool = false,
};

/// 回退链：字体的顺序 + 哪些是表情字体
pub const Chain = struct {
    faces: []FaceId,
    emoji: []bool,

    pub fn deinit(c: *Chain, gpa: std.mem.Allocator) void {
        gpa.free(c.faces);
        gpa.free(c.emoji);
    }
};

/// 这个字按什么样式显示（分段时算出来）
pub const Presentation = enum { text, emoji };

/// 界面文字的字重档：系统的静态字体只有这几种文件的组合
pub const UiWeight = enum { light, regular, medium, semibold, bold };

/// CSS 字重（100～900）→ 用哪一档。Chrome 在 Windows 上由 DirectWrite 在每个家族里取最接近的字重、一样近取粗的
/// （2026-12-01 用 CDP 的 CSS.getPlatformFontsForNode 量过 vue-tsx-pro 文档站）：
/// Segoe UI 有 400 / 600 / 700、雅黑 UI 有 400 / 700，所以 500 是 Segoe UI Semibold + 雅黑 UI 常规体，
/// 600 是 Segoe UI Semibold + 雅黑 UI 粗体，700 是两边的粗体
/// Segoe UI Light 300、雅黑 UI Light 290：小于 400 的字重取不大于它的里最接近的（CSS 字重匹配），300 就是两边的 Light
pub fn uiWeight(css: u16) UiWeight {
    if (css < 350) return .light;
    if (css < 450) return .regular;
    if (css < 550) return .medium;
    if (css < 650) return .semibold;
    return .bold;
}

/// 界面文字的回退链（docs/environment.md「字体」），按字重档。
/// 和 Chrome 在这台机器上显示 vue-tsx-pro 的字体栈一致（用户 2026-12-01 定：文档站和网页像素级对齐）：
/// system-ui 是静态的 Segoe UI（不是 Segoe UI Variable），中文回退到微软雅黑 UI；前两项按字重换文件，后面的共用
pub fn uiChain(w: UiWeight) []const ChainEntry {
    return switch (w) {
        .light => &(.{ ChainEntry{ .file = "segoeuil.ttf" }, ChainEntry{ .file = "msyhl.ttc", .family = "Microsoft YaHei UI Light" } } ++ ui_chain_rest),
        .regular => &default_ui_chain,
        .medium => &(.{ ChainEntry{ .file = "seguisb.ttf" }, ChainEntry{ .file = "msyh.ttc", .family = "Microsoft YaHei UI" } } ++ ui_chain_rest),
        .semibold => &(.{ ChainEntry{ .file = "seguisb.ttf" }, ChainEntry{ .file = "msyhbd.ttc", .family = "Microsoft YaHei UI" } } ++ ui_chain_rest),
        .bold => &(.{ ChainEntry{ .file = "segoeuib.ttf" }, ChainEntry{ .file = "msyhbd.ttc", .family = "Microsoft YaHei UI" } } ++ ui_chain_rest),
    };
}

/// 斜体的回退链（按字重档）：Segoe UI 有斜体文件（400 / 600 / 700，500 同正体用 600），
/// 后面的字体（中文等）没有斜体，和正体共用、画的时候倾斜（同 Chrome 的合成斜体）
pub fn uiItalicChain(w: UiWeight) []const ChainEntry {
    return switch (w) {
        .light => &(.{ ChainEntry{ .file = "seguili.ttf" }, ChainEntry{ .file = "msyhl.ttc", .family = "Microsoft YaHei UI Light" } } ++ ui_chain_rest),
        .regular => &(.{ChainEntry{ .file = "segoeuii.ttf" }} ++ default_ui_chain[1..].*),
        .medium => &(.{ ChainEntry{ .file = "seguisbi.ttf" }, ChainEntry{ .file = "msyh.ttc", .family = "Microsoft YaHei UI" } } ++ ui_chain_rest),
        .semibold => &(.{ ChainEntry{ .file = "seguisbi.ttf" }, ChainEntry{ .file = "msyhbd.ttc", .family = "Microsoft YaHei UI" } } ++ ui_chain_rest),
        .bold => &(.{ ChainEntry{ .file = "segoeuiz.ttf" }, ChainEntry{ .file = "msyhbd.ttc", .family = "Microsoft YaHei UI" } } ++ ui_chain_rest),
    };
}

/// 界面文字（常规体）的回退链
pub const default_ui_chain = [_]ChainEntry{
    .{ .file = "segoeui.ttf" },
    .{ .file = "msyh.ttc", .family = "Microsoft YaHei UI" },
} ++ ui_chain_rest;

/// 各字重共用的后半段：罕用字、符号、表情、其他文字
const ui_chain_rest = [_]ChainEntry{
    .{ .file = "Deng.ttf" },
    .{ .file = "simsunb.ttf" },
    .{ .file = "SimsunExtG.ttf" },
    .{ .file = "seguisym.ttf" },
    .{ .file = "seguiemj.ttf", .emoji = true },
    .{ .file = "YuGothR.ttc", .family = "Yu Gothic UI" },
    .{ .file = "malgun.ttf" },
    .{ .file = "Nirmala.ttc", .family = "Nirmala UI" },
    .{ .file = "ebrima.ttf" },
};

/// 等宽（代码、日志）的回退链
/// 等宽链：顺序同 vue-tsx-pro 的 mono 字体栈（Cascadia Code、JetBrains Mono、Consolas），Chrome 在这台机器上用的是
/// Windows Terminal 随带的 Cascadia Code（CDP 量过），不在注册表里，按家族名现查
pub const default_mono_chain = [_]ChainEntry{
    .{ .file = "CascadiaCode.ttf", .system_family = "Cascadia Code" },
    .{ .file = "JetBrainsMono[wght].ttf", .system_family = "JetBrains Mono" },
    .{ .file = "consola.ttf" },
    .{ .file = "msyh.ttc", .family = "Microsoft YaHei UI" },
    .{ .file = "seguisym.ttf" },
    .{ .file = "seguiemj.ttf", .emoji = true },
};

pub const Pick = struct { face: FaceId, glyph: u16 };

pub const Library = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    faces: std.ArrayList(Face) = .empty,

    pub fn init(gpa: std.mem.Allocator, io: std.Io) Library {
        return .{ .gpa = gpa, .io = io };
    }

    pub fn deinit(lib: *Library) void {
        for (lib.faces.items) |*f| {
            if (f.map) |*m| m.destroy(lib.io);
            if (f.file) |file| file.close(lib.io);
            lib.gpa.free(f.path);
            if (f.family) |fam| lib.gpa.free(fam);
        }
        lib.faces.deinit(lib.gpa);
    }

    /// 登记一个字体文件（不打开）；同一个文件 + 族名登记过就返回原来的
    pub fn add(lib: *Library, path: []const u8, family: ?[]const u8) error{OutOfMemory}!FaceId {
        for (lib.faces.items, 0..) |f, i| {
            const same_family = if (f.family) |a| (if (family) |b| std.mem.eql(u8, a, b) else false) else family == null;
            if (same_family and std.ascii.eqlIgnoreCase(f.path, path)) return @enumFromInt(i);
        }
        const p = try lib.gpa.dupe(u8, path);
        errdefer lib.gpa.free(p);
        const fam = if (family) |x| try lib.gpa.dupe(u8, x) else null;
        errdefer if (fam) |x| lib.gpa.free(x);
        try lib.faces.append(lib.gpa, .{ .path = p, .family = fam });
        return @enumFromInt(lib.faces.items.len - 1);
    }

    /// 按回退链登记；`resolver.find(file)` 返回带 `.path` 的可空值（`platform.FontList` 就是）。找不到的跳过
    pub fn addChain(lib: *Library, gpa: std.mem.Allocator, entries: []const ChainEntry, resolver: anytype) error{OutOfMemory}!Chain {
        var ids: std.ArrayList(FaceId) = .empty;
        errdefer ids.deinit(gpa);
        var emoji: std.ArrayList(bool) = .empty;
        errdefer emoji.deinit(gpa);
        for (entries) |e| {
            const R = @typeInfo(@TypeOf(resolver)).pointer.child;
            const found = resolver.find(e.file) orelse lookup: {
                // 列表里没有：按家族名向系统现查（只有给了 system_family、resolver 能查时）
                if (comptime !@hasDecl(R, "findFamily")) break :lookup null;
                const fam = e.system_family orelse break :lookup null;
                break :lookup try resolver.findFamily(fam, e.file);
            } orelse {
                log.info("fallback font {s} not installed, skipped", .{e.file});
                continue;
            };
            try ids.append(gpa, try lib.add(found.path, e.family));
            try emoji.append(gpa, e.emoji);
        }
        const faces = try ids.toOwnedSlice(gpa);
        errdefer gpa.free(faces);
        return .{ .faces = faces, .emoji = try emoji.toOwnedSlice(gpa) };
    }

    /// 取字体（第一次用时映射并解析）；坏了或打不开返回 null（只记一次日志）
    pub fn face(lib: *Library, id: FaceId) ?*Face {
        const f = &lib.faces.items[@intFromEnum(id)];
        switch (f.state) {
            .ready => return f,
            .failed => return null,
            .unloaded => {},
        }
        lib.load(f) catch |e| {
            log.warn("cannot load font {s}: {t}", .{ f.path, e });
            if (f.map) |*m| m.destroy(lib.io);
            if (f.file) |file| file.close(lib.io);
            f.map = null;
            f.file = null;
            f.state = .failed;
            return null;
        };
        f.state = .ready;
        return f;
    }

    fn load(lib: *Library, f: *Face) !void {
        const file = try std.Io.Dir.cwd().openFile(lib.io, f.path, .{});
        f.file = file;
        const len = try file.length(lib.io);
        f.map = try file.createMemoryMap(lib.io, .{ .len = @intCast(len), .protection = .{ .read = true }, .populate = false });
        const data: []const u8 = f.map.?.memory[0..@intCast(len)];
        const index = try pickIndex(data, f.family);
        f.index = index;
        f.font = try .init(data, index);
        f.metrics = try .init(&f.font);
        f.hmetrics = try .init(&f.font, f.metrics.num_glyphs);
        f.cmap = try .init(&f.font);
    }

    /// 按回退链给码点选字体和字形；表情样式先问表情字体；都没有就是链首字体的 .notdef
    pub fn pick(lib: *Library, chain: Chain, cp: u21, presentation: Presentation) ?Pick {
        if (presentation == .emoji) for (chain.faces, chain.emoji) |id, is_emoji| {
            if (!is_emoji) continue;
            const f = lib.face(id) orelse continue;
            const g = f.cmap.glyph(cp);
            if (g != 0) return .{ .face = id, .glyph = g };
        };
        var first: ?FaceId = null;
        for (chain.faces) |id| {
            const f = lib.face(id) orelse continue;
            if (first == null) first = id;
            const g = f.cmap.glyph(cp);
            if (g != 0) return .{ .face = id, .glyph = g };
        }
        return if (first) |id| .{ .face = id, .glyph = 0 } else null;
    }
};

/// 字体集里族名（或排版族名）等于 family 的那个；没给族名取 0
fn pickIndex(data: []const u8, family: ?[]const u8) !u32 {
    const want = family orelse return 0;
    const n = try sfnt.Font.count(data);
    var buf: [256]u8 = undefined;
    for (0..n) |i| {
        const f = try sfnt.Font.init(data, @intCast(i));
        inline for (.{ name.NameId.typographic_family, name.NameId.family }) |id| {
            if (try name.get(&f, id, &buf)) |got| if (std.mem.eql(u8, got, want)) return @intCast(i);
        }
    }
    return error.FamilyNotFound;
}

/// 测试用：只认 C:\Windows\Fonts 下的文件
const TestResolver = struct {
    buf: [260]u8 = undefined,
    fn find(r: *TestResolver, file: []const u8) ?struct { path: []const u8 } {
        const p = std.mem.print(&r.buf, "C:\\Windows\\Fonts\\{s}", .{file}) catch return null;
        std.Io.Dir.cwd().access(std.testing.io, p, .{}) catch return null;
        return .{ .path = p };
    }
};

test "回退链：拉丁走 Segoe UI、汉字走雅黑 UI、表情走 Segoe UI Emoji、罕用字走扩展字体、都没有给链首的 .notdef" {
    const t = std.testing;
    var lib: Library = .init(t.allocator, t.io);
    defer lib.deinit();
    var r: TestResolver = .{};
    var chain = try lib.addChain(t.allocator, &default_ui_chain, &r);
    defer chain.deinit(t.allocator);
    try t.expect(chain.faces.len >= 7);
    var buf: [256]u8 = undefined;
    const familyOf = struct {
        fn f(l: *Library, p: Pick, b: []u8) ![]const u8 {
            return (try name.get(&l.face(p.face).?.font, .family, b)).?;
        }
    }.f;
    const a = lib.pick(chain, 'A', .text).?;
    try t.expectEqualStrings("Segoe UI", try familyOf(&lib, a, &buf));
    const zhong = lib.pick(chain, 0x4E2D, .text).?;
    try t.expectEqualStrings("Microsoft YaHei UI", try familyOf(&lib, zhong, &buf));
    // 用到的才加载：到这里只碰过链里的前两个
    var loaded: usize = 0;
    for (lib.faces.items) |f| loaded += @intFromBool(f.state == .ready);
    try t.expectEqual(2, loaded);
    // 😀：按表情显示时是彩色的 Segoe UI Emoji；按文字显示时链里更靠前的 Segoe UI Symbol 也有
    const smile = lib.pick(chain, 0x1F600, .emoji).?;
    try t.expectEqualStrings("Segoe UI Emoji", try familyOf(&lib, smile, &buf));
    const smile_text = lib.pick(chain, 0x1F600, .text).?;
    try t.expectEqualStrings("Segoe UI Symbol", try familyOf(&lib, smile_text, &buf));
    // 表情字体没有的字按表情要也退回普通链（Segoe UI Emoji 有拉丁字母，没有汉字）
    try t.expectEqualStrings("Microsoft YaHei UI", try familyOf(&lib, lib.pick(chain, 0x4E2D, .emoji).?, &buf));
    // 扩展 B 区的字（𠀀 U+20000）雅黑没有
    const ext_b = lib.pick(chain, 0x20000, .text).?;
    try t.expect(ext_b.glyph != 0);
    try t.expect(ext_b.face != zhong.face);
    // 私用区没人有：链首的 .notdef
    const none = lib.pick(chain, 0x10FFFD, .text).?;
    try t.expectEqual(0, none.glyph);
    try t.expectEqual(chain.faces[0], none.face);
}

test "字重：500 是 Segoe UI Semibold + 雅黑 UI 常规体、600 是 Segoe UI Semibold + 雅黑 UI 粗体、700 是粗体（同 Chrome）" {
    const t = std.testing;
    try t.expectEqual(UiWeight.regular, uiWeight(400));
    try t.expectEqual(UiWeight.medium, uiWeight(500));
    try t.expectEqual(UiWeight.semibold, uiWeight(600));
    try t.expectEqual(UiWeight.bold, uiWeight(700));
    var lib: Library = .init(t.allocator, t.io);
    defer lib.deinit();
    var r: TestResolver = .{};
    var buf: [256]u8 = undefined;
    var semi = try lib.addChain(t.allocator, uiChain(.semibold), &r);
    defer semi.deinit(t.allocator);
    const a = lib.pick(semi, 'A', .text).?;
    try t.expectEqual(600, lib.face(a.face).?.metrics.weight);
    const zhong = lib.pick(semi, 0x4E2D, .text).?;
    try t.expectEqual(700, lib.face(zhong.face).?.metrics.weight);
    try t.expectEqualStrings("Microsoft YaHei UI", (try name.get(&lib.face(zhong.face).?.font, .typographic_family, &buf)) orelse (try name.get(&lib.face(zhong.face).?.font, .family, &buf)).?);
    var medium = try lib.addChain(t.allocator, uiChain(.medium), &r);
    defer medium.deinit(t.allocator);
    try t.expectEqual(600, lib.face(lib.pick(medium, 'A', .text).?.face).?.metrics.weight);
    try t.expectEqual(400, lib.face(lib.pick(medium, 0x4E2D, .text).?.face).?.metrics.weight);
    var bold = try lib.addChain(t.allocator, uiChain(.bold), &r);
    defer bold.deinit(t.allocator);
    try t.expectEqual(700, lib.face(lib.pick(bold, 'A', .text).?.face).?.metrics.weight);
}

test "字体库：同一个文件 + 族名只登记一次；打不开的字体返回 null 不崩" {
    const t = std.testing;
    var lib: Library = .init(t.allocator, t.io);
    defer lib.deinit();
    const a = try lib.add("C:\\Windows\\Fonts\\msyh.ttc", "Microsoft YaHei UI");
    const b = try lib.add("C:\\Windows\\Fonts\\MSYH.TTC", "Microsoft YaHei UI");
    const c = try lib.add("C:\\Windows\\Fonts\\msyh.ttc", null);
    try t.expectEqual(a, b);
    try t.expect(a != c);
    const missing = try lib.add("C:\\no\\such\\font.ttf", null);
    try t.expectEqual(null, lib.face(missing));
    try t.expectEqual(null, lib.face(missing));
    const wrong_family = try lib.add("C:\\Windows\\Fonts\\msyh.ttc", "Not A Family");
    try t.expectEqual(null, lib.face(wrong_family));
    // 细体：雅黑的细体集里按族名挑出 UI 那一个
    const light = try lib.add("C:\\Windows\\Fonts\\msyhl.ttc", "Microsoft YaHei UI Light");
    try t.expect(lib.face(light) != null);
}
