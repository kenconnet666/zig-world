//! 终端屏幕模拟（VT100 / xterm 的常用子集）：喂进程序输出的字节，得到“屏幕上现在显示什么”——各行文字、光标、
//! 备用屏幕、滚出屏幕的行。只管文字，不记颜色和字体（SGR 吃掉）；够 shell、提示符、向导和全屏程序（vim、less、TUI）用。
//! 解析按 DEC 终端的解析器状态机（vt100.net/emu/dec_ansi_parser；对照过 libvaxis 的 widgets/terminal/Parser.zig，自己写的）。
//! 程序问光标位置（`ESC [ 6 n`）、设备属性（`ESC [ c`）时的回答攒在 `replies`，由伪终端那层写回给程序。
//! 不是线程安全的：伪终端那层加锁。
const std = @import("std");
const Allocator = std.mem.Allocator;

/// 等宽格子里一个码点占几格：东亚宽字符（中日韩、全角、emoji）两格，组合符号和零宽字符零格，其余一格（wcwidth 的粗分）
pub fn cellWidth(cp: u21) u2 {
    if (cp == 0x200B or cp == 0x200C or cp == 0x200D or cp == 0x2060 or cp == 0xFEFF) return 0;
    if ((cp >= 0x0300 and cp <= 0x036F) or (cp >= 0x1AB0 and cp <= 0x1AFF) or (cp >= 0x1DC0 and cp <= 0x1DFF) or
        (cp >= 0x20D0 and cp <= 0x20FF) or (cp >= 0xFE00 and cp <= 0xFE0F) or (cp >= 0xFE20 and cp <= 0xFE2F)) return 0;
    const wide = (cp >= 0x1100 and cp <= 0x115F) or (cp >= 0x2E80 and cp <= 0xA4CF and cp != 0x303F) or (cp >= 0xAC00 and cp <= 0xD7A3) or
        (cp >= 0xF900 and cp <= 0xFAFF) or (cp >= 0xFE30 and cp <= 0xFE4F) or (cp >= 0xFF00 and cp <= 0xFF60) or (cp >= 0xFFE0 and cp <= 0xFFE6) or
        (cp >= 0x1F300 and cp <= 0x1FAFF) or (cp >= 0x20000 and cp <= 0x3FFFD);
    return if (wide) 2 else 1;
}

/// 一格：码点；宽字符的后一半是 0
const Cell = u21;
const blank: Cell = ' ';
const tail: Cell = 0;

const State = enum { ground, escape, escape_intermediate, csi, osc, osc_esc, ignore_string, ignore_string_esc };

pub const Pos = struct { row: u16 = 0, col: u16 = 0 };

