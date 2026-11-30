//! 原型的使用方：材质面板 + 数据表，跑四帧，打印节点树和各种编译期生成的东西。
const std = @import("std");
const ui = @import("ui/root.zig");
const kit = @import("kit/root.zig");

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

const App = struct {
    material: Material = .{},
    entities: []const Entity,
    sort: kit.data_table.Sort(Entity) = .{},
    saved: u32 = 0,
    renamed: u32 = 0,
};

/// 每帧的界面代码：这就是用组件的人写的全部
fn build(u: *ui.Ui, app: *App) void {
    const c = u.card(.{ .title = "岩石材质" });
    defer c.end();

    if (u.textField("名称", &app.material.name, .{ .placeholder = "输入名称", .clearable = true }).committed)
        app.renamed += 1;

    if (u.collapsible("全部参数", .{ .default_open = true })) |s| {
        defer s.end();
        _ = u.propertyGrid("参数", &app.material);
    }

    {
        const g = u.buttonGroup(.{ .variant = .outline, .tone = .neutral });
        defer g.end();
        if (u.button("保存", .{ .icon = .save, .variant = .solid, .tone = .accent }).clicked) app.saved += 1;
        _ = u.button("另存为", .{}); // 外观来自按钮组：outline + neutral
        _ = u.button("导出", .{ .loading = true, .parts = .{ .spinner = .{ .base = .{ .foreground = .accent } } } });
    }
    _ = u.button("删除", .{ .tone = .danger, .variant = .soft, .sx = .{ .align_self = .end } });

    _ = u.dataTable(Entity, "实体", app.entities, .{
        .columns = .{
            .id = .{ .title = "编号", .sortable = true },
            .name = .{ .title = "名称", .sortable = true },
            .kind = .{ .title = "类型" },
        },
        .sort = &app.sort,
        .viewport = 3 * 28,
    });
}

fn find(u: *ui.Ui, component: []const u8, part: []const u8, text: []const u8) u64 {
    for (u.nodes.items) |n| if (std.mem.eql(u8, n.component, component) and std.mem.eql(u8, n.part, part) and std.mem.startsWith(u8, n.text, text)) return n.id;
    return 0;
}

fn dump(u: *ui.Ui) void {
    for (u.nodes.items) |n| {
        var buf: [512]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        const s = n.style.resolve(n.flags);
        inline for (@typeInfo(ui.Sx).@"struct".field_names) |name| {
            const v = @field(s, name);
            if (@intFromEnum(v) != 0) w.print(" {s}={t}", .{ name, v }) catch {};
        }
        const flag: []const u8 = if (n.flags.disabled) " [禁用]" else if (n.flags.pressed) " [按下]" else if (n.flags.hovered) " [悬停]" else "";
        std.debug.print("{[ind]s}{[c]s}.{[p]s} 「{[t]s}」{[f]s}{[sx]s}\n", .{ .ind = "                    "[0 .. n.depth * 2], .c = n.component, .p = n.part, .t = n.text, .f = flag, .sx = w.buffered() });
    }
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    // 主题：所有按钮默认圆角 full，按钮的图标部件改大（真实实现从 assets/theme.jsonc 按 ui.Theme 的结构读）
    const theme: ui.Theme = .{ .button = .{
        .defaults = .{ .radius = .full },
        .styles = .{ .icon = .{ .base = .{ .height = .lg } } },
    } };
    var u: ui.Ui = .init(gpa, &theme, &kit.zh_cn);
    defer u.deinit();

    const entities = [_]Entity{
        .{ .id = 3, .name = "地面", .kind = .mesh },
        .{ .id = 1, .name = "太阳光", .kind = .light },
        .{ .id = 2, .name = "主相机", .kind = .camera },
        .{ .id = 4, .name = "岩石", .kind = .mesh },
    };
    var app: App = .{ .entities = &entities };
    defer app.material.name.deinit(gpa);

    std.debug.print("── button 的属性表（编译期从 Options 生成）──\n{s}\n", .{ui.propsDoc(kit.button.Options)});
    std.debug.print("── 按钮配方：基础 + 3 个档位 + {d} 条组合档位（编译期按 token 命名生成）──\n\n", .{kit.button.recipe.compound.len});

    // 第 1 帧：空闲；第 2 帧：悬停并点击「保存」
    u.beginFrame(.{});
    build(&u, &app);
    u.endFrame();
    const save = find(&u, "button", "root", "保存");
    const name_header = find(&u, "data_table", "header_cell", "名称");
    const name_field = find(&u, "text_field", "root", "名称");
    u.beginFrame(.{ .hovered = save, .pressed = save, .clicked = save });
    build(&u, &app);
    u.endFrame();
    // 第 3 帧：点表头「名称」排序（同一帧里就生效）、在名称框里打字回车
    u.beginFrame(.{ .clicked = name_header, .focused = name_field, .typed = "玄武岩", .enter = true });
    build(&u, &app);
    u.endFrame();
    std.debug.print("── 第 3 帧的节点树（悬停的样式在绘制时求，所以这里不显示）──\n", .{});
    dump(&u);

    // 第 4 帧：换英文，主题换成默认
    const plain: ui.Theme = .{};
    u.setTheme(&plain);
    u.lang = &kit.en_us;
    u.beginFrame(.{ .hovered = save });
    build(&u, &app);
    u.endFrame();
    std.debug.print("\n第 4 帧（英文、默认主题）：", .{});
    for (u.nodes.items) |n| if (std.mem.eql(u8, n.component, "button") and std.mem.eql(u8, n.part, "root") and std.mem.eql(u8, n.text, "保存")) {
        std.debug.print("「保存」悬停时 {any}；", .{n.style.resolve(n.flags).background});
    };
    for (u.nodes.items) |n| if (std.mem.eql(u8, n.part, "spinner")) std.debug.print("加载圈文字「{s}」\n", .{n.text});
    std.debug.print("saved={d} renamed={d} name=「{s}」 排序={any} 节点数 {d}\n", .{ app.saved, app.renamed, app.material.name.items, app.sort.by, u.nodes.items.len });
}

test {
    _ = @import("ui/sx.zig");
    _ = @import("ui/props.zig");
}
