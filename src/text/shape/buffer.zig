//! 整形的缓冲区：进来是码点（每个一项，簇号默认是序号），整形后每项是一个字形和它的位置。
//! 语义对照 HarfBuzz 的 hb_buffer_t（harfrust buffer.rs）：
//! - 替换阶段用“输入游标 idx + 输出区 out”：不变长时输出就写在输入数组前部（同一块内存），变长时才换到独立的输出数组，
//!   `sync` 把输出变成新的输入。HarfBuzz 把位置数组借来当输出区，这里单独留一个同容量的数组（缓冲区复用时不再分配）。
//! - 簇合并、不可断开 / 不可拼接标志按簇级别处理；工作量有上限（max_ops / max_len），超了就标记失败、后面的循环停下。
//! 分配失败返回 error.OutOfMemory；超出长度或工作量上限不报错，只把 `successful` 置假（同 HarfBuzz）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tags = @import("tags.zig");
const unicode = @import("../unicode/root.zig");
const info_mod = @import("info.zig");
const GlyphInfo = info_mod.GlyphInfo;
const GlyphPosition = info_mod.GlyphPosition;
const GlyphFlags = info_mod.GlyphFlags;

pub const Direction = enum(u3) {
    invalid,
    ltr,
    rtl,
    ttb,
    btt,

    pub fn horizontal(d: Direction) bool {
        return d == .ltr or d == .rtl;
    }
    pub fn vertical(d: Direction) bool {
        return d == .ttb or d == .btt;
    }
    pub fn forward(d: Direction) bool {
        return d == .ltr or d == .ttb;
    }
    pub fn backward(d: Direction) bool {
        return d == .rtl or d == .btt;
    }
    pub fn reverse(d: Direction) Direction {
        return switch (d) {
            .invalid => .invalid,
            .ltr => .rtl,
            .rtl => .ltr,
            .ttb => .btt,
            .btt => .ttb,
        };
    }

    /// 脚本的水平书写方向；古匈牙利文、古意大利文、卢恩文、提非纳文两个方向都有，返回 .invalid（同 HarfBuzz）
    pub fn ofScript(script: tags.Tag) Direction {
        if (std.mem.indexOfScalar(tags.Tag, &rtl_scripts, script) != null) return .rtl;
        if (std.mem.indexOfScalar(tags.Tag, &bidirectional_scripts, script) != null) return .invalid;
        return .ltr;
    }

    const rtl_scripts = blk: {
        const names = [_]*const [4]u8{
            "Arab", "Hebr", "Syrc", "Thaa", "Cprt", "Khar", "Phnx", "Nkoo", "Lydi", "Avst", "Armi", "Phli",
            "Prti", "Sarb", "Orkh", "Samr", "Mand", "Merc", "Mero", "Mani", "Mend", "Nbat", "Narb", "Palm",
            "Phlp", "Hatr", "Adlm", "Rohg", "Sogo", "Sogd", "Elym", "Chrs", "Yezi", "Ougr", "Gara", "Sidt",
        };
        var out: [names.len]tags.Tag = undefined;
        for (names, &out) |n, *o| o.* = tags.tag(n);
        break :blk out;
    };
    const bidirectional_scripts = [_]tags.Tag{ tags.tag("Hung"), tags.tag("Ital"), tags.tag("Runr"), tags.tag("Tfng") };
};

/// 簇怎么合并（同 HarfBuzz 的 cluster level）
pub const ClusterLevel = enum(u2) {
    /// 单调、按字素合并（默认）
    monotone_graphemes,
    /// 单调、按字符
    monotone_characters,
    /// 不单调、按字符
    characters,
    /// 不单调、按字素
    graphemes,

    pub fn monotone(l: ClusterLevel) bool {
        return l == .monotone_graphemes or l == .monotone_characters;
    }
    pub fn byGraphemes(l: ClusterLevel) bool {
        return l == .monotone_graphemes or l == .graphemes;
    }
};

pub const Flags = packed struct(u16) {
    beginning_of_text: bool = false,
    end_of_text: bool = false,
    preserve_default_ignorables: bool = false,
    remove_default_ignorables: bool = false,
    do_not_insert_dotted_circle: bool = false,
    verify: bool = false,
    produce_unsafe_to_concat: bool = false,
    produce_safe_to_insert_tatweel: bool = false,
    _pad: u8 = 0,
};

/// 上下文最多各 5 个码点（同 HarfBuzz 的 CONTEXT_LENGTH）
pub const context_length = 5;

const max_len_factor = 512;
const max_len_min = 65536;
const max_len_default = 0x3FFF_FFFF;
// 杜普洛伊速记字体每个字符要约 4300 步，给十倍以上的余量（同 harfrust）
const max_ops_factor = 65536;
const max_ops_min = 524_288;
const max_ops_default = 0x3FFF_FFFF;

pub const Trace = struct {
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, buf: *const Buffer, table: []const u8, lookup: u16) void,
};

