//! 希伯来整形器（对照 HarfBuzz 的 hb-ot-shaper-hebrew.cc）：
//! - 组合：字体没有 GPOS 标记定位时，把标准归一化排除在外的带点呈现形式（U+FB1D..FB4E）也组合上，给只有呈现形式的旧字体；
//! - 重排：patah / qamats 后面是 sheva / hiriq 再是 meteg / 下方标记时，把后两个对调（SBL Hebrew 的顺序）；
//! - 只有 GPOS 选中 hebr 脚本时才用 GPOS，否则走回退定位。
const std = @import("std");
const tag = @import("../shape/tags.zig").tag;
const unicode = @import("../unicode/root.zig");
const plan_mod = @import("../shape/plan.zig");
const Plan = plan_mod.Plan;
const Font = @import("../shape/font.zig").Font;
const Buffer = @import("../shape/buffer.zig").Buffer;

pub const shaper: plan_mod.Shaper = .{
    .normalize = .{ .compose = compose, .reorder_marks = reorderMarks },
    .gpos_tag = tag("hebr"),
};

/// U+05D0..05EA 加 dagesh 的呈现形式（0 是没有编码）
const dagesh_forms = [_]u21{
    0xFB30, 0xFB31, 0xFB32, 0xFB33, 0xFB34, 0xFB35, 0xFB36, 0, 0xFB38, 0xFB39, 0xFB3A, 0xFB3B, 0xFB3C, 0, 0xFB3E, 0,
    0xFB40, 0xFB41, 0, 0xFB43, 0xFB44, 0, 0xFB46, 0xFB47, 0xFB48, 0xFB49, 0xFB4A,
};

fn compose(p: *const Plan, _: *const Font, a: u21, b: u21) ?u21 {
    if (unicode.compose(a, b)) |ab| return ab;
    if (p.has_gpos_mark) return null;
    const r: u21 = switch (b) {
        0x05B4 => if (a == 0x05D9) 0xFB1D else 0, // hiriq
        0x05B7 => switch (a) { // patah
            0x05F2 => 0xFB1F,
            0x05D0 => 0xFB2E,
            else => 0,
        },
        0x05B8 => if (a == 0x05D0) 0xFB2F else 0, // qamats
        0x05B9 => if (a == 0x05D5) 0xFB4B else 0, // holam
        0x05BC => switch (a) { // dagesh
            0x05D0...0x05EA => dagesh_forms[a - 0x05D0],
            0xFB2A => 0xFB2C,
            0xFB2B => 0xFB2D,
            else => 0,
        },
        0x05BF => switch (a) { // rafe
            0x05D1 => 0xFB4C,
            0x05DB => 0xFB4D,
            0x05E4 => 0xFB4E,
            else => 0,
        },
        0x05C1 => switch (a) { // shin dot
            0x05E9 => 0xFB2A,
            0xFB49 => 0xFB2C,
            else => 0,
        },
        0x05C2 => switch (a) { // sin dot
            0x05E9 => 0xFB2B,
            0xFB49 => 0xFB2D,
            else => 0,
        },
        else => 0,
    };
    return if (r != 0) r else null;
}

// HarfBuzz 修改过的组合类（见 info.zig 的 modifiedClass）
const ccc10 = 22; // sheva
const ccc14 = 23; // hiriq
const ccc17 = 20; // patah
const ccc18 = 21; // qamats
const ccc22 = 25; // meteg
const below = 220;

fn reorderMarks(buf: *Buffer, start: usize, end: usize) void {
    const items = buf.info;
    var i = start + 2;
    while (i < end) : (i += 1) {
        const c0 = items[i - 2].modifiedCombiningClass();
        const c1 = items[i - 1].modifiedCombiningClass();
        const c2 = items[i].modifiedCombiningClass();
        if ((c0 == ccc17 or c0 == ccc18) and (c1 == ccc10 or c1 == ccc14) and (c2 == ccc22 or c2 == below)) {
            buf.mergeClusters(i - 1, i + 1);
            std.mem.swap(@TypeOf(items[0]), &items[i - 1], &items[i]);
            break;
        }
    }
}
