//! lucide 图标 → src/kit/base/lucide.zig（生成结果进仓库；加图标时在 `names` 里加一行，再 `zig build gen-icons`）。
//!
//! 输入是 lucide 仓库的 icons/*.svg（版本跟 vue-tsx-pro 用的 @lucide/icons 一致，现在是 1.69.0，
//! 本机在 C:\code\refs\lucide-1.69.0）。每个 SVG 的 path / circle / ellipse / rect / line / polyline / polygon
//! 换成 gfx2d.vector.Cmd（移动、直线、三次曲线、闭合）：二次曲线升成三次，圆弧按 SVG 规范 F.6.5 换成圆心参数再切成
//! 不超过 90° 的三次曲线。名字是 vue-tsx-pro 导入的名字转成蛇形（Trash2 → trash_2）；已改名的旧名按 icons/*.json 的 aliases 找。
const std = @import("std");

/// 组件库用到的图标：vue-tsx-pro packages/ui/src 里从 @lucide/icons 导入的全部（2026-12-01 统计，98 个），
/// 写成 lucide 的文件名（短横线）。生成的标识符把短横线换成下划线
const names = [_][]const u8{
    "arrow-down",          "arrow-left",          "arrow-right",       "arrow-up",           "arrow-up-down",   "arrow-up-right",
    "asterisk",            "ban",                 "bell",              "book-open",          "boxes",           "briefcase-business",
    "building",            "calendar-days",       "calendar-range",    "captions",           "check",           "chevron-down",
    "chevron-left",        "chevron-right",       "chevrons-down-up",  "chevrons-right",     "chevrons-up-down", "chevron-up",
    "circle-alert",        "circle-check",        "circle-dashed",     "circle-minus",       "circle-x",        "clipboard-list",
    "clock",               "code",                "columns-3",         "copy",               "dot",             "download",
    "ellipsis",            "ellipsis-vertical",   "eraser",            "eye",                "eye-off",         "file",
    "file-question-mark",  "file-spreadsheet",    "file-text",         "funnel",             "gauge",           "globe",
    "grip-vertical",       "hash",                "house",             "image-down",         "image-off",       "image-plus",
    "inbox",               "info",                "list-filter",       "list-tree",          "loader-circle",   "maximize",
    "menu",                "message-circle",      "minimize",          "minus",              "package",         "panel-left-close",
    "panel-left-open",     "paperclip",           "pause",             "pencil-line",        "pipette",         "plane",
    "play",                "plus",                "refresh-cw",        "rotate-ccw",         "rotate-cw",       "rows-3",
    "scan",                "scroll-text",         "search",            "server-crash",       "settings",        "shield-x",
    "sliders-horizontal",  "star",                "trash-2",           "trending-down",      "trending-up",     "triangle-alert",
    "truck",               "undo-2",              "upload",            "user",               "users-round",     "volume-2",
    "volume-x",            "x",
    // 文档站用的（vue-tsx-pro apps/docs 的外壳和示例里导入的）
    "box",                 "database-zap",        "square-pen",        "type",               "heart",           "share-2",
    "send",                "external-link",       "bold",              "italic",             "underline",       "link",
    "align-left",          "align-center",        "align-right",
};

