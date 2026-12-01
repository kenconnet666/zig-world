//! 材质面板（演示）：Z6 的验收演示，输入框、按钮组、提示浮层、折叠、属性表、数据表拼成的一块编辑器面板。
const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");
const site = @import("../panel.zig");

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

/// 这页的状态（每个字段都要有默认值：热重载换库时新字段用默认值）
pub const State = struct {
    material: Material = .{},
    sort: kit.data_table.Sort(Entity) = .{},
    saved: u32 = 0,
    params_open: bool = true,
};

/// 演示浮层用的最小提示组件（正式的 Tooltip 在组件库里按 vue-tsx-pro 做，临时的）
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

    fn show(g: *kit.Gui, s: []const u8) void {
        const p: Props = .{};
        g.open(@This(), s, &p, g.recipeParts(@TypeOf(recipe), &recipe, .{})).close();
    }
};

pub fn render(st: *State, g: *kit.Gui, force_tip: bool) void {
    var c = g.card(.{ .title = "岩石材质", .layout = .{ .padding = .{ .all = .lg }, .width = .auto }, .look = .{ .shadow = .sm } });
    defer c.end();

    _ = g.textField("名称", &st.material.name, .{ .placeholder = "输入名称", .clearable = true });
    {
        const r = site.row(g, .{});
        defer r.end();
        const save = g.button("保存", .{});
        if (save.clicked) st.saved += 1;
        {
            // 相连的一组：组上的 outline + neutral 是组里按钮的默认值
            const group = g.buttonGroup(.{ .variant = .outline, .tone = .neutral });
            defer group.end();
            _ = g.button("另存为", .{});
            _ = g.button("导出", .{ .loading = true });
            _ = g.iconButton("更多", &kit.lucide.chevron_down, .{});
        }
        // 悬停在“保存”上时在按钮组下方弹出提示（浮层：不占文档流、画在最上面）
        if (save.hovered or force_tip) Tip.show(g, "保存到材质库（Ctrl+S）");
    }
    {
        const p = g.provider(.{ .button = .{ .variant = .soft }, .text = .{ .tone = .muted } });
        defer p.end();
        _ = g.text(g.fmt("已保存 {d} 次；下面的按钮由 provider 统一成浅底", .{st.saved}), .{});
        const r = site.row(g, .{});
        defer r.end();
        _ = g.button("删除", .{ .tone = .danger });
        _ = g.button("信息", .{ .tone = .info });
        _ = g.button("成功", .{ .tone = .success });
        _ = g.button("警告", .{ .tone = .warning });
    }
    const params = g.button("全部参数", .{ .variant = .ghost, .tone = .neutral, .icon_end = &kit.lucide.chevron_down, .parts = &.{ .icon_end = .{ .look = .{ .rotate = if (st.params_open) .half else .none } } } });
    if (g.collapsible(params, &st.params_open, .{})) |s| {
        defer s.end();
        _ = g.propertyGrid("参数", &st.material, .{});
    }
    _ = g.dataTable(Entity, "实体", &entities, .{
        .columns = .{ .id = .{ .title = "编号", .sortable = true }, .name = .{ .title = "名称", .sortable = true }, .kind = .{ .title = "类型" } },
        .sort = &st.sort,
        .viewport = 3 * 28,
    });
}

pub fn deinit(st: *State, g: *kit.Gui) void {
    st.material.name.deinit(g.gpa());
}
