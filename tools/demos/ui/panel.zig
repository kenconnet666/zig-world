//! 演示的界面代码（单独的模块 `panel`）。`zig build run-ui-demo -Dhot=true` 时由 plugin.zig 编成 DLL
//! （改了这个文件、组件库的代码，后台增量编译、换库，状态按字段名搬过去）；不开热重载时直接编进程序。两种方式都走 `update`。
const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");

/// 宿主每帧传进来的上下文（它的形状决定新编的 DLL 能不能换上）
pub const Ctx = struct {
    ui: *kit.Ui,
    /// `--tip`：一直显示提示（截图看浮层用）
    force_tip: bool = false,
    /// `--page <名字>`：显示哪一页（组件对照页和 vue-tsx-pro 文档站同一节的示例一致，截图并排比）
    page: Page = .material,

    pub const Page = enum { material, icons, buttons };

    /// 热重载卸旧插件之前（宿主调）：清掉界面内核里指着插件代码和常量的东西
    pub fn pluginUnloading(c: *Ctx) void {
        c.ui.core.forgetPluginData();
    }
};

const Blend = enum { opaque_, masked, translucent };
const Material = struct {
    name: std.ArrayList(u8) = .empty,
    roughness: f32 = 0.5,
    metallic: bool = false,
    blend: Blend = .opaque_,
    pub const labels = .{ .name = "名称", .roughness = "粗糙度", .metallic = "金属", .blend = "混合" };
};
const Kind = enum { mesh, light, camera };
const Entity = struct { id: u32, name: []const u8, kind: Kind };

const entities = [_]Entity{
    .{ .id = 3, .name = "地面", .kind = .mesh },
    .{ .id = 1, .name = "太阳光", .kind = .light },
    .{ .id = 2, .name = "主相机", .kind = .camera },
    .{ .id = 4, .name = "岩石 01", .kind = .mesh },
    .{ .id = 5, .name = "补光", .kind = .light },
};

/// 演示的状态（每个字段都要有默认值：换库时新字段用默认值）
pub const App = struct {
    material: Material = .{},
    sort: kit.data_table.Sort(Entity) = .{},
    saved: u32 = 0,
};

/// 演示浮层用的最小提示组件（正式的 Tooltip 在组件库里按 vue-tsx-pro 做）
const Tip = struct {
    pub const Part = enum {
        root,
        pub const component = "demo_tip";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{ .root = .{
        .layout = .{ .layer = .overlay, .placement = .bottom_start, .padding = .{ .x = .sm, .y = .xs } },
        .look = .{ .background = .inverse_surface, .foreground = .inverse_text, .radius = .{ .all = .sm }, .shadow = .md },
        .text = .{ .size = .sm },
        .motion = .{ .enter = .scale, .duration = .fast },
    } } };

    fn show(u: *kit.Ui, s: []const u8) void {
        const p: Props = .{};
        u.open(@This(), s, &p, u.recipeParts(@TypeOf(recipe), &recipe, .{})).close();
    }
};

/// 演示用的排列容器（正式的 Flex 在组件库里按 vue-tsx-pro 做）
const Row = struct {
    pub const Part = enum {
        root,
        pub const component = "demo_row";
    };
    pub const Look = struct {};
    pub const Own = struct {};
    pub const docs = .{};
    pub const Props = ui.PropsOf(@This());
    pub const recipe: ui.Recipe(Part, Look) = .{ .base = .{ .root = .{ .layout = .{ .direction = .row, .align_items = .end, .gap = .md } } } };

    fn begin(u: *kit.Ui, p: Props) ui.Scope(Row) {
        return u.open(@This(), "", &p, u.recipeParts(@TypeOf(recipe), &recipe, .{})).scope();
    }
};

pub fn update(app: *App, ctx: *Ctx) void {
    switch (ctx.page) {
        .material => material(app, ctx),
        .icons => icons(ctx),
        .buttons => buttons(ctx),
    }
}

/// 对照 vue-tsx-pro 文档站 /components/button 的"样式""色调""尺寸""不可用""加载中""图标按钮"
fn buttons(ctx: *Ctx) void {
    const u = ctx.ui;
    const c = u.card(.{ .title = "按钮", .layout = .{ .margin = .{ .all = .lg }, .padding = .{ .all = .lg }, .width = .auto, .gap = .lg } });
    defer c.end();
    const L = kit.lucide;
    const variants = .{ .solid, .soft, .surface, .outline, .ghost, .link };
    {
        const r = Row.begin(u, .{ .layout = .{ .align_items = .center } });
        defer r.end();
        inline for (variants) |v| _ = u.button(@tagName(v), .{ .variant = v });
    }
    inline for (.{ .neutral, .accent, .info, .success, .warning, .danger }) |t| {
        const r = Row.begin(u, .{ .layout = .{ .align_items = .center } });
        defer r.end();
        inline for (variants) |v| _ = u.button(@tagName(t), .{ .variant = v, .tone = t });
    }
    {
        const r = Row.begin(u, .{ .layout = .{ .align_items = .center } });
        defer r.end();
        inline for (.{ .xs, .sm, .md, .lg, .xl }) |s| _ = u.button(@tagName(s), .{ .size = s, .icon = &L.plus });
        inline for (.{ .xs, .sm, .md, .lg, .xl }) |s| _ = u.iconButton("设置", &L.settings, .{ .size = s, .variant = .soft });
    }
    {
        const r = Row.begin(u, .{ .layout = .{ .align_items = .center } });
        defer r.end();
        inline for (variants) |v| _ = u.button(@tagName(v), .{ .variant = v, .disabled = true });
        _ = u.button("提交", .{ .disabled = true, .focusable_when_disabled = true });
        _ = u.button("保存", .{ .loading = true });
        _ = u.button("下载", .{ .icon = &L.download, .icon_end = &L.chevron_down, .variant = .outline, .tone = .neutral });
    }
    {
        const r = Row.begin(u, .{ .layout = .{ .align_items = .center } });
        defer r.end();
        inline for (.{ &L.pencil_line, &L.copy, &L.settings, &L.ellipsis, &L.star, &L.trash_2 }) |v| _ = u.iconButton("图标", v, .{});
        _ = u.iconButton("编辑", &L.pencil_line, .{ .variant = .solid, .tone = .accent });
        _ = u.iconButton("删除", &L.trash_2, .{ .tone = .danger });
    }
}

