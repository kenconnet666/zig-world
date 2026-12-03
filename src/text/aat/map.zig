//! AAT 特性映射，对照 HarfBuzz 的 hb-aat-map.cc 和 hb-aat-layout.cc：
//! 用户的 OpenType 特性按苹果给的对照表换成 AAT 的（特性类型、选择器），字体的 feat 表里有这个类型才算数；
//! 再按特性的簇范围切段，每段对每条 morx 链算出开着的子表标志（链的默认标志，按链里的特性记录开 / 关）。
//! 语言标签类型的特性按 ltag 表和缓冲区的语言匹配。
const std = @import("std");
const Allocator = std.mem.Allocator;
const common = @import("common.zig");
const u16At = common.u16At;
const u32At = common.u32At;
const RangeFlags = common.RangeFlags;
const tag = @import("../shape/tags.zig").tag;
const Tag = @import("../shape/tags.zig").Tag;

const type_letter_case = 3;
const selector_small_caps = 3;
const type_character_alternatives = 17;
const type_lower_case = 37;
const selector_lower_case_small_caps = 1;
const type_language_tag = 39;

/// OpenType 特性 → (AAT 特性类型, 开的选择器, 关的选择器)，按标签排好（数据同 HarfBuzz 的 feature_mappings，苹果提供）
const mappings = [_]struct { Tag, u16, u16, u16 }{
    .{ tag("afrc"), 11, 1, 0 },   .{ tag("c2pc"), 38, 2, 0 },   .{ tag("c2sc"), 38, 1, 0 },   .{ tag("calt"), 36, 0, 1 },
    .{ tag("case"), 33, 0, 1 },   .{ tag("clig"), 1, 18, 19 },  .{ tag("cpsp"), 33, 2, 3 },   .{ tag("cswh"), 36, 4, 5 },
    .{ tag("dlig"), 1, 4, 5 },    .{ tag("expt"), 20, 10, 16 }, .{ tag("frac"), 11, 2, 0 },   .{ tag("fwid"), 22, 1, 7 },
    .{ tag("halt"), 22, 6, 7 },   .{ tag("hist"), 40, 0, 1 },   .{ tag("hkna"), 34, 0, 1 },   .{ tag("hlig"), 1, 20, 21 },
    .{ tag("hngl"), 23, 1, 0 },   .{ tag("hojo"), 20, 12, 16 }, .{ tag("hwid"), 22, 2, 7 },   .{ tag("ital"), 32, 2, 3 },
    .{ tag("jp04"), 20, 11, 16 }, .{ tag("jp78"), 20, 2, 16 },  .{ tag("jp83"), 20, 3, 16 },  .{ tag("jp90"), 20, 4, 16 },
    .{ tag("liga"), 1, 2, 3 },    .{ tag("lnum"), 21, 1, 2 },   .{ tag("mgrk"), 15, 10, 11 }, .{ tag("nlck"), 20, 13, 16 },
    .{ tag("onum"), 21, 0, 2 },   .{ tag("ordn"), 10, 3, 0 },   .{ tag("palt"), 22, 5, 7 },   .{ tag("pcap"), 37, 2, 0 },
    .{ tag("pkna"), 22, 0, 7 },   .{ tag("pnum"), 6, 1, 4 },    .{ tag("pwid"), 22, 0, 7 },   .{ tag("qwid"), 22, 4, 7 },
    .{ tag("rlig"), 1, 0, 1 },    .{ tag("ruby"), 28, 2, 3 },   .{ tag("sinf"), 10, 4, 0 },   .{ tag("smcp"), 37, 1, 0 },
    .{ tag("smpl"), 20, 1, 16 },  .{ tag("ss01"), 35, 2, 3 },   .{ tag("ss02"), 35, 4, 5 },   .{ tag("ss03"), 35, 6, 7 },
    .{ tag("ss04"), 35, 8, 9 },   .{ tag("ss05"), 35, 10, 11 }, .{ tag("ss06"), 35, 12, 13 }, .{ tag("ss07"), 35, 14, 15 },
    .{ tag("ss08"), 35, 16, 17 }, .{ tag("ss09"), 35, 18, 19 }, .{ tag("ss10"), 35, 20, 21 }, .{ tag("ss11"), 35, 22, 23 },
    .{ tag("ss12"), 35, 24, 25 }, .{ tag("ss13"), 35, 26, 27 }, .{ tag("ss14"), 35, 28, 29 }, .{ tag("ss15"), 35, 30, 31 },
    .{ tag("ss16"), 35, 32, 33 }, .{ tag("ss17"), 35, 34, 35 }, .{ tag("ss18"), 35, 36, 37 }, .{ tag("ss19"), 35, 38, 39 },
    .{ tag("ss20"), 35, 40, 41 }, .{ tag("subs"), 10, 2, 0 },   .{ tag("sups"), 10, 1, 0 },   .{ tag("swsh"), 36, 2, 3 },
    .{ tag("titl"), 19, 4, 0 },   .{ tag("tnam"), 20, 14, 16 }, .{ tag("tnum"), 6, 0, 4 },    .{ tag("trad"), 20, 0, 16 },
    .{ tag("twid"), 22, 3, 7 },   .{ tag("unic"), 3, 14, 15 },  .{ tag("valt"), 22, 5, 7 },   .{ tag("vert"), 4, 0, 1 },
    .{ tag("vhal"), 22, 6, 7 },   .{ tag("vkna"), 34, 2, 3 },   .{ tag("vpal"), 22, 5, 7 },   .{ tag("vrt2"), 4, 0, 1 },
    .{ tag("vrtr"), 4, 2, 3 },    .{ tag("zero"), 14, 4, 5 },
};