/// 缓冲区里的整形缓存：码点 → 字形（同 HarfBuzz 字体上的 cmap 缓存）和热子表的覆盖 / 类查询（同 hb_ot_lookup_cache_t）。
/// 按字体编号失效；查询缓存的表地址都在这个字体的数据里，换字体时一起清
pub const Caches = struct {
    font: u32 = 0,
    /// (码点 + 1) << 32 | 字形（没有字形是 0xFFFFFFFF），0 是空
    glyph: [256]u64 = @splat(0),
    lookup: [256]LookupEntry = @splat(.{}),

    pub const LookupEntry = struct { table: usize = 0, glyph: u32 = 0xFFFFFFFF, value: u32 = 0 };

    pub fn use(c: *Caches, font_id: u32) void {
        if (c.font != font_id) c.* = .{ .font = font_id };
    }
};

pub const Buffer = struct {
    gpa: Allocator,
    /// 三个数组同容量（cap）；字形和位置的有效部分是 [0, len)，out 是独立输出区
    info: []GlyphInfo = &.{},
    pos: []GlyphPosition = &.{},
    out: []GlyphInfo = &.{},
    cap: usize = 0,
    len: usize = 0,

    direction: Direction = .invalid,
    script: ?tags.Tag = null,
    language: ?[]const u8 = null,
    cluster_level: ClusterLevel = .monotone_graphemes,
    flags: Flags = .{},
    /// 找不到字形的码点换成这个（默认 0）
    not_found: u32 = 0,
    /// 找不到字形的变体选择符换成这个；null 是保持可忽略、最后隐藏（同 HarfBuzz 的默认）
    not_found_variation_selector: ?u32 = null,
    /// 隐藏的默认可忽略字符用的字形；null 是用空格的字形
    invisible: ?u32 = null,
    /// 调试用：每个 GSUB / GPOS 查找应用完后调用（同 HarfBuzz 的 buffer message，test-shape --trace 用它和 hb-shape --trace 对照）
    trace: ?Trace = null,
    /// 前文（离正文近的在前）和后文，只给整形器看，不出现在结果里
    /// 整形用的缓存（缓冲区按行复用、clear 不清，换字体时清空）
    caches: Caches = .{},
    pre_context: [context_length]u21 = undefined,
    pre_len: u8 = 0,
    post_context: [context_length]u21 = undefined,
    post_len: u8 = 0,

    // ---- 整形过程中的状态 ----
    idx: usize = 0,
    out_len: usize = 0,
    have_output: bool = false,
    have_separate_output: bool = false,
    have_positions: bool = false,
    successful: bool = true,
    scratch: info_mod.Scratch = .{},
    serial: u8 = 0,
    max_len: usize = max_len_default,
    max_ops: i32 = max_ops_default,

    pub fn init(gpa: Allocator) Buffer {
        return .{ .gpa = gpa };
    }

    pub fn deinit(b: *Buffer) void {
        b.gpa.free(b.info);
        b.gpa.free(b.pos);
        b.gpa.free(b.out);
        b.* = undefined;
    }

    /// 清空内容和属性，保留已分配的内存
    pub fn clear(b: *Buffer) void {
        b.* = .{ .gpa = b.gpa, .info = b.info, .pos = b.pos, .out = b.out, .cap = b.cap, .caches = b.caches };
    }

    /// 字体里码点的字形（带缓存）；font 要有 `id` 和 `glyph(cp) ?u32`
    pub fn cachedGlyph(b: *Buffer, font: anytype, cp: u21) ?u32 {
        b.caches.use(font.id);
        const slot = &b.caches.glyph[cp % b.caches.glyph.len];
        if (slot.* >> 32 == @as(u64, cp) + 1) {
            const g: u32 = @truncate(slot.*);
            return if (g == 0xFFFFFFFF) null else g;
        }
        const g = font.glyph(cp);
        slot.* = ((@as(u64, cp) + 1) << 32) | (g orelse 0xFFFFFFFF);
        return g;
    }

    pub fn infos(b: *const Buffer) []GlyphInfo {
        return b.info[0..b.len];
    }

    pub fn positions(b: *const Buffer) []GlyphPosition {
        return b.pos[0..b.len];
    }

    /// 加一个码点，簇号是现在的个数
    pub fn add(b: *Buffer, cp: u21) Allocator.Error!void {
        try b.addWithCluster(cp, @intCast(b.len));
    }

    pub fn addWithCluster(b: *Buffer, cp: u21, cluster: u32) Allocator.Error!void {
        if (!try b.ensure(b.len + 1)) return;
        b.info[b.len] = .{ .codepoint = cp, .cluster = cluster };
        b.pos[b.len] = .{};
        b.len += 1;
    }

    pub fn addSlice(b: *Buffer, cps: []const u21) Allocator.Error!void {
        for (cps) |cp| try b.add(cp);
    }

    /// 前文：保留最后 5 个
    pub fn setPreContext(b: *Buffer, cps: []const u21) void {
        const n = @min(cps.len, context_length);
        for (0..n) |k| b.pre_context[k] = cps[cps.len - 1 - k];
        b.pre_len = @intCast(n);
    }

    /// 后文：保留前 5 个
    pub fn setPostContext(b: *Buffer, cps: []const u21) void {
        const n = @min(cps.len, context_length);
        @memcpy(b.post_context[0..n], cps[0..n]);
        b.post_len = @intCast(n);
    }

    /// 猜还没设的脚本和方向：脚本取第一个不是 Common / Inherited / Unknown 的字符的，方向按脚本（没有就从左到右）
    pub fn guessSegmentProperties(b: *Buffer) void {
        if (b.script == null) {
            for (b.infos()) |i| {
                const s = unicode.script(@intCast(i.codepoint));
                if (s != tags.tag("Zyyy") and s != tags.tag("Zinh") and s != tags.tag("Zzzz")) {
                    b.script = s;
                    break;
                }
            }
        }
        if (b.direction == .invalid) {
            if (b.script) |s| b.direction = Direction.ofScript(s);
            if (b.direction == .invalid) b.direction = .ltr;
        }
    }

    // ---- 容量 ----

    /// 保证容量至少 size；超出长度上限时标记失败并返回 false
    pub fn ensure(b: *Buffer, size: usize) Allocator.Error!bool {
        if (size <= b.cap) return true;
        if (size > b.max_len) {
            b.successful = false;
            return false;
        }
        const new_cap = @max(size, b.cap + b.cap / 2, 32);
        b.info = try b.gpa.realloc(b.info, new_cap);
        b.pos = try b.gpa.realloc(b.pos, new_cap);
        b.out = try b.gpa.realloc(b.out, new_cap);
        b.cap = new_cap;
        return true;
    }

    /// 要读 num_in 项、写 num_out 项：写会超过读的位置时换到独立输出区
    fn makeRoomFor(b: *Buffer, num_in: usize, num_out: usize) Allocator.Error!bool {
        if (!try b.ensure(b.out_len + num_out)) return false;
        if (!b.have_separate_output and b.out_len + num_out > b.idx + num_in) {
            std.debug.assert(b.have_output);
            b.have_separate_output = true;
            @memcpy(b.out[0..b.out_len], b.info[0..b.out_len]);
        }
        return true;
    }

    /// 输入部分整体后移 count（回退输出时输入前面不够放）
    fn shiftForward(b: *Buffer, count: usize) Allocator.Error!bool {
        std.debug.assert(b.have_output);
        if (!try b.ensure(b.len + count)) return false;
        if (!b.charge(b.len - b.idx)) return false;
        std.mem.copyBackwards(GlyphInfo, b.info[b.idx + count .. b.len + count], b.info[b.idx..b.len]);
        if (b.idx + count > b.len) @memset(b.info[b.len .. b.idx + count], .{});
        b.len += count;
        b.idx += count;
        return true;
    }

    // ---- 工作量上限 ----

    /// 整形开始时按长度定上限
    pub fn enter(b: *Buffer) void {
        b.serial = 0;
        b.scratch = .{};
        b.successful = true;
        b.max_len = @max(b.len *| max_len_factor, max_len_min);
        const ops = std.math.clamp(@as(u64, b.len) *| max_ops_factor, max_ops_min, max_ops_default);
        b.max_ops = @intCast(ops);
    }

    pub fn leave(b: *Buffer) void {
        b.max_len = max_len_default;
        b.max_ops = max_ops_default;
        b.serial = 0;
    }

    /// 记 count 步；用完了标记失败并返回 false
    pub fn charge(b: *Buffer, count: usize) bool {
        b.max_ops -|= std.math.cast(i32, count) orelse std.math.maxInt(i32);
        if (b.max_ops < 0) {
            b.successful = false;
            return false;
        }
        return true;
    }

    // ---- 输出区（替换阶段） ----

    pub fn clearOutput(b: *Buffer) void {
        b.have_output = true;
        b.have_positions = false;
        b.idx = 0;
        b.out_len = 0;
        b.have_separate_output = false;
    }

    /// 开始定位：位置清零
    pub fn clearPositions(b: *Buffer) void {
        b.have_output = false;
        b.have_positions = true;
        b.out_len = 0;
        b.have_separate_output = false;
        @memset(b.pos[0..b.len], .{});
    }

    /// 把还没处理的输入接到输出后面，输出变成新的输入；失败时保留原来的输入，返回 false
    pub fn sync(b: *Buffer) Allocator.Error!bool {
        std.debug.assert(b.have_output and b.idx <= b.len);
        if (b.successful) try b.nextGlyphs(b.len - b.idx);
        const complete = b.successful;
        if (complete) {
            if (b.have_separate_output) std.mem.swap([]GlyphInfo, &b.info, &b.out);
            b.len = b.out_len;
        }
        b.have_separate_output = false;
        b.have_output = false;
        b.out_len = 0;
        b.idx = 0;
        return complete;
    }

    /// 输出区（同一块内存时就是 info）
    pub fn outInfo(b: *const Buffer) []GlyphInfo {
        return if (b.have_separate_output) b.out else b.info;
    }

    /// 当前输入项（偏移 i）
    pub fn cur(b: *const Buffer, i: usize) *GlyphInfo {
        return &b.info[b.idx + i];
    }

    pub fn curPos(b: *const Buffer) *GlyphPosition {
        return &b.pos[b.idx];
    }

    /// 最后一个输出项
    pub fn prev(b: *const Buffer) *GlyphInfo {
        return &b.outInfo()[b.out_len - 1];
    }

    /// 往前能看的长度（替换阶段是输出区）和往后的长度
    pub fn backtrackLen(b: *const Buffer) usize {
        return if (b.have_output) b.out_len else b.idx;
    }

    pub fn lookaheadLen(b: *const Buffer) usize {
        return b.len - b.idx;
    }

    /// 当前项拷到输出、前进；没有输出区时只前进
    pub fn nextGlyph(b: *Buffer) Allocator.Error!void {
        if (b.have_output) {
            if (b.have_separate_output or b.out_len != b.idx) {
                if (!try b.ensure(b.out_len + 1)) return;
                b.outInfo()[b.out_len] = b.info[b.idx];
            }
            b.out_len += 1;
        }
        b.idx += 1;
    }

    pub fn nextGlyphs(b: *Buffer, n: usize) Allocator.Error!void {
        if (b.have_output) {
            if (b.have_separate_output or b.out_len != b.idx) {
                if (!try b.ensure(b.out_len + n)) return;
                b.copyToOut(b.idx, b.out_len, n);
            }
            b.out_len += n;
        }
        b.idx += n;
    }

    /// 输入 [src, src+n) 拷到输出 [dst, dst+n)；同一块内存时 dst <= src，顺着拷不会盖掉没读的
    fn copyToOut(b: *Buffer, src: usize, dst: usize, n: usize) void {
        if (b.have_separate_output) {
            @memcpy(b.out[dst..][0..n], b.info[src..][0..n]);
        } else {
            std.debug.assert(dst <= src);
            std.mem.copyForwards(GlyphInfo, b.info[dst..][0..n], b.info[src..][0..n]);
        }
    }

    /// 跳过当前项（不输出）
    pub fn skipGlyph(b: *Buffer) void {
        b.idx += 1;
    }

    /// 当前项拷到输出但不前进
    pub fn copyGlyph(b: *Buffer) Allocator.Error!void {
        if (!try b.makeRoomFor(0, 1)) return;
        b.outInfo()[b.out_len] = b.info[b.idx];
        b.out_len += 1;
    }

    /// 当前项换成字形 g 输出、前进
    pub fn replaceGlyph(b: *Buffer, g: u32) Allocator.Error!void {
        if (b.have_separate_output or b.out_len != b.idx) {
            if (!try b.makeRoomFor(1, 1)) return;
            b.outInfo()[b.out_len] = b.info[b.idx];
        }
        b.outInfo()[b.out_len].codepoint = g;
        b.idx += 1;
        b.out_len += 1;
    }

    /// num_in 个输入项换成 glyphs 里的 num_out 个字形（合并成一个簇，属性拷第一个的）
    pub fn replaceGlyphs(b: *Buffer, num_in: usize, num_out: usize, glyphs: []const u32) Allocator.Error!void {
        if (!try b.makeRoomFor(num_in, num_out)) return;
        std.debug.assert(b.idx + num_in <= b.len);
        b.mergeClusters(b.idx, b.idx + num_in);
        const orig = b.info[b.idx];
        for (b.outInfo()[b.out_len..][0..num_out], glyphs[0..num_out]) |*o, g| {
            o.* = orig;
            o.codepoint = g;
        }
        b.idx += num_in;
        b.out_len += num_out;
    }

    /// 输出一个字形 g（属性拷当前项，到了结尾就拷最后一个输出），不前进
    pub fn outputGlyph(b: *Buffer, g: u32) Allocator.Error!void {
        if (!try b.makeRoomFor(0, 1)) return;
        if (b.idx == b.len and b.out_len == 0) return;
        const o = b.outInfo();
        o[b.out_len] = if (b.idx < b.len) b.info[b.idx] else o[b.out_len - 1];
        o[b.out_len].codepoint = g;
        b.out_len += 1;
    }

    pub fn outputInfo(b: *Buffer, i: GlyphInfo) Allocator.Error!void {
        if (!try b.makeRoomFor(0, 1)) return;
        b.outInfo()[b.out_len] = i;
        b.out_len += 1;
    }

    /// 删掉当前项：它的簇合并到前一个或后一个簇里（簇号还有别的项就不动），然后跳过
    pub fn deleteGlyph(b: *Buffer) void {
        b.mergeDeletedCluster();
        b.skipGlyph();
    }

    fn mergeDeletedCluster(b: *Buffer) void {
        const cluster = b.info[b.idx].cluster;
        const mask = b.info[b.idx].mask;
        if (b.idx + 1 < b.len and b.info[b.idx + 1].cluster == cluster) return;
        if (b.out_len != 0) {
            const o = b.outInfo();
            const old = o[b.out_len - 1].cluster;
            if (old == cluster) return;
            // 合并到前一个簇
            if (cluster < old and b.max_ops >= 0) {
                var i = b.out_len;
                while (i != 0 and o[i - 1].cluster == old) : (i -= 1) setCluster(&o[i - 1], cluster, mask);
                _ = b.charge(b.out_len - i);
            }
            return;
        }
        // 合并到后一个簇
        if (b.idx + 1 < b.len) b.mergeClusters(b.idx, b.idx + 2);
    }

    /// 输出区移到恰好有 i 项：多了就把输出退回输入前面（上下文查找要回到前面重匹配），少了就把输入拷过去
    pub fn moveTo(b: *Buffer, i: usize) Allocator.Error!bool {
        if (!b.have_output) {
            std.debug.assert(i <= b.len);
            b.idx = i;
            return true;
        }
        if (!b.successful) return false;
        std.debug.assert(i <= b.out_len + (b.len - b.idx));
        if (b.out_len < i) {
            const count = i - b.out_len;
            if (!try b.makeRoomFor(count, count)) return false;
            if (!b.charge(count)) return false;
            b.copyToOut(b.idx, b.out_len, count);
            b.idx += count;
            b.out_len += count;
        } else if (b.out_len > i) {
            const count = b.out_len - i;
            if (b.idx < count and !try b.shiftForward(count - b.idx)) return false;
            if (!b.charge(count)) return false;
            b.idx -= count;
            b.out_len -= count;
            // 输出 [out_len, out_len+count) 拷回输入 [idx, idx+count)；同一块内存时 idx >= out_len，倒着拷
            if (b.have_separate_output) {
                @memcpy(b.info[b.idx..][0..count], b.out[b.out_len..][0..count]);
            } else {
                std.mem.copyBackwards(GlyphInfo, b.info[b.idx..][0..count], b.info[b.out_len..][0..count]);
            }
        }
        return true;
    }

    // ---- 簇 ----

    fn setCluster(i: *GlyphInfo, cluster: u32, mask: u32) void {
        if (i.cluster != cluster) i.mask = (i.mask & ~GlyphFlags.defined) | (mask & GlyphFlags.defined);
        i.cluster = cluster;
    }

    /// [start, end) 合并成一个簇（取最小的簇号，并把两头同簇的项一起带上）；不单调的簇级别只标不可断开
    pub fn mergeClusters(b: *Buffer, start: usize, end: usize) void {
        if (end - start < 2) return;
        if (!b.cluster_level.monotone()) return b.unsafeToBreak(start, end);
        b.mergeClustersImpl(start, end);
    }

    /// 同上，但只在按字素合并的簇级别合并
    pub fn mergeGraphemeClusters(b: *Buffer, start: usize, end: usize) void {
        if (end - start < 2) return;
        if (!b.cluster_level.byGraphemes()) return b.unsafeToBreak(start, end);
        b.mergeClustersImpl(start, end);
    }

    fn mergeClustersImpl(b: *Buffer, start0: usize, end0: usize) void {
        if (!b.charge(end0 - start0)) return;
        var cluster: u32 = std.math.maxInt(u32);
        for (b.info[start0..end0]) |i| cluster = @min(cluster, i.cluster);
        var start = start0;
        var end = end0;
        if (cluster != b.info[end - 1].cluster) {
            while (end < b.len and b.info[end - 1].cluster == b.info[end].cluster) end += 1;
        }
        if (cluster != b.info[start].cluster) {
            while (b.idx < start and b.info[start - 1].cluster == b.info[start].cluster) start -= 1;
        }
        // 到了输入的开头：接着改输出区末尾同簇的项
        var i = b.out_len;
        if (b.idx == start and b.info[start].cluster != cluster) {
            const o = b.outInfo();
            const sc = b.info[start].cluster;
            while (i != 0 and o[i - 1].cluster == sc) : (i -= 1) setCluster(&o[i - 1], cluster, 0);
        }
        _ = b.charge(start0 - start + end - end0 + b.out_len - i);
        for (b.info[start..end]) |*x| setCluster(x, cluster, 0);
    }

    /// 输出区 [start, end) 合并成一个簇
    pub fn mergeOutClusters(b: *Buffer, start: usize, end: usize) void {
        if (end - start < 2) return;
        if (!b.cluster_level.monotone()) return;
        b.mergeOutClustersImpl(start, end);
    }

    pub fn mergeOutGraphemeClusters(b: *Buffer, start: usize, end: usize) void {
        if (end - start < 2) return;
        if (!b.cluster_level.byGraphemes()) return b.unsafeToBreakInOutbuffer(start, end);
        b.mergeOutClustersImpl(start, end);
    }

    fn mergeOutClustersImpl(b: *Buffer, start0: usize, end0: usize) void {
        if (!b.charge(end0 - start0)) return;
        const o = b.outInfo();
        var cluster: u32 = std.math.maxInt(u32);
        for (o[start0..end0]) |i| cluster = @min(cluster, i.cluster);
        var start = start0;
        var end = end0;
        var extended: usize = 0;
        if (cluster != o[start].cluster) {
            while (start != 0 and o[start - 1].cluster == o[start].cluster) : (extended += 1) start -= 1;
        }
        if (cluster != o[end - 1].cluster) {
            while (end < b.out_len and o[end - 1].cluster == o[end].cluster) : (extended += 1) end += 1;
        }
        // 到了输出区的末尾：接着改输入开头同簇的项
        const ec = o[end - 1].cluster;
        if (end == b.out_len and ec != cluster) {
            var i = b.idx;
            while (i < b.len and b.info[i].cluster == ec) : (i += 1) setCluster(&b.info[i], cluster, 0);
            extended += i - b.idx;
        }
        _ = b.charge(extended);
        for (o[start..end]) |*x| setCluster(x, cluster, 0);
    }

    /// 就地删掉 filter 为真的项（定位之后用，不能用输出区），簇的合并同 deleteGlyph
    pub fn deleteGlyphsInplace(b: *Buffer, comptime filter: fn (GlyphInfo) bool) void {
        var j: usize = 0;
        var i: usize = 0;
        while (i < b.len) : (i += 1) {
            const x = b.info[i];
            if (filter(x)) {
                if (i + 1 < b.len and b.info[i + 1].cluster == x.cluster) continue;
                if (j != 0) {
                    const old = b.info[j - 1].cluster;
                    if (x.cluster < old and b.max_ops >= 0) {
                        var k = j;
                        while (k != 0 and b.info[k - 1].cluster == old) : (k -= 1) setCluster(&b.info[k - 1], x.cluster, x.mask);
                        _ = b.charge(j - k);
                    }
                    continue;
                }
                if (i + 1 < b.len) b.mergeClusters(i, i + 2);
                continue;
            }
            if (j != i) {
                b.info[j] = x;
                b.pos[j] = b.pos[i];
            }
            j += 1;
        }
        b.len = j;
    }

    // ---- 字形标志（不可断开 / 不可拼接 / 可插入 tatweel） ----

    /// [start, end) 里除了最小簇号那个簇以外的项标不可断开（和不可拼接）；null 是到缓冲区的头 / 尾
    pub fn unsafeToBreak(b: *Buffer, start: ?usize, end: ?usize) void {
        b.setGlyphFlags(GlyphFlags.unsafe_to_break | GlyphFlags.unsafe_to_concat, start, end, true, false);
    }

    /// 同上，start 是输出区的位置、end 是输入的位置（上下文查找的回溯部分在输出区）
    pub fn unsafeToBreakFromOutbuffer(b: *Buffer, start: ?usize, end: ?usize) void {
        b.setGlyphFlags(GlyphFlags.unsafe_to_break | GlyphFlags.unsafe_to_concat, start, end, true, true);
    }

    /// 两头都是输出区的位置
    pub fn unsafeToBreakInOutbuffer(b: *Buffer, start: usize, end: usize) void {
        std.debug.assert(start <= end and end <= b.out_len);
        if (end - start < 2) return;
        const cluster = b.findMinCluster(b.outInfo(), start, end, std.math.maxInt(u32));
        b.infosSetGlyphFlags(true, start, end, cluster, GlyphFlags.unsafe_to_break | GlyphFlags.unsafe_to_concat);
    }

    /// [start, end) 整段标不可拼接（只在要求产出这个标志时）
    pub fn unsafeToConcat(b: *Buffer, start: ?usize, end: ?usize) void {
        if (!b.flags.produce_unsafe_to_concat) return;
        b.setGlyphFlags(GlyphFlags.unsafe_to_concat, start, end, false, false);
    }

    pub fn unsafeToConcatFromOutbuffer(b: *Buffer, start: ?usize, end: ?usize) void {
        if (!b.flags.produce_unsafe_to_concat) return;
        b.setGlyphFlags(GlyphFlags.unsafe_to_concat, start, end, false, true);
    }

    pub fn safeToInsertTatweel(b: *Buffer, start: ?usize, end: ?usize) void {
        if (!b.flags.produce_safe_to_insert_tatweel) return b.unsafeToBreak(start, end);
        b.setGlyphFlags(GlyphFlags.safe_to_insert_tatweel, start, end, true, false);
    }

    /// interior：跳过最小簇号那个簇；from_out：start 是输出区的位置。指定了范围时超过 255 项不处理（同 HarfBuzz）
    fn setGlyphFlags(b: *Buffer, mask: u32, start_opt: ?usize, end_opt: ?usize, interior: bool, from_out: bool) void {
        if (start_opt != null and end_opt != null and end_opt.? -% start_opt.? > 255) return;
        const start = start_opt orelse 0;
        const end = @min(end_opt orelse b.len, b.len);
        if (interior and !from_out and end - start < 2) return;
        if (!from_out or !b.have_output) {
            if (!interior) {
                for (b.info[start..end]) |*i| i.mask |= mask;
            } else {
                const cluster = b.findMinCluster(b.info, start, end, std.math.maxInt(u32));
                b.infosSetGlyphFlags(false, start, end, cluster, mask);
            }
            return;
        }
        std.debug.assert(start <= b.out_len and b.idx <= end);
        if (!interior) {
            for (b.outInfo()[start..b.out_len]) |*i| i.mask |= mask;
            for (b.info[b.idx..end]) |*i| i.mask |= mask;
        } else {
            var cluster = b.findMinCluster(b.info, b.idx, end, std.math.maxInt(u32));
            cluster = b.findMinCluster(b.outInfo(), start, b.out_len, cluster);
            b.infosSetGlyphFlags(true, start, b.out_len, cluster, mask);
            b.infosSetGlyphFlags(false, b.idx, end, cluster, mask);
        }
    }

    /// 最小簇号：单调时只看两头
    fn findMinCluster(b: *const Buffer, items: []const GlyphInfo, start: usize, end: usize, initial: u32) u32 {
        if (start == end) return initial;
        var cluster = initial;
        if (!b.cluster_level.monotone()) {
            for (items[start..end]) |i| cluster = @min(cluster, i.cluster);
        }
        return @min(cluster, items[start].cluster, items[end - 1].cluster);
    }

    /// [start, end) 里簇号不是 cluster 的项加上 mask；单调时从 cluster 所在的一头往另一头走，碰到两头的簇就停
    fn infosSetGlyphFlags(b: *Buffer, out: bool, start: usize, end: usize, cluster: u32, mask: u32) void {
        if (start == end) return;
        _ = b.charge(end - start);
        const items = if (out) b.outInfo() else b.info;
        const first = items[start].cluster;
        const last = items[end - 1].cluster;
        if (!b.cluster_level.monotone() or (cluster != first and cluster != last)) {
            for (items[start..end]) |*i| {
                if (i.cluster != cluster) i.mask |= mask;
            }
            return;
        }
        if (cluster == first) {
            var i = end;
            while (start < i and items[i - 1].cluster != first) : (i -= 1) {
                if (items[i - 1].cluster != cluster) items[i - 1].mask |= mask;
            }
        } else {
            var i = start;
            while (i < end and items[i].cluster != last) : (i += 1) {
                if (items[i].cluster != cluster) items[i].mask |= mask;
            }
        }
    }

    /// 簇号在 [cluster_start, cluster_end) 里的项：mask 位换成 value（用户特性的范围）
    pub fn setMasks(b: *Buffer, value: u32, mask: u32, cluster_start: u32, cluster_end: u32) void {
        if (mask == 0 or !b.successful or !b.charge(b.len)) return;
        if (cluster_start >= cluster_end) return;
        const v = value & mask;
        const all = cluster_start == 0 and cluster_end == std.math.maxInt(u32);
        for (b.infos()) |*i| {
            if (all or (cluster_start <= i.cluster and i.cluster < cluster_end)) i.mask = (i.mask & ~mask) | v;
        }
    }

    // ---- 反向、分组、排序 ----

    pub fn reverse(b: *Buffer) void {
        b.reverseRange(0, b.len);
    }

    pub fn reverseRange(b: *Buffer, start: usize, end: usize) void {
        if (end - start < 2) return;
        std.mem.reverse(GlyphInfo, b.info[start..end]);
        if (b.have_positions) std.mem.reverse(GlyphPosition, b.pos[start..end]);
    }

    /// 整体反向，但每组（group(前, 后) 为真的相邻项）内部保持原序；merge 时顺带把每组合并成一个簇
    pub fn reverseGroups(b: *Buffer, comptime group: fn (GlyphInfo, GlyphInfo) bool, merge: bool) void {
        if (b.len == 0) return;
        var start: usize = 0;
        var i: usize = 1;
        while (i < b.len) : (i += 1) {
            if (!group(b.info[i - 1], b.info[i])) {
                if (merge) b.mergeClusters(start, i);
                b.reverseRange(start, i);
                start = i;
            }
        }
        if (merge) b.mergeClusters(start, i);
        b.reverseRange(start, i);
        b.reverse();
    }

    pub fn reverseClusters(b: *Buffer) void {
        b.reverseGroups(sameCluster, false);
    }

    /// 按字素反向；单调、按字符的簇级别顺带把字素合并成簇（按字素的已经在组簇时合并过）
    pub fn reverseGraphemes(b: *Buffer) void {
        b.reverseGroups(graphemeContinues, b.cluster_level == .monotone_characters);
    }

    /// 从 start 开始的一组在哪里结束
    pub fn groupEnd(b: *const Buffer, start: usize, comptime group: fn (GlyphInfo, GlyphInfo) bool) usize {
        var i = start + 1;
        while (i < b.len and group(b.info[i - 1], b.info[i])) i += 1;
        return i;
    }

    pub fn clusterEnd(b: *const Buffer, start: usize) usize {
        return b.groupEnd(start, sameCluster);
    }

    pub fn graphemeEnd(b: *const Buffer, start: usize) usize {
        return b.groupEnd(start, graphemeContinues);
    }

    pub fn sameCluster(a: GlyphInfo, c: GlyphInfo) bool {
        return a.cluster == c.cluster;
    }

    pub fn graphemeContinues(_: GlyphInfo, c: GlyphInfo) bool {
        return c.isContinuation();
    }

    /// [start, end) 稳定插入排序（greater(前, 后) 为真就交换），挪动过的项合并簇；只在定位前用
    pub fn sort(b: *Buffer, start: usize, end: usize, comptime greater: fn (GlyphInfo, GlyphInfo) bool) void {
        std.debug.assert(!b.have_positions);
        var i = start + 1;
        while (i < end) : (i += 1) {
            const item = b.info[i];
            var j = i;
            while (j > start and greater(b.info[j - 1], item)) j -= 1;
            if (i == j) continue;
            b.mergeClusters(j, i + 1);
            std.mem.rotate(GlyphInfo, b.info[j .. i + 1], i - j);
        }
    }

    /// 新的连字编号（1..7 循环）
    pub fn allocateLigId(b: *Buffer) u8 {
        while (true) {
            b.serial +%= 1;
            if (b.serial == 0) b.serial = 1;
            const id = b.serial & 0x07;
            if (id != 0) return id;
        }
    }
};

