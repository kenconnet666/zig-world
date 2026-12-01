//! 和 Chrome 对照：读 Taffy 的 XML 用例（third_party/taffy/fixtures/ 下的 flex、grid、gridflex，期望值是 Chrome 量的），建树、排版、取整，
//! 逐节点比位置和尺寸（误差 0.1 像素，同上游 `tests/xml.rs`）。文字节点按 Ahem 字体量（每个字 10×10，
//! 零宽空格是换行机会），同上游 `tests/common`。
const std = @import("std");
const types = @import("types.zig");
const tree_mod = @import("tree.zig");
const Style = types.Style;
const Size = types.Size;
const AvailableSpace = types.AvailableSpace;
const NodeId = tree_mod.NodeId;

const fixtures_root = "third_party/taffy/fixtures";

// ─── 极简 XML ───

const Element = struct {
    name: []const u8,
    attrs: []const [2][]const u8,
    children: []const *Element,
    text: []const u8,

    fn attr(e: *const Element, key: []const u8) ?[]const u8 {
        for (e.attrs) |a| if (std.mem.eql(u8, a[0], key)) return a[1];
        return null;
    }
    fn child(e: *const Element, name: []const u8) ?*const Element {
        for (e.children) |c| if (std.mem.eql(u8, c.name, name)) return c;
        return null;
    }
};

const Parser = struct {
    a: std.mem.Allocator,
    s: []const u8,
    i: usize = 0,

    fn skipWs(p: *Parser) void {
        while (p.i < p.s.len and std.ascii.isWhitespace(p.s[p.i])) p.i += 1;
    }

    fn element(p: *Parser) !*Element {
        p.skipWs();
        if (p.s[p.i] != '<') return error.BadXml;
        p.i += 1;
        const name_start = p.i;
        while (p.s[p.i] != ' ' and p.s[p.i] != '>' and p.s[p.i] != '/') p.i += 1;
        const name = p.s[name_start..p.i];
        var attrs: std.ArrayList([2][]const u8) = .empty;
        while (true) {
            p.skipWs();
            if (p.s[p.i] == '/') {
                p.i += 2; // "/>"
                const e = try p.a.create(Element);
                e.* = .{ .name = name, .attrs = try attrs.toOwnedSlice(p.a), .children = &.{}, .text = "" };
                return e;
            }
            if (p.s[p.i] == '>') {
                p.i += 1;
                break;
            }
            const k0 = p.i;
            while (p.s[p.i] != '=') p.i += 1;
            const key = p.s[k0..p.i];
            p.i += 2; // ="
            const v0 = p.i;
            while (p.s[p.i] != '"') p.i += 1;
            try attrs.append(p.a, .{ key, p.s[v0..p.i] });
            p.i += 1;
        }
        var children: std.ArrayList(*Element) = .empty;
        var text: []const u8 = "";
        while (true) {
            const t0 = p.i;
            while (p.s[p.i] != '<') p.i += 1;
            const chunk = std.mem.trim(u8, p.s[t0..p.i], " \t\r\n");
            if (chunk.len > 0) text = chunk;
            if (p.s[p.i + 1] == '/') {
                while (p.s[p.i] != '>') p.i += 1;
                p.i += 1;
                break;
            }
            try children.append(p.a, try p.element());
        }
        const e = try p.a.create(Element);
        e.* = .{ .name = name, .attrs = try attrs.toOwnedSlice(p.a), .children = try children.toOwnedSlice(p.a), .text = text };
        return e;
    }
};

// ─── 属性 → 样式 ───

fn num(s: []const u8) f32 {
    return std.fmt.parseFloat(f32, s) catch std.debug.panic("bad number {s}", .{s});
}

fn lengthPercentage(s: []const u8) types.LengthPercentage {
    if (std.mem.endsWith(u8, s, "px")) return .{ .length = num(s[0 .. s.len - 2]) };
    if (std.mem.endsWith(u8, s, "%")) return .{ .percent = num(s[0 .. s.len - 1]) / 100 };
    std.debug.panic("bad length {s}", .{s});
}

fn lpa(s: ?[]const u8, default: types.LengthPercentageAuto) types.LengthPercentageAuto {
    const v = s orelse return default;
    if (std.mem.eql(u8, v, "auto")) return .auto;
    return switch (lengthPercentage(v)) {
        .length => |l| .{ .length = l },
        .percent => |p| .{ .percent = p },
    };
}