pub const Screen = struct {
    gpa: Allocator,
    cols: u16,
    rows: u16,
    primary: []Cell,
    alternate: []Cell,
    alt_active: bool = false,
    cursor: Pos = .{},
    /// 写到最后一列后先不换行，下一个字到了才换（同 xterm）
    pending_wrap: bool = false,
    saved: Pos = .{},
    saved_alt: Pos = .{},
    /// 滚动区域（含两端）
    top: u16 = 0,
    bottom: u16,
    app_cursor: bool = false,
    autowrap: bool = true,
    origin: bool = false,
    insert: bool = false,
    /// 主屏幕滚出去的行（去掉行尾空白，旧的在前），最多 scrollback_max 行；取走后清空
    scrollback: std.ArrayList([]u8) = .empty,
    scrollback_max: usize = 5000,
    /// 超出上限丢掉的行数（取走时报给调用方）
    dropped: usize = 0,
    /// 要回给程序的字节（光标位置、设备属性的回答）
    replies: std.ArrayList(u8) = .empty,

    state: State = .ground,
    params: [16]u16 = @splat(0),
    nparams: u8 = 0,
    param_started: bool = false,
    private: u8 = 0,
    intermediate: u8 = 0,
    utf8: [4]u8 = undefined,
    utf8_len: u3 = 0,
    utf8_need: u3 = 0,

    pub fn init(gpa: Allocator, cols: u16, rows: u16) Allocator.Error!Screen {
        const c = @max(cols, 1);
        const r = @max(rows, 1);
        const p = try gpa.alloc(Cell, @as(usize, c) * r);
        errdefer gpa.free(p);
        const alt = try gpa.alloc(Cell, @as(usize, c) * r);
        @memset(p, blank);
        @memset(alt, blank);
        return .{ .gpa = gpa, .cols = c, .rows = r, .primary = p, .alternate = alt, .bottom = r - 1 };
    }

    pub fn deinit(s: *Screen) void {
        s.gpa.free(s.primary);
        s.gpa.free(s.alternate);
        for (s.scrollback.items) |l| s.gpa.free(l);
        s.scrollback.deinit(s.gpa);
        s.replies.deinit(s.gpa);
    }

    fn cells(s: *Screen) []Cell {
        return if (s.alt_active) s.alternate else s.primary;
    }

    fn row(s: *Screen, r: u16) []Cell {
        const start = @as(usize, r) * s.cols;
        return s.cells()[start .. start + s.cols];
    }

    // ───────────── 读 ─────────────

    /// 一行的文字（UTF-8，去掉行尾空白；在 a 里）
    pub fn lineText(s: *Screen, a: Allocator, r: u16) Allocator.Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (s.row(r)) |c| {
            if (c == tail) continue;
            var buf: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(c, &buf) catch 1;
            try out.appendSlice(a, buf[0..n]);
        }
        return std.mem.trimEnd(u8, out.items, " ");
    }

    /// 可见的各行（去掉行尾空白和末尾的空行）
    pub fn lines(s: *Screen, a: Allocator) Allocator.Error![]const []const u8 {
        const out = try a.alloc([]const u8, s.rows);
        for (out, 0..) |*l, r| l.* = try s.lineText(a, @intCast(r));
        var n: usize = out.len;
        while (n > 0 and out[n - 1].len == 0) n -= 1;
        return out[0..n];
    }

    /// 给“等到屏幕上出现某段文字”匹配用：一行一行；光标那一行补空格到光标处——提示符都停在光标前，
    /// `> $`、`\? $` 这种带尾随空格的写法才对得上（行尾空白平时是去掉的）
    pub fn matchText(s: *Screen, a: Allocator) Allocator.Error![]u8 {
        var out: std.ArrayList(u8) = .empty;
        for (0..s.rows) |r| {
            if (r > 0) try out.append(a, '\n');
            const text = try s.lineText(a, @intCast(r));
            try out.appendSlice(a, text);
            if (r == s.cursor.row) {
                const have = std.unicode.utf8CountCodepoints(text) catch text.len;
                if (have < s.cursor.col) try out.appendNTimes(a, ' ', s.cursor.col - have);
            }
        }
        return out.items;
    }

    pub const Scrolled = struct { lines: []const []const u8, skipped: usize };

    /// 取走上次以来滚出屏幕的行：最近的 limit 行（在 a 里），更早的只报个数；之后清空
    pub fn takeScrolled(s: *Screen, a: Allocator, limit: usize) Allocator.Error!Scrolled {
        const n = s.scrollback.items.len;
        const take = @min(n, limit);
        const out = try a.alloc([]const u8, take);
        for (out, s.scrollback.items[n - take ..]) |*o, l| o.* = try a.dupe(u8, l);
        const skipped = n - take + s.dropped;
        for (s.scrollback.items) |l| s.gpa.free(l);
        s.scrollback.clearRetainingCapacity();
        s.dropped = 0;
        return .{ .lines = out, .skipped = skipped };
    }

    // ───────────── 写 ─────────────

    /// 喂一段程序输出
    pub fn feed(s: *Screen, bytes: []const u8) Allocator.Error!void {
        for (bytes) |b| try s.byte(b);
    }

    fn byte(s: *Screen, b: u8) Allocator.Error!void {
        // 多字节的 UTF-8：攒齐了再处理（只在正文里有意义，别的状态里当普通字节吃掉）
        if (s.utf8_need > 0) {
            if (b & 0xC0 == 0x80) {
                s.utf8[s.utf8_len] = b;
                s.utf8_len += 1;
                if (s.utf8_len == s.utf8_need) {
                    s.utf8_need = 0;
                    const cp = std.unicode.utf8Decode(s.utf8[0..s.utf8_len]) catch 0xFFFD;
                    if (s.state == .ground) s.print(cp);
                }
                return;
            }
            // 半个字符后面跟了别的：丢掉半个字
            s.utf8_need = 0;
            if (s.state == .ground) s.print(0xFFFD);
        }
        if (b >= 0x80) {
            const n = std.unicode.utf8ByteSequenceLength(b) catch {
                if (s.state == .ground) s.print(0xFFFD);
                return;
            };
            s.utf8[0] = b;
            s.utf8_len = 1;
            s.utf8_need = @intCast(n);
            return;
        }
        // 任何状态下：CAN / SUB 取消序列，ESC 开始新序列（字符串里的 ESC 看是不是 ST）
        switch (b) {
            0x18, 0x1A => {
                s.state = .ground;
                return;
            },
            0x1B => {
                s.state = switch (s.state) {
                    .osc => .osc_esc,
                    .ignore_string => .ignore_string_esc,
                    else => .escape,
                };
                s.intermediate = 0;
                return;
            },
            else => {},
        }
        switch (s.state) {
            .ground => if (b < 0x20) s.control(b) else if (b != 0x7F) s.print(b),
            .escape => {
                if (b < 0x20) return s.control(b);
                switch (b) {
                    '[' => {
                        s.state = .csi;
                        s.params = @splat(0);
                        s.nparams = 0;
                        s.param_started = false;
                        s.private = 0;
                        s.intermediate = 0;
                    },
                    ']' => s.state = .osc,
                    'P', 'X', '^', '_' => s.state = .ignore_string,
                    0x20...0x2F => {
                        s.intermediate = b;
                        s.state = .escape_intermediate;
                    },
                    else => {
                        s.state = .ground;
                        s.escDispatch(b);
                    },
                }
            },
            .escape_intermediate => {
                if (b < 0x20) return s.control(b);
                // 字符集选择（ESC ( B）之类：吃掉
                if (b >= 0x30) s.state = .ground;
            },
            .csi => {
                if (b < 0x20) return s.control(b);
                switch (b) {
                    '0'...'9' => {
                        if (s.nparams == 0) s.nparams = 1;
                        const p = &s.params[s.nparams - 1];
                        p.* = p.* *| 10 +| (b - '0');
                        s.param_started = true;
                    },
                    ';', ':' => {
                        if (s.nparams == 0) s.nparams = 1;
                        if (s.nparams < s.params.len) s.nparams += 1;
                    },
                    '<'...'?' => s.private = b,
                    0x20...0x2F => s.intermediate = b,
                    0x40...0x7E => {
                        s.state = .ground;
                        try s.csiDispatch(b);
                    },
                    else => {},
                }
            },
            .osc => if (b == 0x07) {
                s.state = .ground;
            },
            .osc_esc, .ignore_string_esc => {
                // ESC \ 是字符串结束；别的字符：字符串被打断，按新的转义序列处理
                if (b == '\\') {
                    s.state = .ground;
                } else {
                    s.state = .escape;
                    try s.byte(b);
                }
            },
            .ignore_string => {},
        }
    }

    fn control(s: *Screen, b: u8) void {
        switch (b) {
            0x08 => {
                if (s.cursor.col > 0) s.cursor.col -= 1;
                s.pending_wrap = false;
            },
            0x09 => s.tabForward(1),
            0x0A, 0x0B, 0x0C => s.linefeed(),
            0x0D => {
                s.cursor.col = 0;
                s.pending_wrap = false;
            },
            else => {},
        }
    }

    fn print(s: *Screen, cp: u21) void {
        const w = cellWidth(cp);
        if (w == 0) return;
        if (s.pending_wrap) {
            s.pending_wrap = false;
            if (s.autowrap) {
                s.cursor.col = 0;
                s.linefeed();
            }
        }
        // 宽字符放不下最后一列：先换行
        if (w == 2 and s.cursor.col + 1 >= s.cols) {
            if (!s.autowrap or s.cols < 2) return;
            s.clearCell(s.cursor.row, s.cursor.col);
            s.cursor.col = 0;
            s.linefeed();
        }
        const r = s.row(s.cursor.row);
        if (s.insert) {
            const c = s.cursor.col;
            std.mem.copyBackwards(Cell, r[c + w ..], r[c .. r.len - w]);
        }
        s.clearCell(s.cursor.row, s.cursor.col);
        if (w == 2) s.clearCell(s.cursor.row, s.cursor.col + 1);
        r[s.cursor.col] = cp;
        if (w == 2) r[s.cursor.col + 1] = tail;
        if (s.cursor.col + w >= s.cols) {
            s.cursor.col = s.cols - 1;
            s.pending_wrap = s.autowrap;
        } else s.cursor.col += w;
    }

    /// 要覆盖一格前，把被拆开的宽字符的另一半清掉
    fn clearCell(s: *Screen, r: u16, c: u16) void {
        const line = s.row(r);
        if (line[c] == tail and c > 0) line[c - 1] = blank;
        if (c + 1 < s.cols and line[c + 1] == tail) line[c + 1] = blank;
        line[c] = blank;
    }

    fn tabForward(s: *Screen, n: u16) void {
        var i: u16 = 0;
        while (i < n) : (i += 1) s.cursor.col = @min(s.cols - 1, (s.cursor.col / 8 + 1) * 8);
        s.pending_wrap = false;
    }

    fn linefeed(s: *Screen) void {
        s.pending_wrap = false;
        if (s.cursor.row == s.bottom) s.scrollUp(1) else if (s.cursor.row + 1 < s.rows) s.cursor.row += 1;
    }

    fn reverseIndex(s: *Screen) void {
        s.pending_wrap = false;
        if (s.cursor.row == s.top) s.scrollDown(1) else if (s.cursor.row > 0) s.cursor.row -= 1;
    }

    /// 滚动区域往上滚 n 行（底下补空行）；主屏幕整屏滚时，滚出去的行进滚动缓冲
    fn scrollUp(s: *Screen, n: u16) void {
        const k = @min(n, s.bottom - s.top + 1);
        if (s.top == 0 and !s.alt_active) {
            var i: u16 = 0;
            while (i < k) : (i += 1) s.pushScrollback(i);
        }
        s.moveRows(s.top + k, s.top, s.bottom - s.top + 1 - k);
        s.clearRows(s.bottom + 1 - k, k);
    }

    fn scrollDown(s: *Screen, n: u16) void {
        const k = @min(n, s.bottom - s.top + 1);
        s.moveRows(s.top, s.top + k, s.bottom - s.top + 1 - k);
        s.clearRows(s.top, k);
    }

    fn pushScrollback(s: *Screen, r: u16) void {
        var tmp: std.heap.ArenaAllocator = .init(s.gpa);
        defer tmp.deinit();
        const text = s.lineText(tmp.allocator(), r) catch return;
        const copy = s.gpa.dupe(u8, text) catch return;
        if (s.scrollback.items.len >= s.scrollback_max) {
            s.gpa.free(s.scrollback.orderedRemove(0));
            s.dropped += 1;
        }
        s.scrollback.append(s.gpa, copy) catch s.gpa.free(copy);
    }

    fn moveRows(s: *Screen, from: u16, to: u16, count: u16) void {
        if (count == 0) return;
        const c = s.cells();
        const w: usize = s.cols;
        @memmove(c[@as(usize, to) * w ..][0 .. @as(usize, count) * w], c[@as(usize, from) * w ..][0 .. @as(usize, count) * w]);
    }

    fn clearRows(s: *Screen, from: u16, count: u16) void {
        const w: usize = s.cols;
        @memset(s.cells()[@as(usize, from) * w ..][0 .. @as(usize, count) * w], blank);
    }

    fn param(s: *Screen, i: usize, default: u16) u16 {
        if (i >= s.nparams or s.params[i] == 0) return default;
        return s.params[i];
    }

    fn setCursor(s: *Screen, r: u16, c: u16) void {
        const lo: u16 = if (s.origin) s.top else 0;
        const hi: u16 = if (s.origin) s.bottom else s.rows - 1;
        s.cursor.row = std.math.clamp(r +| lo, lo, hi);
        s.cursor.col = @min(c, s.cols - 1);
        s.pending_wrap = false;
    }

    fn escDispatch(s: *Screen, b: u8) void {
        switch (b) {
            '7' => s.saveCursor(),
            '8' => s.restoreCursor(),
            'D' => s.linefeed(),
            'E' => {
                s.cursor.col = 0;
                s.linefeed();
            },
            'M' => s.reverseIndex(),
            'c' => s.reset(),
            else => {},
        }
    }

    fn saveCursor(s: *Screen) void {
        if (s.alt_active) s.saved_alt = s.cursor else s.saved = s.cursor;
    }

    fn restoreCursor(s: *Screen) void {
        s.cursor = if (s.alt_active) s.saved_alt else s.saved;
        s.cursor.row = @min(s.cursor.row, s.rows - 1);
        s.cursor.col = @min(s.cursor.col, s.cols - 1);
        s.pending_wrap = false;
    }

    fn reset(s: *Screen) void {
        s.alt_active = false;
        @memset(s.primary, blank);
        @memset(s.alternate, blank);
        s.cursor = .{};
        s.pending_wrap = false;
        s.top = 0;
        s.bottom = s.rows - 1;
        s.app_cursor = false;
        s.autowrap = true;
        s.origin = false;
        s.insert = false;
    }

    fn eraseInRow(s: *Screen, r: u16, from: u16, to: u16) void {
        if (from >= to) return;
        if (from > 0) s.clearCell(r, from);
        if (to < s.cols) s.clearCell(r, to - 1);
        @memset(s.row(r)[from..to], blank);
    }

    fn csiDispatch(s: *Screen, final: u8) Allocator.Error!void {
        const cur = s.cursor;
        if (s.private == '?') {
            if (final == 'h' or final == 'l') {
                const on = final == 'h';
                for (0..@max(s.nparams, 1)) |i| s.privateMode(s.params[i], on);
            }
            return;
        }
        if (s.private != 0 or s.intermediate != 0) return;
        switch (final) {
            'A' => s.setCursorRaw(cur.row -| s.param(0, 1), cur.col, true),
            'B', 'e' => s.setCursorRaw(cur.row +| s.param(0, 1), cur.col, true),
            'C', 'a' => s.setCursorRaw(cur.row, cur.col +| s.param(0, 1), false),
            'D' => s.setCursorRaw(cur.row, cur.col -| s.param(0, 1), false),
            'E' => s.setCursorRaw(cur.row +| s.param(0, 1), 0, true),
            'F' => s.setCursorRaw(cur.row -| s.param(0, 1), 0, true),
            'G', '`' => s.setCursorRaw(cur.row, s.param(0, 1) - 1, false),
            'H', 'f' => s.setCursor(s.param(0, 1) - 1, s.param(1, 1) - 1),
            'd' => s.setCursor(s.param(0, 1) - 1, cur.col),
            'I' => s.tabForward(s.param(0, 1)),
            'Z' => {
                var i: u16 = 0;
                while (i < s.param(0, 1)) : (i += 1) s.cursor.col = if (s.cursor.col == 0) 0 else (s.cursor.col - 1) / 8 * 8;
                s.pending_wrap = false;
            },
            'J' => switch (s.param(0, 0)) {
                0 => {
                    s.eraseInRow(cur.row, cur.col, s.cols);
                    if (cur.row + 1 < s.rows) s.clearRows(cur.row + 1, s.rows - cur.row - 1);
                },
                1 => {
                    s.clearRows(0, cur.row);
                    s.eraseInRow(cur.row, 0, cur.col + 1);
                },
                2 => s.clearRows(0, s.rows),
                3 => {
                    s.clearRows(0, s.rows);
                    for (s.scrollback.items) |l| s.gpa.free(l);
                    s.scrollback.clearRetainingCapacity();
                },
                else => {},
            },
            'K' => switch (s.param(0, 0)) {
                0 => s.eraseInRow(cur.row, cur.col, s.cols),
                1 => s.eraseInRow(cur.row, 0, cur.col + 1),
                2 => s.eraseInRow(cur.row, 0, s.cols),
                else => {},
            },
            'L', 'M' => if (cur.row >= s.top and cur.row <= s.bottom) {
                // 插入 / 删除行：只动光标到区域底部这一段
                const saved_top = s.top;
                s.top = cur.row;
                if (final == 'L') s.scrollDown(s.param(0, 1)) else s.scrollUpNoHistory(s.param(0, 1));
                s.top = saved_top;
                s.cursor.col = 0;
                s.pending_wrap = false;
            },
            '@' => {
                const n = @min(s.param(0, 1), s.cols - cur.col);
                const r = s.row(cur.row);
                std.mem.copyBackwards(Cell, r[cur.col + n ..], r[cur.col .. s.cols - n]);
                @memset(r[cur.col .. cur.col + n], blank);
            },
            'P' => {
                const n = @min(s.param(0, 1), s.cols - cur.col);
                const r = s.row(cur.row);
                std.mem.copyForwards(Cell, r[cur.col .. s.cols - n], r[cur.col + n ..]);
                @memset(r[s.cols - n ..], blank);
            },
            'X' => s.eraseInRow(cur.row, cur.col, @min(s.cols, cur.col +| s.param(0, 1))),
            'S' => s.scrollUp(s.param(0, 1)),
            'T' => s.scrollDown(s.param(0, 1)),
            'r' => {
                const t = s.param(0, 1) - 1;
                const b = @min(s.param(1, s.rows), s.rows) - 1;
                if (t < b) {
                    s.top = t;
                    s.bottom = b;
                    s.setCursor(0, 0);
                }
            },
            's' => s.saveCursor(),
            'u' => s.restoreCursor(),
            'h', 'l' => if (s.param(0, 0) == 4) {
                s.insert = final == 'h';
            },
            'n' => switch (s.param(0, 0)) {
                5 => try s.replies.appendSlice(s.gpa, "\x1b[0n"),
                6 => try s.replies.print(s.gpa, "\x1b[{d};{d}R", .{ cur.row + 1, cur.col + 1 }),
                else => {},
            },
            'c' => if (s.param(0, 0) == 0) try s.replies.appendSlice(s.gpa, "\x1b[?1;2c"),
            else => {},
        }
    }

    /// 相对移动：不受原点模式影响，上下移动停在滚动区域边上（光标在区域里时）
    fn setCursorRaw(s: *Screen, r: u16, c: u16, vertical: bool) void {
        var lo: u16 = 0;
        var hi: u16 = s.rows - 1;
        if (vertical and s.cursor.row >= s.top and s.cursor.row <= s.bottom) {
            lo = s.top;
            hi = s.bottom;
        }
        s.cursor.row = std.math.clamp(r, lo, hi);
        s.cursor.col = @min(c, s.cols - 1);
        s.pending_wrap = false;
    }

    /// 删除行：往上挪，不进滚动缓冲
    fn scrollUpNoHistory(s: *Screen, n: u16) void {
        const k = @min(n, s.bottom - s.top + 1);
        s.moveRows(s.top + k, s.top, s.bottom - s.top + 1 - k);
        s.clearRows(s.bottom + 1 - k, k);
    }

    fn privateMode(s: *Screen, mode: u16, on: bool) void {
        switch (mode) {
            1 => s.app_cursor = on,
            6 => {
                s.origin = on;
                s.setCursor(0, 0);
            },
            7 => s.autowrap = on,
            47, 1047, 1049 => {
                if (on == s.alt_active) return;
                if (on) {
                    if (mode == 1049) s.saved = s.cursor;
                    s.alt_active = true;
                    @memset(s.alternate, blank);
                } else {
                    s.alt_active = false;
                    if (mode == 1049) s.restoreCursor();
                }
                s.pending_wrap = false;
            },
            else => {},
        }
    }

    /// 改大小：重叠的部分照旧，光标收进屏幕，滚动区域复位（不重排换行）
    pub fn resize(s: *Screen, cols: u16, rows: u16) Allocator.Error!void {
        const c = @max(cols, 1);
        const r = @max(rows, 1);
        if (c == s.cols and r == s.rows) return;
        // 行数变少时：光标会出屏才从上面丢行（同 xterm）
        const drop: u16 = if (s.cursor.row >= r) s.cursor.row + 1 - r else 0;
        for ([_]*[]Cell{ &s.primary, &s.alternate }) |buf| {
            const next = try s.gpa.alloc(Cell, @as(usize, c) * r);
            @memset(next, blank);
            const keep_rows = @min(s.rows - drop, r);
            const keep_cols = @min(s.cols, c);
            for (0..keep_rows) |i| {
                const src = buf.*[(i + drop) * s.cols ..][0..keep_cols];
                @memcpy(next[i * c ..][0..keep_cols], src);
                // 截断时切开的宽字符
                if (keep_cols < s.cols and keep_cols > 0 and src.len == keep_cols and buf.*[(i + drop) * s.cols + keep_cols] == tail) next[i * c + keep_cols - 1] = blank;
            }
            s.gpa.free(buf.*);
            buf.* = next;
        }
        s.cursor.row -= drop;
        s.cols = c;
        s.rows = r;
        s.cursor.row = @min(s.cursor.row, r - 1);
        s.cursor.col = @min(s.cursor.col, c - 1);
        s.pending_wrap = false;
        s.top = 0;
        s.bottom = r - 1;
    }
};

