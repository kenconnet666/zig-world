//! Select 下拉选择页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/select（`zw ui diff select`）。
//!
//! 和对面故意不同（记下）：值是任意类型的指针、选项是 `kit.ListOption(T)`（对面是字符串值加 toOption）；
//! 没有“原生下拉框”一节（NativeSelect 是浏览器和手机的系统列表，桌面端没有对应的）。
//! 暂时不同（等组件做好再补）：多选与标签（“单选与多选”的标签字段、“多选的标签”一节、“可搜索”的多选字段）、
//! 自定义选项内容（负责人的头像）、“异步加载与自定义显示”“远程搜索与分页”两节、拼音匹配、键盘说明表；
//! “单选与多选”的网格最小宽用 item_md（14rem，对面 13rem）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "单选与多选", "选项是 `ListOption`（值、文字、图标、说明、分组、不可用），值可以是枚举、字符串等任意类型；值是可空类型时没选显示 `placeholder`、`clearable` 能清空。键盘同原生 select：关闭时按字母直接选中以它开头的项。", @import("select/assign.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "可搜索", "选项多（供应商、人员、件号）时写 `searchable`：弹出层顶部是搜索框，打开后焦点就在里面，输入即按显示文字过滤，↑↓ 移动、Enter 选中，Esc 关闭并把焦点还给触发框。已选的项被过滤掉时，触发框里照样显示它的文字。", @import("select/searchable.zig"));
            site.example(g, "图标、外观与状态", "`icon`、`variant`、`size`、`radius` 与其他输入框同一套。只读时能聚焦、能看到已选的内容，不能打开、不能清空；Field 上的 `required`、`readonly`、`disabled`、`err` 都交给里面的 Select。", @import("select/appearance.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.select, "Select");
}