const V = [2]f64;
const Cmd = union(enum) { move: V, line: V, cubic: [3]V, close };

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) {
        std.debug.print("usage: gen-icons <lucide icons dir> <out.zig>\n", .{});
        return error.BadArgs;
    }
    const dir = try std.Io.Dir.cwd().openDir(io, args[1], .{ .iterate = true });
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    const w = &out.writer;
    try w.writeAll(
        \\//! lucide 图标（ISC 许可，Copyright (c) Lucide Icons and Contributors；上游 https://github.com/lucide-icons/lucide 1.69.0）。
        \\//! 由 tools/gen/icons 生成，不要手改：加图标在生成器的 names 里加一行，再 `zig build gen-icons`。
        \\//! 坐标在 24 × 24 的画布上，按描边画（圆头、圆角连接，线宽默认 2）。
        \\const Vector = @import("ui").Vector;
        \\
        \\
    );
    for (names) |name| {
        const text = try readIcon(io, arena, dir, name);
        var cmds: std.ArrayList(Cmd) = .empty;
        try parseSvg(arena, text, &cmds);
        // 和关键字、原始类型同名的（type）写成 @"type"
        try w.print("pub const {f}: Vector = .{{ .cmds = &.{{", .{std.zig.fmtId(try ident(arena, name))});
        for (cmds.items) |c| switch (c) {
            .move => |p| try w.print(" .{{ .move = .{{ {d}, {d} }} }},", .{ round(p[0]), round(p[1]) }),
            .line => |p| try w.print(" .{{ .line = .{{ {d}, {d} }} }},", .{ round(p[0]), round(p[1]) }),
            .cubic => |q| try w.print(" .{{ .cubic = .{{ .{{ {d}, {d} }}, .{{ {d}, {d} }}, .{{ {d}, {d} }} }} }},", .{ round(q[0][0]), round(q[0][1]), round(q[1][0]), round(q[1][1]), round(q[2][0]), round(q[2][1]) }),
            .close => try w.writeAll(" .close,"),
        };
        try w.writeAll(" } };\n");
    }
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = args[2], .data = out.written() });
    std.debug.print("{d} icons -> {s}\n", .{ names.len, args[2] });
}

/// 保留 4 位小数（去掉 f64 运算的尾巴，生成的文件稳定、可读）
fn round(x: f64) f32 {
    return @floatCast(@round(x * 10000) / 10000);
}

fn ident(a: std.mem.Allocator, name: []const u8) ![]const u8 {
    const s = try a.dupe(u8, name);
    std.mem.replaceScalar(u8, s, '-', '_');
    return s;
}

/// 按文件名读；没有这个文件就在 *.json 的 aliases 里找改了名的
fn readIcon(io: std.Io, a: std.mem.Allocator, dir: std.Io.Dir, name: []const u8) ![]const u8 {
    const file = try std.fmt.allocPrint(a, "{s}.svg", .{name});
    if (dir.readFileAlloc(io, file, a, .limited(1 << 20))) |t| return t else |err| if (err != error.FileNotFound) return err;
    const needle = try std.fmt.allocPrint(a, "\"name\": \"{s}\"", .{name});
    var it = dir.iterate();
    while (try it.next(io)) |e| {
        if (!std.mem.endsWith(u8, e.name, ".json")) continue;
        const json = try dir.readFileAlloc(io, e.name, a, .limited(1 << 20));
        if (std.mem.indexOf(u8, json, needle) == null) continue;
        const svg = try std.fmt.allocPrint(a, "{s}.svg", .{e.name[0 .. e.name.len - 5]});
        return dir.readFileAlloc(io, svg, a, .limited(1 << 20));
    }
    std.debug.print("icon not found: {s}\n", .{name});
    return error.IconNotFound;
}

// ───────────── SVG ─────────────

/// 取元素 `<tag ...>` 里的属性值
fn attr(el: []const u8, name: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, el, i, name)) |at| {
        i = at + name.len;
        // 前面是空白、后面紧跟 ="
        if (at == 0 or !std.ascii.isWhitespace(el[at - 1])) continue;
        if (i + 1 >= el.len or el[i] != '=' or el[i + 1] != '"') continue;
        const end = std.mem.indexOfScalarPos(u8, el, i + 2, '"') orelse return null;
        return el[i + 2 .. end];
    }
    return null;
}

fn num(el: []const u8, name: []const u8) !f64 {
    const s = attr(el, name) orelse return 0;
    return std.fmt.parseFloat(f64, s);
}