// ───────────── 测试 ─────────────

const testing = std.testing;

fn screenText(s: *Screen, a: Allocator) ![]const u8 {
    return std.mem.join(a, "|", try s.lines(a));
}

test "终端屏幕：回车换行、自动换行、滚出屏幕进滚动缓冲" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Screen.init(testing.allocator, 5, 3);
    defer s.deinit();
    // 第三行的 h 后面的换行把 ab 滚出去
    try s.feed("ab\r\ncdefgh\r\n");
    try testing.expectEqualStrings("cdefg|h", try screenText(&s, a));
    try s.feed("x\r\ny");
    try testing.expectEqualStrings("h|x|y", try screenText(&s, a));
    const sc = try s.takeScrolled(a, 10);
    try testing.expectEqual(@as(usize, 2), sc.lines.len);
    try testing.expectEqualStrings("ab", sc.lines[0]);
    try testing.expectEqualStrings("cdefg", sc.lines[1]);
    try testing.expectEqual(@as(usize, 0), (try s.takeScrolled(a, 10)).lines.len);
}

test "终端屏幕：光标移动、清屏清行、宽字符、光标位置的回答" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Screen.init(testing.allocator, 10, 3);
    defer s.deinit();
    try s.feed("hello\x1b[2;3Hxy\x1b[1;2H\x1b[K");
    try testing.expectEqualStrings("h|  xy", try screenText(&s, a));
    try s.feed("\x1b[2J\x1b[H中文ab\x1b[6n");
    try testing.expectEqualStrings("中文ab", try screenText(&s, a));
    try testing.expectEqual(@as(u16, 6), s.cursor.col);
    try testing.expectEqualStrings("\x1b[1;7R", s.replies.items);
    // 把宽字符的后一半盖掉：前一半也清掉
    try s.feed("\x1b[1;2HZ");
    try testing.expectEqualStrings(" Z文ab", try screenText(&s, a));
    // 颜色、标题、字符集都吃掉
    try s.feed("\x1b[2;1H\x1b[1;31mred\x1b[0m\x1b]0;title\x07\x1b(B!");
    try testing.expectEqualStrings(" Z文ab|red!", try screenText(&s, a));
}

