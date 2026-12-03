//! AAT（苹果高级排版）：morx / mort 替换、kerx / kern 字距、trak 字距调整（对照 HarfBuzz 的 hb-aat-layout）。
//! 整形流程按计划决定用 GSUB 还是 morx、用 GPOS 还是 kerx / kern（见 shape/plan.zig 的 decide）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const sfnt = @import("../font/sfnt.zig");
pub const common = @import("common.zig");
pub const morx = @import("morx.zig");
pub const map = @import("map.zig");
pub const kerx = @import("kerx.zig");
pub const trak = @import("trak.zig");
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

    pub fn hasPositioning(t: Tables) bool {
        return kerx.Kerx.init(t.kerx) != null;
    }

    pub fn hasKerning(t: Tables) bool {
        return kernTable(t.kern, "count") != 0;
    }

    /// kern 表有状态机子表（影响标记宽度清零）
    pub fn hasMachineKerning(t: Tables) bool {
        return kernTable(t.kern, "hasStateMachine") != 0;
    }

    /// kern 表有交叉方向的子表（影响标记位置调整）
    pub fn hasCrossKerning(t: Tables) bool {
        return kernTable(t.kern, "hasCrossStream") != 0;
    }

    pub fn hasTracking(t: Tables) bool {
        return trak.hasData(t.trak);
    }
};

/// 按版本取 OpenType 或苹果的 kern 表，读一个字段或调一个方法（没有表是 0）
fn kernTable(data: []const u8, comptime what: []const u8) u32 {
    const kind = kerx.kernKind(data) orelse return 0;
    switch (kind) {
        inline .kern_ot, .kern_aat => |k| {
            const t = kerx.Table(k).init(data) orelse return 0;
            if (comptime std.mem.eql(u8, what, "count")) return t.count;
            return @intFromBool(@field(kerx.Table(k), what)(t));
        },
        .kerx => unreachable,
    }
}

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

/// 字距用的计划参数
pub const KernOptions = struct {
    kern_mask: u32,
    requested_kerning: bool,
    apply_gpos: bool,
};

fn kernContext(font: *const Font, buf: *Buffer, o: KernOptions) common.Context {
    var ac: common.Context = .init(buf, font);
    ac.kern_mask = o.kern_mask;
    ac.requested_kerning = o.requested_kerning;
    ac.apply_gpos = o.apply_gpos;
    return ac;
}

/// 用 kerx 定位
pub fn position(font: *const Font, buf: *Buffer, o: KernOptions) Allocator.Error!void {
    const t = kerx.Kerx.init(font.aat.kerx) orelse return;
    var ac = kernContext(font, buf, o);
    try t.apply(&ac);
}

/// 用 kern 表定位（OpenType 或苹果的）
pub fn kern(font: *const Font, buf: *Buffer, o: KernOptions) Allocator.Error!void {
    var ac = kernContext(font, buf, o);
    switch (kerx.kernKind(font.aat.kern) orelse return) {
        inline .kern_ot, .kern_aat => |k| if (kerx.Table(k).init(font.aat.kern)) |t| try t.apply(&ac),
        .kerx => unreachable,
    }
}

/// trak 字距调整
pub fn track(font: *const Font, buf: *Buffer) void {
    trak.apply(font.aat.trak, font, buf);
}