fn findMapping(t: Tag) ?struct { Tag, u16, u16, u16 } {
    for (mappings) |m| if (m[0] == t) return m;
    return null;
}

/// feat 表里这个特性类型的记录：有没有、是不是互斥的
fn featFeature(feat: []const u8, feature_type: u16) ?struct { exclusive: bool } {
    if (feat.len < 12) return null;
    const n = u16At(feat, 4);
    for (0..n) |i| {
        const at = 12 + i * 12;
        if (u16At(feat, at) == feature_type) return .{ .exclusive = u16At(feat, at + 8) & 0x8000 != 0 };
    }
    return null;
}

/// ltag 第 i 个标签是不是 language 的前缀（到子标签边界），是就返回长度（同 hb_language_matching_prefix）
pub fn ltagMatchingPrefix(ltag: []const u8, i: u32, language: ?[]const u8) ?usize {
    if (ltag.len < 12 or i >= u32At(ltag, 8)) return if (language == null) 0 else null;
    const rec = 12 + @as(usize, i) * 4;
    const off = u16At(ltag, rec);
    const len = u16At(ltag, rec + 2);
    const s = common.from(ltag, off);
    if (len == 0 or s.len == 0 or s[0] == 0) return if (language == null) 0 else null;
    const lang = language orelse return null;
    var l: usize = 0;
    while (l < @min(len, s.len)) : (l += 1) {
        const ch = canon(s[l]) orelse break;
        if (l >= lang.len or canon(lang[l]) != ch) return null;
    }
    return if (l == lang.len or lang[l] == '-' or lang[l] == '_') l else null;
}

/// 同 HarfBuzz 的 canon_map：字母小写、'_' 当 '-'，字母数字和 '-' 以外的字符结束
fn canon(ch: u8) ?u8 {
    if (std.ascii.isAlphanumeric(ch)) return std.ascii.toLower(ch);
    if (ch == '-' or ch == '_') return '-';
    return null;
}

const FeatureInfo = struct {
    type: u16,
    setting: u16,
    exclusive: bool,
    /// 请求的先后（也是在 features 里的序号 + 1）
    seq: u32,

    /// 排序：类型、（非互斥时按开 / 关成对的）设置、后请求的在前
    fn less(_: void, a: FeatureInfo, b: FeatureInfo) bool {
        if (a.type != b.type) return a.type < b.type;
        if (!a.exclusive and (a.setting & ~@as(u16, 1)) != (b.setting & ~@as(u16, 1))) return a.setting < b.setting;
        return a.seq > b.seq;
    }
};

const FeatureRange = struct { info: FeatureInfo, start: u32, end: u32 };