fn parseSvg(a: std.mem.Allocator, text: []const u8, out: *std.ArrayList(Cmd)) !void {
    var i: usize = 0;
    while (std.mem.indexOfScalarPos(u8, text, i, '<')) |lt| {
        const gt = std.mem.indexOfScalarPos(u8, text, lt, '>') orelse break;
        i = gt + 1;
        const el = text[lt + 1 .. gt];
        var tag_end: usize = 0;
        while (tag_end < el.len and (std.ascii.isAlphanumeric(el[tag_end]))) tag_end += 1;
        const tag = el[0..tag_end];
        if (std.mem.eql(u8, tag, "path")) {
            try parsePath(a, attr(el, "d") orelse continue, out);
        } else if (std.mem.eql(u8, tag, "circle")) {
            const r = try num(el, "r");
            try ellipse(a, out, try num(el, "cx"), try num(el, "cy"), r, r);
        } else if (std.mem.eql(u8, tag, "ellipse")) {
            try ellipse(a, out, try num(el, "cx"), try num(el, "cy"), try num(el, "rx"), try num(el, "ry"));
        } else if (std.mem.eql(u8, tag, "line")) {
            try out.append(a, .{ .move = .{ try num(el, "x1"), try num(el, "y1") } });
            try out.append(a, .{ .line = .{ try num(el, "x2"), try num(el, "y2") } });
        } else if (std.mem.eql(u8, tag, "polyline") or std.mem.eql(u8, tag, "polygon")) {
            var it = Tokens{ .s = attr(el, "points") orelse continue };
            var first = true;
            while (it.number()) |x| {
                const y = it.number() orelse return error.BadPoints;
                try out.append(a, if (first) .{ .move = .{ x, y } } else .{ .line = .{ x, y } });
                first = false;
            }
            if (tag[4] == 'g') try out.append(a, .close);
        } else if (std.mem.eql(u8, tag, "rect")) {
            try rect(a, out, el);
        }
    }
}

/// 圆 / 椭圆：四段三次曲线，从最右边的点顺时针（y 向下）
fn ellipse(a: std.mem.Allocator, out: *std.ArrayList(Cmd), cx: f64, cy: f64, rx: f64, ry: f64) !void {
    const k = 0.5522847498;
    try out.append(a, .{ .move = .{ cx + rx, cy } });
    try out.append(a, .{ .cubic = .{ .{ cx + rx, cy + ry * k }, .{ cx + rx * k, cy + ry }, .{ cx, cy + ry } } });
    try out.append(a, .{ .cubic = .{ .{ cx - rx * k, cy + ry }, .{ cx - rx, cy + ry * k }, .{ cx - rx, cy } } });
    try out.append(a, .{ .cubic = .{ .{ cx - rx, cy - ry * k }, .{ cx - rx * k, cy - ry }, .{ cx, cy - ry } } });
    try out.append(a, .{ .cubic = .{ .{ cx + rx * k, cy - ry }, .{ cx + rx, cy - ry * k }, .{ cx + rx, cy } } });
    try out.append(a, .close);
}

/// 矩形（可带圆角 rx / ry；只写一个时另一个取同值，同 SVG）
fn rect(a: std.mem.Allocator, out: *std.ArrayList(Cmd), el: []const u8) !void {
    const x = try num(el, "x");
    const y = try num(el, "y");
    const w = try num(el, "width");
    const h = try num(el, "height");
    var rx = try num(el, "rx");
    var ry = try num(el, "ry");
    if (attr(el, "ry") == null) ry = rx;
    if (attr(el, "rx") == null) rx = ry;
    rx = @min(rx, w / 2);
    ry = @min(ry, h / 2);
    if (rx == 0 or ry == 0) {
        try out.appendSlice(a, &.{ .{ .move = .{ x, y } }, .{ .line = .{ x + w, y } }, .{ .line = .{ x + w, y + h } }, .{ .line = .{ x, y + h } }, .close });
        return;
    }
    const kx = rx * 0.5522847498;
    const ky = ry * 0.5522847498;
    try out.append(a, .{ .move = .{ x + rx, y } });
    try out.append(a, .{ .line = .{ x + w - rx, y } });
    try out.append(a, .{ .cubic = .{ .{ x + w - rx + kx, y }, .{ x + w, y + ry - ky }, .{ x + w, y + ry } } });
    try out.append(a, .{ .line = .{ x + w, y + h - ry } });
    try out.append(a, .{ .cubic = .{ .{ x + w, y + h - ry + ky }, .{ x + w - rx + kx, y + h }, .{ x + w - rx, y + h } } });
    try out.append(a, .{ .line = .{ x + rx, y + h } });
    try out.append(a, .{ .cubic = .{ .{ x + rx - kx, y + h }, .{ x, y + h - ry + ky }, .{ x, y + h - ry } } });
    try out.append(a, .{ .line = .{ x, y + ry } });
    try out.append(a, .{ .cubic = .{ .{ x, y + ry - ky }, .{ x + rx - kx, y }, .{ x + rx, y } } });
    try out.append(a, .close);
}