test "缓冲区：输出区的替换、变长、回退和同步" {
    const t = std.testing;
    var b = Buffer.init(t.allocator);
    defer b.deinit();
    try b.addSlice(&.{ 'a', 'b', 'c', 'd' });
    b.enter();
    defer b.leave();
    b.clearOutput();
    try b.replaceGlyph('A'); // 同一块内存里就地改
    try t.expect(!b.have_separate_output);
    try b.replaceGlyphs(1, 3, &.{ 'x', 'y', 'z' }); // b → xyz，变长，换到独立输出区
    try t.expect(b.have_separate_output);
    try t.expect(try b.moveTo(2)); // 退回两个（y、z 回到输入）
    try t.expectEqual(@as(u32, 'y'), b.cur(0).codepoint);
    b.deleteGlyph(); // 删掉 y，簇还有 z，不动
    try t.expect(try b.sync());
    var got: [5]u32 = undefined;
    for (b.infos(), 0..) |i, k| got[k] = i.codepoint;
    try t.expectEqualSlices(u32, &.{ 'A', 'x', 'z', 'c', 'd' }, got[0..b.len]);
    try t.expectEqualSlices(u32, &.{ 0, 1, 1, 2, 3 }, &.{ b.info[0].cluster, b.info[1].cluster, b.info[2].cluster, b.info[3].cluster, b.info[4].cluster });
}

