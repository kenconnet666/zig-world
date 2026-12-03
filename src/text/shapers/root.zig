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
pub const syllables = @import("syllables.zig");
pub const use = @import("use.zig");
pub const indic = @import("indic.zig");
pub const khmer = @import("khmer.zig");
pub const myanmar = @import("myanmar.zig");

test {
    _ = syllables;
}

/// 整形器在计划里的数据（data_create 时建，计划释放时一起释放）
pub const Data = union(enum) {
    none,
    arabic: arabic.PlanData,
    hangul: hangul.PlanData,
    use: use.PlanData,
    indic: indic.PlanData,
    khmer: khmer.PlanData,

    pub fn deinit(d: *Data, gpa: Allocator) void {
        switch (d.*) {
            .none, .hangul, .indic, .khmer => {},
            .arabic => |*x| x.deinit(gpa),
            .use => |*x| x.deinit(gpa),
        }
        d.* = .none;
    }
};

/// 按脚本、方向和 GSUB 选中的脚本标签挑整形器
pub fn categorize(script: ?Tag, direction: Direction, gsub_script: Tag) *const Shaper {
    const s = script orelse return &plan.default_shaper;
    const dflt_or_latn = gsub_script == tag("DFLT") or gsub_script == tag("latn");
    return switch (s) {
        // 阿拉伯文即使字体没有这个脚本也用阿拉伯整形器（只有它有回退整形）；竖排不连写，用默认整形器
        tag("Arab"), tag("Syrc") => if ((gsub_script != tag("DFLT") or s == tag("Arab")) and direction.horizontal())
            &arabic.shaper
        else
            &plan.default_shaper,
        tag("Hebr") => &hebrew.shaper,
        tag("Thai"), tag("Laoo") => &thai.shaper,
        tag("Hang") => &hangul.shaper,
        // 印度系：字体按 DFLT / latn 做的用默认整形器，*3 新标签走 USE
        tag("Beng"), tag("Deva"), tag("Gujr"), tag("Guru"), tag("Knda"), tag("Mlym"), tag("Orya"), tag("Taml"), tag("Telu") => if (dflt_or_latn)
            &plan.default_shaper
        else if (gsub_script & 0xFF == '3')
            &use.shaper
        else
            &indic.shaper,
        tag("Khmr") => &khmer.shaper,
        // 缅甸文：字体按 DFLT / latn 或规范之前的 mymr 标签做的用默认整形器（规范用 mym2）
        tag("Mymr") => if (dflt_or_latn or gsub_script == tag("mymr")) &plan.default_shaper else &myanmar.shaper,
        tag("Qaag") => &myanmar.zawgyi,
        // 字体按 DFLT / latn 做的用默认整形器（有些简单脚本可能根本不需要 GSUB / GPOS）
        tag("Tibt"), tag("Mong"), tag("Sinh"), tag("Buhd"), tag("Hano"), tag("Tglg"), tag("Tagb"), tag("Limb"), tag("Tale"),
        tag("Bugi"), tag("Khar"), tag("Sylo"), tag("Tfng"), tag("Bali"), tag("Nkoo"), tag("Phag"), tag("Cham"), tag("Kali"),
        tag("Lepc"), tag("Rjng"), tag("Saur"), tag("Sund"), tag("Egyp"), tag("Java"), tag("Kthi"), tag("Mtei"), tag("Lana"),
        tag("Tavt"), tag("Batk"), tag("Brah"), tag("Mand"), tag("Cakm"), tag("Plrd"), tag("Shrd"), tag("Takr"), tag("Dupl"),
        tag("Gran"), tag("Khoj"), tag("Sind"), tag("Mahj"), tag("Mani"), tag("Modi"), tag("Hmng"), tag("Phlp"), tag("Sidd"),
        tag("Tirh"), tag("Ahom"), tag("Mult"), tag("Adlm"), tag("Bhks"), tag("Marc"), tag("Newa"), tag("Gonm"), tag("Soyo"),
        tag("Zanb"), tag("Dogr"), tag("Gong"), tag("Rohg"), tag("Maka"), tag("Medf"), tag("Sogo"), tag("Sogd"), tag("Elym"),
        tag("Nand"), tag("Hmnp"), tag("Wcho"), tag("Chrs"), tag("Diak"), tag("Kits"), tag("Yezi"), tag("Cpmn"), tag("Ougr"),
        tag("Tnsa"), tag("Toto"), tag("Vith"), tag("Kawi"), tag("Nagm"), tag("Gara"), tag("Gukh"), tag("Krai"), tag("Onao"),
        tag("Sunu"), tag("Todr"), tag("Tutg"), tag("Berf"), tag("Sidt"), tag("Tayo"), tag("Tols"), tag("Jurc"), tag("Pcun"),
        tag("Seal"),
        => if (dflt_or_latn) &plan.default_shaper else &use.shaper,
        // 其余复杂脚本的整形器在后面的步骤里加，在那之前走默认整形器
        else => &plan.default_shaper,
    };
}
