//! 分段：把一段文字（UTF-8）切成能各自整形的段——同一段里双向层级、脚本、字体、显示样式都一样。
//! - 双向层级：UAX #9（unicode/bidi.zig），按段落分隔符切段落；
//! - 脚本：Common / Inherited 的字跟着所在的段，成对的括号取开括号那时的脚本（同 ICU 的 UScriptRun，括号栈 32 层）；
//! - 显示样式：按字素簇，跟着 U+FE0F 或默认 Emoji_Presentation、带肤色修饰、表情 ZWJ 序列按表情，跟着 U+FE0E 按文字（UTS #51）；
//! - 字体：按字素簇的基字符在回退链里选（library.zig 的 pick，和 Chrome 一样取第一个有这个字的字体）。
//! 段按逻辑顺序给出；按行重排（L1 / L2）在换行之后做。
const std = @import("std");
const Allocator = std.mem.Allocator;
const unicode = @import("unicode/root.zig");
const bidi = unicode.bidi;
const Graphemes = @import("unicode/grapheme.zig").Graphemes;
const grapheme = @import("unicode/grapheme.zig");
const library = @import("library.zig");

pub const Run = struct {
    /// 字节范围
    start: u32,
    end: u32,
    /// 双向层级（奇数是从右到左）
    level: u8,
    /// 脚本的四字母代码（同 unicode.script）
    script: u32,
    /// 回退链里选中的字体（链里一个能用的都没有时是 null）
    face: ?library.FaceId,
    presentation: library.Presentation,
};

pub const Options = struct {
    direction: bidi.Direction = .auto,
};

const tag = struct {
    fn f(comptime s: *const [4]u8) u32 {
        return std.mem.readInt(u32, s, .big);
    }
}.f;
const common = tag("Zyyy");
const inherited = tag("Zinh");

/// 切分；返回的切片归调用方
pub fn itemize(gpa: Allocator, lib: *library.Library, chain: library.Chain, text: []const u8, options: Options) Allocator.Error![]Run {
    // 码点和它们的字节位置
    var cps: std.ArrayList(u21) = .empty;
    defer cps.deinit(gpa);
    var offsets: std.ArrayList(u32) = .empty;
    defer offsets.deinit(gpa);
    var it: std.unicode.Utf8Iterator = .{ .bytes = text, .i = 0 };
    while (true) {
        const at = it.i;
        const cp = it.nextCodepoint() orelse break;
        try cps.append(gpa, cp);
        try offsets.append(gpa, @intCast(at));
    }
    const n = cps.items.len;
    if (n == 0) return &.{};

    const classes = try gpa.alloc(bidi.Class, n);
    defer gpa.free(classes);
    for (cps.items, classes) |cp, *c| c.* = bidi.class(cp);
    const levels = try gpa.alloc(u8, n);
    defer gpa.free(levels);
    try bidi.resolve(gpa, classes, cps.items, options.direction, levels);

    const scripts = try gpa.alloc(u32, n);
    defer gpa.free(scripts);
    resolveScripts(cps.items, scripts);

    // 按字素簇定字体和显示样式，和前一段属性一样就接上
    var runs: std.ArrayList(Run) = .empty;
    errdefer runs.deinit(gpa);
    var g: Graphemes = .{ .bytes = text };
    var ci: usize = 0;
    while (g.next()) |cluster| {
        const first = ci;
        const start: u32 = @intCast(@intFromPtr(cluster.ptr) - @intFromPtr(text.ptr));
        const end: u32 = start + @as(u32, @intCast(cluster.len));
        while (ci < n and offsets.items[ci] < end) ci += 1;
        const presentation = presentationOf(cps.items[first..ci]);
        const face: ?library.FaceId = if (lib.pick(chain, cps.items[first], presentation)) |p| p.face else null;
        const run: Run = .{ .start = start, .end = end, .level = levels[first], .script = scripts[first], .face = face, .presentation = presentation };
        if (runs.items.len > 0) {
            const last = &runs.items[runs.items.len - 1];
            if (last.level == run.level and last.script == run.script and last.face == run.face and last.presentation == run.presentation) {
                last.end = end;
                continue;
            }
        }
        try runs.append(gpa, run);
    }
    return runs.toOwnedSlice(gpa);
}

/// 一个字素簇按表情还是文字显示（UTS #51 的默认规则）
pub fn presentationOf(cluster: []const u21) library.Presentation {
    for (cluster) |cp| switch (cp) {
        0xFE0F => return .emoji,
        0xFE0E => return .text,
        else => {},
    };
    const base = cluster[0];
    if (unicode.emojiPresentation(base)) return .emoji;
    if (cluster.len > 1 and grapheme.isExtendedPictographic(base)) {
        for (cluster[1..]) |cp| {
            // 肤色修饰、表情 ZWJ 序列、键帽
            if ((cp >= 0x1F3FB and cp <= 0x1F3FF) or cp == 0x200D) return .emoji;
        }
    }
    if (cluster.len > 1 and cluster[cluster.len - 1] == 0x20E3) return .emoji;
    return .text;
}

