//! Skeleton 骨架屏页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/skeleton（`zw ui diff skeleton`）。
//!
//! 和对面故意不同（记下）：包着内容是作用域写法（`skeletonScope`），延迟用秒；形状网格的最小宽用 item_sm（9rem，对面 10em）。
//! 暂时不同（等组件做好再补）：“表格”一节（DataTable 的 loading）；“常见布局”里的配图（Image）、Stat 和 Card 自带的 loading
//!（这里用包着内容的骨架代替）、内容出现时的淡入。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "形状", "`shape` 给出常用形状：文字行、标题、头像、按钮、图片；多行段落用 `skeletonText`，最后一行短一些，各行的光带依次错开。其他大小直接写 `layout` / `raw`。", @import("skeleton/shapes.zig"));
            site.example(g, "包着内容", "`skeletonScope` 包着真实内容时，内容照常排版但看不见、点不到，占位正好是内容的大小，加载完换成内容时布局不跳。`delay` 让几块骨架依次扫过，连成一道波；间隔用 `stagger` 的倍数。", @import("skeleton/wrapping.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "常见布局", "按真实布局拼骨架：文章（配图、标题、段落）、消息列表（头像加两行文字）、看板、表单，光带自上而下依次扫过；整块区域加载时在外层标 `busy`（骨架本身对读屏隐藏）。", @import("skeleton/layouts.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.skeleton, "Skeleton");
    site.propsTable(g, kit.skeleton.Text, "SkeletonText");
}