fn lp(s: ?[]const u8) types.LengthPercentage {
    return if (s) |v| lengthPercentage(v) else .zero;
}

fn dimension(s: ?[]const u8) types.Dimension {
    const v = s orelse return .auto;
    if (std.mem.eql(u8, v, "auto")) return .auto;
    if (std.mem.eql(u8, v, "min-content")) return .min_content;
    if (std.mem.eql(u8, v, "max-content")) return .max_content;
    if (std.mem.eql(u8, v, "stretch")) return .stretch;
    if (std.mem.eql(u8, v, "content")) return .content;
    if (std.mem.eql(u8, v, "fit-content")) return .{ .fit_content = null };
    if (std.mem.startsWith(u8, v, "fit-content(")) return .{ .fit_content = lengthPercentage(v["fit-content(".len .. v.len - 1]) };
    return switch (lengthPercentage(v)) {
        .length => |l| .{ .length = l },
        .percent => |p| .{ .percent = p },
    };
}

fn keyword(comptime E: type, s: []const u8) E {
    var buf: [32]u8 = undefined;
    const name = buf[0..s.len];
    for (s, 0..) |c, i| name[i] = if (c == '-' or c == ' ') '_' else c;
    return std.meta.stringToEnum(E, name) orelse std.debug.panic("bad {s} value {s}", .{ @typeName(E), s });
}

fn alignment(comptime T: type, comptime K: type, s: []const u8) T {
    if (std.mem.startsWith(u8, s, "safe ")) return .{ .keyword = keyword(K, s[5..]), .safety = .safe };
    if (std.mem.startsWith(u8, s, "unsafe ")) return .{ .keyword = keyword(K, s[7..]), .safety = .unsafe };
    return .{ .keyword = keyword(K, s) };
}

// ─── 网格属性 ───

/// 轨道列表的极简解析器：长度、百分比、fr、auto、min-content、max-content、fit-content()、minmax()、repeat()。
/// 具名网格线（[name]）不支持，用例在 skipReason 里跳过
const TrackParser = struct {
    s: []const u8,
    i: usize = 0,

    fn skipWs(p: *TrackParser) void {
        while (p.i < p.s.len and (p.s[p.i] == ' ' or p.s[p.i] == ',')) p.i += 1;
    }
    fn done(p: *TrackParser) bool {
        p.skipWs();
        return p.i >= p.s.len or p.s[p.i] == ')';
    }
    /// 下一个词（到空白、逗号或括号为止，含左括号）
    fn word(p: *TrackParser) []const u8 {
        p.skipWs();
        const s0 = p.i;
        while (p.i < p.s.len and p.s[p.i] != ' ' and p.s[p.i] != ',' and p.s[p.i] != ')') {
            p.i += 1;
            if (p.s[p.i - 1] == '(') break;
        }
        return p.s[s0..p.i];
    }
    fn close(p: *TrackParser) void {
        p.skipWs();
        std.debug.assert(p.s[p.i] == ')');
        p.i += 1;
    }
    fn minValue(w: []const u8) types.MinTrackSizing {
        if (std.mem.eql(u8, w, "auto")) return .auto;
        if (std.mem.eql(u8, w, "min-content")) return .min_content;
        if (std.mem.eql(u8, w, "max-content")) return .max_content;
        return switch (lengthPercentage(w)) {
            .length => |l| .{ .length = l },
            .percent => |v| .{ .percent = v },
        };
    }
    fn maxValue(w: []const u8) types.MaxTrackSizing {
        if (std.mem.endsWith(u8, w, "fr")) return .{ .fr = num(w[0 .. w.len - 2]) };
        return switch (minValue(w)) {
            .length => |l| .{ .length = l },
            .percent => |v| .{ .percent = v },
            .auto => .auto,
            .min_content => .min_content,
            .max_content => .max_content,
            .length_capped => unreachable,
        };
    }
    fn track(p: *TrackParser) types.TrackSizing {
        const w = p.word();
        if (std.mem.eql(u8, w, "minmax(")) {
            const mn = minValue(p.word());
            const mx = maxValue(p.word());
            p.close();
            return .{ .min = mn, .max = mx };
        }
        if (std.mem.eql(u8, w, "fit-content(")) {
            const v = lengthPercentage(p.word());
            p.close();
            return switch (v) {
                .length => |l| .fitContentPx(l),
                .percent => |x| .fitContentPercent(x),
            };
        }
        if (std.mem.endsWith(u8, w, "fr")) return .fr(num(w[0 .. w.len - 2]));
        // 单个值：min 和 max 相同
        return switch (minValue(w)) {
            .length => |l| .length(l),
            .percent => |v| .percent(v),
            .auto => .auto,
            .min_content => .min_content,
            .max_content => .max_content,
            .length_capped => unreachable,
        };
    }
    fn tracks(p: *TrackParser, a: std.mem.Allocator) ![]const types.TrackSizing {
        var list: std.ArrayList(types.TrackSizing) = .empty;
        while (!p.done()) try list.append(a, p.track());
        return list.items;
    }
    fn template(p: *TrackParser, a: std.mem.Allocator) ![]const types.GridTemplateComponent {
        var list: std.ArrayList(types.GridTemplateComponent) = .empty;
        while (!p.done()) {
            const save = p.i;
            if (std.mem.eql(u8, p.word(), "repeat(")) {
                const c = p.word();
                const count: types.RepetitionCount = if (std.mem.eql(u8, c, "auto-fill")) .auto_fill else if (std.mem.eql(u8, c, "auto-fit")) .auto_fit else .{ .count = std.fmt.parseInt(u16, c, 10) catch unreachable };
                const ts = try p.tracks(a);
                p.close();
                try list.append(a, .{ .repeat = .{ .count = count, .tracks = ts } });
            } else {
                p.i = save;
                try list.append(a, .{ .single = p.track() });
            }
        }
        return list.items;
    }
};