/// 每个码点所在脚本段的脚本（同 ICU 的 UScriptRun）：Common / Inherited 和任何脚本都算同一个；
/// 段开头的 Common 取后面第一个真正的脚本；闭括号取配对的开括号那时的脚本（括号里换了脚本也能回到外面的）
pub fn resolveScripts(cps: []const u21, out: []u32) void {
    const max_stack = 32;
    const Entry = struct { closer: u21, script: u32 };
    var stack: [max_stack]Entry = undefined;
    var depth: usize = 0;
    // 当前段里压的第一个括号（脚本定下来时把段内压的都改成它）
    var run_stack_start: usize = 0;
    var run_start: usize = 0;
    var run_script = common;
    for (cps, 0..) |cp, i| {
        var sc = unicode.script(cp);
        if (sc == inherited) sc = common;
        const br = bidi.pairedBracket(cp);
        var close_found = false;
        if (br) |b| {
            if (b.open) {
                // 栈满了丢掉最早的
                if (depth == max_stack) {
                    std.mem.copyForwards(Entry, stack[0 .. max_stack - 1], stack[1..max_stack]);
                    depth -= 1;
                    run_stack_start -|= 1;
                }
                stack[depth] = .{ .closer = b.pair, .script = run_script };
                depth += 1;
            } else {
                // 往下找配对的开括号，上面没配上的丢掉
                var d = depth;
                while (d > 0) : (d -= 1) {
                    if (stack[d - 1].closer == cp) break;
                }
                if (d > 0) {
                    depth = d;
                    sc = stack[d - 1].script;
                    close_found = true;
                }
            }
        }
        if (sc == common or run_script == common or sc == run_script) {
            if (run_script == common and sc != common) {
                run_script = sc;
                for (stack[@min(run_stack_start, depth)..depth]) |*e| e.script = sc;
            }
            if (close_found) {
                depth -= 1;
                run_stack_start = @min(run_stack_start, depth);
            }
        } else {
            // 换脚本：结束上一段
            @memset(out[run_start..i], run_script);
            run_start = i;
            run_script = sc;
            run_stack_start = depth;
            if (close_found) {
                depth -= 1;
                run_stack_start = @min(run_stack_start, depth);
            }
        }
    }
    @memset(out[run_start..], run_script);
}

test "脚本分段：空格和标点跟着前后的脚本，括号回到开括号时的脚本" {
    const t = std.testing;
    // "(аб cd) ef"：括号里从西里尔换到拉丁，闭括号取开括号时的西里尔
    const cps = [_]u21{ '(', 0x0430, 0x0431, ' ', 'c', 'd', ')', ' ', 'e', 'f' };
    var out: [cps.len]u32 = undefined;
    resolveScripts(&cps, &out);
    const cyrl = tag("Cyrl");
    const latn = tag("Latn");
    try t.expectEqualSlices(u32, &.{ cyrl, cyrl, cyrl, cyrl, latn, latn, cyrl, cyrl, latn, latn }, &out);
    // 全是 Common
    var out2: [2]u32 = undefined;
    resolveScripts(&.{ '1', ' ' }, &out2);
    try t.expectEqual(common, out2[0]);
}

test "显示样式：默认表情、FE0E / FE0F、肤色修饰" {
    const t = std.testing;
    try t.expectEqual(library.Presentation.emoji, presentationOf(&.{0x1F600}));
    try t.expectEqual(library.Presentation.text, presentationOf(&.{ 0x1F600, 0xFE0E }));
    try t.expectEqual(library.Presentation.text, presentationOf(&.{0x2605})); // ★ 默认文字
    try t.expectEqual(library.Presentation.emoji, presentationOf(&.{ 0x2764, 0xFE0F }));
    try t.expectEqual(library.Presentation.emoji, presentationOf(&.{ 0x270B, 0x1F3FD }));
    try t.expectEqual(library.Presentation.text, presentationOf(&.{'a'}));
}

test "分段：中英混排按字体切、希伯来文单独成从右到左的段、表情走表情字体" {
    const t = std.testing;
    var lib: library.Library = .init(t.allocator, t.io);
    defer lib.deinit();
    const Resolver = struct {
        buf: [260]u8 = undefined,
        pub fn find(r: *@This(), file: []const u8) ?struct { path: []const u8 } {
            const p = std.fmt.bufPrint(&r.buf, "C:\\Windows\\Fonts\\{s}", .{file}) catch return null;
            std.Io.Dir.cwd().access(t.io, p, .{}) catch return null;
            return .{ .path = p };
        }
    };
    var r: Resolver = .{};
    var chain = try lib.addChain(t.allocator, &library.default_ui_chain, &r);
    defer chain.deinit(t.allocator);
    // 希伯来文用转义写（源码里直接写从右到左的字，编辑器里的显示顺序会乱）
    const shalom = "\u{05E9}\u{05DC}\u{05D5}\u{05DD}";
    const s = "Hi 你好 " ++ shalom ++ " 😀";
    const runs = try itemize(t.allocator, &lib, chain, s, .{});
    defer t.allocator.free(runs);
    // 段首尾相接、覆盖整段
    try t.expectEqual(@as(u32, 0), runs[0].start);
    try t.expectEqual(@as(u32, s.len), runs[runs.len - 1].end);
    for (runs[1..], runs[0 .. runs.len - 1]) |b, a| try t.expectEqual(a.end, b.start);
    var saw_rtl = false;
    var saw_emoji = false;
    var saw_hani = false;
    for (runs) |run| {
        const piece = s[run.start..run.end];
        if (std.mem.indexOf(u8, piece, shalom) != null) {
            saw_rtl = true;
            try t.expectEqual(@as(u8, 1), run.level);
            try t.expectEqual(tag("Hebr"), run.script);
        }
        if (std.mem.indexOf(u8, piece, "😀") != null) {
            saw_emoji = true;
            try t.expectEqual(library.Presentation.emoji, run.presentation);
        }
        if (std.mem.indexOf(u8, piece, "你好") != null) {
            saw_hani = true;
            try t.expectEqual(tag("Hani"), run.script);
        }
    }
    try t.expect(saw_rtl and saw_emoji and saw_hani);
}
