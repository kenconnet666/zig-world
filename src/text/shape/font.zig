//! 整形用的字体：在字体字节上直接读 cmap、hmtx 等表，按设定的缩放把字体单位换成输出单位（取整同 HarfBuzz 的 em_mult）。
//! 字形名只在要的时候建（序列化、调试用）。
const std = @import("std");
const sfnt = @import("../font/sfnt.zig");
const Cmap = @import("../font/cmap.zig").Cmap;
const metrics = @import("../font/metrics.zig");
const GlyphNames = @import("../font/glyph_names.zig").GlyphNames;
const layout = @import("../layout/common.zig");
const sanitize = @import("../layout/sanitize.zig");
const aat = @import("../aat/root.zig");
const Gdef = @import("../layout/gdef.zig").Gdef;
const glyf_mod = @import("../font/glyf.zig");
const Glyf = glyf_mod.Glyf;
const variation = @import("../font/variation.zig");
const color = @import("../font/color.zig");

/// 一个可变轴的设置（用户坐标，如 wght 600）
pub const Variation = struct { tag: u32, value: f32 };

/// 只要前进宽度时丢掉轮廓
const NullSink = struct {
    pub fn moveTo(_: *NullSink, _: f32, _: f32) void {}
    pub fn lineTo(_: *NullSink, _: f32, _: f32) void {}
    pub fn quadTo(_: *NullSink, _: f32, _: f32, _: f32, _: f32) void {}
    pub fn close(_: *NullSink) void {}
};

/// 收集轮廓点（含控制点）的包围盒。两个控制点之间隐含的落点在它们中间，不影响结果，所以和按字体里的点算一样
const BoundsSink = struct {
    min_x: f32 = std.math.inf(f32),
    min_y: f32 = std.math.inf(f32),
    max_x: f32 = -std.math.inf(f32),
    max_y: f32 = -std.math.inf(f32),

    fn add(s: *BoundsSink, x: f32, y: f32) void {
        s.min_x = @min(s.min_x, x);
        s.min_y = @min(s.min_y, y);
        s.max_x = @max(s.max_x, x);
        s.max_y = @max(s.max_y, y);
    }

    fn empty(s: BoundsSink) bool {
        return s.min_x > s.max_x;
    }

    pub fn moveTo(s: *BoundsSink, x: f32, y: f32) void {
        s.add(x, y);
    }
    pub fn lineTo(s: *BoundsSink, x: f32, y: f32) void {
        s.add(x, y);
    }
    pub fn quadTo(s: *BoundsSink, cx: f32, cy: f32, x: f32, y: f32) void {
        s.add(cx, cy);
        s.add(x, y);
    }
    pub fn close(_: *BoundsSink) void {}
};

/// 字形的墨水范围（输出单位）：原点到左上角的距离和宽高（高是负的，y 向上，同 HarfBuzz 的 hb_glyph_extents_t）
pub const Extents = struct {
    x_bearing: i32 = 0,
    y_bearing: i32 = 0,
    width: i32 = 0,
    height: i32 = 0,
};

