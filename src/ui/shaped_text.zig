//! 整形的文字后端（实现 arrange.TextBackend）：一段文字先分段（双向层级、脚本、回退字体、显示样式，text.itemize），
//! 每段用它的字体整形（text.shape，字距、连字、复杂文字），按 UAX #14 的断行机会贪心换行，每行按双向层级把段排成视觉顺序。
//! 彩色表情按 COLR v0 的分层画（调色板 0，前景色层用文字颜色）。字形轮廓第一次画时加进画布的路径库（Slug）。
//!
//! 自己定的：
//! - 整形结果按「文字 + 字重档 / 等宽」缓存，位置存成 em 的倍数（字体单位 / upem），各种字号共用；界面每帧重画同样的文字，
//!   缓存命中时不再整形。缓存超过上限就整个清空重来（简单，界面里不同的文字有限）；
//! - 整形计划按「字体 + 脚本 + 方向」缓存（同 HarfBuzz 的 shape plan 缓存）；
//! - 换行不重新整形断开处（整段整形的结果直接切开）；一行里的字共用链首字体的基线（同浏览器的行框）。
//! 字重和回退链：每种字重档和等宽各一条（text.uiChain，和 Chrome 显示 vue-tsx-pro 时一致）。
const std = @import("std");
const text = @import("text");
const gfx2d = @import("gfx2d/root.zig");
const arrange = @import("frame/arrange.zig");
const lt = @import("layout/root.zig").types;

const shape = text.shape;
const bidi = text.unicode.bidi;
const LineBreaks = text.unicode.line_break.LineBreaks;
const TextStyle = arrange.TextStyle;

/// 用哪条回退链：界面字体的五档字重、等宽、五档字重的斜体（等宽的斜体用等宽链、画的时候倾斜）。顺序和 init 里登记链的顺序一致
const Slot = enum(u4) {
    regular,
    medium,
    semibold,
    bold,
    mono,
    regular_italic,
    medium_italic,
    semibold_italic,
    bold_italic,
    light,
    light_italic,

    fn of(style: TextStyle) Slot {
        if (style.family == .mono) return .mono;
        const css: u16 = switch (style.weight) {
            .light => 300,
            .unset, .regular => 400,
            .medium => 500,
            .semibold => 600,
            .bold => 700,
        };
        return switch (text.uiWeight(css)) {
            .light => if (style.italic) .light_italic else .light,
            .regular => if (style.italic) .regular_italic else .regular,
            .medium => if (style.italic) .medium_italic else .medium,
            .semibold => if (style.italic) .semibold_italic else .semibold,
            .bold => if (style.italic) .bold_italic else .bold,
        };
    }
};

/// 合成斜体的倾斜：x 加上 y 的 0.25 倍（约 14°，同 Skia / Chrome 的合成斜体；在 vue-tsx-pro 文档站量过中文的 em）
const oblique_skew = 0.25;

/// 整形出来的一个字形（位置是 em 的倍数）
const Glyph = struct {
    face: text.FaceId,
    id: u16,
    /// 所在簇的第一个字节
    cluster: u32,
    advance: f32,
    dx: f32,
    dy: f32,
    emoji: bool,
};

/// 一段（同一字体、脚本、层级）的字形范围；从右到左的段里字形已经是视觉顺序
const Run = struct { start: u32, end: u32, glyph_start: u32, glyph_end: u32, level: u8 };

/// 一段文字的整形结果
const Shaped = struct {
    text: []const u8,
    glyphs: []Glyph,
    runs: []Run,
    /// prefix[i]：字节 i 之前所有簇的前进之和（em），量 [a, b) 的宽就是 prefix[b] - prefix[a]
    prefix: []f32,

    fn deinit(s: *Shaped, gpa: std.mem.Allocator) void {
        gpa.free(s.text);
        gpa.free(s.glyphs);
        gpa.free(s.runs);
        gpa.free(s.prefix);
    }

    fn width(s: *const Shaped, a: usize, b: usize) f32 {
        return s.prefix[b] - s.prefix[a];
    }
};

/// tabular：等宽数字（整形开 tnum）；spacing：字距（em，按位比）
const ShapedKey = struct { hash: u64, slot: Slot, tabular: bool, spacing: u32 };
/// mono：等宽链的文字关掉连字（liga、calt）：代码里的 => 不显示成 ⇒，照着抄的人不会看错（同 vue-tsx-pro 代码块的 font-variant-ligatures: none）
const PlanKey = struct { face: text.FaceId, script: u32, rtl: bool, tabular: bool, mono: bool };
/// oblique：合成斜体（斜切过的轮廓单独存一份）
const OutlineKey = struct { face: text.FaceId, glyph: u16, oblique: bool };
const Outline = struct {
    id: ?gfx2d.OutlineId = null,
    /// 加进路径库时的代数：路径库超预算清空过（代数变了）就重新加
    generation: u32,
};

