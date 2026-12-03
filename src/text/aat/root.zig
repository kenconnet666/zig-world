//! AAT（苹果高级排版）：morx / mort 替换、kerx / kern 字距、trak 字距调整（对照 HarfBuzz 的 hb-aat-layout）。
//! 整形流程按计划决定用 GSUB 还是 morx、用 GPOS 还是 kerx / kern（见 shape/plan.zig 的 decide）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const sfnt = @import("../font/sfnt.zig");
pub const common = @import("common.zig");
pub const morx = @import("morx.zig");
pub const map = @import("map.zig");
const Buffer = @import("../shape/buffer.zig").Buffer;
const Font = @import("../shape/font.zig").Font;

pub const RangeFlags = common.RangeFlags;

/// 字体里的 AAT 表（缺的是空）
pub const Tables = struct {
    morx: []const u8 = &.{},
    mort: []const u8 = &.{},
    feat: []const u8 = &.{},
    ltag: []const u8 = &.{},
    kerx: []const u8 = &.{},
    kern: []const u8 = &.{},
    ankr: []const u8 = &.{},
    trak: []const u8 = &.{},
    /// 有 STAT 表（trak 只给“现代字体”默认开，按有没有 STAT 判断，同 HarfBuzz）
    has_stat: bool = false,

    pub fn init(face: *const sfnt.Font) Tables {
        const get = struct {
            fn f(fc: *const sfnt.Font, comptime t: *const [4]u8) []const u8 {
                return (fc.table(sfnt.tag(t)) catch null) orelse &.{};
            }
        }.f;
        return .{
            .morx = get(face, "morx"),
            .mort = get(face, "mort"),
            .feat = get(face, "feat"),
            .ltag = get(face, "ltag"),
            .kerx = get(face, "kerx"),
            .kern = get(face, "kern"),
            .ankr = get(face, "ankr"),
            .trak = get(face, "trak"),
            .has_stat = get(face, "STAT").len != 0,
        };
    }

    /// morx 优先，没有再看 mort
    pub fn hasSubstitution(t: Tables) bool {
        return morx.Morx.init(t.morx) != null or morx.Mort.init(t.mort) != null;
    }
};

/// 按用户特性编译各条链的子表标志（计划建好时做一次）
pub fn compileMap(gpa: Allocator, t: Tables, language: ?[]const u8, user_features: anytype) Allocator.Error![][]RangeFlags {
    if (morx.Morx.init(t.morx)) |m| return map.compile(gpa, m, t.feat, t.ltag, language, user_features);
    if (morx.Mort.init(t.mort)) |m| return map.compile(gpa, m, t.feat, t.ltag, language, user_features);
    return gpa.alloc([]RangeFlags, 0);
}

/// 用 morx（或 mort）做替换
pub fn substitute(font: *const Font, buf: *Buffer, chain_flags: []const []const RangeFlags) Allocator.Error!void {
    var ac: common.Context = .init(buf, font);
    if (morx.Morx.init(font.aat.morx)) |m| return m.apply(&ac, chain_flags);
    if (morx.Mort.init(font.aat.mort)) |m| return m.apply(&ac, chain_flags);
}

pub const removeDeletedGlyphs = common.removeDeletedGlyphs;