pub const Font = struct {
    face: sfnt.Font,
    cmap: ?Cmap,
    hmtx: ?metrics.HMetrics,
    /// 竖排度量（vhea + vmtx）和竖排原点（VORG）
    vmtx: ?metrics.HMetrics = null,
    vorg: []const u8 = &.{},
    glyf: ?Glyf = null,
    /// 彩色位图（墨水范围先看它们，同 HarfBuzz）
    cbdt: ?color.Cbdt = null,
    sbix: ?color.Sbix = null,
    /// 横排的上、下空（字体单位，表里的原值，取绝对值在加上 MVAR 之后）；null 是字体没有 hhea
    ascender: ?i16 = null,
    descender: ?i16 = null,
    /// 可变字体的度量变体（上下空等按坐标的增量）
    mvar: []const u8 = &.{},
    upem: u16,
    num_glyphs: u16,
    /// 缩放：字体单位 × mult >> 16（同 HarfBuzz：没设缩放时是 1 << 16，输出就是字体单位）
    x_mult: i64 = 1 << 16,
    y_mult: i64 = 1 << 16,
    /// 同上的浮点版（锚点坐标保留小数用）
    x_multf: f32 = 1,
    y_multf: f32 = 1,
    x_scale: i32,
    y_scale: i32,
    /// 点大小（trak、光学尺寸用）和每 em 像素数（设备表用）；0 是没设
    ptem: f32 = 0,
    x_ppem: u32 = 0,
    y_ppem: u32 = 0,
    names: ?GlyphNames = null,
    gdef: Gdef = .{},
    gsub: layout.LayoutTable = .{},
    gpos: layout.LayoutTable = .{},
    /// AAT 表（morx / mort / kerx / kern / trak 等）
    aat: aat.Tables = .{},
    /// 可变字体：轴、字形增量、水平度量的变体表，和当前的归一化坐标（都是 0 是默认实例）
    fvar: ?variation.Fvar = null,
    gvar: ?variation.Gvar = null,
    hvar: []const u8 = &.{},
    var_coords: variation.Coords = .{},
    /// 用 gvar 算前进宽度时取轮廓要的临时内存（setVariations 时给）
    var_gpa: ?std.mem.Allocator = null,
    /// 全局唯一的编号（缓冲区里的缓存按它失效；不用地址，释放后同一地址可能是另一个字体）
    id: u32 = 0,

    var next_id: std.atomic.Value(u32) = .init(1);

    /// 缺表也能整形（同 HarfBuzz）：没有 head 时每 em 按 1000 单位，没有 maxp 时字形数按 hmtx 算，没有 hhea / hmtx 时前进是 0
    pub fn init(data: []const u8, index: u32) sfnt.Error!Font {
        const face = try sfnt.Font.init(data, index);
        const id = next_id.fetchAdd(1, .monotonic);
        const head = face.table(sfnt.tag("head")) catch null;
        const upem: u16 = blk: {
            const h = head orelse break :blk 1000;
            const u = sfnt.read(u16, h, 18) catch break :blk 1000;
            break :blk if (u >= 16 and u <= 16384) u else 1000;
        };
        const num_glyphs: u16 = blk: {
            const maxp = (face.table(sfnt.tag("maxp")) catch null) orelse break :blk 0xFFFF;
            break :blk sfnt.read(u16, maxp, 4) catch 0xFFFF;
        };
        return .{
            .face = face,
            .id = id,
            .cmap = Cmap.init(&face) catch null,
            .hmtx = metrics.HMetrics.init(&face, num_glyphs) catch null,
            .upem = upem,
            .num_glyphs = num_glyphs,
            .x_scale = upem,
            .y_scale = upem,
            // 结构不对的整张表不要（同 HarfBuzz 的 sanitize）
            .gdef = .init(sanitized(&face, "GDEF")),
            .gsub = .init(sanitized(&face, "GSUB")),
            .gpos = .init(sanitized(&face, "GPOS")),
            .aat = .init(&face),
            .vmtx = blk: {
                const vhea = (face.table(sfnt.tag("vhea")) catch null) orelse break :blk null;
                const vmtx = (face.table(sfnt.tag("vmtx")) catch null) orelse break :blk null;
                break :blk metrics.HMetrics.initTables(vhea, vmtx, num_glyphs) catch null;
            },
            .vorg = (face.table(sfnt.tag("VORG")) catch null) orelse &.{},
            .cbdt = color.Cbdt.init(&face),
            .sbix = color.Sbix.init(&face, num_glyphs),
            .fvar = variation.Fvar.init(&face) catch null,
            .gvar = variation.Gvar.init(&face) catch null,
            .hvar = (face.table(sfnt.tag("HVAR")) catch null) orelse &.{},
            .mvar = (face.table(sfnt.tag("MVAR")) catch null) orelse &.{},
            .ascender = ascDesc(&face, 0),
            .descender = ascDesc(&face, 1),
            .glyf = blk: {
                const loca = (face.table(sfnt.tag("loca")) catch null) orelse break :blk null;
                const glyf = (face.table(sfnt.tag("glyf")) catch null) orelse break :blk null;
                const long = if (head) |h| (sfnt.read(i16, h, 50) catch 0) == 1 else false;
                break :blk .{ .loca = loca, .glyf = glyf, .long_loca = long, .num_glyphs = num_glyphs };
            },
        };
    }

    /// 布局表的字节；没有或结构不对是空
    fn sanitized(face: *const sfnt.Font, comptime t: *const [4]u8) []const u8 {
        const d = (face.table(sfnt.tag(t)) catch null) orelse return &.{};
        const ok = if (comptime std.mem.eql(u8, t, "GDEF")) sanitize.gdef(d) else sanitize.layout(d, if (comptime std.mem.eql(u8, t, "GSUB")) .gsub else .gpos);
        return if (ok) d else &.{};
    }

    /// 上 / 下空（which 0 / 1）的原值：OS/2 要求用 typo 度量时取 typo，否则 hhea（同 HarfBuzz）
    fn ascDesc(face: *const sfnt.Font, which: u1) ?i16 {
        var v: ?i16 = null;
        if (face.table(sfnt.tag("OS/2")) catch null) |os2| {
            const sel = sfnt.read(u16, os2, 62) catch 0;
            if (sel & 0x80 != 0) v = sfnt.read(i16, os2, if (which == 0) 68 else 70) catch null;
        }
        if (v == null) {
            const hhea = (face.table(sfnt.tag("hhea")) catch null) orelse return null;
            v = sfnt.read(i16, hhea, if (which == 0) 4 else 6) catch return null;
        }
        return v;
    }

    /// 浮点的字体单位缩放后取整（同 HarfBuzz 的 em_multf：取整后限在 i32 内；HarfBuzz 的 roundf 是 floor(x + 0.5)）
    pub fn scalefX(f: *const Font, v: f32) i32 {
        return clampRound(v * f.x_multf);
    }

    pub fn scalefY(f: *const Font, v: f32) i32 {
        return clampRound(v * f.y_multf);
    }

    fn clampRound(v: f32) i32 {
        return @intFromFloat(std.math.clamp(@floor(@as(f64, v) + 0.5), std.math.minInt(i32), std.math.maxInt(i32)));
    }

    /// MVAR 里度量 tag 在当前坐标的增量（字体单位）；没有是 0
    pub fn metricDelta(f: *const Font, comptime t: *const [4]u8) f32 {
        const m = f.mvar;
        if (m.len < 12 or !f.hasNonzeroCoords()) return 0;
        const rec_size: usize = layout.u16At(m, 6);
        const count: usize = layout.u16At(m, 8);
        if (rec_size < 8) return 0;
        const key = sfnt.tag(t);
        var lo: usize = 0;
        var hi: usize = count;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            const at = 12 + mid * rec_size;
            const k = layout.u32At(m, at);
            if (key < k) hi = mid else if (key > k) lo = mid + 1 else {
                const store: layout.VarStore = .{ .data = layout.off16(m, 10) };
                return store.delta((@as(u32, layout.u16At(m, at + 4)) << 16) | layout.u16At(m, at + 6), f.coords());
            }
        }
        return 0;
    }

    /// 横排字体的上、下空（输出单位）：原值加 MVAR 增量后上取绝对值、下取负的绝对值；
    /// 没有时上取 0.8 em、下取上减 1 em（同 HarfBuzz 的 get_h_extents_with_fallback）
    pub fn hExtents(f: *const Font) struct { ascender: i32, descender: i32 } {
        if (f.ascender) |a| if (f.descender) |d| return .{
            .ascender = f.scalefY(@abs(@as(f32, @floatFromInt(a)) + f.metricDelta("hasc"))),
            .descender = f.scalefY(-@abs(@as(f32, @floatFromInt(d)) + f.metricDelta("hdsc"))),
        };
        const asc: i32 = @intFromFloat(@as(f64, @floatFromInt(f.y_scale)) * 0.8);
        return .{ .ascender = asc, .descender = asc - f.y_scale };
    }

    /// 竖排前进（向下是负）；没有 vmtx 时是横排的下空减上空
    pub fn vAdvance(f: *const Font, g: u32) i32 {
        const v = f.vmtx orelse {
            const e = f.hExtents();
            return e.descender -| e.ascender;
        };
        if (g >= f.num_glyphs) return 0;
        return f.scaleY(-@as(i32, v.advance(@intCast(g))));
    }

    /// 竖排原点（相对横排原点）：x 是前进宽度的一半；y 优先 VORG，其次 glyf 字体用 vmtx 的顶部幻影点（yMax + 上侧距），
    /// 都没有就把墨水在一个横排行高里垂直居中（同 HarfBuzz 的 hb_ot_get_glyph_v_origins）
    pub fn vOrigin(f: *const Font, g: u32) struct { x: i32, y: i32 } {
        const x = @divTrunc(f.hAdvance(g), 2);
        if (f.vorg.len >= 8) {
            const vo = f.vorg;
            var y: i16 = sfnt.read(i16, vo, 4) catch 0;
            const n = sfnt.read(u16, vo, 6) catch 0;
            var lo: usize = 0;
            var hi: usize = n;
            while (lo < hi) {
                const mid = (lo + hi) / 2;
                const mg = sfnt.read(u16, vo, 8 + mid * 4) catch break;
                if (g < mg) hi = mid else if (g > mg) lo = mid + 1 else {
                    y = sfnt.read(i16, vo, 8 + mid * 4 + 2) catch y;
                    break;
                }
            }
            return .{ .x = x, .y = f.scalefY(@floatFromInt(y)) };
        }
        if (f.vmtx != null and f.glyf != null) {
            if (g >= f.num_glyphs) return .{ .x = x, .y = 0 };
            const d = f.glyf.?.data(@intCast(g)) catch &.{};
            const y_max: i32 = if (d.len >= 10) sfnt.read(i16, d, 8) catch 0 else 0;
            const tsb: i32 = f.vmtx.?.leftBearing(@intCast(g));
            return .{ .x = x, .y = f.scalefY(@floatFromInt(y_max + tsb)) };
        }
        const e = f.hExtents();
        const font_advance = e.ascender -| e.descender;
        const y: i32 = if (f.extents(g)) |ext|
            @intCast(std.math.clamp(@as(i64, ext.y_bearing) + ((@as(i64, font_advance) + ext.height) >> 1), std.math.minInt(i32), std.math.maxInt(i32)))
        else
            e.ascender;
        return .{ .x = x, .y = y };
    }

    /// 字形的墨水范围；都没有返回 null。顺序同 HarfBuzz 的 hb_ot_get_glyph_extents：sbix、CBDT 的位图，再是 glyf
    pub fn extents(f: *const Font, g: u32) ?Extents {
        const ppem = @max(f.x_ppem, f.y_ppem);
        if (f.sbix) |s| if (s.extents(g, ppem)) |e| {
            // 像素按 strike 换成字体单位、再缩放
            const k = @as(f32, @floatFromInt(f.upem)) / @as(f32, @floatFromInt(e.ppem_x));
            return f.scaleExtents(.{ .x_bearing = roundClamp(e.x_bearing, k), .y_bearing = roundClamp(e.y_bearing, k), .width = roundClamp(e.width, k), .height = roundClamp(e.height, k) });
        };
        if (f.cbdt) |c| if (c.extents(g, ppem)) |e| {
            // CBDT 反过来：先把像素当字体单位缩放，再乘 upem / ppem（同 HarfBuzz）
            const s = f.scaleExtents(.{ .x_bearing = e.x_bearing, .y_bearing = e.y_bearing, .width = e.width, .height = e.height });
            const kx = @as(f32, @floatFromInt(f.upem)) / @as(f32, @floatFromInt(e.ppem_x));
            const ky = @as(f32, @floatFromInt(f.upem)) / @as(f32, @floatFromInt(e.ppem_y));
            return .{ .x_bearing = roundClamp(s.x_bearing, kx), .y_bearing = roundClamp(s.y_bearing, ky), .width = roundClamp(s.width, kx), .height = roundClamp(s.height, ky) };
        };
        return f.glyfExtents(g);
    }

    /// v × k 取整（HarfBuzz 的 roundf，即 floor(x + 0.5)）并限在 i32 内
    fn roundClamp(v: i32, k: f32) i32 {
        const r = @floor(@as(f64, @floatFromInt(v)) * k + 0.5);
        return @intFromFloat(std.math.clamp(r, std.math.minInt(i32), std.math.maxInt(i32)));
    }

    /// 字体单位的范围缩放后向外取整（同 HarfBuzz 的 scale_glyph_extents）
    fn scaleExtents(f: *const Font, e: Extents) Extents {
        const x1 = @as(f32, @floatFromInt(e.x_bearing)) * f.x_multf;
        const y1 = @as(f32, @floatFromInt(e.y_bearing)) * f.y_multf;
        return roundExtents(x1, y1, x1 + @as(f32, @floatFromInt(e.width)) * f.x_multf, y1 + @as(f32, @floatFromInt(e.height)) * f.y_multf);
    }

    /// glyf 取字形头的包围盒、左边用 hmtx 的左侧距（光栅化器的惯例），缩放后向外取整
    /// （同 HarfBuzz 的 get_extents_without_var_scaled）
    fn glyfExtents(f: *const Font, g: u32) ?Extents {
        const gl = f.glyf orelse return null;
        if (g >= f.num_glyphs) return null;
        if (f.hasNonzeroCoords() and f.gvar != null and f.var_gpa != null and f.hmtx != null) {
            // 可变：取套了 gvar 的轮廓点的包围盒（带小数），缩放后再取整（同 HarfBuzz 的 glyf points_aggregator_t）
            const inst: glyf_mod.Instance = .{ .gvar = &f.gvar.?, .coords = f.coords(), .hmetrics = &f.hmtx.? };
            var sink: BoundsSink = .{};
            _ = gl.outlineAt(f.var_gpa.?, @intCast(g), inst, &sink) catch return null;
            if (sink.empty()) return .{};
            return roundExtents(sink.min_x * f.x_multf, sink.max_y * f.y_multf, sink.max_x * f.x_multf, sink.min_y * f.y_multf);
        }
        const d = gl.data(@intCast(g)) catch return null;
        if (d.len < 10) return .{};
        const x_min = sfnt.read(i16, d, 2) catch 0;
        const y_min = sfnt.read(i16, d, 4) catch 0;
        const x_max = sfnt.read(i16, d, 6) catch 0;
        const y_max = sfnt.read(i16, d, 8) catch 0;
        var lsb: i32 = @min(x_min, x_max);
        if (f.hmtx) |h| lsb = h.leftBearing(@intCast(g));
        const width: i32 = @as(i32, @max(x_min, x_max)) - @min(x_min, x_max);
        const height: i32 = @as(i32, @min(y_min, y_max)) - @max(y_min, y_max);
        return f.scaleExtents(.{ .x_bearing = lsb, .y_bearing = @max(y_min, y_max), .width = width, .height = height });
    }

    /// 从原点角 (x1, y1) 和对角 (x2, y2) 向外取整（缩放反向时也向外）
    fn roundExtents(x1: f32, y1: f32, x2: f32, y2: f32) Extents {
        const x_forward = x1 <= x2;
        const y_forward = y1 >= y2;
        const xb: i32 = @intFromFloat(if (x_forward) @floor(x1) else @ceil(x1));
        const yb: i32 = @intFromFloat(if (y_forward) @ceil(y1) else @floor(y1));
        return .{
            .x_bearing = xb,
            .y_bearing = yb,
            .width = @as(i32, @intFromFloat(if (x_forward) @ceil(x2) else @floor(x2))) - xb,
            .height = @as(i32, @intFromFloat(if (y_forward) @floor(y2) else @ceil(y2))) - yb,
        };
    }

    pub fn deinit(f: *Font, gpa: std.mem.Allocator) void {
        if (f.names) |*n| n.deinit(gpa);
        f.names = null;
    }

    /// 设可变轴（同 hb_font_set_variations）：用户坐标按 fvar 归一化、过 avar；不是可变字体时忽略。
    /// gpa 只在字体没有 HVAR、要从 gvar 算前进宽度时用
    pub fn setVariations(f: *Font, gpa: std.mem.Allocator, settings: []const Variation) void {
        const fv = f.fvar orelse return;
        var list: [variation.max_axes]struct { sfnt.Tag, f32 } = undefined;
        const n = @min(settings.len, list.len);
        for (settings[0..n], 0..) |s, i| list[i] = .{ s.tag, s.value };
        f.var_coords = fv.normalize(list[0..n]);
        f.var_gpa = gpa;
    }

    pub fn coords(f: *const Font) []const i16 {
        return f.var_coords.slice();
    }

    pub fn hasNonzeroCoords(f: *const Font) bool {
        return !f.var_coords.isDefault();
    }

    /// 设缩放（同 hb_font_set_scale）：输出单位里一个 em 是多少
    pub fn setScale(f: *Font, x: i32, y: i32) void {
        f.x_scale = x;
        f.y_scale = y;
        f.x_mult = multFromScale(x, f.upem);
        f.y_mult = multFromScale(y, f.upem);
        f.x_multf = @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(f.upem));
        f.y_multf = @as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(f.upem));
    }

    fn multFromScale(scale: i32, upem: u16) i64 {
        const s: i64 = scale;
        return if (s < 0) -(@divTrunc((-s) << 16, upem)) else @divTrunc(s << 16, upem);
    }

    pub fn scaleX(f: *const Font, v: i32) i32 {
        return @intCast((@as(i64, v) * f.x_mult + 32768) >> 16);
    }

    pub fn scaleY(f: *const Font, v: i32) i32 {
        return @intCast((@as(i64, v) * f.y_mult + 32768) >> 16);
    }

    /// 码点的字形；没有返回 null
    pub fn glyph(f: *const Font, cp: u21) ?u32 {
        const c = f.cmap orelse return null;
        const g = c.glyph(cp);
        return if (g == 0) null else g;
    }

    /// 变体选择符指定的字形；没有专门的映射返回 null
    pub fn variant(f: *const Font, cp: u21, selector: u21) ?u32 {
        const c = f.cmap orelse return null;
        const g = c.variant(cp, selector) orelse return null;
        return if (g == 0) null else g;
    }

    /// 横排的前进宽度（输出单位）
    pub fn hAdvance(f: *const Font, g: u32) i32 {
        // 没有 hmtx 时默认半个 em（同 HarfBuzz）
        const h = f.hmtx orelse return f.scaleX(@divTrunc(f.upem, 2));
        if (g >= f.num_glyphs) return 0;
        const base: i32 = h.advance(@intCast(g));
        if (!f.hasNonzeroCoords()) return f.scaleX(base);
        // 可变：有 HVAR 用它的增量，否则 glyf 字体用 gvar 里幻影点的增量
        var adv: f32 = @floatFromInt(base);
        if (f.hvar.len != 0) {
            const store: layout.VarStore = .{ .data = layout.off32(f.hvar, 4) };
            adv += sfnt.roundHalfUp(store.delta(layout.deltaSetIndex(layout.off32(f.hvar, 8), g), f.coords()));
        } else if (f.gvar != null and f.glyf != null and f.var_gpa != null) {
            const inst: glyf_mod.Instance = .{ .gvar = &f.gvar.?, .coords = f.coords(), .hmetrics = &f.hmtx.? };
            var sink: NullSink = .{};
            if (f.glyf.?.outlineAt(f.var_gpa.?, @intCast(g), inst, &sink) catch null) |a| adv = sfnt.roundHalfUp(a);
        }
        return f.scaleX(@intFromFloat(std.math.clamp(adv, 0, 2147483647.0)));
    }

    /// 字形名（第一次用时建表）；没有返回 null
    pub fn glyphName(f: *Font, gpa: std.mem.Allocator, g: u32) ?[]const u8 {
        if (f.names == null) f.names = GlyphNames.init(gpa, &f.face) catch return null;
        return f.names.?.get(g);
    }
};
