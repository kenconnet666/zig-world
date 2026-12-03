//! 泰文 / 老挝文整形器（对照 HarfBuzz 的 hb-ot-shaper-thai.cc，规则见 https://linux.thai.net/~thep/th-otf/shaping.html）：
//! - SARA AM（U+0E33 / U+0EB3）拆成 NIKHAHIT + SARA AA，并把 NIKHAHIT 挪到前面的上方标记之前（同 Uniscribe）；
//! - 泰文字体没有 GSUB 的泰文脚本时，按上方 / 下方两个状态机把标记换成旧字体里私用区的下移 / 左移形式，
//!   把有下伸的辅音换成去掉下伸的形式（Windows 和 Mac 两套私用区都试）。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tag = @import("../shape/tags.zig").tag;
const plan_mod = @import("../shape/plan.zig");
const Plan = plan_mod.Plan;
const Font = @import("../shape/font.zig").Font;
const Buffer = @import("../shape/buffer.zig").Buffer;

pub const shaper: plan_mod.Shaper = .{
    .preprocess_text = preprocessText,
    .fallback_position = false,
};

const Consonant = enum { nc, ac, rc, dc, not_consonant };

fn consonantType(u: u32) Consonant {
    return switch (u) {
        0x0E1B, 0x0E1D, 0x0E1F => .ac,
        0x0E0D, 0x0E10 => .rc,
        0x0E0E, 0x0E0F => .dc,
        0x0E01...0x0E0C, 0x0E11...0x0E1A, 0x0E1C, 0x0E1E, 0x0E20...0x0E2E => .nc,
        else => .not_consonant,
    };
}

const Mark = enum { av, bv, t, not_mark };

fn markType(u: u32) Mark {
    return switch (u) {
        0x0E31, 0x0E34...0x0E37, 0x0E47, 0x0E4D...0x0E4E => .av,
        0x0E38...0x0E3A => .bv,
        0x0E48...0x0E4C => .t,
        else => .not_mark,
    };
}

const Action = enum { nop, sd, sl, sdl, rd };

/// [字符, Windows 私用区, Mac 私用区]
const Pua = [3]u16;
const sd_pua = [_]Pua{
    .{ 0x0E48, 0xF70A, 0xF88B }, .{ 0x0E49, 0xF70B, 0xF88E }, .{ 0x0E4A, 0xF70C, 0xF891 }, .{ 0x0E4B, 0xF70D, 0xF894 },
    .{ 0x0E4C, 0xF70E, 0xF897 }, .{ 0x0E38, 0xF718, 0xF89B }, .{ 0x0E39, 0xF719, 0xF89C }, .{ 0x0E3A, 0xF71A, 0xF89D },
};
const sdl_pua = [_]Pua{
    .{ 0x0E48, 0xF705, 0xF88C }, .{ 0x0E49, 0xF706, 0xF88F }, .{ 0x0E4A, 0xF707, 0xF892 }, .{ 0x0E4B, 0xF708, 0xF895 },
    .{ 0x0E4C, 0xF709, 0xF898 },
};
const sl_pua = [_]Pua{
    .{ 0x0E48, 0xF713, 0xF88A }, .{ 0x0E49, 0xF714, 0xF88D }, .{ 0x0E4A, 0xF715, 0xF890 }, .{ 0x0E4B, 0xF716, 0xF893 },
    .{ 0x0E4C, 0xF717, 0xF896 }, .{ 0x0E31, 0xF710, 0xF884 }, .{ 0x0E34, 0xF701, 0xF885 }, .{ 0x0E35, 0xF702, 0xF886 },
    .{ 0x0E36, 0xF703, 0xF887 }, .{ 0x0E37, 0xF704, 0xF888 }, .{ 0x0E47, 0xF712, 0xF889 }, .{ 0x0E4D, 0xF711, 0xF899 },
};
const rd_pua = [_]Pua{ .{ 0x0E0D, 0xF70F, 0xF89A }, .{ 0x0E10, 0xF700, 0xF89E } };

fn puaShape(u: u32, action: Action, font: *const Font) u32 {
    const table: []const Pua = switch (action) {
        .nop => return u,
        .sd => &sd_pua,
        .sdl => &sdl_pua,
        .sl => &sl_pua,
        .rd => &rd_pua,
    };
    for (table) |m| {
        if (m[0] != u) continue;
        if (font.glyph(m[1]) != null) return m[1];
        if (font.glyph(m[2]) != null) return m[2];
        break;
    }
    return u;
}