test "缓冲区：簇合并带上两头同簇的项、不可断开只标最小簇以外的、稳定排序" {
    const t = std.testing;
    var b = Buffer.init(t.allocator);
    defer b.deinit();
    for ([_]u32{ 0, 1, 1, 2, 3 }, 0..) |c, k| try b.addWithCluster(@intCast('a' + k), c);
    b.enter();
    defer b.leave();
    b.mergeClusters(2, 4); // 簇 1、2 合成 1
    try t.expectEqualSlices(u32, &.{ 0, 1, 1, 1, 3 }, &.{ b.info[0].cluster, b.info[1].cluster, b.info[2].cluster, b.info[3].cluster, b.info[4].cluster });
    b.unsafeToBreak(0, 5);
    try t.expectEqual(@as(u32, 0), b.info[0].mask);
    for (b.info[1..5]) |i| try t.expect(i.mask & GlyphFlags.unsafe_to_break != 0);

    var c = Buffer.init(t.allocator);
    defer c.deinit();
    try c.addSlice(&.{ 3, 1, 2, 1 });
    c.enter();
    defer c.leave();
    const greater = struct {
        fn f(x: GlyphInfo, y: GlyphInfo) bool {
            return x.codepoint > y.codepoint;
        }
    }.f;
    c.sort(0, 4, greater);
    var got: [4]u32 = undefined;
    for (c.infos(), 0..) |i, k| got[k] = i.codepoint;
    try t.expectEqualSlices(u32, &.{ 1, 1, 2, 3 }, &got);
    for (c.infos()) |i| try t.expectEqual(@as(u32, 0), i.cluster); // 挪动过的都合并了
}

test "方向：脚本的书写方向" {
    try std.testing.expectEqual(Direction.rtl, Direction.ofScript(tags.tag("Arab")));
    try std.testing.expectEqual(Direction.ltr, Direction.ofScript(tags.tag("Latn")));
    try std.testing.expectEqual(Direction.invalid, Direction.ofScript(tags.tag("Runr")));
}
