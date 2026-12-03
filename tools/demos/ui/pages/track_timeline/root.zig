//! TrackTimeline 轨道时间轴页：章节、示例内容同 vue-tsx-pro 文档站 /components/track-timeline（`zw ui diff track_timeline`）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        const col = site.wideColumn(g);
        defer col.end();
        site.example(g, "过场", "轨道的项有三种：`key`（菱形，拖着改时刻）、`clip`（一段时间的条，没有 `end` 时按名字的宽度）、`marker`（竖线加名字）。`time` 是播放头，`frame_rate` 决定吸附到哪一帧；拖关键帧经 `moved` 交出新的时刻（拖动中 `move`、松开 `end`）。开了 `detail` 时轨道区换成作用域里写的内容（选中轨道的曲线编辑器），时间尺和播放头照旧。", @import("cutscene.zig"));
    }
    site.keyboard(g, "拖时间尺或空白处定位播放头，点轨道名选中轨道，按下关键帧、片段、标记选中它。", &.{
        .{ "← / →", "播放头往前、往后一帧" },
        .{ "Shift + ← / →", "一次一秒" },
        .{ "Home / End", "到开头、结尾" },
        .{ "Alt + ← / →", "选中的关键帧挪一帧" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.track_timeline, "TrackTimeline");
}