/// 一个字体整形和画字用的东西（第一次用到时建）
const FaceData = struct {
    font: shape.Font,
    upem: f32,
    glyf: ?text.Glyf,
    colr: ?text.color.Colr,
    cpal: ?text.color.Cpal,
};

/// 缓存的不同文字超过这么多就整个清空
const max_shaped = 4096;

pub const ShapedText = struct {
    gpa: std.mem.Allocator,
    library: *text.Library,
    /// 每种字重档、等宽、斜体各一条回退链（按 Slot 的顺序）
    chains: [@typeInfo(Slot).@"enum".field_names.len]text.Chain,
    canvas: *gfx2d.Canvas,
    faces: std.AutoHashMapUnmanaged(text.FaceId, *FaceData) = .empty,
    plans: std.AutoHashMapUnmanaged(PlanKey, *shape.Plan) = .empty,
    shaped: std.AutoHashMapUnmanaged(ShapedKey, *Shaped) = .empty,
    outlines: std.AutoHashMapUnmanaged(OutlineKey, Outline) = .empty,
    buffer: shape.Buffer,
    builder: gfx2d.path.Builder,
    /// 用过的字体的 head 全局字形边界（em）：判断一行 / 一个字形会不会画进裁剪框
    min_x_em: f32 = 0,
    max_x_em: f32 = 0,
    min_y_em: f32 = 0,
    max_y_em: f32 = 0,

    /// 登记各条回退链：`resolver.find(file)` 把文件名换成完整路径（`platform.FontList` 就是），字体用到才打开
    pub fn init(gpa: std.mem.Allocator, library: *text.Library, resolver: anytype, canvas: *gfx2d.Canvas) error{OutOfMemory}!ShapedText {
        var chains: [@typeInfo(Slot).@"enum".field_names.len]text.Chain = undefined;
        var made: usize = 0;
        errdefer for (chains[0..made]) |*c| c.deinit(gpa);
        inline for (.{ text.uiChain(.regular), text.uiChain(.medium), text.uiChain(.semibold), text.uiChain(.bold), &text.default_mono_chain, text.uiItalicChain(.regular), text.uiItalicChain(.medium), text.uiItalicChain(.semibold), text.uiItalicChain(.bold), text.uiChain(.light), text.uiItalicChain(.light) }, 0..) |entries, i| {
            chains[i] = try library.addChain(gpa, entries, resolver);
            made += 1;
        }
        return .{ .gpa = gpa, .library = library, .chains = chains, .canvas = canvas, .buffer = .init(gpa), .builder = .init(gpa, 0.5) };
    }

    pub fn deinit(s: *ShapedText) void {
        for (&s.chains) |*c| c.deinit(s.gpa);
        s.clearShaped();
        s.shaped.deinit(s.gpa);
        var plans = s.plans.valueIterator();
        while (plans.next()) |p| {
            p.*.deinit();
            s.gpa.destroy(p.*);
        }
        s.plans.deinit(s.gpa);
        var faces = s.faces.valueIterator();
        while (faces.next()) |f| {
            f.*.font.deinit(s.gpa);
            s.gpa.destroy(f.*);
        }
        s.faces.deinit(s.gpa);
        s.outlines.deinit(s.gpa);
        s.buffer.deinit();
        s.builder.deinit();
    }

    fn clearShaped(s: *ShapedText) void {
        var it = s.shaped.valueIterator();
        while (it.next()) |v| {
            v.*.deinit(s.gpa);
            s.gpa.destroy(v.*);
        }
        s.shaped.clearRetainingCapacity();
    }

    pub fn backend(s: *ShapedText) arrange.TextBackend {
        return .{ .ctx = s, .measure_fn = measureFn, .width_fn = widthFn, .metrics_fn = metricsFn, .draw_fn = drawFn, .advances_fn = advancesFn };
    }

    /// 这条链的首选字体（链里第一个打得开的）：行框和基线按它的度量算
    fn primary(s: *ShapedText, slot: Slot) ?*text.Face {
        for (s.chains[@backingInt(slot)].faces) |id| if (s.library.face(id)) |f| return f;
        return null;
    }

    fn faceData(s: *ShapedText, id: text.FaceId) ?*FaceData {
        if (s.faces.get(id)) |f| return f;
        const face = s.library.face(id) orelse return null;
        const fd = s.gpa.create(FaceData) catch return null;
        fd.* = .{
            .font = shape.Font.init(face.bytes(), face.index) catch {
                s.gpa.destroy(fd);
                return null;
            },
            .upem = @floatFromInt(face.metrics.units_per_em),
            .glyf = text.Glyf.init(&face.font, face.metrics) catch null,
            .colr = text.color.Colr.init(&face.font) catch null,
            .cpal = text.color.Cpal.init(&face.font) catch null,
        };
        s.faces.put(s.gpa, id, fd) catch {
            fd.font.deinit(s.gpa);
            s.gpa.destroy(fd);
            return null;
        };
        const em = fd.upem;
        s.min_x_em = @min(s.min_x_em, @as(f32, @floatFromInt(face.metrics.bbox[0])) / em);
        s.max_x_em = @max(s.max_x_em, @as(f32, @floatFromInt(face.metrics.bbox[2])) / em);
        s.min_y_em = @min(s.min_y_em, @as(f32, @floatFromInt(face.metrics.bbox[1])) / em);
        s.max_y_em = @max(s.max_y_em, @as(f32, @floatFromInt(face.metrics.bbox[3])) / em);
        return fd;
    }

    fn plan(s: *ShapedText, id: text.FaceId, fd: *FaceData, script: u32, rtl: bool, tabular: bool, mono: bool) ?*shape.Plan {
        const key: PlanKey = .{ .face = id, .script = script, .rtl = rtl, .tabular = tabular, .mono = mono };
        if (s.plans.get(key)) |p| return p;
        const p = s.gpa.create(shape.Plan) catch return null;
        var features: [3]shape.Feature = undefined;
        var n: usize = 0;
        if (tabular) {
            features[n] = .{ .tag = std.mem.readInt(u32, "tnum", .big) };
            n += 1;
        }
        if (mono) {
            features[n] = .{ .tag = std.mem.readInt(u32, "liga", .big), .value = 0 };
            features[n + 1] = .{ .tag = std.mem.readInt(u32, "calt", .big), .value = 0 };
            n += 2;
        }
        p.* = shape.Plan.init(s.gpa, &fd.font, .{ .direction = if (rtl) .rtl else .ltr, .script = scriptTag(script) }, features[0..n]) catch {
            s.gpa.destroy(p);
            return null;
        };
        s.plans.put(s.gpa, key, p) catch {
            p.deinit();
            s.gpa.destroy(p);
            return null;
        };
        return p;
    }

    /// Common / Inherited / Unknown 不当脚本给整形（按默认脚本）
    fn scriptTag(script: u32) ?u32 {
        const z = std.mem.readInt(u32, "Zyyy", .big);
        const zinh = std.mem.readInt(u32, "Zinh", .big);
        const zzzz = std.mem.readInt(u32, "Zzzz", .big);
        return if (script == z or script == zinh or script == zzzz) null else script;
    }

    /// 取一段文字的整形结果（缓存）：按样式选回退链、要不要等宽数字
    fn get(s: *ShapedText, str: []const u8, style: TextStyle) ?*Shaped {
        const slot = Slot.of(style);
        const key: ShapedKey = .{ .hash = std.hash.Wyhash.hash(0, str), .slot = slot, .tabular = style.tabular, .spacing = @bitCast(style.letter_spacing) };
        if (s.shaped.get(key)) |v| if (std.mem.eql(u8, v.text, str)) return v;
        const v = s.shapeText(str, slot, style.tabular, style.letter_spacing) catch return null;
        if (s.shaped.count() >= max_shaped) s.clearShaped();
        if (s.shaped.fetchPut(s.gpa, key, v) catch null) |old| {
            old.value.deinit(s.gpa);
            s.gpa.destroy(old.value);
        }
        return v;
    }

    /// spacing：字距（em），加在每个簇的第一个字形的前进上（同 CSS letter-spacing 加在每个字后面）
    fn shapeText(s: *ShapedText, str: []const u8, slot: Slot, tabular: bool, spacing: f32) !*Shaped {
        const gpa = s.gpa;
        const chain = s.chains[@backingInt(slot)];
        // 基本方向从左到右（同浏览器元素默认的 direction: ltr）
        const items = try text.itemize.itemize(gpa, s.library, chain, str, .{ .direction = .ltr });
        defer gpa.free(items);
        var glyphs: std.ArrayList(Glyph) = .empty;
        errdefer glyphs.deinit(gpa);
        var runs: std.ArrayList(Run) = .empty;
        errdefer runs.deinit(gpa);
        const prefix = try gpa.alloc(f32, str.len + 1);
        errdefer gpa.free(prefix);
        @memset(prefix, 0);
        for (items) |item| {
            const glyph_start: u32 = @intCast(glyphs.items.len);
            const rtl = item.level & 1 != 0;
            if (item.face) |face_id| if (s.faceData(face_id)) |fd| if (s.plan(face_id, fd, item.script, rtl, tabular, slot == .mono)) |p| {
                const b = &s.buffer;
                b.clear();
                b.direction = if (rtl) .rtl else .ltr;
                b.script = scriptTag(item.script);
                var it: std.unicode.Utf8Iterator = .{ .bytes = str[0..item.end], .i = item.start };
                while (true) {
                    const at = it.i;
                    const cp = it.nextCodepoint() orelse break;
                    try b.addWithCluster(cp, @intCast(at));
                }
                setContext(b, str, item.start, item.end);
                try shape.shapeWithPlan(p, &fd.font, b, &.{});
                const k = 1 / fd.upem;
                var last_cluster: ?u32 = null;
                for (b.infos(), b.positions()) |info, pos| {
                    const first_in_cluster = last_cluster == null or last_cluster.? != info.cluster;
                    last_cluster = info.cluster;
                    const g: Glyph = .{
                        .face = face_id,
                        .id = @intCast(info.codepoint),
                        .cluster = info.cluster,
                        .advance = @as(f32, @floatFromInt(pos.x_advance)) * k + (if (first_in_cluster) spacing else 0),
                        .dx = @as(f32, @floatFromInt(pos.x_offset)) * k,
                        .dy = @as(f32, @floatFromInt(pos.y_offset)) * k,
                        .emoji = item.presentation == .emoji,
                    };
                    try glyphs.append(gpa, g);
                    // 前进算在簇的第一个字节上
                    prefix[info.cluster + 1] += g.advance;
                }
            };
            try runs.append(gpa, .{ .start = item.start, .end = item.end, .glyph_start = glyph_start, .glyph_end = @intCast(glyphs.items.len), .level = item.level });
        }
        for (1..prefix.len) |i| prefix[i] += prefix[i - 1];
        const v = try gpa.create(Shaped);
        errdefer gpa.destroy(v);
        const owned_text = try gpa.dupe(u8, str);
        errdefer gpa.free(owned_text);
        v.* = .{ .text = owned_text, .glyphs = try glyphs.toOwnedSlice(gpa), .runs = &.{}, .prefix = prefix };
        v.runs = runs.toOwnedSlice(gpa) catch |e| {
            gpa.free(v.glyphs);
            return e;
        };
        return v;
    }

    /// 前后文（各 5 个码点）：跨字体段的阿拉伯连写等要看到邻居
    fn setContext(b: *shape.Buffer, str: []const u8, start: usize, end: usize) void {
        var pre: [5]u21 = undefined;
        var n: usize = 0;
        var i = start;
        while (i > 0 and n < pre.len) {
            i -= 1;
            while (i > 0 and str[i] & 0xC0 == 0x80) i -= 1;
            const len = std.unicode.utf8ByteSequenceLength(str[i]) catch break;
            pre[pre.len - 1 - n] = std.unicode.utf8Decode(str[i..][0..len]) catch break;
            n += 1;
        }
        b.setPreContext(pre[pre.len - n ..]);
        var post: [5]u21 = undefined;
        var m: usize = 0;
        var it: std.unicode.Utf8Iterator = .{ .bytes = str, .i = end };
        while (m < post.len) : (m += 1) post[m] = it.nextCodepoint() orelse break;
        b.setPostContext(post[0..m]);
    }

    // ---- 换行 ----

    /// 一行：字节范围（不含行尾的换行符）和宽（em；自动折行处不算行尾的空格）
    const LineSpan = struct { start: usize, end: usize, width: f32 };

    fn isSpace(c: u8) bool {
        return c == ' ' or c == '\t';
    }

    fn isNewline(c: u8) bool {
        return c == '\n' or c == '\r';
    }

    /// 去掉末尾的空白和换行符后的结束位置
    fn trimEnd(str: []const u8, start: usize, end: usize) usize {
        var e = end;
        while (e > start and (isSpace(str[e - 1]) or isNewline(str[e - 1]))) e -= 1;
        return e;
    }

    /// 贪心折行：对每一行调用 visit；返回行数。max_em 为 null 不折行（0 是每个机会都折）
    fn lines(sh: *const Shaped, max_em: ?f32, ctx: anytype, comptime visit: fn (@TypeOf(ctx), LineSpan) void) usize {
        const str = sh.text;
        var count: usize = 0;
        var line_start: usize = 0;
        var last: usize = 0;
        var br: LineBreaks = .init(str);
        while (br.next()) |b| {
            if (max_em) |mw| if (last > line_start) {
                const w = sh.width(line_start, trimEnd(str, line_start, b.index));
                if (w > mw) {
                    const e = trimEnd(str, line_start, last);
                    visit(ctx, .{ .start = line_start, .end = trimNewline(str, line_start, last), .width = sh.width(line_start, e) });
                    count += 1;
                    line_start = last;
                }
            };
            if ((b.mandatory and b.index < str.len) or (b.mandatory and b.index == str.len and isNewline(str[str.len - 1]))) {
                // 强制换行前的空格照算宽度（只有自动折行处的行尾空格不算，同行内排版）
                const e = trimNewline(str, line_start, b.index);
                visit(ctx, .{ .start = line_start, .end = e, .width = sh.width(line_start, e) });
                count += 1;
                line_start = b.index;
            }
            last = b.index;
        }
        // 最后一行（以换行符结尾时是空行）
        if (line_start < str.len or count == 0 or isNewline(str[str.len - 1])) {
            visit(ctx, .{ .start = line_start, .end = str.len, .width = sh.width(line_start, str.len) });
            count += 1;
        }
        return count;
    }

    fn trimNewline(str: []const u8, start: usize, end: usize) usize {
        var e = end;
        while (e > start and isNewline(str[e - 1])) e -= 1;
        return e;
    }

    fn countLines(sh: *const Shaped, max_em: ?f32) usize {
        return lines(sh, max_em, {}, struct {
            fn f(_: void, _: LineSpan) void {}
        }.f);
    }

    /// 最后一行
    fn lastLine(sh: *const Shaped, max_em: ?f32) LineSpan {
        var last: LineSpan = .{ .start = 0, .end = 0, .width = 0 };
        _ = lines(sh, max_em, &last, struct {
            fn f(l: *LineSpan, span: LineSpan) void {
                l.* = span;
            }
        }.f);
        return last;
    }

    /// 一行里还能不能再折（中间有没有换行机会）
    fn breakable(sh: *const Shaped, l: LineSpan) bool {
        var br: LineBreaks = .init(sh.text[0..l.end]);
        while (br.next()) |b| if (b.index > l.start and b.index < l.end) return true;
        return false;
    }

    /// 按换行风格定折行用的宽度（em）：只改在哪里断，行数不变。
    /// balance（同 Chrome：2～6 行）二分出行数不变的最窄宽度；pretty 在最后一行是一个不能再折的字（词）时，
    /// 一点点收窄（至多到四分之三），直到最后一行多分到字
    fn breakWidth(sh: *const Shaped, max_em: ?f32, style: TextStyle) ?f32 {
        const mw = max_em orelse return null;
        switch (style.wrap_style) {
            .balance => {
                const n = countLines(sh, mw);
                if (n < 2 or n > 6) return mw;
                var lo: f32 = 0;
                var hi: f32 = mw;
                for (0..14) |_| {
                    const mid = (lo + hi) / 2;
                    if (countLines(sh, mid) > n) lo = mid else hi = mid;
                }
                return hi;
            },
            .pretty => {
                const n = countLines(sh, mw);
                if (n < 2 or breakable(sh, lastLine(sh, mw))) return mw;
                var w = mw;
                while (w > mw * 0.75) {
                    w -= 0.25;
                    if (countLines(sh, w) != n) return mw;
                    if (breakable(sh, lastLine(sh, w))) return w;
                }
                return mw;
            },
            else => return mw,
        }
    }

    // ---- TextBackend ----

    fn measureFn(ctx: *anyopaque, str: []const u8, style: TextStyle, max_width: ?f32) lt.Size(f32) {
        const s: *ShapedText = @ptrCast(@alignCast(ctx)); // 安全：ctx 只由 backend() 设成 *ShapedText
        const h1 = style.size * style.line_height;
        if (str.len == 0) return .{ .width = 0, .height = h1 };
        const sh = s.get(str, style) orelse return .{ .width = 0, .height = h1 };
        // 只算显示出来的行（line_clamp）
        const Widest = struct { w: f32 = 0, n: usize = 0, max: usize };
        var acc: Widest = .{ .max = if (style.max_lines > 0) style.max_lines else std.math.maxInt(usize) };
        _ = lines(sh, breakWidth(sh, if (max_width) |w| w / style.size else null, style), &acc, struct {
            fn f(a: *Widest, l: LineSpan) void {
                if (a.n < a.max) a.w = @max(a.w, l.width);
                a.n += 1;
            }
        }.f);
        return .{ .width = @ceil(acc.w * style.size), .height = @as(f32, @floatFromInt(@min(acc.n, acc.max))) * h1 };
    }

    /// 每个字节位置的前进（簇的第一个字节是整个簇的前进，含字距和连字）
    fn advancesFn(ctx: *anyopaque, str: []const u8, style: TextStyle, out: []f32) void {
        const s: *ShapedText = @ptrCast(@alignCast(ctx)); // 安全：同上
        @memset(out, 0);
        if (str.len == 0) return;
        const sh = s.get(str, style) orelse return;
        for (out, 0..) |*o, i| o.* = (sh.prefix[i + 1] - sh.prefix[i]) * style.size;
    }

    fn widthFn(ctx: *anyopaque, str: []const u8, style: TextStyle) f32 {
        const s: *ShapedText = @ptrCast(@alignCast(ctx)); // 安全：同上
        if (str.len == 0) return 0;
        const sh = s.get(str, style) orelse return 0;
        return sh.prefix[str.len] * style.size;
    }

    /// 首选字体的上伸、下伸（画字的基线也按它算）
    fn metricsFn(ctx: *anyopaque, style: TextStyle) arrange.LineMetrics {
        const s: *ShapedText = @ptrCast(@alignCast(ctx)); // 安全：同上
        const pf = s.primary(Slot.of(style)) orelse return .{ .ascent = 0.8 * style.size, .descent = 0.2 * style.size };
        const k = style.size / @as(f32, @floatFromInt(pf.metrics.units_per_em));
        return .{ .ascent = @as(f32, @floatFromInt(pf.metrics.ascent)) * k, .descent = @as(f32, @floatFromInt(-pf.metrics.descent)) * k };
    }

    fn drawFn(ctx: *anyopaque, canvas: *gfx2d.Canvas, str: []const u8, content: arrange.Box, style: TextStyle, color: gfx2d.Color) void {
        const s: *ShapedText = @ptrCast(@alignCast(ctx)); // 安全：同上
        if (str.len == 0) return;
        const sh = s.get(str, style) orelse return;
        const max_em = (content.w + 0.5) / style.size;
        const at = breakWidth(sh, max_em, style);
        // line_clamp：行数超了时，最后一行是从它开始的全部文字、在宽度里省略
        const clamp: usize = if (style.max_lines > 0 and countLines(sh, at) > style.max_lines) style.max_lines else 0;
        const Ctx = struct { s: *ShapedText, sh: *Shaped, canvas: *gfx2d.Canvas, x: f32, y: f32, style: TextStyle, color: gfx2d.Color, n: usize = 0, clamp: usize, max_em: f32 };
        var c: Ctx = .{ .s = s, .sh = sh, .canvas = canvas, .x = content.x, .y = content.y, .style = style, .color = color, .clamp = clamp, .max_em = max_em };
        _ = lines(sh, at, &c, struct {
            fn f(cc: *Ctx, l: LineSpan) void {
                defer cc.n += 1;
                if (cc.clamp > 0 and cc.n >= cc.clamp) return;
                if (cc.clamp > 0 and cc.n + 1 == cc.clamp) return cc.s.drawClampedLine(cc.canvas, cc.sh, l.start, cc.x, cc.y, cc.max_em, cc.style, cc.color);
                cc.s.drawLine(cc.canvas, cc.sh, l, cc.x + cc.style.lineOffset(l.width * cc.style.size), cc.y, cc.style, cc.color);
                cc.y += cc.style.size * cc.style.line_height;
            }
        }.f);
    }

    /// 多行截断的最后一行：从 start 到文字末尾当一行，留出“…”的宽度后在码点边界上断，省略号接在后面
    fn drawClampedLine(s: *ShapedText, canvas: *gfx2d.Canvas, sh: *const Shaped, start: usize, x: f32, y: f32, max_em: f32, style: TextStyle, color: gfx2d.Color) void {
        const mark = s.get("\u{2026}", style) orelse return;
        const room = max_em - mark.prefix[mark.text.len];
        const str = sh.text;
        var end = start;
        var it: std.unicode.Utf8Iterator = .{ .bytes = str, .i = start };
        while (true) {
            const before = it.i;
            const cp = it.nextCodepoint() orelse break;
            if (cp == '\n' or cp == '\r') break;
            if (sh.width(start, it.i) > room) {
                end = before;
                break;
            }
            end = it.i;
        }
        end = trimEnd(str, start, end);
        const w = sh.width(start, end);
        const line: LineSpan = .{ .start = start, .end = end, .width = w };
        const x0 = x + style.lineOffset((w + mark.prefix[mark.text.len]) * style.size);
        s.drawLine(canvas, sh, line, x0, y, style, color);
        s.drawLine(canvas, mark, .{ .start = 0, .end = mark.text.len, .width = mark.prefix[mark.text.len] }, x0 + w * style.size, y, style, color);
    }

    /// 一行里的一块：某段在这行里的字形范围
    const Piece = struct { glyph_start: u32, glyph_end: u32, level: u8 };

    /// 画一行：基线按首选字体的上下伸部在行框里居中（CSS 的半行距），各段按双向层级排成视觉顺序
    fn drawLine(s: *ShapedText, canvas: *gfx2d.Canvas, sh: *const Shaped, l: LineSpan, x0: f32, top: f32, style: TextStyle, color: gfx2d.Color) void {
        const font_px = style.size;
        const pf = s.primary(Slot.of(style)) orelse return;
        const pk = font_px / @as(f32, @floatFromInt(pf.metrics.units_per_em));
        const asc: f32 = @floatFromInt(pf.metrics.ascent);
        const desc: f32 = @floatFromInt(-pf.metrics.descent);
        const baseline = top + (font_px * style.line_height - (asc + desc) * pk) / 2 + asc * pk;
        const clip = canvas.clip();
        const ink = canvas.mapRect(.{ .min = .{ 0, baseline - font_px * s.max_y_em }, .max = .{ 0, baseline - font_px * s.min_y_em } });
        if (clip.isEmpty() or ink.max[1] + 1 < clip.min[1] or ink.min[1] - 1 > clip.max[1]) return;
        const left = (clip.min[0] - 1 - canvas.offset[0]) / canvas.scale - font_px * s.max_x_em;
        const right = (clip.max[0] + 1 - canvas.offset[0]) / canvas.scale - font_px * s.min_x_em;

        // 这一行包含的块（行尾的空白不画），按 L2 排成视觉顺序
        const end = trimEnd(sh.text, l.start, l.end);
        var pieces: [64]Piece = undefined;
        var n: usize = 0;
        for (sh.runs) |r| {
            if (r.end <= l.start or r.start >= end) continue;
            // 簇在 [l.start, end) 里的字形在段里连续（顺序或逆序）
            var gs = r.glyph_start;
            var ge = r.glyph_end;
            while (gs < ge and !inRange(sh.glyphs[gs].cluster, l.start, end)) gs += 1;
            while (ge > gs and !inRange(sh.glyphs[ge - 1].cluster, l.start, end)) ge -= 1;
            if (gs == ge) continue;
            if (n == pieces.len) break;
            pieces[n] = .{ .glyph_start = gs, .glyph_end = ge, .level = r.level };
            n += 1;
        }
        bidi.reorderByLevel(Piece, pieces[0..n]);
        var x = x0;
        for (pieces[0..n]) |p| {
            for (sh.glyphs[p.glyph_start..p.glyph_end]) |g| {
                if (x > right) return;
                defer x += g.advance * font_px;
                if (x < left) continue;
                s.drawGlyph(canvas, g, x + g.dx * font_px, baseline - g.dy * font_px, font_px, color, style.italic);
            }
        }
    }

    fn inRange(c: u32, a: usize, b: usize) bool {
        return c >= a and c < b;
    }

    /// 画一个字形：彩色表情按 COLR v0 的层从下往上画，否则画轮廓。要斜体而字体本身不是斜体时画合成斜体
    fn drawGlyph(s: *ShapedText, canvas: *gfx2d.Canvas, g: Glyph, x: f32, y: f32, font_px: f32, color: gfx2d.Color, italic: bool) void {
        const fd = s.faceData(g.face) orelse return;
        const oblique = italic and !g.emoji and if (s.library.face(g.face)) |f| !f.metrics.italic else false;
        const k = font_px / fd.upem;
        const xf: gfx2d.PathTransform = .{ .scale = .{ k, -k }, .translate = .{ x, y } };
        if (g.emoji) if (fd.colr) |*colr| if (colr.layers(g.id)) |layers| {
            var it = layers;
            while (it.next()) |layer| {
                const c = if (layer.palette_index) |pi| blk: {
                    const rgba = if (fd.cpal) |*cpal| cpal.color(0, pi) else null;
                    break :blk if (rgba) |v| gfx2d.Color.srgb(v[0], v[1], v[2], @as(f32, @floatFromInt(v[3])) / 255 * color.a) else color;
                } else color;
                if (s.outline(canvas, g.face, fd, layer.glyph, false)) |id| canvas.path(id, xf, c);
            }
            return;
        };
        if (s.outline(canvas, g.face, fd, g.id, oblique)) |id| canvas.path(id, xf, color);
    }

    /// 字形轮廓在画布路径库里的 id（第一次用到或路径库清空过时加进去）；空字形是 null
    fn outline(s: *ShapedText, canvas: *gfx2d.Canvas, face: text.FaceId, fd: *FaceData, glyph: u16, oblique: bool) ?gfx2d.OutlineId {
        const key: OutlineKey = .{ .face = face, .glyph = glyph, .oblique = oblique };
        const gen = canvas.outlines.generation;
        if (s.outlines.get(key)) |o| if (o.generation == gen) return o.id;
        var id: ?gfx2d.OutlineId = null;
        if (fd.glyf) |gl| {
            s.builder.reset();
            if (oblique) {
                var sheared: Sheared = .{ .b = &s.builder };
                gl.outline(s.gpa, glyph, &sheared) catch {};
            } else gl.outline(s.gpa, glyph, &s.builder) catch {};
            if (s.builder.finish()) |curves| {
                id = canvas.outlines.add(curves) catch null;
            } else |_| {}
        }
        s.outlines.put(s.gpa, key, .{ .id = id, .generation = gen }) catch {};
        return id;
    }
};