fn parseTemplate(a: std.mem.Allocator, s: []const u8) ![]const types.GridTemplateComponent {
    var p: TrackParser = .{ .s = s };
    return p.template(a);
}
fn parseTracks(a: std.mem.Allocator, s: []const u8) ![]const types.TrackSizing {
    var p: TrackParser = .{ .s = s };
    return p.tracks(a);
}

/// grid-row-start 等：auto、线号（超出 i16 的夹住）、span N
fn gridPlacement(s: ?[]const u8) types.GridPlacement {
    const v = s orelse return .auto;
    if (std.mem.eql(u8, v, "auto")) return .auto;
    if (std.mem.startsWith(u8, v, "span ")) return .{ .span = @intCast(std.math.clamp(std.fmt.parseInt(i32, v[5..], 10) catch unreachable, 1, std.math.maxInt(u16))) };
    return .{ .line = @intCast(std.math.clamp(std.fmt.parseInt(i32, v, 10) catch unreachable, std.math.minInt(i16), std.math.maxInt(i16))) };
}

fn styleOf(a: std.mem.Allocator, e: *const Element) !Style {
    var s: Style = .{};
    if (e.attr("display")) |v| s.display = keyword(types.Display, v);
    if (e.attr("box-sizing")) |v| s.box_sizing = keyword(types.BoxSizing, v);
    if (e.attr("direction")) |v| s.direction = keyword(types.Direction, v);
    if (e.attr("position")) |v| s.position = keyword(types.Position, v);
    if (e.attr("overflow-x")) |v| s.overflow.x = keyword(types.Overflow, v);
    if (e.attr("overflow-y")) |v| s.overflow.y = keyword(types.Overflow, v);
    if (e.attr("scrollbar-width")) |v| s.scrollbar_width = num(v);
    s.size = .{ .width = dimension(e.attr("width")), .height = dimension(e.attr("height")) };
    s.min_size = .{ .width = lpa(e.attr("min-width"), .auto), .height = lpa(e.attr("min-height"), .auto) };
    s.max_size = .{ .width = lpa(e.attr("max-width"), .auto), .height = lpa(e.attr("max-height"), .auto) };
    s.inset = .{ .left = lpa(e.attr("left"), .auto), .right = lpa(e.attr("right"), .auto), .top = lpa(e.attr("top"), .auto), .bottom = lpa(e.attr("bottom"), .auto) };
    s.margin = .{ .left = lpa(e.attr("margin-left"), .zero), .right = lpa(e.attr("margin-right"), .zero), .top = lpa(e.attr("margin-top"), .zero), .bottom = lpa(e.attr("margin-bottom"), .zero) };
    s.padding = .{ .left = lp(e.attr("padding-left")), .right = lp(e.attr("padding-right")), .top = lp(e.attr("padding-top")), .bottom = lp(e.attr("padding-bottom")) };
    s.border = .{ .left = lp(e.attr("border-left")), .right = lp(e.attr("border-right")), .top = lp(e.attr("border-top")), .bottom = lp(e.attr("border-bottom")) };
    s.gap = .{ .width = lp(e.attr("column-gap")), .height = lp(e.attr("row-gap")) };
    if (e.attr("aspect-ratio")) |v| s.aspect_ratio = num(v);
    if (e.attr("align-items")) |v| s.align_items = alignment(types.AlignItems, types.AlignItemsKeyword, v);
    if (e.attr("align-self")) |v| if (!std.mem.eql(u8, v, "auto")) {
        s.align_self = alignment(types.AlignItems, types.AlignItemsKeyword, v);
    };
    if (e.attr("align-content")) |v| s.align_content = alignment(types.AlignContent, types.AlignContentKeyword, v);
    if (e.attr("justify-content")) |v| s.justify_content = alignment(types.AlignContent, types.AlignContentKeyword, v);
    if (e.attr("flex-direction")) |v| s.flex_direction = keyword(types.FlexDirection, v);
    if (e.attr("flex-wrap")) |v| s.flex_wrap = if (std.mem.eql(u8, v, "nowrap")) .no_wrap else keyword(types.FlexWrap, v);
    if (e.attr("flex-grow")) |v| s.flex_grow = num(v);
    if (e.attr("flex-shrink")) |v| s.flex_shrink = num(v);
    s.flex_basis = dimension(e.attr("flex-basis"));
    if (e.attr("grid-template-columns")) |v| s.grid_template_columns = try parseTemplate(a, v);
    if (e.attr("grid-template-rows")) |v| s.grid_template_rows = try parseTemplate(a, v);
    if (e.attr("grid-auto-columns")) |v| s.grid_auto_columns = try parseTracks(a, v);
    if (e.attr("grid-auto-rows")) |v| s.grid_auto_rows = try parseTracks(a, v);
    if (e.attr("grid-auto-flow")) |v| s.grid_auto_flow = keyword(types.GridAutoFlow, v);
    if (e.attr("justify-items")) |v| s.justify_items = alignment(types.AlignItems, types.AlignItemsKeyword, v);
    if (e.attr("justify-self")) |v| if (!std.mem.eql(u8, v, "auto")) {
        s.justify_self = alignment(types.AlignItems, types.AlignItemsKeyword, v);
    };
    s.grid_row = .{ .start = gridPlacement(e.attr("grid-row-start")), .end = gridPlacement(e.attr("grid-row-end")) };
    s.grid_column = .{ .start = gridPlacement(e.attr("grid-column-start")), .end = gridPlacement(e.attr("grid-column-end")) };
    return s;
}