/// 路径数据的记号：命令字母和数字（数字之间可以没有分隔：`.5.5`、`1-2`；圆弧的标志位可以连写 `011`）
const Tokens = struct {
    s: []const u8,
    i: usize = 0,

    fn skip(t: *Tokens) void {
        while (t.i < t.s.len and (std.ascii.isWhitespace(t.s[t.i]) or t.s[t.i] == ',')) t.i += 1;
    }

    fn command(t: *Tokens) ?u8 {
        t.skip();
        if (t.i < t.s.len and std.ascii.isAlphabetic(t.s[t.i])) {
            t.i += 1;
            return t.s[t.i - 1];
        }
        return null;
    }

    fn number(t: *Tokens) ?f64 {
        t.skip();
        const start = t.i;
        if (t.i < t.s.len and (t.s[t.i] == '-' or t.s[t.i] == '+')) t.i += 1;
        var dot = false;
        var digits = false;
        while (t.i < t.s.len) : (t.i += 1) {
            const c = t.s[t.i];
            if (std.ascii.isDigit(c)) {
                digits = true;
            } else if (c == '.' and !dot) {
                dot = true;
            } else if ((c == 'e' or c == 'E') and digits) {
                t.i += 1;
                if (t.i < t.s.len and (t.s[t.i] == '-' or t.s[t.i] == '+')) t.i += 1;
                while (t.i < t.s.len and std.ascii.isDigit(t.s[t.i])) t.i += 1;
                break;
            } else break;
        }
        if (!digits) {
            t.i = start;
            return null;
        }
        return std.fmt.parseFloat(f64, t.s[start..t.i]) catch null;
    }

    /// 圆弧的标志位：一个字符 0 或 1
    fn flag(t: *Tokens) ?bool {
        t.skip();
        if (t.i < t.s.len and (t.s[t.i] == '0' or t.s[t.i] == '1')) {
            t.i += 1;
            return t.s[t.i - 1] == '1';
        }
        return null;
    }
};