/// 把轮廓斜切后交给路径构造器（合成斜体：字体坐标 y 向上，x += y × 0.25）
const Sheared = struct {
    b: *gfx2d.path.Builder,

    fn x(px: f32, py: f32) f32 {
        return px + py * oblique_skew;
    }
    pub fn moveTo(s: *Sheared, px: f32, py: f32) void {
        s.b.moveTo(x(px, py), py);
    }
    pub fn lineTo(s: *Sheared, px: f32, py: f32) void {
        s.b.lineTo(x(px, py), py);
    }
    pub fn quadTo(s: *Sheared, cx: f32, cy: f32, px: f32, py: f32) void {
        s.b.quadTo(x(cx, cy), cy, x(px, py), py);
    }
    pub fn close(s: *Sheared) void {
        s.b.close();
    }
};

const TestResolver = struct {
    buf: [260]u8 = undefined,
    pub fn find(r: *@This(), file: []const u8) ?struct { path: []const u8 } {
        const p = std.fmt.bufPrint(&r.buf, "C:\\Windows\\Fonts\\{s}", .{file}) catch return null;
        std.Io.Dir.cwd().access(std.testing.io, p, .{}) catch return null;
        return .{ .path = p };
    }
};

test "整形文字：字距让 AV 比两个字母单量窄；中文逐字换行；换行符后另起一行" {
    const t = std.testing;
    const gpa = t.allocator;
    var lib: text.Library = .init(gpa, t.io);
    defer lib.deinit();
    var canvas: gfx2d.Canvas = .init(gpa);
    defer canvas.deinit();
    var r: TestResolver = .{};
    var st = try ShapedText.init(gpa, &lib, &r, &canvas);
    defer st.deinit();
    const b = st.backend();
    const style: TextStyle = .{ .size = 20 };
    const av = b.width("AV", style);
    try t.expect(av < b.width("A", style) + b.width("V", style));
    // 一行放不下时中文逐字断开
    const one = b.measure("中文换行测试", style, null);
    try t.expectEqual(@as(f32, 25), one.height);
    const narrow = b.measure("中文换行测试", style, 50);
    try t.expect(narrow.height >= 75);
    // 强制换行和末尾的换行符
    try t.expectEqual(@as(f32, 50), b.measure("ab\ncd", style, null).height);
    try t.expectEqual(@as(f32, 50), b.measure("ab\n", style, null).height);
    // 单独的空格有宽度（代码块的高亮小段各自是节点）
    try t.expect(b.measure(" ", style, null).width > 0);
    // 画一行混排的文字（含希伯来文和彩色表情）：生成了路径
    canvas.begin(800, 80);
    // 希伯来文用转义写（源码里直接写从右到左的字，编辑器里的显示顺序会乱）
    const mixed = "Hi \u{05E9}\u{05DC}\u{05D5}\u{05DD} 你好 😀";
    b.draw(&canvas, mixed, .{ .x = 0, .y = 0, .w = 800, .h = 40 }, style, .black);
    try t.expect(canvas.prims.items.len > 8);
    // 缓存：同样的文字不再整形
    const count = st.shaped.count();
    _ = b.width(mixed, style);
    try t.expectEqual(count, st.shaped.count());
}