/// 用户特性（和整形接口的 Feature 同形）
pub fn compile(
    gpa: Allocator,
    table: anytype,
    feat: []const u8,
    ltag: []const u8,
    language: ?[]const u8,
    user_features: anytype,
) Allocator.Error![][]RangeFlags {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // 用户特性 → AAT 特性
    var features: std.ArrayList(FeatureRange) = .empty;
    if (feat.len >= 12) for (user_features) |f| {
        if (f.tag == tag("aalt")) {
            if (featFeature(feat, type_character_alternatives) == null) continue;
            try features.append(arena, .{ .info = .{ .type = type_character_alternatives, .setting = @truncate(f.value), .exclusive = true, .seq = @intCast(features.items.len + 1) }, .start = f.start, .end = f.end });
            continue;
        }
        const m = findMapping(f.tag) orelse continue;
        var fe = featFeature(feat, m[1]);
        if (fe == null) {
            // Chain.compileFlags 会退回旧的小型大写写法，所以那时也要看那个类型（harfbuzz#2307）
            if (m[1] == type_lower_case and m[2] == selector_lower_case_small_caps) {
                fe = featFeature(feat, type_letter_case) orelse continue;
            } else continue;
        }
        try features.append(arena, .{ .info = .{ .type = m[1], .setting = if (f.value != 0) m[2] else m[3], .exclusive = fe.?.exclusive, .seq = @intCast(features.items.len + 1) }, .start = f.start, .end = f.end });
    };

    const n_chains = table.chainCount();
    const lists = try arena.alloc(std.ArrayList(RangeFlags), n_chains);
    for (lists) |*l| l.* = .empty;
    var b: Builder(@TypeOf(table)) = .{ .table = table, .ltag = ltag, .language = language, .lists = lists, .arena = arena };

    if (features.items.len == 0) {
        try b.compileRange(&.{}, 0, std.math.maxInt(u32));
    } else {
        // 按开始 / 结束事件扫，记下每段开着的特性
        const Event = struct { index: u32, start: bool, info: FeatureInfo };
        var events: std.ArrayList(Event) = .empty;
        for (features.items) |f| {
            if (f.start == f.end) continue;
            try events.append(arena, .{ .index = f.start, .start = true, .info = f.info });
            try events.append(arena, .{ .index = f.end, .start = false, .info = f.info });
        }
        std.mem.sort(Event, events.items, {}, struct {
            fn lt(_: void, x: Event, y: Event) bool {
                if (x.index != y.index) return x.index < y.index;
                if (x.start != y.start) return !x.start;
                return FeatureInfo.less({}, x.info, y.info);
            }
        }.lt);
        // 最后一个“魔法”事件：index 是最大值
        try events.append(arena, .{ .index = std.math.maxInt(u32), .start = false, .info = .{ .type = 0, .setting = 0, .exclusive = false, .seq = @intCast(features.items.len + 1) } });
        var active: std.ArrayList(FeatureInfo) = .empty;
        var last_index: u32 = 0;
        for (events.items) |ev| {
            if (ev.index != last_index) {
                // 这一段：排序、去重（互斥的每个类型留最后请求的；非互斥的每对开 / 关留一个）
                const current = try arena.dupe(FeatureInfo, active.items);
                std.mem.sort(FeatureInfo, current, {}, FeatureInfo.less);
                var j: usize = 0;
                for (current, 0..) |x, i| {
                    if (i == 0) continue;
                    const y = current[j];
                    if (x.type != y.type or (!x.exclusive and (x.setting & ~@as(u16, 1)) != (y.setting & ~@as(u16, 1)))) {
                        j += 1;
                        current[j] = x;
                    }
                }
                const n = if (current.len > 0) j + 1 else 0;
                try b.compileRange(current[0..n], last_index, ev.index -% 1);
                last_index = ev.index;
                // 去掉在这里结束的
                var k: usize = 0;
                for (active.items) |x| {
                    if (features.items[x.seq - 1].end != last_index) {
                        active.items[k] = x;
                        k += 1;
                    }
                }
                active.shrinkRetainingCapacity(k);
            }
            if (ev.start) try active.append(arena, ev.info);
        }
        for (lists) |*l| if (l.items.len > 0) {
            l.items[l.items.len - 1].cluster_last = std.math.maxInt(u32);
        };
    }

    const out = try gpa.alloc([]RangeFlags, n_chains);
    var done: usize = 0;
    errdefer {
        for (out[0..done]) |x| gpa.free(x);
        gpa.free(out);
    }
    for (lists, 0..) |l, i| {
        out[i] = try gpa.dupe(RangeFlags, l.items);
        done += 1;
    }
    return out;
}

pub fn free(gpa: Allocator, map: [][]RangeFlags) void {
    for (map) |x| gpa.free(x);
    gpa.free(map);
}

/// 按段编译各链的标志（同 HarfBuzz 的 mortmorx::compile_flags / Chain::compile_flags）
fn Builder(comptime T: type) type {
    return struct {
        const Self = @This();
        table: T,
        ltag: []const u8,
        language: ?[]const u8,
        lists: []std.ArrayList(RangeFlags),
        arena: Allocator,

        fn compileRange(b: *Self, current: []const FeatureInfo, first: u32, last: u32) Allocator.Error!void {
            for (b.lists, 0..) |*list, i| {
                const ch = b.table.chain(i) orelse continue;
                const flags = b.chainFlags(ch, current);
                // 和上一段标志一样就延长上一段
                if (list.items.len > 0 and list.items[list.items.len - 1].flags == flags) {
                    list.items[list.items.len - 1].cluster_last = last;
                } else try list.append(b.arena, .{ .flags = flags, .cluster_first = first, .cluster_last = last });
            }
        }

        fn chainFlags(b: *Self, ch: anytype, current: []const FeatureInfo) u32 {
            var flags = ch.defaultFlags();
            for (0..ch.featureCount()) |i| {
                const f = ch.feature(i);
                var t = f.type;
                var s = f.setting;
                while (true) {
                    if (contains(current, t, s)) {
                        flags &= f.disable;
                        flags |= f.enable;
                    } else if (t == type_letter_case and s == selector_small_caps) {
                        // 旧的小型大写写法（harfbuzz#1342）
                        t = type_lower_case;
                        s = selector_lower_case_small_caps;
                        continue;
                    } else if (t == type_language_tag and s != 0 and ltagMatchingPrefix(b.ltag, s - 1, b.language) != null) {
                        flags &= f.disable;
                        flags |= f.enable;
                    }
                    break;
                }
            }
            return flags;
        }

        fn contains(current: []const FeatureInfo, t: u16, s: u16) bool {
            for (current) |x| if (x.type == t and x.setting == s) return true;
            return false;
        }
    };
}
