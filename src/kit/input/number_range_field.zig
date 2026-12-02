//! 数值区间：两个 NumberField 共用格式与边界，各端可空。仅在用户改值且两端倒序时交换。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const number = @import("number_field.zig");
const field = @import("field.zig");

pub const Part = enum {
    root,
    start,
    separator,
    end,
    pub const component = "number_range_field";
};
pub const Look = struct { size: number.Size = .inherit };
pub const Own = struct {
    min: ?f64 = null,
    max: ?f64 = null,
    step: ?f64 = null,
    big_step: ?f64 = null,
    decimals: ?u8 = null,
    min_decimals: ?u8 = null,
    grouping: ?bool = null,
    percent: ?bool = null,
    scale: ?f64 = null,
    unit: ?[]const u8 = null,
    prefix: ?[]const u8 = null,
    suffix: ?[]const u8 = null,
    variant: ?number.Variant = null,
    size: ?number.Size = null,
    radius: ?ui.Radius = null,
    disabled: ?bool = null,
    readonly: ?bool = null,
    invalid: ?bool = null,
    required: ?bool = null,
    placeholder: ?[2][]const u8 = null,
    separator: ?[]const u8 = null,
};
pub const docs = .{
    .min = number.docs.min,
    .max = number.docs.max,
    .step = number.docs.step,
    .big_step = number.docs.big_step,
    .decimals = number.docs.decimals,
    .min_decimals = number.docs.min_decimals,
    .grouping = number.docs.grouping,
    .percent = number.docs.percent,
    .scale = number.docs.scale,
    .unit = number.docs.unit,
    .prefix = number.docs.prefix,
    .suffix = number.docs.suffix,
    .variant = number.docs.variant,
    .size = number.docs.size,
    .radius = number.docs.radius,
    .disabled = number.docs.disabled,
    .readonly = number.docs.readonly,
    .invalid = number.docs.invalid,
    .required = "起始端必填，结束端仍可留空",
    .placeholder = "两端的占位文字，默认取语言包的最小值和最大值",
    .separator = "两端之间的分隔文字，默认 –，读屏跳过",
};
pub const sub = .{ .start = number, .end = number };
pub const managed = .{ .root = .{ .a11y = .{ .role, .label } }, .separator = .{ .a11y = .{.hidden} } };
pub const Props = ui.PropsOf(@This());
const half: ui.KitDiv = .{ .layout = .{ .grow = .on, .width = .none, .min_width = .none } };
pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .sm, .min_width = .none }, .a11y = .{ .role = .group } },
        .start = half,
        .end = half,
        .separator = .{ .layout = .{ .shrink = .off }, .look = .{ .foreground = .text_muted }, .a11y = .{ .hidden = .on } },
    },
    .variants = .{ .size = ui.axisTable(Part, .root, "text", "size", number.Size) },
};

