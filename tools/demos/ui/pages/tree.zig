//! Tree 树页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/tree（`zw ui diff tree`）。
//!
//! 暂时不同（等做好再补）：“搜索与拖动”只有搜索（拖动、Alt + 方向键移动还没做），不认拼音；键盘表里也就没有那几行。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "文件树", "取数据的函数（`key`、`label`、`children`）读你自己的数据结构，不用先转换；`icon` 按展开状态换图标。键盘 ↑↓ 移动，→ 展开，← 收起，Enter 选中，输入文字跳到匹配项。高度写 `raw.max_height_px`：节点少时按内容高，多了才在树里滚动（始终虚拟滚动，上万个节点也只建看得见的）。", @import("tree/files.zig"));
            site.example(g, "搜索与拖动", "`filter` 按节点文字过滤（不分大小写）：留下匹配的节点与它们的上级并展开上级，匹配的加粗；清空后回到原来的展开状态。拖动节点调整层级与顺序还没做。", @import("tree/outline.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "勾选", "`checkable` 时每项前有勾选框：勾上父节点会勾上全部子孙，子节点全勾上时父节点也勾上，只勾一部分时父节点半选（读屏念“部分选中”）。`TreeState.checked` 里是全部勾上的节点。权限树里“只给这一级”时写 `check_strictly`：父子不联动，各自勾选。", @import("tree/checkable.zig"));
            site.example(g, "按需加载、不可用与自定义内容", "`hasChildren` 说节点有子节点（还没取回来也能展开），展开时 `t.load` 报告这个节点，取回前显示加载指示；取回后放进数据。`disabled` 的节点可以经过、展开，不能选中；`icon` 按节点（和展开状态）换图标，在行里自己写内容就是自定义文字部分，`indent` 改每层的缩进（em）。整棵树还没取回来时写 `loading`（骨架行），没有节点时显示 `empty_text`（默认“暂无数据”）。", @import("tree/lazy.zig"));
        }
    }
    site.keyboard(g, "整棵树只占一个 Tab 位置，当前项是树自己记的（有焦点时浅底标出）。", &.{
        .{ "↓ / ↑", "移到下一个 / 上一个看得见的节点" },
        .{ "→", "展开节点；已展开时进入第一个子节点" },
        .{ "←", "收起节点；已收起或是叶子时回到父节点" },
        .{ "Home / End", "移到第一个 / 最后一个看得见的节点" },
        .{ "Enter", "选中节点；不能选中时展开或收起" },
        .{ "Space", "勾选（checkable 时），否则选中" },
        .{ "字母键", "移到下一个以它开头的节点" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.tree, "Tree");
}
