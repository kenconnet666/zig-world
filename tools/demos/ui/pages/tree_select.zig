//! TreeSelect 树形选择页：章节、顺序同 vue-tsx-pro 文档站 /components/tree-select（`zw ui diff tree_select`）；
//! 对面是宽页，示例一栏占满。
//!
//! 和对面故意不同（记下）：值的类型决定单选还是多选（`*?[]const u8` / `*KeySet`），对面是 selectionMode；
//! 远程搜索按返回值的 opened / text_changed 去请求（对面给 load 返回 Promise）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    site.example(g, "组织机构", "取数据的函数与 Tree 相同：`key`、`label`、`children`（按需加载用 `hasChildren` 和返回值的 `load`）。值是 `?[]const u8` 时单选：点节点或 Enter 选中并关闭；值是 `kit.KeySet` 时勾选，勾上父节点会勾上它的子孙，值默认是勾上的全部节点，触发框里只列最上层的整枝。`searchable` 按节点文字过滤，命中节点的上级一起显示并展开；打开时已选节点的上级自动展开。", @import("tree_select/basic.zig"));
    site.example(g, "勾选的取法与标签", "`checked_strategy` 决定多选的值放哪些勾上的节点（同 Ant Design 的 showCheckedStrategy）：`all` 全部；`parent` 整枝勾上时只放父节点（提交“整个中心”）；`child` 只放叶子（提交“具体的团队”）。标签同 Select 的多选：排在触发框里，点 × 取消整枝，`max_tag_count` / `responsive_tags` 按数量或宽度收起，Backspace 移除最后一个。", @import("tree_select/strategy.zig"));
    site.example(g, "外观与状态", "取数据的命名空间里写 `disabled` 让某些节点不能选（这里只能选到团队，中心、部这一级只用来展开）。图标、外观、尺寸、必填、只读、不可用同 Select。", @import("tree_select/appearance.zig"));
    site.example(g, "远程搜索", "数据多（整个集团的组织机构）时写 `filter = false`：按返回值的 `opened`（打开时）和 `text_changed`（输入变了，最好停一下再查）去请求，搜索词在 `input_text` 里；服务端返回命中的节点连同它们的上级，结果全部展开。`items` 是第一次结果回来之前的树，编辑页放上已选节点的那一枝，触发框一开始就有文字；结果换掉之后也仍按见过的文字显示。", @import("tree_select/remote.zig"));
    site.keyboard(g, "触发框的角色是 combobox；弹出的树同 Tree 的键盘与读屏。", &.{
        .{ "↓ / Enter / Space", "关闭时：打开，焦点进到树里（可搜索时进到搜索框）" },
        .{ "↓（搜索框里）", "从搜索框进到树里" },
        .{ "↑ / ↓ / ← / →", "树里：移动、收起、展开（同 Tree）" },
        .{ "Enter", "单选：选中并关闭" },
        .{ "Space", "多选：勾选或取消（父子联动）" },
        .{ "Esc", "关闭并把焦点还给触发框" },
        .{ "Tab / Shift+Tab", "搜索框里：关闭，从触发框向后或向前移焦" },
        .{ "Backspace", "多选（触发框上）：移除最后一个标签" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.tree_select, "TreeSelect");
}