fn parsePath(a: std.mem.Allocator, d: []const u8, out: *std.ArrayList(Cmd)) !void {
    var t = Tokens{ .s = d };
    var cur: V = .{ 0, 0 };
    var start: V = .{ 0, 0 };
    // 上一条曲线的第二个控制点（S / T 的反射用）
    var last_ctrl: ?V = null;
    var last_quad: ?V = null;
    var cmd: u8 = 0;
    while (true) {
        if (t.command()) |c| {
            cmd = c;
        } else {
            t.skip();
            if (t.i >= t.s.len) break;
            // 省略命令字母：重复上一个（M 之后的坐标当 L）
            if (cmd == 'M') cmd = 'L';
            if (cmd == 'm') cmd = 'l';
        }
        const rel = std.ascii.isLower(cmd);
        const base: V = if (rel) cur else .{ 0, 0 };
        const R = struct {
            fn pt(tk: *Tokens, b: V) !V {
                const x = tk.number() orelse return error.BadPath;
                const y = tk.number() orelse return error.BadPath;
                return .{ b[0] + x, b[1] + y };
            }
        };
        var ctrl: ?V = null;
        var quad: ?V = null;
        switch (std.ascii.toUpper(cmd)) {
            'M' => {
                cur = try R.pt(&t, base);
                start = cur;
                try out.append(a, .{ .move = cur });
            },
            'L' => {
                cur = try R.pt(&t, base);
                try out.append(a, .{ .line = cur });
            },
            'H' => {
                const x = t.number() orelse return error.BadPath;
                cur[0] = if (rel) cur[0] + x else x;
                try out.append(a, .{ .line = cur });
            },
            'V' => {
                const y = t.number() orelse return error.BadPath;
                cur[1] = if (rel) cur[1] + y else y;
                try out.append(a, .{ .line = cur });
            },
            'C' => {
                const c1 = try R.pt(&t, base);
                const c2 = try R.pt(&t, base);
                const p = try R.pt(&t, base);
                try out.append(a, .{ .cubic = .{ c1, c2, p } });
                ctrl = c2;
                cur = p;
            },
            'S' => {
                const c1: V = if (last_ctrl) |lc| .{ 2 * cur[0] - lc[0], 2 * cur[1] - lc[1] } else cur;
                const c2 = try R.pt(&t, base);
                const p = try R.pt(&t, base);
                try out.append(a, .{ .cubic = .{ c1, c2, p } });
                ctrl = c2;
                cur = p;
            },
            'Q', 'T' => {
                const q: V = if (std.ascii.toUpper(cmd) == 'Q') try R.pt(&t, base) else if (last_quad) |lq| .{ 2 * cur[0] - lq[0], 2 * cur[1] - lq[1] } else cur;
                const p = try R.pt(&t, base);
                // 二次升三次：控制点各取 2/3
                try out.append(a, .{ .cubic = .{ .{ cur[0] + 2.0 / 3.0 * (q[0] - cur[0]), cur[1] + 2.0 / 3.0 * (q[1] - cur[1]) }, .{ p[0] + 2.0 / 3.0 * (q[0] - p[0]), p[1] + 2.0 / 3.0 * (q[1] - p[1]) }, p } });
                quad = q;
                cur = p;
            },
            'A' => {
                const rx = t.number() orelse return error.BadPath;
                const ry = t.number() orelse return error.BadPath;
                const rot = t.number() orelse return error.BadPath;
                const large = t.flag() orelse return error.BadPath;
                const sweep = t.flag() orelse return error.BadPath;
                const p = try R.pt(&t, base);
                try arc(a, out, cur, rx, ry, rot, large, sweep, p);
                cur = p;
            },
            'Z' => {
                try out.append(a, .close);
                cur = start;
            },
            else => return error.BadPath,
        }
        last_ctrl = ctrl;
        last_quad = quad;
    }
}

