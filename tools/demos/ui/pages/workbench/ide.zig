// 一个小 IDE：左边文件和大纲，右边属性，下边的运行输出点“运行”时才出来；收起工具窗口时中间的编辑区不重建
const kit = @import("kit");
pub const source = @embedFile("ide.zig");

const WB = kit.workbench;
const L = kit.lucide;

const App = struct {
    running: bool = false,
    layout: ?WB.Layout = null,
    windows: [4]WB.Window = .{
        .{ .id = 0, .title = "文件", .icon = &L.file_text, .anchor = .left },
        .{ .id = 1, .title = "大纲", .icon = &L.list_tree, .anchor = .left_bottom },
        .{ .id = 2, .title = "属性", .icon = &L.sliders_horizontal, .anchor = .right, .detail = "Button.tsx" },
        .{ .id = 3, .title = "运行", .icon = &L.scroll_text, .anchor = .bottom, .show_when_available = true, .actions = true },
    },

    // 顶栏：项目名和“运行”
    pub fn header(app: *App, g: *kit.Gui) void {
        const bar = g.flex(.{ .layout = .{ .align_items = .center, .gap = .sm, .padding = .{ .x = .sm } }, .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .bottom } }, .raw = .{ .min_height_px = 36 } });
        defer bar.end();
        _ = g.strong("演示项目", .{});
        if (g.button("运行", .{ .size = .sm, .icon = &L.play, .disabled = app.running, .layout = .{ .push_end = .on } }).clicked) app.running = true;
    }

    pub fn main(_: *App, g: *kit.Gui) void {
        const p = g.flex(.{ .layout = .{ .padding = .{ .all = .md } }, .text = .{ .family = .mono } });
        defer p.end();
        _ = g.text("export const Button = () => …", .{});
    }

    pub fn window(_: *App, g: *kit.Gui, w: *const WB.Window) void {
        const p = g.flex(.{ .layout = .{ .direction = .column, .padding = .{ .all = .sm } } });
        defer p.end();
        switch (w.id) {
            0 => for ([_][]const u8{ "main.ts", "Button.tsx" }) |f| {
                _ = g.text(f, .{});
            },
            1 => for ([_][]const u8{ "Button", "onClick" }) |f| {
                _ = g.text(f, .{});
            },
            2 => _ = g.small("选中的对象的属性", .{ .tone = .muted }),
            else => g.code("vite ready in 312 ms", .{}),
        }
    }

    pub fn actions(app: *App, g: *kit.Gui, _: *const WB.Window) void {
        if (g.button("停止", .{ .size = .sm, .variant = .ghost }).clicked) app.running = false;
    }
};

pub fn demo(g: *kit.Gui) void {
    const app = g.state(App, g.core.scopeId(0), .{});
    if (app.layout == null) app.layout = .initDefault(&app.windows);
    app.windows[3].available = app.running;
    // 外框：高 24rem、细描边、圆角 md
    const frame = g.flex(.{ .layout = .{ .direction = .column, .overflow = .clip }, .look = .{ .border = .{ .width = .xxs, .color = .border }, .radius = .{ .all = .md } }, .raw = .{ .height_px = 384 } });
    defer frame.end();
    g.workbench("小 IDE", &app.windows, &app.layout.?, app, .{});
}