// ─── 测试用的树 ───

const Node = struct {
    style: Style,
    children: []NodeId,
    /// 叶子的 Ahem 文字（null 是没有内容）
    text: ?[]const u8,
    vertical: bool,
    cache: tree_mod.Cache = .{},
    unrounded: types.Layout = .{},
    final: types.Layout = .{},
};

const TestTree = struct {
    nodes: std.ArrayList(Node) = .empty,
    arena: std.mem.Allocator,

    pub fn childCount(t: *TestTree, n: NodeId) usize {
        return t.nodes.items[n].children.len;
    }
    pub fn childAt(t: *TestTree, n: NodeId, i: usize) NodeId {
        return t.nodes.items[n].children[i];
    }
    pub fn style(t: *TestTree, n: NodeId) *const Style {
        return &t.nodes.items[n].style;
    }
    pub fn setUnroundedLayout(t: *TestTree, n: NodeId, l: types.Layout) void {
        t.nodes.items[n].unrounded = l;
    }
    pub fn unroundedLayout(t: *TestTree, n: NodeId) types.Layout {
        return t.nodes.items[n].unrounded;
    }
    pub fn setFinalLayout(t: *TestTree, n: NodeId, l: types.Layout) void {
        t.nodes.items[n].final = l;
    }
    pub fn cache(t: *TestTree, n: NodeId) *tree_mod.Cache {
        return &t.nodes.items[n].cache;
    }
    pub fn allocator(t: *TestTree) std.mem.Allocator {
        return t.arena;
    }
    pub fn computeChildLayout(t: *TestTree, n: NodeId, inputs: types.LayoutInput) tree_mod.Error!types.LayoutOutput {
        return tree_mod.computeCachedLayout(t, n, inputs);
    }
    pub fn measureLeaf(t: *TestTree, n: NodeId, inputs: types.LayoutInput) types.LayoutOutput {
        const node = &t.nodes.items[n];
        var out = tree_mod.computeLeaf(inputs, &node.style, Ahem{ .text = node.text, .vertical = node.vertical });
        // Ahem（10px，行高 1）：每行基线上 8、下 2
        if (node.text != null and !node.vertical) {
            const pad = types.resolveRectOrZero(node.style.padding, inputs.parent_size.width);
            const bor = types.resolveRectOrZero(node.style.border, inputs.parent_size.width);
            const first = pad.top + bor.top + 8;
            out.baselines = .{ .first = first, .last = @max(out.size.height - pad.bottom - bor.bottom - 2, first) };
        }
        return out;
    }
};