/// SVG 圆弧（端点参数）→ 三次曲线（SVG 1.1 规范附录 F.6.5 / F.6.6）
fn arc(a: std.mem.Allocator, out: *std.ArrayList(Cmd), p0: V, rx_in: f64, ry_in: f64, rot_deg: f64, large: bool, sweep: bool, p1: V) !void {
    var rx = @abs(rx_in);
    var ry = @abs(ry_in);
    if (rx == 0 or ry == 0 or (p0[0] == p1[0] and p0[1] == p1[1])) {
        try out.append(a, .{ .line = p1 });
        return;
    }
    const phi = rot_deg * std.math.pi / 180;
    const cp = @cos(phi);
    const sp = @sin(phi);
    const dx = (p0[0] - p1[0]) / 2;
    const dy = (p0[1] - p1[1]) / 2;
    const x1 = cp * dx + sp * dy;
    const y1 = -sp * dx + cp * dy;
    // 半径太小时等比放大（F.6.6）
    const lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry);
    if (lambda > 1) {
        rx *= @sqrt(lambda);
        ry *= @sqrt(lambda);
    }
    const num_ = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1;
    const den = rx * rx * y1 * y1 + ry * ry * x1 * x1;
    var coef = @sqrt(@max(0, num_ / den));
    if (large == sweep) coef = -coef;
    const cxp = coef * rx * y1 / ry;
    const cyp = -coef * ry * x1 / rx;
    const cx = cp * cxp - sp * cyp + (p0[0] + p1[0]) / 2;
    const cy = sp * cxp + cp * cyp + (p0[1] + p1[1]) / 2;
    const ang = struct {
        fn f(ux: f64, uy: f64, vx: f64, vy: f64) f64 {
            return std.math.atan2(ux * vy - uy * vx, ux * vx + uy * vy);
        }
    }.f;
    const theta1 = ang(1, 0, (x1 - cxp) / rx, (y1 - cyp) / ry);
    var dtheta = ang((x1 - cxp) / rx, (y1 - cyp) / ry, (-x1 - cxp) / rx, (-y1 - cyp) / ry);
    if (!sweep and dtheta > 0) dtheta -= 2 * std.math.pi;
    if (sweep and dtheta < 0) dtheta += 2 * std.math.pi;
    const n: usize = @intFromFloat(@max(1, @ceil(@abs(dtheta) / (std.math.pi / 2.0) - 1e-9)));
    const step = dtheta / @as(f64, @floatFromInt(n));
    const k = 4.0 / 3.0 * @tan(step / 4);
    const pointAt = struct {
        fn f(c: [2]f64, r: [2]f64, cs: [2]f64, t: f64) [2]f64 {
            const x = r[0] * @cos(t);
            const y = r[1] * @sin(t);
            return .{ c[0] + cs[0] * x - cs[1] * y, c[1] + cs[1] * x + cs[0] * y };
        }
    }.f;
    const derivAt = struct {
        fn f(r: [2]f64, cs: [2]f64, t: f64) [2]f64 {
            const x = -r[0] * @sin(t);
            const y = r[1] * @cos(t);
            return .{ cs[0] * x - cs[1] * y, cs[1] * x + cs[0] * y };
        }
    }.f;
    var t0 = theta1;
    for (0..n) |i| {
        const t1 = if (i + 1 == n) theta1 + dtheta else t0 + step;
        const a0 = pointAt(.{ cx, cy }, .{ rx, ry }, .{ cp, sp }, t0);
        const a1 = if (i + 1 == n) p1 else pointAt(.{ cx, cy }, .{ rx, ry }, .{ cp, sp }, t1);
        const d0 = derivAt(.{ rx, ry }, .{ cp, sp }, t0);
        const d1 = derivAt(.{ rx, ry }, .{ cp, sp }, t1);
        try out.append(a, .{ .cubic = .{ .{ a0[0] + k * d0[0], a0[1] + k * d0[1] }, .{ a1[0] - k * d1[0], a1[1] - k * d1[1] }, a1 } });
        t0 = t1;
    }
}

test "路径：相对命令、省略命令字母、H / V、闭合" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var out: std.ArrayList(Cmd) = .empty;
    try parsePath(arena.allocator(), "m21 21-4.34-4.34M3 6h18v2H3z", &out);
    const c = out.items;
    try std.testing.expectEqual(@as(usize, 7), c.len);
    try std.testing.expectEqual(V{ 16.66, 16.66 }, c[1].line);
    try std.testing.expectEqual(V{ 21, 6 }, c[3].line);
    try std.testing.expectEqual(V{ 21, 8 }, c[4].line);
    try std.testing.expect(c[6] == .close);
}

test "圆弧：半圆切成两段三次曲线，终点准确、中点在圆上" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var out: std.ArrayList(Cmd) = .empty;
    // 从 (2, 12) 到 (22, 12)、半径 10 的上半圆（sweep = 1：y 向下时顺时针，经过 (12, 2)）
    try parsePath(arena.allocator(), "M2 12a10 10 0 0 1 20 0", &out);
    const c = out.items;
    try std.testing.expectEqual(@as(usize, 3), c.len);
    try std.testing.expectEqual(V{ 22, 12 }, c[2].cubic[2]);
    const mid = c[1].cubic[2];
    try std.testing.expectApproxEqAbs(@as(f64, 12), mid[0], 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 2), mid[1], 1e-9);
}
