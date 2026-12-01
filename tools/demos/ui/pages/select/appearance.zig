// 前置图标、外观与状态：与 TextField 同一套；Field 的必填、只读、不可用、错误交给里面的 Select
const kit = @import("kit");
pub const source = @embedFile("appearance.zig");

const L = kit.lucide;
const languages = [_]kit.ListOption([]const u8){
    .{ .value = "zh-CN", .label = "简体中文" },
    .{ .value = "en-US", .label = "English" },
    .{ .value = "ja-JP", .label = "日本語" },
};
const cities = [_]kit.ListOption([]const u8){
    .{ .value = "北京", .label = "北京" },
    .{ .value = "上海", .label = "上海" },
    .{ .value = "广州", .label = "广州" },
    .{ .value = "深圳", .label = "深圳" },
    .{ .value = "杭州", .label = "杭州" },
};

const State = struct { language: []const u8 = "zh-CN", city: ?[]const u8 = null, readonly: []const u8 = "en-US", disabled: []const u8 = "ja-JP" };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const grid = g.grid(.{ .layout = .{ .min_item = .item_md, .gap = .lg } });
    defer grid.end();
    {
        const f = g.field("界面语言", .{});
        defer f.end();
        _ = g.select("界面语言", &s.language, &languages, .{ .icon = &L.globe });
    }
    {
        const f = g.field("variant=\"soft\" radius=\"full\"", .{});
        defer f.end();
        _ = g.select("城市", &s.city, &cities, .{ .icon = &L.map_pin, .variant = .soft, .radius = .full, .clearable = true, .placeholder = "选择城市" });
    }
    {
        const f = g.field("必填", .{ .required = true, .err = if (s.city == null) "请选择城市" else null });
        defer f.end();
        _ = g.select("必填", &s.city, &cities, .{ .placeholder = "选择城市" });
    }
    {
        const f = g.field("size=\"sm\"", .{});
        defer f.end();
        _ = g.select("界面语言（小）", &s.language, &languages, .{ .size = .sm });
    }
    {
        const f = g.field("只读", .{ .readonly = true, .description = "能聚焦、能看，不能打开" });
        defer f.end();
        _ = g.select("只读", &s.readonly, &languages, .{ .icon = &L.globe });
    }
    const f = g.field("不可用", .{ .disabled = true });
    defer f.end();
    _ = g.select("不可用", &s.disabled, &languages, .{});
}
