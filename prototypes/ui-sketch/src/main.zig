//! 原型的使用方：材质面板 + 数据表，跑几帧，打印节点树。演示属性的四层：主题 → provider → 调用方 → 部件透传。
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

fn build(u: *ui.Ui, app: *App) void {
    const c = u.card(.{ .title = "岩石材质" });
    defer c.end();

    // 部件透传两层：输入框的 clear 部件是 Button，再改到按钮的 icon 部件
    if (u.textField("名称", &app.material.name, .{
        .placeholder = "输入名称",
        .clearable = true,
        .parts = &.{ .clear = .{ .tone = .danger, .parts = &.{ .icon = .{ .look = .{ .foreground = .danger_text } } } } },
    }).committed) app.renamed += 1;

    if (u.collapsible("全部参数", .{ .default_open = true })) |s| {
        defer s.end();
        _ = u.propertyGrid("参数", &app.material, .{});
    }

    {
        const g = u.buttonGroup(.{ .variant = .outline, .tone = .neutral });
        defer g.end();
        if (u.button("保存", .{ .icon = .save, .variant = .solid, .tone = .accent }).clicked) app.saved += 1;
        _ = u.button("另存为", .{}); // 外观来自按钮组（它就是一个 provider）
        _ = u.button("导出", .{ .loading = true, .parts = &.{ .spinner = .{ .look = .{ .foreground = .accent } } } });
    }

    // provider：这一段里所有按钮都变成 ghost、内边距 xl；文字块都变成次要色
    {
        const p = u.provider(.{
            .button = .{ .variant = .ghost, .layout = .{ .padding = .{ .x = .xl } } },
            .text = .{ .tone = .muted },
        });
        defer p.end();
        _ = u.text("危险操作", .{});
        _ = u.button("删除", .{ .tone = .danger, .a11y = .{ .label = "删除材质" } });
    }

    _ = u.dataTable(Entity, "实体", app.entities, .{
        .columns = .{ .id = .{ .title = "编号", .sortable = true }, .name = .{ .title = "名称", .sortable = true }, .kind = .{ .title = "类型" } },
        .sort = &app.sort,
        .viewport = 2 * 28,
    });
}

fn find(u: *ui.Ui, component: []const u8, part: []const u8, text: []const u8) ?*const ui.Node {
    for (u.nodes.items) |*n| if (std.mem.eql(u8, n.component, component) and std.mem.eql(u8, n.part, part) and std.mem.startsWith(u8, n.text, text)) return n;
    return null;
}

/// 打印节点：只列写了的属性（分组.字段=值）
fn dump(u: *ui.Ui) void {
    for (u.nodes.items) |n| {
        var buf: [1024]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        var d = n.props.*;
        d.look = n.props.lookFor(n.flags);
        printSet(&w, "", d);
        const flag: []const u8 = if (n.flags.disabled) " [禁用]" else if (n.flags.hovered) " [悬停]" else "";
        std.debug.print("{[ind]s}{[c]s}.{[p]s} 「{[t]s}」{[f]s}{[sx]s}\n", .{ .ind = "                    "[0 .. n.depth * 2], .c = n.component, .p = n.part, .t = n.text, .f = flag, .sx = w.buffered() });
    }
}

fn printSet(w: *std.Io.Writer, comptime prefix: []const u8, v: anytype) void {
    inline for (@typeInfo(@TypeOf(v)).@"struct".field_names) |name| {
        const f = @field(v, name);
        // 状态样式在绘制时求，这里不重复列
        if (comptime std.mem.eql(u8, name, "states")) continue;
        switch (@typeInfo(@TypeOf(f))) {
            .@"struct" => printSet(w, prefix ++ name ++ ".", f),
            .@"enum" => if (@backingInt(f) != 0) w.print(" {s}{s}={t}", .{ prefix, name, f }) catch {},
            .optional => if (f) |x| switch (@typeInfo(@TypeOf(x))) {
                .pointer => w.print(" {s}{s}=「{s}」", .{ prefix, name, x }) catch {},
                else => w.print(" {s}{s}={any}", .{ prefix, name, x }) catch {},
            },
            else => {},
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    // 主题（真实实现从 theme.jsonc 按 ui.Theme 的结构读）：所有按钮圆角 full，按钮的图标部件放大
    const theme: ui.Theme = .{ .button = .{ .radius = .full, .parts = &.{ .icon = .{ .layout = .{ .height = .lg } } } } };
    var u: ui.Ui = .init(gpa, &theme, &kit.zh_cn);
    defer u.deinit();

    const entities = [_]Entity{
        .{ .id = 3, .name = "地面", .kind = .mesh },
        .{ .id = 1, .name = "太阳光", .kind = .light },
        .{ .id = 2, .name = "主相机", .kind = .camera },
    };
    var app: App = .{ .entities = &entities };
    defer app.material.name.deinit(gpa);

    std.debug.print("── button 的属性表（编译期生成）──\n{s}\n", .{ui.propsDoc(kit.button)});
    std.debug.print("── text_field 的属性表 ──\n{s}\n\n", .{ui.propsDoc(kit.text_field)});

    u.beginFrame(.{});
    build(&u, &app);
    u.endFrame();
    const save = find(&u, "button", "root", "保存").?.id;
    const name_field = find(&u, "text_field", "root", "名称").?.id;
    u.beginFrame(.{ .hovered = save, .clicked = save, .focused = name_field, .typed = "玄武岩", .enter = true });
    build(&u, &app);
    u.endFrame();
    // 第 3 帧：名称框有内容了，清除按钮出现
    u.beginFrame(.{ .hovered = save });
    build(&u, &app);
    u.endFrame();
    std.debug.print("── 第 3 帧的节点树 ──\n", .{});
    dump(&u);
    std.debug.print("\nsaved={d} renamed={d} name=「{s}」 节点数 {d}\n", .{ app.saved, app.renamed, app.material.name.items, u.nodes.items.len });
}

test {
    _ = @import("ui/props.zig");
    _ = @import("kit/tests.zig");
}
