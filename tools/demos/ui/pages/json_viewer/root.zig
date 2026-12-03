//! JsonViewer JSON 查看器页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/json-viewer（`zw ui diff json_viewer`）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "接口返回", "值是 `std.json.Value`（`parseFromSlice` 的结果）：对象、数组可以展开，收起时显示项数；解析时写 `.parse_numbers = false`，大整数和金额照原文显示（不丢精度、不丢尾部的 0）。`expand_depth` 是一开始展开几层（默认 1）。点一项（或用方向键移过去按 Enter）后，下方显示它的路径（`$.data.items[0].sku`，不是标识符的键写成 `[\"delivery-window\"]`），可以复制路径与值；对象、数组复制成缩进两格的 JSON。", @import("response.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "粘贴 JSON 与大数据", "建在 Tree 上：只建看得见的行，五千条也流畅；子节点展开到哪一层才建哪一层。搜索框按键名与值过滤，留下匹配的项与它们的祖先，匹配的加粗；“全部展开”会展开全部的对象与数组。`.toolbar = false` 去掉顶部的搜索与按钮，`max_height_px` 是超出后滚动的高度（默认 384，24rem）。", @import("paste.zig"));
        }
    }
    site.keyboard(g, "键值树是 role tree，层级、位置告诉读屏；路径栏的两个复制按钮名称是“复制路径”“复制值”。", &.{
        .{ "↓ / ↑", "移动到下一项、上一项" },
        .{ "→ / ←", "展开、进入第一个子项 / 收起、回到父项" },
        .{ "Home / End", "第一项、最后一项" },
        .{ "Enter", "选中当前项，路径栏显示它的路径与复制按钮" },
        .{ "字母键", "跳到下一个以它开头的项" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.json_viewer, "JsonViewer");
}