/// Ahem 字体的文字：每个字 10×10，零宽空格（U+200B）分开的片段之间可以换行
const Ahem = struct {
    text: ?[]const u8,
    vertical: bool,

    pub fn measure(m: Ahem, known: Size(?f32), available: Size(AvailableSpace)) Size(f32) {
        if (known.width != null and known.height != null) return .{ .width = known.width.?, .height = known.height.? };
        const text = m.text orelse return .{ .width = known.width orelse 0, .height = known.height orelse 0 };
        const zws = "\u{200B}";
        var min_line: usize = 0;
        var max_line: usize = 0;
        var it = std.mem.splitSequence(u8, text, zws);
        while (it.next()) |w| {
            min_line = @max(min_line, w.len);
            max_line += w.len;
        }
        const inline_axis: types.AbsoluteAxis = if (m.vertical) .vertical else .horizontal;
        const block_axis: types.AbsoluteAxis = if (m.vertical) .horizontal else .vertical;
        const fmin: f32 = @floatFromInt(min_line);
        const fmax: f32 = @floatFromInt(max_line);
        const inline_size = @max(known.get(inline_axis) orelse switch (available.get(inline_axis)) {
            .min_content => fmin * 10,
            .max_content => fmax * 10,
            .definite => |v| @min(v, fmax * 10),
        }, fmin * 10);
        const block_size = known.get(block_axis) orelse blk: {
            const per_line: usize = @intFromFloat(@floor(inline_size / 10));
            var lines: usize = 1;
            var current: usize = 0;
            var words = std.mem.splitSequence(u8, text, zws);
            while (words.next()) |w| {
                if (current + w.len > per_line) {
                    if (current > 0) lines += 1;
                    current = w.len;
                } else current += w.len;
            }
            break :blk @as(f32, @floatFromInt(lines)) * 10;
        };
        return if (m.vertical) .{ .width = block_size, .height = inline_size } else .{ .width = inline_size, .height = block_size };
    }
};

fn build(t: *TestTree, e: *const Element) !NodeId {
    const id: NodeId = @intCast(t.nodes.items.len);
    try t.nodes.append(t.arena, .{ .style = try styleOf(t.arena, e), .children = &.{}, .text = null, .vertical = false });
    if (e.children.len > 0) {
        const kids = try t.arena.alloc(NodeId, e.children.len);
        for (e.children, 0..) |c, i| kids[i] = try build(t, c);
        t.nodes.items[id].children = kids;
    } else {
        if (e.text.len > 0) t.nodes.items[id].text = e.text;
        if (e.attr("writing-mode")) |wm| t.nodes.items[id].vertical = std.mem.indexOf(u8, wm, "vertical") != null;
    }
    return id;
}