/// value 是 *[2]T 或 *[2]?T。区间提交时改调用方的数组，返回两端合并后的 changed / committed。
pub fn numberRangeField(g: *kit.Gui, label: []const u8, value: anytype, o: Props) ui.Response {
    const Pair = @typeInfo(@TypeOf(value)).pointer.child;
    const array = @typeInfo(Pair).array;
    if (array.len != 2) @compileError("数值区间需要两个端点");
    const T = switch (@typeInfo(array.child)) {
        .optional => |opt| opt.child,
        else => array.child,
    };
    if (@typeInfo(T) != .int and @typeInfo(T) != .float) @compileError("数值区间只接受整数与浮点数");

    var m = g.resolve(@This(), o);
    var fs = field.stateOf(g);
    const access = field.inherit(g, &m);
    fs.disabled = access.disabled;
    fs.readonly = access.readonly;
    fs.invalid = m.invalid orelse fs.invalid;
    fs.required = m.required orelse fs.required;
    fs.description = m.a11y.description orelse fs.description;
    const name = if (label.len != 0) label else fs.label orelse "";
    const el = g.open(@This(), name, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    el.setDisabled(fs.disabled);
    el.patchRoot(&.{ .a11y = .{ .label = name, .description = fs.description, .invalid = if (fs.invalid) .on else .unset } });

    var shared: number.Props = .{ .stepper = false };
    inline for (.{ "min", "max", "step", "big_step", "decimals", "min_decimals", "grouping", "percent", "scale", "unit", "prefix", "suffix", "variant", "size", "radius", "disabled", "readonly", "invalid" }) |key| @field(shared, key) = @field(m, key);
    var result = el.response();
    const before = value.*;
    inline for (.{ Part.start, Part.end }, 0..) |part, index| {
        if (index == 1) el.leaf(.separator, m.separator orelse "–");
        const default_name = g.t(if (index == 0) .range_min else .range_max);
        shared.placeholder = if (m.placeholder) |hints| hints[index] else default_name;
        var endpoint = el.sub(part, shared);
        const endpoint_name = endpoint.a11y.label orelse default_name;
        endpoint.a11y.label = null;
        var state = fs;
        state.required = if (index == 0) fs.required else endpoint.a11y.required == .on;
        g.core.provide(field.State, state);
        const response = g.key(index).numberField(endpoint_name, &value[index], endpoint);
        result.changed = result.changed or response.changed;
        result.committed = result.committed or response.committed;
    }
    if (result.changed) {
        const lower: ?T = value[0];
        const upper: ?T = value[1];
        if (lower != null and upper != null and lower.? > upper.?) {
            std.mem.swap(array.child, &value[0], &value[1]);
            g.core.wakeAt(g.input().time);
        }
        result.changed = !std.meta.eql(before, value.*);
    }
    return result;
}

test "数值区间：从字段取得组名，端点各自命名，任一端可清空，倒序对调后焦点和显示同步" {
    const Demo = struct {
        values: [2]?f64 = .{ 100000, 500000 },
        response: ui.Response = .{ .id = 0 },
        locked: bool = false,
        disabled: bool = false,
        fn build(g: *kit.Gui, d: *@This()) void {
            const f = g.field("预算", .{ .description = "按万元输入", .required = true, .readonly = d.locked, .disabled = d.disabled });
            defer f.end();
            d.response = g.numberRangeField("", &d.values, .{ .min = 0, .scale = 10_000, .suffix = "万元" });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(kit.Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 500, .height = 160 });
    try h.frame();
    const group = try h.get(.{ .component = "number_range_field", .part = "root" });
    const first = try h.get(.{ .role = .spinbutton });
    const second = try h.get(.{ .role = .spinbutton, .nth = 1 });
    const start = first.id();
    const end = second.id();
    const t = std.testing;
    try t.expectEqualStrings("预算", group.node.props.a11y.label.?);
    try t.expectEqualStrings("最小值", first.node.props.a11y.label.?);
    try t.expectEqualStrings("最大值", second.node.props.a11y.label.?);
    try t.expectEqualStrings("按万元输入", second.node.props.a11y.description.?);
    try t.expect(first.node.props.a11y.required == .on and second.node.props.a11y.required != .on);
    try t.expect((try h.get(.{ .component = "number_range_field", .part = "separator" })).node.props.a11y.hidden == .on);
    try t.expect(first.box.w > 0 and @abs(first.box.w - second.box.w) <= 1);
    try h.frameWith(.{ .focus = start });
    try h.frameWith(.{ .focus = start, .assign = .{ .target = start, .text = "70" } });
    try t.expectEqual([2]?f64{ 500000, 700000 }, d.values);
    try t.expect(d.response.changed and d.response.committed);
    try h.frameWith(.{ .focus = start });
    try t.expectEqualStrings("50", (try h.get(.{ .role = .spinbutton })).node.text);
    try t.expect(!d.response.changed and !d.response.committed);
    try h.frameWith(.{ .assign = .{ .target = end, .text = "" } });
    try t.expectEqual([2]?f64{ 500000, null }, d.values);
    try h.frameWith(.{ .range_assign = .{ .target = end, .value = 100000 } });
    try t.expectEqual([2]?f64{ 100000, 500000 }, d.values);
    d.locked = true;
    try h.frameWith(.{ .range_assign = .{ .target = start, .value = 123 } });
    try t.expect(!d.response.changed);
    d.locked = false;
    d.disabled = true;
    try h.frameWith(.{ .assign = .{ .target = end, .text = "" } });
    try t.expectEqual([2]?f64{ 100000, 500000 }, d.values);
}

test "数值区间：整数端点只在有效改值后排序，负数按步长写回" {
    const Demo = struct {
        values: [2]i32 = .{ 20, -10 },
        fn build(g: *kit.Gui, d: *@This()) void {
            _ = g.numberRangeField("库存变动", &d.values, .{ .step = 2, .separator = "至" });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(kit.Gui, *Demo).init(&g, &d, Demo.build, .{});
    try h.frame();
    const end = (try h.get(.{ .role = .spinbutton, .nth = 1 })).id();
    try std.testing.expectEqual([2]i32{ 20, -10 }, d.values);
    try h.frameWith(.{ .assign = .{ .target = end, .text = "无效" } });
    try std.testing.expectEqual([2]i32{ 20, -10 }, d.values);
    try h.frameWith(.{ .range_assign = .{ .target = end, .value = -7 } });
    try std.testing.expectEqual([2]i32{ -8, 20 }, d.values);
}
