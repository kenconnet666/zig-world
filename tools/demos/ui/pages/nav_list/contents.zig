// 本页目录：正文在自己的滚动区里，目录列出各节标题、滚动时高亮正在读的一节，点了滚到那一节
const kit = @import("kit");
pub const source = @embedFile("contents.zig");

const Section = struct { label: []const u8, level: u3, text: []const []const u8 };

const sections = [_]Section{
    .{ .label = "安装", .level = 2, .text = &.{"支持 Zig 0.17.1；组件库是一个模块，用到哪个组件就编译哪个。"} },
    .{ .label = "用 build.zig.zon 引入", .level = 3, .text = &.{ "在 build.zig.zon 里加上依赖，再在 build.zig 里把 kit 模块加给自己的可执行文件。", "升级时按发布说明改，每一版对使用方的变化都写了。" } },
    .{ .label = "拷贝源码", .level = 3, .text = &.{ "也可以把 src/ui 和 src/kit 拷进项目，不经包管理。", "这种方式升级要自己合并，适合要改内核的项目。" } },
    .{ .label = "使用", .level = 2, .text = &.{ "每帧调一遍界面代码：g.button、g.field 这些直接写，返回这一帧发生了什么。", "每个组件都能用 layout / look / text 覆盖样式，用 parts 给里面的部件加属性，层层合并。" } },
    .{ .label = "主题", .level = 2, .text = &.{ "亮色、暗色两套调色板，主题文件（jsonc）可以改 token 和各组件的默认值。", "g.provider 可以给一块区域换默认值，控件上显式写的仍然优先。" } },
    .{ .label = "常见问题", .level = 2, .text = &.{ "界面只在有变化时重画；动画、光标闪烁这类自己约下一帧的时刻。", "要改某个组件全应用的默认值，写在主题里，不用每处都传。" } },
};

pub fn demo(g: *kit.Gui) void {
    var card = g.card(.{});
    defer card.end();
    // 正文和目录两列：目录 9rem
    const row = g.flex(.{ .layout = .{ .gap = .lg, .align_items = .start } });
    defer row.end();
    var items: []const kit.table_of_contents.Entry = &.{};
    var article_id: u64 = 0;
    {
        const article = g.flex(.{ .grow = true, .layout = .{ .direction = .column, .gap = .md, .min_width = .none, .overflow = .scroll_y, .padding = .{ .right = .md } }, .raw = .{ .height_px = 18 * 16 }, .a11y = .{ .label = "文章" } });
        defer article.end();
        article_id = article.el.id();
        const start = kit.table_of_contents.mark(g);
        for (sections, 0..) |s, i| {
            _ = g.core.key(i);
            if (s.level == 2) _ = g.heading(2, s.label, .{ .size = .lg }) else _ = g.heading(3, s.label, .{ .size = .md });
            for (s.text) |t| _ = g.text(t, .{ .size = .sm });
        }
        items = kit.table_of_contents.collect(g, start, null);
    }
    g.tableOfContents(items, .{ .scroll_root = article_id, .title = "本文目录", .raw = .{ .width_px = 9 * 16 } });
}