fn availableOf(s: ?[]const u8) AvailableSpace {
    const v = s orelse return .max_content;
    if (std.mem.eql(u8, v, "max-content")) return .max_content;
    if (std.mem.eql(u8, v, "min-content")) return .min_content;
    return .{ .definite = num(v[0 .. v.len - 2]) };
}

/// 比过滚动尺寸的节点数（报告用）
var scroll_checks: usize = 0;

/// 逐节点比较；不一致时把第一处写进 msg
fn compare(t: *TestTree, n: NodeId, x: *const Element, rounding: bool, path: []const u8, msg: *std.ArrayList(u8), a: std.mem.Allocator) !bool {
    const l = if (rounding) t.nodes.items[n].final else t.nodes.items[n].unrounded;
    const ex = num(x.attr("x").?);
    const ey = num(x.attr("y").?);
    const ew = num(x.attr("width").?);
    const eh = num(x.attr("height").?);
    if (@abs(l.location.x - ex) >= 0.1 or @abs(l.location.y - ey) >= 0.1 or @abs(l.size.width - ew) >= 0.1 or @abs(l.size.height - eh) >= 0.1) {
        try msg.print(a, "{s}: expected x{d} y{d} w{d} h{d}, got x{d} y{d} w{d} h{d}", .{ path, ex, ey, ew, eh, l.location.x, l.location.y, l.size.width, l.size.height });
        return false;
    }
    // 有滚动尺寸期望值的也比（能滚多远）
    if (x.attr("scroll_width")) |sw| if (x.attr("scroll_height")) |sh| {
        scroll_checks += 1;
        if (@abs(l.scrollWidth() - num(sw)) >= 0.1 or @abs(l.scrollHeight() - num(sh)) >= 0.1) {
            try msg.print(a, "{s}: expected scroll {s}x{s}, got {d}x{d}", .{ path, sw, sh, l.scrollWidth(), l.scrollHeight() });
            return false;
        }
    };
    const kids = t.nodes.items[n].children;
    if (kids.len != x.children.len) return error.ShapeMismatch;
    for (kids, x.children, 0..) |k, xc, i| {
        const sub = try std.fmt.allocPrint(a, "{s}/{d}", .{ path, i });
        if (!try compare(t, k, xc, rounding, sub, msg, a)) return false;
    }
    return true;
}

/// 用不到的用例：块布局、flex-wrap: balance / flex-line-count、具名网格线和区域没有实现；
/// 有节点没写 position（Taffy 里是 static）的：我们的绝对定位包含块总是父节点（见 flex.zig 开头）
fn skipReason(src: []const u8) ?[]const u8 {
    const input = src[std.mem.indexOf(u8, src, "<input>").?..std.mem.indexOf(u8, src, "</input>").?];
    var lines = std.mem.splitScalar(u8, input, '\n');
    while (lines.next()) |line| {
        const tag = std.mem.trimStart(u8, line, " ");
        if ((std.mem.startsWith(u8, tag, "<div") or std.mem.startsWith(u8, tag, "<text")) and std.mem.indexOf(u8, tag, "position=") == null) return "static position";
    }
    if (std.mem.indexOf(u8, src, "display=\"block\"") != null) return "block layout";
    if (namedGridLines(input)) return "named grid lines";
    if (std.mem.indexOf(u8, src, "flex-line-count") != null or std.mem.indexOf(u8, src, "balance") != null) return "flex-wrap: balance";
    return null;
}

/// 用了具名网格线：轨道列表里有 [name]，或放置属性的值不是 auto / 数字 / span 数字
fn namedGridLines(input: []const u8) bool {
    if (std.mem.indexOf(u8, input, "grid-template-areas") != null) return true;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, input, i, "grid-")) |k| {
        i = k + 5;
        const eq = std.mem.indexOfScalarPos(u8, input, k, '=') orelse break;
        const name = input[k..eq];
        if (std.mem.indexOfScalar(u8, name, ' ') != null) continue;
        const v0 = eq + 2;
        const v1 = std.mem.indexOfScalarPos(u8, input, v0, '"') orelse break;
        const v = input[v0..v1];
        if (std.mem.startsWith(u8, name, "grid-template")) {
            if (std.mem.indexOfScalar(u8, v, '[') != null) return true;
        } else if (std.mem.endsWith(u8, name, "-start") or std.mem.endsWith(u8, name, "-end")) {
            const rest = if (std.mem.startsWith(u8, v, "span ")) v[5..] else v;
            if (!std.mem.eql(u8, rest, "auto") and (std.fmt.parseInt(i32, rest, 10) catch null) == null) return true;
        }
    }
    return false;
}

