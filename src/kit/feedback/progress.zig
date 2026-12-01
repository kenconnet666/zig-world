//! 进度条：有 value 时是完成比例，没有时是不确定进度（一段色块来回扫）。对照 vue-tsx-pro feedback/Progress 的条形。
//!
//!   _ = g.progress(.{ .value = 38, .label = "上传中" });                      // 上方一行：标签和百分比
//!   _ = g.progress(.{ .value = 38.6, .max = 50, .label = "存储空间", .value_label = "38.6 / 50 GB", .tone = .warning });
//!   _ = g.progress(.{ .label = "正在准备" });                                  // 不确定进度
//!
//! 外观同对面：轨道是填充色、高 0.375em（xs × 1.5）、圆角 full，进度是色调色；标签行标签在左、数值在右（次要色）。
//! 读屏：role progressbar，值念百分比（或 value_text）。
//!
//! 和 vue-tsx-pro 的不同：值是 f32（对面支持 bigint、Decimal）。
//! 未做（记下）：环形（shape = circle，要画圆弧）、目标线（target）、量表区间（bands、role meter）、进度变化时宽度的过渡动画、字号档位。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    header,
    label,
    value_label,
    track,
    indicator,
    pub const component = "progress";
};

pub const Tone = enum { neutral, accent, info, success, warning, danger };
pub const Look = struct { tone: Tone = .accent, radius: ui.Radius = .full };

pub const Own = struct {
    tone: ?Tone = null,
    radius: ?ui.Radius = null,
    /// 当前值；不写时是不确定进度
    value: ?f32 = null,
    /// 最大值，默认 100
    max: ?f32 = null,
    /// 上方的标签（同时是读屏名称）
    label: ?[]const u8 = null,
    /// 数值文字，替换默认的百分比（只是显示）
    value_label: ?[]const u8 = null,
    /// 读屏念的取值文字；默认是百分比
    value_text: ?[]const u8 = null,
    /// 在标签行右侧显示数值；有 label 或 value_label 时默认显示，不确定进度时不显示
    show_value_label: ?bool = null,
};

pub const docs = .{
    .tone = "色调，默认 accent",
    .radius = "圆角，默认 full",
    .value = "当前值；不写时是不确定进度",
    .max = "最大值，默认 100",
    .label = "上方的标签（同时是读屏名称）",
    .value_label = "数值文字，替换默认的百分比（只是显示）",
    .value_text = "读屏念的取值文字；默认是百分比",
    .show_value_label = "在标签行右侧显示数值；有 label 时默认显示",
};

pub const managed = .{ .track = .{ .a11y = .{ .role, .value_text, .label } } };
pub const Props = ui.PropsOf(@This());

fn toneTable() std.enums.EnumFieldStruct(Tone, ui.PartDivs(Part), .{}) {
    var t: std.enums.EnumFieldStruct(Tone, ui.PartDivs(Part), .{}) = .{};
    for (@typeInfo(Tone).@"enum".field_names) |name| {
        @field(t, name) = .{ .indicator = .{ .look = .{ .background = if (std.mem.eql(u8, name, "neutral")) .inverse_surface else @field(ui.Color, name) } } };
    }
    return t;
}

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .column, .gap = .xs, .width = .fill } },
        .header = .{ .layout = .{ .direction = .row, .align_items = .baseline, .justify = .between, .gap = .sm } },
        .value_label = .{ .look = .{ .foreground = .text_muted }, .a11y = .{ .hidden = .on }, .text = .{ .tabular = .on } },
        // 轨道高 xs × 1.5 = 0.375em；进度的位置是绝对的（不确定进度的色块从左边外面扫进来），轨道裁掉超出的
        .track = .{ .layout = .{ .width = .fill, .overflow = .clip }, .look = .{ .background = .fill }, .a11y = .{ .role = .progressbar }, .raw = .{ .height_em = 0.375 } },
        .indicator = .{ .layout = .{ .height = .fill }, .a11y = .{ .hidden = .on } },
    },
    .variants = .{
        .tone = toneTable(),
        .radius = .{
            .unset = .{},
            .none = .{},
            .xs = .{ .track = .{ .look = .{ .radius = .{ .all = .xs } } }, .indicator = .{ .look = .{ .radius = .{ .all = .xs } } } },
            .sm = .{ .track = .{ .look = .{ .radius = .{ .all = .sm } } }, .indicator = .{ .look = .{ .radius = .{ .all = .sm } } } },
            .md = .{ .track = .{ .look = .{ .radius = .{ .all = .md } } }, .indicator = .{ .look = .{ .radius = .{ .all = .md } } } },
            .lg = .{ .track = .{ .look = .{ .radius = .{ .all = .lg } } }, .indicator = .{ .look = .{ .radius = .{ .all = .lg } } } },
            .xl = .{ .track = .{ .look = .{ .radius = .{ .all = .xl } } }, .indicator = .{ .look = .{ .radius = .{ .all = .xl } } } },
            .full = .{ .track = .{ .look = .{ .radius = .{ .all = .full } } }, .indicator = .{ .look = .{ .radius = .{ .all = .full } } } },
        },
    },
};

