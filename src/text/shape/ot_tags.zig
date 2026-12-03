//! 脚本和语言 → OpenType 的脚本标签、语言系统标签（同 HarfBuzz 的 hb_ot_tags_from_script_and_language）。
//! 语言按 BCP 47：先看私用子标签 -hbsc-xxxx / -hbot-xxxx（直接指定标签），再看多个子标签的规则（如 zh-hant-hk），
//! 再查两 / 三字母代码的对照表（lang_tags.zig，由 gen-harfbuzz 从 HarfBuzz 的表生成），三字母代码查不到就大写当标签用。
const std = @import("std");
const tags = @import("tags.zig");
const Tag = tags.Tag;
const tag = tags.tag;
const data = @import("lang_tags.zig");

pub const max_tags = 3;

/// 脚本 → 脚本标签（新的印度系标签 dev3 / dev2 在前，再是旧标签）
pub fn scriptTags(script: Tag, out: *[max_tags]Tag) usize {
    if (script == 0) return 0;
    var n: usize = 0;
    const new: Tag = switch (script) {
        tag("Beng") => tag("bng2"),
        tag("Deva") => tag("dev2"),
        tag("Gujr") => tag("gjr2"),
        tag("Guru") => tag("gur2"),
        tag("Knda") => tag("knd2"),
        tag("Mlym") => tag("mlm2"),
        tag("Orya") => tag("ory2"),
        tag("Taml") => tag("tml2"),
        tag("Telu") => tag("tel2"),
        tag("Mymr") => tag("mym2"),
        else => 0,
    };
    if (new != 0) {
        // 缅甸文只有 mym2，没有 mym3
        if (new != tag("mym2")) {
            out[n] = (new & 0xFFFFFF00) | '3';
            n += 1;
        }
        out[n] = new;
        n += 1;
    }
    out[n] = switch (script) {
        tag("Zmth") => tag("math"),
        tag("Hira"), tag("Hrkt") => tag("kana"),
        tag("Laoo") => tag("lao "),
        tag("Yiii") => tag("yi  "),
        tag("Nkoo") => tag("nko "),
        tag("Vaii") => tag("vai "),
        else => script | 0x20000000,
    };
    return n + 1;
}

pub const Result = struct {
    scripts: [max_tags]Tag = undefined,
    script_count: usize = 0,
    languages: [max_tags]Tag = undefined,
    language_count: usize = 0,
};

/// 脚本和语言一起换（语言里的 -hbsc 私用子标签能覆盖脚本标签）
pub fn fromScriptAndLanguage(script: ?Tag, language: ?[]const u8) Result {
    var r: Result = .{};
    var needs_script = true;
    if (language) |raw| {
        var buf: [128]u8 = undefined;
        const n = @min(raw.len, buf.len);
        // 同 hb_language_from_string：小写、'_' 换成 '-'
        for (raw[0..n], buf[0..n]) |ch, *o| o.* = if (ch == '_') '-' else std.ascii.toLower(ch);
        const lang = buf[0..n];
        var limit: usize = lang.len;
        var private: ?[]const u8 = null;
        if (std.mem.startsWith(u8, lang, "x-")) {
            private = lang;
            limit = 0;
        } else {
            var have_limit = false;
            var s: usize = 1;
            while (s < lang.len) : (s += 1) {
                if (lang[s - 1] == '-' and s + 1 < lang.len and lang[s + 1] == '-') {
                    if (lang[s] == 'x') {
                        private = lang[s..];
                        if (!have_limit) limit = s - 1;
                        break;
                    } else if (!have_limit) {
                        limit = s - 1;
                        have_limit = true;
                    }
                }
            }
        }
        if (privateUseTag(private, "-hbsc", false)) |t| {
            r.scripts[0] = t;
            r.script_count = 1;
            needs_script = false;
        }
        if (privateUseTag(private, "-hbot", true)) |t| {
            r.languages[0] = t;
            r.language_count = 1;
        } else if (limit > 0) {
            r.language_count = fromLanguage(lang, limit, &r.languages);
        }
    }
    if (needs_script) r.script_count = scriptTags(script orelse 0, &r.scripts);
    return r;
}

/// 私用子标签里 prefix 后面的标签：-xxxxxxxx 是 8 位十六进制，否则最多 4 个字母数字（按要求大写或小写）
fn privateUseTag(private: ?[]const u8, prefix: []const u8, upper: bool) ?Tag {
    const p = private orelse return null;
    const at = std.mem.indexOf(u8, p, prefix) orelse return null;
    const s = p[at + prefix.len ..];
    var t: Tag = 0;
    if (s.len > 0 and s[0] == '-') {
        if (s.len < 9) return null;
        for (s[1..9]) |ch| t = (t << 4) | (std.fmt.charToDigit(ch, 16) catch return null);
    } else {
        var b: [4]u8 = @splat(' ');
        var i: usize = 0;
        while (i < 4 and i < s.len and std.ascii.isAlphanumeric(s[i])) : (i += 1) b[i] = if (upper) std.ascii.toUpper(s[i]) else std.ascii.toLower(s[i]);
        if (i == 0) return null;
        t = std.mem.readInt(u32, &b, .big);
    }
    // DFLT 的大小写变体换掉（同 HarfBuzz）
    if (t & 0xDFDFDFDF == tag("DFLT")) t ^= ~@as(u32, 0xDFDFDFDF);
    return t;
}

/// 按 hb_tag_from_string：最多取 4 个字符，不足补空格
fn tagFrom(s: []const u8) Tag {
    var b: [4]u8 = @splat(' ');
    for (s[0..@min(s.len, 4)], 0..) |ch, i| b[i] = ch;
    return std.mem.readInt(u32, &b, .big);
}

