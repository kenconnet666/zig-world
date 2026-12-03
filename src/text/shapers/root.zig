//! 整形器：按脚本挑哪个整形器（同 HarfBuzz 的 hb_ot_shaper_categorize），以及各整形器放在计划里的数据。
//! 每个整形器一个文件，导出 `shaper: Shaper`；还没做的整形器先走默认整形器。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tags = @import("../shape/tags.zig");
const Tag = tags.Tag;
const tag = tags.tag;
const plan = @import("../shape/plan.zig");
const Shaper = plan.Shaper;
const Direction = @import("../shape/buffer.zig").Direction;

pub const arabic = @import("arabic.zig");
pub const hebrew = @import("hebrew.zig");
pub const thai = @import("thai.zig");
pub const hangul = @import("hangul.zig");

/// 整形器在计划里的数据（data_create 时建，计划释放时一起释放）
pub const Data = union(enum) {
    none,
    arabic: arabic.PlanData,
    hangul: hangul.PlanData,

    pub fn deinit(d: *Data, gpa: Allocator) void {
        switch (d.*) {
            .none, .hangul => {},
            .arabic => |*x| x.deinit(gpa),
        }
        d.* = .none;
    }
};

/// 按脚本、方向和 GSUB 选中的脚本标签挑整形器
pub fn categorize(script: ?Tag, direction: Direction, gsub_script: Tag) *const Shaper {
    const s = script orelse return &plan.default_shaper;
    return switch (s) {
        // 阿拉伯文即使字体没有这个脚本也用阿拉伯整形器（只有它有回退整形）；竖排不连写，用默认整形器
        tag("Arab"), tag("Syrc") => if ((gsub_script != tag("DFLT") or s == tag("Arab")) and direction.horizontal())
            &arabic.shaper
        else
            &plan.default_shaper,
        tag("Hebr") => &hebrew.shaper,
        tag("Thai"), tag("Laoo") => &thai.shaper,
        tag("Hang") => &hangul.shaper,
        // 其余复杂脚本的整形器在后面的步骤里加，在那之前走默认整形器
        else => &plan.default_shaper,
    };
}
