//! 虚拟列表页。联系人与相册对照网页，运行日志演示前插和高度测量后的滚动锚定。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "一万条联系人", "`measuredVirtualList` 是滚动容器，由调用方给出高度。用 `replace` 提交联系人键和估计行高，排版后测量实际高度。按姓名或电话过滤时保留相同键的测量；空结果给出搜索词，读屏念出当前项在完整结果中的序号与总数。", @import("contacts.zig"));
            site.example(g, "横向与跳到指定项", "在相册里用方向键、Home 和 End 浏览，或者按编号跳到指定图纸。", @import("gallery.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "运行日志", "短消息和带说明的消息各按内容排版。先跳到第 5000 条，再在队首插入记录；当前消息仍贴着视口上沿，读屏序号会随插入更新。`scrollToKey` 可选对齐开头、居中、末尾或就近显示，滚轮和键盘都可以接着浏览。", @import("events.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.virtual_list, "VirtualList");
}