/// 跑一个用例：返回 null 是通过，否则是失败说明
fn runOne(a: std.mem.Allocator, src: []const u8) !?[]const u8 {
    var p: Parser = .{ .a = a, .s = src };
    const root_el = try p.element();
    const viewport = root_el.child("viewport").?;
    const input = root_el.child("input").?;
    const expect = root_el.child("expectations").?;
    const rounding = !std.mem.eql(u8, root_el.attr("use-rounding") orelse "true", "false");

    var t: TestTree = .{ .arena = a };
    const root = try build(&t, input.children[0]);
    try tree_mod.computeRootLayout(&t, root, .{ .width = availableOf(viewport.attr("width")), .height = availableOf(viewport.attr("height")) });
    if (rounding) tree_mod.roundLayout(&t, root);
    var msg: std.ArrayList(u8) = .empty;
    if (try compare(&t, root, expect.children[0], rounding, "root", &msg, a)) return null;
    return msg.items;
}

test "和 Chrome 对照：Taffy 的弹性盒用例" {
    try runFixtures("flex", 2572, 188);
}

test "和 Chrome 对照：Taffy 的网格用例" {
    try runFixtures("grid", 2292, 76);
}

test "和 Chrome 对照：Taffy 的网格套弹性盒用例" {
    try runFixtures("gridflex", 44, 0);
}

/// 跑一个目录的全部用例。通过和跳过的个数也锁住：跳过的少了说明新支持了一类用例，改调用处的数字
fn runFixtures(comptime sub: []const u8, expect_passed: usize, expect_skipped: usize) !void {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var dir = std.Io.Dir.cwd().openDir(io, fixtures_root ++ "/" ++ sub, .{ .iterate = true }) catch return error.SkipZigTest;
    defer dir.close(io);

    var names: std.ArrayList([]const u8) = .empty;
    defer {
        for (names.items) |n| gpa.free(n);
        names.deinit(gpa);
    }
    var it = dir.iterate();
    while (try it.next(io)) |entry| if (std.mem.endsWith(u8, entry.name, ".xml")) try names.append(gpa, try gpa.dupe(u8, entry.name));
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);

    var passed: usize = 0;
    var skipped: usize = 0;
    var skip_counts: std.StringArrayHashMapUnmanaged(usize) = .empty;
    defer skip_counts.deinit(gpa);
    var failed: usize = 0;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    for (names.items) |name| {
        _ = arena_state.reset(.retain_capacity);
        const a = arena_state.allocator();
        const src = try dir.readFileAlloc(io, name, a, .limited(1 << 20));
        if (skipReason(src)) |why| {
            skipped += 1;
            const e = try skip_counts.getOrPutValue(gpa, why, 0);
            e.value_ptr.* += 1;
            continue;
        }
        if (try runOne(a, src)) |why| {
            failed += 1;
            if (failed <= 40) std.debug.print("FAIL {s}: {s}\n", .{ name, why });
        } else passed += 1;
    }
    if (failed > 0) {
        std.debug.print("taffy " ++ sub ++ " fixtures: {d} passed, {d} failed, {d} skipped (of {d}); scroll sizes checked on {d} nodes\n", .{ passed, failed, skipped, names.items.len, scroll_checks });
        for (skip_counts.keys(), skip_counts.values()) |k, v| std.debug.print("  skipped {d}: {s}\n", .{ v, k });
    }
    if (passed != expect_passed or skipped != expect_skipped) {
        std.debug.print("taffy " ++ sub ++ " fixtures: {d} passed, {d} skipped\n", .{ passed, skipped });
        for (skip_counts.keys(), skip_counts.values()) |k, v| std.debug.print("  skipped {d}: {s}\n", .{ v, k });
    }
    try std.testing.expectEqual(0, failed);
    try std.testing.expectEqual(expect_passed, passed);
    try std.testing.expectEqual(expect_skipped, skipped);
}
