//! Viewport 视口页：编辑器专用，vue-tsx-pro 没有对应的组件。文档站里没有三维渲染器，示例显示占位和读到的尺寸、拖动、滚轮。
const kit = @import("kit");
const site = @import("../panel.zig");

const Example = struct {
    pub const source = @embedFile("viewport.zig");
    const State = struct { yaw: f32 = 0, pitch: f32 = 0, distance: f32 = 10 };
    pub fn demo(g: *kit.Gui) void {
        const s = g.state(State, g.core.scopeId(0), .{});
        const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
        defer col.end();
        // 宿主有渲染器时把贴图传进 .texture；按住拖动转视角（锁定指针），滚轮推远拉近
        const v = g.viewport("场景视口", .{ .lock_pointer = true, .placeholder = "这里是宿主渲染的三维画面（按住拖动转视角、滚轮推远拉近）", .raw = .{ .height_px = 220 } });
        if (v.drag) |d| {
            s.yaw += d[0] * 0.2;
            s.pitch = @max(-89, @min(89, s.pitch - d[1] * 0.2));
        }
        if (v.wheel != 0) s.distance = @max(1, s.distance * (1 + v.wheel * 0.1));
        _ = g.text(g.core.fmt("尺寸 {d}×{d} 物理像素　偏航 {d:.0}°　俯仰 {d:.0}°　距离 {d:.1}", .{ v.size[0], v.size[1], s.yaw, s.pitch, s.distance }), .{ .size = .sm, .tone = .muted });
    }
};

pub fn render(g: *kit.Gui) void {
    site.example(g, "拖动转视角", "`size` 是内容盒的物理像素尺寸，宿主按它渲染、把贴图（bindless 下标和尺寸）传回 `texture`。`lock_pointer` 时按住拖动会锁定指针：光标藏起来、停在按下处，`drag` 是鼠标的原始相对量，转一圈也不会撞到屏幕边；滚轮归视口（不滚外面的页面）。视口能聚焦，焦点在这里时宿主把移动键交给相机。", Example);
    site.apiHeading(g);
    site.propsTable(g, kit.viewport, "Viewport");
}
