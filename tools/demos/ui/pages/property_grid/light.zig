// 灯光的属性：几种之一（点光、聚光、方向光，各有自己的字段）、线性颜色、有默认值的可选强度、写了才开的阴影、列表，
// 和使用方自己的种类（贴图：从一组贴图里选，Renderer 给编辑器）。每次修改落到值上，右边是当前的值
const std = @import("std");
const kit = @import("kit");
const property = kit.property;
pub const source = @embedFile("light.zig");

const Field = property.Field;
const Value = property.Value;

const textures = [_][]const u8{ "cookies/window", "cookies/leaves", "cookies/grid" };

const range = [_]Field{.{ .name = "range", .label = "范围", .type = .{ .number = .{ .min = 0, .unit = "m" } } }};
const spot = [_]Field{
    .{ .name = "angle", .label = "张角", .type = .{ .number = .{ .min = 1, .max = 179, .step = 1, .unit = "°" } } },
    .{ .name = "cookie", .label = "遮罩", .type = .{ .custom = .{ .kind = "texture" } }, .nullable = true },
};
const directional = [_]Field{.{ .name = "direction", .label = "方向", .type = .{ .vector = .{ .size = 3 } } }};
const shadow = [_]Field{
    .{ .name = "size", .label = "图集大小", .type = .{ .choice = .{ .values = &.{ "512", "1024", "2048" } } } },
    .{ .name = "bias", .label = "偏移", .type = .{ .number = .{ .step = 0.001 } } },
};
const layer: property.Type = .string;

const fields = [_]Field{
    .{ .name = "enabled", .label = "开着", .type = .bool },
    .{ .name = "shape", .label = "种类", .type = .{ .variant = .{ .tag = "type", .common = &range, .cases = &.{
        .{ .name = "point", .fields = &.{} },
        .{ .name = "spot", .fields = &spot },
        .{ .name = "directional", .fields = &directional },
    } } } },
    .{ .name = "color", .label = "颜色", .type = .{ .color = .{ .space = .linear } } },
    .{ .name = "intensity", .label = "强度", .description = "不写时是 1", .type = .{ .number = .{ .min = 0, .step = 0.1 } }, .optional = true, .default = .{ .number = 1 } },
    .{ .name = "shadow", .label = "阴影", .description = "写了才投阴影", .optional = true, .type = .{ .object = &shadow } },
    .{ .name = "layers", .label = "照到的层", .type = .{ .list = .{ .item = &layer } } },
};

const initial: Value = .{ .object = &.{
    .{ .key = "enabled", .value = .{ .bool = true } },
    .{ .key = "shape", .value = .{ .object = &.{
        .{ .key = "type", .value = .{ .string = "spot" } },
        .{ .key = "range", .value = .{ .number = 8 } },
        .{ .key = "angle", .value = .{ .number = 45 } },
        .{ .key = "cookie", .value = .null },
    } } },
    .{ .key = "color", .value = .{ .list = &.{ .{ .number = 1 }, .{ .number = 0.8 }, .{ .number = 0.6 } } } },
    .{ .key = "layers", .value = .{ .list = &.{.{ .string = "default" }} } },
} };

const State = struct {
    light: ?property.Owned = null,

    pub fn deinit(s: *State, _: std.mem.Allocator) void {
        if (s.light) |*l| l.deinit();
    }
};

/// 自己的种类：贴图从一组里选
const Textures = struct {
    fn edit(_: *anyopaque, g: *kit.Gui, _: property.Type.Custom, value: Value, label: []const u8) ?property.Edit {
        const opts = comptime blk: {
            var o: [textures.len]kit.ListOption(usize) = undefined;
            for (&o, textures, 0..) |*x, t, i| x.* = .{ .value = i, .label = t };
            break :blk o;
        };
        var sel: ?usize = null;
        for (textures, 0..) |t, i| if (value == .string and std.mem.eql(u8, value.string, t)) {
            sel = i;
        };
        const before = sel;
        _ = g.select(label, &sel, &opts, .{ .size = .sm, .layout = .{ .width = .fill } });
        if (sel) |i| if (before == null or before.? != i) return .{ .path = &.{}, .update = .{ .set = .{ .string = textures[i] } } };
        return null;
    }
    fn empty(_: *anyopaque, _: property.Type.Custom) Value {
        return .{ .string = textures[0] };
    }
};

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.light == null) s.light = property.Owned.init(g.core.gpa, initial) catch @panic("OOM");
    const light = &s.light.?;
    const gr = g.grid(.{ .layout = .{ .min_item = .item_lg, .gap = .lg } });
    defer gr.end();
    if (g.propertyGridWith("灯光", &fields, light.value, .{}, .{ .edit = Textures.edit, .empty = Textures.empty })) |e|
        light.change(g.core.arena(), e) catch @panic("OOM");
    var w: std.Io.Writer.Allocating = .init(g.core.arena());
    property.writeJsonPretty(&w.writer, light.value, 0) catch @panic("OOM");
    _ = g.text(w.written(), .{ .size = .xs, .tone = .muted, .text = .{ .family = .mono } });
}
