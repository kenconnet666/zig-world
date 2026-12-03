//! Select 下拉选择页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/select（`zw ui diff select`）。
//!
//! 和对面故意不同（记下）：值是任意类型的指针、选项是 `kit.ListOption(T)`（对面是字符串值加 toOption）；
//! 没有“原生下拉框”一节（NativeSelect 是浏览器和手机的系统列表，桌面端没有对应的）。
//! 暂时不同（等组件做好再补）：标签移除的淡出、
//! 拼音匹配；
//! “单选与多选”的网格最小宽用 item_md（14rem，对面 13rem）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "单选与多选", "选项是 `ListOption`（值、文字、图标、说明、分组、不可用），值可以是枚举、字符串等任意类型；作用域写法 `selectScope` 自定义选项内容。值是可空类型时没选显示 `placeholder`、`clearable` 能清空。`multiSelect` 多选（值是 `std.ArrayList(T)`），已选的显示成可移除的标签。键盘同原生 select：关闭时按字母直接选中以它开头的项。", @import("assign.zig"));
            site.example(g, "多选的标签：收起、移除与新建", "多选时已选的项是触发框里的一排标签，点 × 移除。`max_tag_count` 只显示前几个，`responsive_tags` 排成一行、按宽度放，其余收进“+N”。这排标签只给指针用：读屏从触发框里念出全部已选内容，键盘在列表里取消勾选，或按 Backspace 移除最后一项。`creatable` 自带搜索框，输入的文字没有对应选项时列表末尾多一项“新建“…””，选中后值就是这段文字，返回值的 `created` 报告它，复制一份加进选项。", @import("tags.zig"));
            site.example(g, "异步加载与自定义显示", "返回值的 `opened` 表示这一帧打开了弹层，调用方这时发请求（searchable 时绑 `search_text`、`filter = false`，按 `search_changed` 再请求），请求期间写 `loading`，列表里是骨架行。作用域写法 `selectScope` / `multiSelectScope`：`value()` 为真时自己写触发框里的已选内容（这里是头像叠放加名字），`next()` 给出的行里写选项内容；分组来自选项的 `group`。", @import("members.zig"));
            site.example(g, "远程搜索与分页", "选项太多、要分页取时：列表滚到末尾（剩不到一行）时返回值的 `reached_end` 为真，调用方带着下一页的页码去取，取的时候写 `loading_more`：已有的选项留着、骨架接在后面；没有更多时不再取。换了搜索词（`search_changed`）从第一页重来。已选的项不在这一批结果里时，触发框里照样显示它的文字。", @import("suppliers.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "可搜索", "选项多（供应商、人员、件号）时写 `searchable`：弹出层顶部是搜索框，打开后焦点就在里面，输入即按显示文字过滤，↑↓ 移动、Enter 选中，Esc 关闭并把焦点还给触发框。已选的项被过滤掉时，触发框里照样显示它的文字。", @import("searchable.zig"));
            site.example(g, "图标、外观与状态", "`icon`、`variant`、`size`、`radius` 与其他输入框同一套。只读时能聚焦、能看到已选的内容，不能打开、不能清空；Field 上的 `required`、`readonly`、`disabled`、`err` 都交给里面的 Select。", @import("appearance.zig"));
        }
    }
    site.keyboard(g, "焦点一直留在触发框上（可搜索时在搜索框里）；读屏靠选项的选中状态，没有 aria-activedescendant。", &.{
        .{ "↓ / Enter / Space", "关闭时：打开列表，高亮已选的项（没有时是第一项）" },
        .{ "↑", "关闭时：打开列表并高亮最后一项" },
        .{ "字母键", "关闭时（单选）：直接选中下一个以它开头的项；打开时移动高亮" },
        .{ "↓ / ↑", "打开时：移动高亮" },
        .{ "Home / End / PageUp / PageDown", "打开时：移到第一项、最后一项，或按一屏移动" },
        .{ "Enter / Space", "打开时：选中高亮的项；单选随后关闭，多选切换勾选" },
        .{ "Esc / Tab", "关闭列表；焦点一直在触发框上" },
        .{ "Backspace", "多选：移除最后一个已选项（触发框上，或空的搜索框里）" },
        .{ "输入（searchable）", "打开时焦点在搜索框里：输入过滤选项，↑↓、Enter 同上，Esc 关闭并回到触发框" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.select, "Select");
}
