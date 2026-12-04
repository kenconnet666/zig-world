//! ComboChart 组合图页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/combo-chart（`zw ui diff combo_chart`）。
//! 对面金额与完成率一节的“新供应商切换”标注这边还没做（标注与区间未做）。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "金额与完成率", "系列的 `kind` 是 `bar`（默认）或 `line`，`axis` 是 `primary`（左侧，默认）或 `secondary`（右侧的第二数值轴）。第二数值轴的刻度与主轴取同样多的格、每格都是整齐的步长，两边落在同一组网格线上；`secondary_format`、`secondary_unit` 是它的格式与单位（单位写在右上方），提示框里按各自的格式显示。目标线、下钻同柱状图。", @import("savings.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "堆叠的柱与平滑的线", "`stacked` 把柱叠起（线不参与堆叠），`curve`、`dots` 同折线图。十字线只在线上画圆点。点图例隐藏系列时，各自的数值轴按剩下的系列重新取范围。", @import("volume.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.xy_chart, "ComboChart");
}