const Above = enum { t0, t1, t2, t3 };
const Below = enum { b0, b1, b2 };

fn aboveStart(c: Consonant) Above {
    return switch (c) {
        .ac => .t1,
        .not_consonant => .t3,
        else => .t0,
    };
}

fn belowStart(c: Consonant) Below {
    return switch (c) {
        .rc => .b1,
        .dc, .not_consonant => .b2,
        else => .b0,
    };
}

const AboveEdge = struct { Action, Above };
const above_machine = [4][3]AboveEdge{
    //  AV               BV               T
    .{ .{ .nop, .t3 }, .{ .nop, .t0 }, .{ .sd, .t3 } },
    .{ .{ .sl, .t2 }, .{ .nop, .t1 }, .{ .sdl, .t2 } },
    .{ .{ .nop, .t3 }, .{ .nop, .t2 }, .{ .sl, .t3 } },
    .{ .{ .nop, .t3 }, .{ .nop, .t3 }, .{ .nop, .t3 } },
};
const BelowEdge = struct { Action, Below };
const below_machine = [3][3]BelowEdge{
    .{ .{ .nop, .b0 }, .{ .nop, .b2 }, .{ .nop, .b0 } },
    .{ .{ .nop, .b1 }, .{ .rd, .b2 }, .{ .nop, .b1 } },
    .{ .{ .nop, .b2 }, .{ .sd, .b2 }, .{ .nop, .b2 } },
};

/// 没有泰文 GSUB 的旧字体：标记和有下伸的辅音换成私用区形式
fn puaShaping(buf: *Buffer, font: *const Font) void {
    var above = aboveStart(.not_consonant);
    var below = belowStart(.not_consonant);
    var base: usize = 0;
    const items = buf.infos();
    for (items, 0..) |*info, i| {
        const mt = markType(info.codepoint);
        if (mt == .not_mark) {
            const ct = consonantType(info.codepoint);
            above = aboveStart(ct);
            below = belowStart(ct);
            base = i;
            continue;
        }
        const ae = above_machine[@intFromEnum(above)][@intFromEnum(mt)];
        const be = below_machine[@intFromEnum(below)][@intFromEnum(mt)];
        above = ae[1];
        below = be[1];
        // 两个动作至少有一个是 nop
        const action = if (ae[0] != .nop) ae[0] else be[0];
        buf.unsafeToBreak(base, i);
        if (action == .rd)
            items[base].codepoint = puaShape(items[base].codepoint, action, font)
        else
            info.codepoint = puaShape(info.codepoint, action, font);
    }
}

fn isSaraAm(u: u32) bool {
    return u & ~@as(u32, 0x80) == 0x0E33;
}

fn isAboveBaseMark(u: u32) bool {
    return switch (u & ~@as(u32, 0x80)) {
        0x0E34...0x0E37, 0x0E47...0x0E4E, 0x0E31, 0x0E3B => true,
        else => false,
    };
}

fn preprocessText(p: *const Plan, font: *const Font, buf: *Buffer) Allocator.Error!void {
    buf.clearOutput();
    const count = buf.len;
    buf.idx = 0;
    while (buf.idx < count) {
        const u = buf.cur(0).codepoint;
        if (!isSaraAm(u)) {
            try buf.nextGlyph();
            continue;
        }
        // SARA AM：拆成 NIKHAHIT + SARA AA
        try buf.outputGlyph(u - 0x0E33 + 0x0E4D);
        buf.prev().setContinuation(&buf.scratch);
        try buf.replaceGlyph(u - 1);
        if (!buf.successful) break;
        const out = buf.outInfo();
        const end = buf.out_len;
        // 让 NIKHAHIT 在清零宽度时被当成组合类 0 的标记
        out[end - 2].setGeneralCategory(.Mn);
        var start = end - 2;
        while (start > 0 and isAboveBaseMark(out[start - 1].codepoint)) start -= 1;
        if (start + 2 < end) {
            // NIKHAHIT 挪到这串上方标记前面
            buf.mergeOutClusters(start, end);
            const t = out[end - 2];
            std.mem.copyBackwards(@TypeOf(t), out[start + 1 .. end - 1], out[start .. end - 2]);
            out[start] = t;
        }
        // 拆出来的 NIKHAHIT 是组合标记，和前一个簇合并
        if (start > 0) buf.mergeOutGraphemeClusters(start - 1, end);
    }
    _ = try buf.sync();
    // 字体有泰文 GSUB 就到此为止
    if (p.script == tag("Thai") and !p.found_script[0]) puaShaping(buf, font);
}
