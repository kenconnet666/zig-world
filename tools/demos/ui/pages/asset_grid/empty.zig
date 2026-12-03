// 空文件夹：没有项时的说明
const kit = @import("kit");
pub const source = @embedFile("empty.zig");

pub fn demo(g: *kit.Gui) void {
    const s = g.state(kit.asset_grid.State, g.core.scopeId(0), .{});
    var grid = g.assetGrid("贴图", s, &.{}, .{ .height_px = 200, .empty_text = "文件夹是空的，把图片拖进来导入" });
    grid.end();
}