fn findLang(table: []const data.LangTag, key: Tag) ?usize {
    var lo: usize = 0;
    var hi: usize = table.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const v = table[mid].lang;
        if (key < v) hi = mid else if (key > v) lo = mid + 1 else return mid;
    }
    return null;
}

/// 语言标签 → 语言系统标签（同 hb_ot_tags_from_language）；limit 是私用部分之前的长度
fn fromLanguage(lang_in: []const u8, limit: usize, out: *[max_tags]Tag) usize {
    if (fromComplex(lang_in, limit, out)) |n| return n;
    var lang = lang_in;
    var lim = limit;
    const s = std.mem.indexOfScalar(u8, lang_in, '-');
    // 有扩展语言子标签（zh-yue 这种）就用它
    if (s != null and limit >= 6) {
        const after = lang_in[s.? + 1 ..];
        const extlang_len = std.mem.indexOfScalar(u8, after, '-') orelse after.len;
        if (extlang_len == 3 and after.len > 0 and std.ascii.isAlphabetic(after[0])) {
            lang = after;
            lim = limit - (s.? + 1);
        }
    }
    const first_len = std.mem.indexOfScalar(u8, lang, '-') orelse lim;
    const lang_tag = tagFrom(lang[0..@min(first_len, lang.len)]);
    if (first_len == 2) {
        if (findLang(&data.languages2, lang_tag)) |found| {
            var i = found;
            while (i > 0 and data.languages2[i - 1].lang == lang_tag) i -= 1;
            var n: usize = 0;
            while (n < max_tags and i + n < data.languages2.len and data.languages2[i + n].tag != 0 and data.languages2[i + n].lang == lang_tag) : (n += 1) out[n] = data.languages2[i + n].tag;
            return n;
        }
    } else if (first_len == 3) {
        if (findLang(&data.languages3, lang_tag)) |found| {
            out[0] = data.languages3[found].tag;
            return 1;
        }
        var lo: usize = 0;
        var hi: usize = data.multi3.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            const v = data.multi3[mid].lang;
            if (lang_tag < v) hi = mid else if (lang_tag > v) lo = mid + 1 else {
                const r = data.multi3[mid];
                const n = @min(max_tags, r.count);
                for (0..n) |k| out[k] = data.multi_values[r.offset + k];
                return n;
            }
        }
        if (std.sort.binarySearch(u32, &data.blocked3, lang_tag, struct {
            fn cmp(k: u32, e: u32) std.math.Order {
                return std.math.order(k, e);
            }
        }.cmp) != null) return 0;
        // 当成 ISO 639-3 代码，大写后直接用
        out[0] = lang_tag & ~@as(u32, 0x20202000);
        return 1;
    }
    const s_end = s orelse lang_in.len;
    if (s_end == 3) {
        out[0] = tagFrom(lang_in[0..3]) & ~@as(u32, 0x20202000);
        return 1;
    }
    return 0;
}

/// subtag（带前导 '-'）在 lang[from..limit) 里作为完整子标签出现
fn subtagMatches(lang: []const u8, from: usize, limit: usize, subtag: []const u8) bool {
    if (limit < from or limit - from < subtag.len) return false;
    var i = from;
    while (std.mem.indexOfPos(u8, lang, i, subtag)) |at| {
        if (at >= limit) return false;
        const after = at + subtag.len;
        if (after >= lang.len or !std.ascii.isAlphanumeric(lang[after])) return true;
        i = after;
    }
    return false;
}

/// 多个子标签的规则（同 hb_ot_tags_from_complex_language）
fn fromComplex(lang: []const u8, limit: usize, out: *[max_tags]Tag) ?usize {
    if (lang.len == 0) return null;
    var p: ?usize = null;
    if (limit >= 7) {
        if (std.mem.indexOfScalar(u8, lang, '-')) |dash| {
            if (dash < limit and limit - dash >= 5) p = dash;
        }
    }
    for (data.complex) |r| {
        const ok = switch (r.kind) {
            .subtag => p != null and subtagMatches(lang, p.?, limit, r.a),
            .exact => lang[0] == r.first and std.mem.eql(u8, lang[1..], r.a),
            .prefix => lang[0] == r.first and limit >= 1 + r.a.len and std.mem.startsWith(u8, lang[1..], r.a) and
                (lang.len == 1 + r.a.len or lang[1 + r.a.len] == '-'),
            .prefix_subtag => lang[0] == r.first and std.mem.startsWith(u8, lang[1..], r.a) and subtagMatches(lang, 0, limit, r.b),
        };
        if (!ok) continue;
        const n = @min(max_tags, r.tags.len);
        @memcpy(out[0..n], r.tags[0..n]);
        return n;
    }
    return null;
}

test "语言标签：两 / 三字母、多个子标签、私用子标签、扩展语言" {
    const t = std.testing;
    var r = fromScriptAndLanguage(tag("Latn"), "en");
    try t.expectEqual(tag("ENG "), r.languages[0]);
    r = fromScriptAndLanguage(null, "zh-Hant-HK");
    try t.expectEqual(tag("ZHH "), r.languages[0]);
    r = fromScriptAndLanguage(null, "x-hbotabcd");
    try t.expectEqual(tag("ABCD"), r.languages[0]);
    r = fromScriptAndLanguage(tag("Deva"), "hi-x-hbscfoo");
    try t.expectEqual(@as(usize, 1), r.script_count);
    try t.expectEqual(tag("foo "), r.scripts[0]);
    r = fromScriptAndLanguage(null, "xyz");
    try t.expectEqual(tag("XYZ "), r.languages[0]);
    var out: [max_tags]Tag = undefined;
    try t.expectEqual(@as(usize, 3), scriptTags(tag("Deva"), &out));
    try t.expectEqual(tag("dev3"), out[0]);
}
