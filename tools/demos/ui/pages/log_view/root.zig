//! LogView 日志查看器页：vue-tsx-pro 没有对应的组件，章节按本库文档站的写法（示例、键盘、属性表）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.wideColumn(g);
            defer col.end();
            site.example(g, "服务日志流", "数据是调用方的 `[]const kit.log_view.Line`（级别、时间、来源、正文），状态 `kit.log_view.State` 也由调用方保留。只追加时每帧只扫新进来的行。停在底部时新行进来就滚到底；往上翻就停下，右下角出现“跳到最新”。工具栏的级别开关带各级行数，搜索不分大小写、查正文和来源，命中处高亮。点一行选中、Shift+点击扩展，Ctrl+C 或工具栏的复制按钮复制选中的行。", @import("stream.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "十万行", "只建看得见的行（不折行时一行一格，高 `row_height`，默认 22），过滤和搜索在变的那一帧扫一遍。`.follow = false` 从第一行开始看。", @import("large.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "构建输出：折行", "`.wrap = true` 长行折成多行（列表按实际高度测量），之后由工具栏的“自动换行”开关决定。错误行浅红底、警告行浅黄底。没有时间、来源的行不占位。", @import("build.zig"));
        }
    }
    site.keyboard(g, "列表是 role list，每行的位置和选中状态告诉读屏；焦点在列表上时：", &.{
        .{ "↓ / ↑", "选中下一行、上一行（按住 Shift 扩展选区）" },
        .{ "PageDown / PageUp", "往下、往上翻一屏" },
        .{ "Home / End", "第一行、最后一行" },
        .{ "Ctrl+A", "全选（过滤后留下的行）" },
        .{ "Ctrl+C", "复制选中的行（每行“时间 级别 [来源] 正文”）" },
        .{ "Esc", "取消选中" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.log_view, "LogView");
}