/// 不确定进度：40% 宽的色块从左边外面扫到右边外面，一趟 1.5 秒
const sweep = 1.5;

pub fn progress(g: *Gui, o: Props) ui.Response {
    const m = g.resolve(@This(), o);
    const el = g.open(@This(), m.label orelse "", &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    defer el.close();
    const max = m.max orelse 100;
    const percent: ?f32 = if (m.value) |v| std.math.clamp(if (max > 0) v / max * 100 else 0, 0, 100) else null;
    const pct_text = if (percent) |p| g.core.fmt("{d}%", .{@round(p)}) else "";
    const show_value = (m.show_value_label orelse (m.label != null or m.value_label != null)) and percent != null;
    if (m.label != null or show_value) {
        const h = el.child(.header, "");
        defer h.close();
        h.leaf(.label, m.label orelse "");
        if (show_value) h.leaf(.value_label, m.value_label orelse pct_text);
    }
    const track = el.child(.track, m.label orelse "");
    defer track.close();
    track.patchRoot(&.{ .a11y = .{ .label = m.label, .value_text = m.value_text orelse (if (percent != null) pct_text else null) } });
    if (percent) |p| {
        track.leafWith(.indicator, "", &.{ .raw = .{ .width_pct = p } });
    } else {
        // 不确定进度：按时间算色块的位置（同对面 translateX(-100%) → 250% 的关键帧），一直要下一帧
        const now = g.input().time;
        const k: f32 = @floatCast(@mod(now, sweep) / sweep);
        track.leafWith(.indicator, "", &.{ .raw = .{ .width_pct = 40, .left_pct = -40 + k * 140 } });
        g.core.wakeAt(now + 1.0 / 60.0);
    }
    return el.response();
}

test "进度条：宽度按比例、读屏是 progressbar 和百分比；标签行显示百分比；不确定进度的色块随时间移动" {
    const D = struct {
        fn build(g: *Gui, _: *u8) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md, .width = .fill } });
            defer col.end();
            _ = g.progress(.{ .value = 25, .label = "上传中" });
            _ = g.progress(.{ .label = "正在准备" });
        }
    };
    const theme: kit.Theme = .{};
    var g: Gui = .init(std.testing.allocator, &theme, &kit.zh_cn);
    defer g.deinit();
    var d: u8 = 0;
    var h = ui.Harness(Gui, *u8).init(&g, &d, D.build, .{ .width = 400 });
    try h.frame();
    const track = try h.get(.{ .component = "progress", .part = "track", .text = "上传中" });
    const ind = try h.get(.{ .component = "progress", .part = "indicator" });
    try std.testing.expectApproxEqAbs(track.box.w * 0.25, ind.box.w, 1);
    try std.testing.expectEqual(ui.Role.progressbar, track.node.props.a11y.role);
    try std.testing.expectEqualStrings("25%", track.node.props.a11y.value_text.?);
    try std.testing.expectEqual(@as(usize, 1), h.count(.{ .component = "progress", .part = "value_label", .text = "25%" }));
    const x0 = (try h.get(.{ .component = "progress", .part = "indicator", .nth = 1 })).box.x;
    try h.advance(0.5);
    const x1 = (try h.get(.{ .component = "progress", .part = "indicator", .nth = 1 })).box.x;
    try std.testing.expect(x1 > x0);
}