/// 对照 vue-tsx-pro 文档站 /components/icon 的"基础用法"和"尺寸与线宽"
fn icons(ctx: *Ctx) void {
    const u = ctx.ui;
    const c = u.card(.{ .title = "图标", .layout = .{ .margin = .{ .all = .lg }, .padding = .{ .all = .lg }, .width = .auto, .gap = .lg } });
    defer c.end();
    const L = kit.lucide;
    {
        const r = Row.begin(u, .{});
        defer r.end();
        inline for (.{ &L.search, &L.bell, &L.settings, &L.house, &L.user, &L.download, &L.star, &L.trash_2, &L.copy, &L.eye, &L.circle_check, &L.triangle_alert, &L.loader_circle, &L.x }) |v| u.icon(v, .{});
    }
    {
        const r = Row.begin(u, .{});
        defer r.end();
        inline for (.{ .xs, .sm, .md, .lg, .xl }) |s| u.icon(&L.star, .{ .size = s });
        _ = u.text("星标", .{ .size = .xl });
    }
    {
        const r = Row.begin(u, .{ .text = .{ .size = .xxl } });
        defer r.end();
        inline for (.{ .xs, .sm, .md, .lg, .xl }) |s| u.icon(&L.star, .{ .stroke = s });
    }
    {
        const r = Row.begin(u, .{});
        defer r.end();
        inline for (.{ .neutral, .muted, .accent, .success, .warning, .danger, .info }) |t| u.icon(&L.circle_check, .{ .tone = t, .size = .lg });
        u.spinner(.{ .size = .lg });
        u.spinner(.{ .label = "正在加载" });
    }
}

fn material(app: *App, ctx: *Ctx) void {
    const u = ctx.ui;
    const c = u.card(.{ .title = "岩石材质", .layout = .{ .margin = .{ .all = .lg }, .padding = .{ .all = .lg }, .width = .auto }, .look = .{ .shadow = .sm } });
    defer c.end();

    _ = u.textField("名称", &app.material.name, .{ .placeholder = "输入名称", .clearable = true });

    {
        const r = Row.begin(u, .{});
        defer r.end();
        const save = u.button("保存", .{});
        if (save.clicked) app.saved += 1;
        {
            // 相连的一组：组上的 outline + neutral 是组里按钮的默认值
            const g = u.buttonGroup(.{ .variant = .outline, .tone = .neutral });
            defer g.end();
            _ = u.button("另存为", .{});
            _ = u.button("导出", .{ .loading = true });
            _ = u.iconButton("更多", &kit.lucide.chevron_down, .{});
        }
        // 悬停在“保存”上时在按钮组下方弹出提示（浮层：不占文档流、画在最上面）
        if (save.hovered or ctx.force_tip) Tip.show(u, "保存到材质库（Ctrl+S）");
    }
    {
        const p = u.provider(.{ .button = .{ .variant = .soft }, .text = .{ .tone = .muted } });
        defer p.end();
        _ = u.text(u.fmt("已保存 {d} 次；下面的按钮由 provider 统一成浅底", .{app.saved}), .{});
        const row = Row.begin(u, .{});
        defer row.end();
        _ = u.button("删除", .{ .tone = .danger });
        _ = u.button("信息", .{ .tone = .info });
        _ = u.button("成功", .{ .tone = .success });
        _ = u.button("警告", .{ .tone = .warning });
    }
    if (u.collapsible("全部参数", .{ .default_open = true })) |s| {
        defer s.end();
        _ = u.propertyGrid("参数", &app.material, .{});
    }
    _ = u.dataTable(Entity, "实体", &entities, .{
        .columns = .{ .id = .{ .title = "编号", .sortable = true }, .name = .{ .title = "名称", .sortable = true }, .kind = .{ .title = "类型" } },
        .sort = &app.sort,
        .viewport = 3 * 28,
    });
}

pub fn deinit(app: *App, ctx: *Ctx) void {
    app.material.name.deinit(ctx.ui.gpa());
}