test "终端屏幕：备用屏幕、滚动区域、插入删除行、应用光标模式、改大小" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try Screen.init(testing.allocator, 6, 4);
    defer s.deinit();
    try s.feed("main\r\n> ");
    try s.feed("\x1b[?1049h\x1b[?1h\x1b[Hvim");
    try testing.expect(s.alt_active and s.app_cursor);
    try testing.expectEqualStrings("vim", try screenText(&s, a));
    try s.feed("\x1b[?1049l\x1b[?1l");
    try testing.expectEqualStrings("main|>", try screenText(&s, a));
    try testing.expectEqual(@as(u16, 1), s.cursor.row);
    try testing.expectEqual(@as(u16, 2), s.cursor.col);
    // matchText 在光标行补空格到光标处
    try testing.expect(std.mem.endsWith(u8, try s.matchText(a), "> \n\n"));
    try s.feed("\x1b[2J\x1b[H1\r\n2\r\n3\r\n4\x1b[2;3r\x1b[3;1H\n");
    try testing.expectEqualStrings("1|3||4", try screenText(&s, a));
    try s.feed("\x1b[r\x1b[2;1H\x1b[L");
    try testing.expectEqualStrings("1||3", try screenText(&s, a));
    try s.feed("\x1b[M");
    try testing.expectEqualStrings("1|3", try screenText(&s, a));
    try s.resize(3, 2);
    try testing.expectEqualStrings("1|3", try screenText(&s, a));
}
