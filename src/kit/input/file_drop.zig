//! 文件选择与外部拖入。返回这一帧接收和拒绝的路径；格式校验、读取或导入文件由调用方执行。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const field = @import("field.zig");

pub const Part = enum {
    root,
    icon,
    hint,
    description,
    pub const component = "file_drop";
};
pub const Look = struct { invalid: bool = false, locked: bool = false };
pub const Own = struct {
    accept: ?[]const u8 = null,
    multiple: ?bool = null,
    directory: ?bool = null,
    disabled: ?bool = null,
    readonly: ?bool = null,
    required: ?bool = null,
    invalid: ?bool = null,
    hint: ?[]const u8 = null,
    description: ?[]const u8 = null,
    icon: ?*const ui.Vector = null,
};
pub const docs = .{
    .accept = "用逗号分开的文件后缀、完整 MIME 或媒体通配符；空值接受所有文件",
    .multiple = "接收所有合格文件，默认只取批次内第一个合格文件",
    .directory = "选择或拖入目录，在后台枚举文件并给出从目录名开始的相对路径",
    .disabled = "禁止拖入和打开选择器",
    .readonly = "只读，同文件输入的不可用状态",
    .required = "向读屏报告必填",
    .invalid = "校验未通过，使用错误边框并通知读屏",
    .hint = "可见的操作提示，默认取语言包",
    .description = "提示下方的类型或使用说明",
    .icon = "提示上方的装饰图标，默认上传",
};
pub const Props = ui.PropsOf(@This());
pub const managed = .{ .root = .{ .a11y = .{.role} } };
pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .direction = .column, .align_items = .center, .justify = .center, .width = .fill, .padding = .{ .all = .lg }, .gap = .xs },
            .raw = .{ .min_height_em = 8 },
            .look = .{
                .background = .surface,
                .foreground = .text,
                .border = .{ .width = .xs, .color = .border_strong, .dashed = .on },
                .radius = .{ .all = .md },
            },
            .input = .{ .cursor = .pointer, .focusable = .on },
            .a11y = .{ .role = .button },
            .text = .{ .@"align" = .center },
            .states = .{
                .hover = .{ .border_color = .accent },
                .focus = .{ .ring = .accent },
                .open = .{ .border_color = .accent, .background = .accent_soft },
            },
            .motion = .{ .transition = .colors, .duration = .fast },
        },
        .icon = .{ .raw = .{ .width_em = 1.5, .height_em = 1.5 }, .look = .{ .foreground = .text_muted }, .a11y = .{ .hidden = .on } },
        .hint = .{ .text = .{ .weight = .medium } },
        .description = .{ .text = .{ .size = .sm }, .look = .{ .foreground = .text_muted } },
    },
    .variants = .{
        .invalid = .{ .true = .{ .root = .{ .look = .{ .border = .{ .color = .danger } }, .states = .{ .open = .{ .border_color = .danger } } } } },
        .locked = .{ .true = .{ .root = .{ .look = .{ .opacity = .disabled }, .input = .{ .cursor = .not_allowed, .focusable = .off } } } },
    },
};

/// 切片与其中的路径有效到宿主开始构建下一帧。延后导入或保存历史时，调用方复制需要的路径。
pub const Selection = struct {
    status: @FieldType(ui.FileInput.Batch, "status"),
    accepted: []const ui.FileInput.Entry,
    rejected: []const ui.FileInput.Entry,
};
pub const Result = struct { response: ui.Response, selection: ?Selection = null };
pub const Area = struct {
    el: ui.El(Self),
    options: Props,
    result: Result,

    pub fn end(area: Area) Result {
        area.el.close();
        return area.result;
    }
};
const Self = @This();

pub fn fileDrop(g: *kit.Gui, label: []const u8, options: Props) Result {
    const area = fileDropScope(g, label, options);
    area.el.vectorLeaf(.icon, area.options.icon orelse &kit.lucide.upload, null);
    area.el.leaf(.hint, area.options.hint orelse g.t(.file_drop_hint));
    if (area.options.description) |d| if (d.len > 0) area.el.leaf(.description, d);
    return area.end();
}

/// 自定义外观时在作用域内构建内容；整个区域承担键盘焦点与文件选择动作。
pub fn fileDropScope(g: *kit.Gui, label: []const u8, options: Props) Area {
    var m = g.resolve(@This(), options);
    var fs = field.stateOf(g);
    const disabled, const readonly = field.inherit(g, &m);
    const locked = disabled or readonly;
    fs.required = m.required orelse fs.required;
    const name = m.a11y.label orelse if (label.len != 0) label else fs.label orelse m.hint orelse g.t(.file_drop_hint);
    const el = g.open(@This(), name, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{ .invalid = m.invalid orelse false, .locked = locked }));
    el.setDisabled(locked);
    const zone = g.core.fileZone(el.id(), m.directory orelse false);
    const dragging = !locked and zone.token == g.input().file_drag;
    var semantics: ui.KitDiv = .{ .a11y = .{ .label = name, .description = m.a11y.description orelse if (m.description) |own| (if (fs.description) |other| g.fmt("{s} {s}", .{ own, other }) else own) else fs.description } };
    fs.describe(&semantics, m.invalid);
    el.patchRoot(&semantics);
    el.setFlags(.{ .open = dragging });
    var result: Result = .{ .response = el.response() };
    if (!locked) {
        if (result.response.clicked) g.core.file_request = .{ .target = zone.token, .options = .{ .accept = m.accept orelse "", .directory = zone.directory, .multiple = m.multiple orelse false } };
        if (g.input().file_batch) |batch| if (batch.target == zone.token) {
            const a = g.core.arena();
            var accepted: std.ArrayList(ui.FileInput.Entry) = .empty;
            var rejected: std.ArrayList(ui.FileInput.Entry) = .empty;
            for (batch.entries) |entry| {
                if (!entry.matches(m.accept orelse "")) {
                    rejected.append(a, entry) catch @panic("OOM");
                } else if (zone.directory or (m.multiple orelse false) or accepted.items.len == 0) {
                    accepted.append(a, entry) catch @panic("OOM");
                }
            }
            result.selection = .{ .status = batch.status, .accepted = accepted.items, .rejected = rejected.items };
            result.response.changed = accepted.items.len > 0;
            result.response.committed = result.response.changed;
        };
    }
    return .{ .el = el, .options = m, .result = result };
}

test "文件接收区：鼠标与键盘激活、裁剪内命中和禁用字段" {
    const Demo = struct {
        locked: bool = false,
        fn build(g: *kit.Gui, d: *@This()) void {
            const group = g.field("资源清单", .{ .required = true, .description = "请补齐清单", .invalid = true, .readonly = d.locked });
            defer group.end();
            _ = g.fileDrop("", .{ .accept = ".json", .description = "项目数据" });
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(kit.Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 480, .height = 320 });
    try h.frame();
    const n = try h.get(.{ .component = "file_drop", .part = "root" });
    const id = n.id();
    const pos = n.center();
    const target = ui.fileDropTarget(&g.core, &h.arranged.?, pos).?;
    try std.testing.expectEqualStrings("资源清单", n.node.props.a11y.label.?);
    try std.testing.expectEqualStrings("项目数据 请补齐清单", n.node.props.a11y.description.?);
    try std.testing.expect(n.node.props.a11y.required == .on and n.node.props.a11y.invalid == .on);
    try std.testing.expect(ui.fileDropTarget(&g.core, &h.arranged.?, .{ -5, -5 }) == null);
    try h.press(.tab);
    try h.press(.enter);
    try std.testing.expectEqual(target.token, g.core.file_request.?.target);
    try std.testing.expectEqualStrings(".json", g.core.file_request.?.options.accept);
    d.locked = true;
    try h.frame();
    try std.testing.expect(ui.fileDropTarget(&g.core, &h.arranged.?, pos) == null);
    try std.testing.expect(!ui.hasFileReceiver(&g.core, target.token));
    try h.frameWith(.{ .activate = id });
    try std.testing.expect(g.core.file_request == null);
}

test "文件接收区：祖先裁剪和模态浮层会阻止背后的外部文件接收区" {
    const Demo = struct {
        modal: bool = false,
        fn build(g: *kit.Gui, d: *@This()) void {
            {
                const view = g.scrollArea(.{ .raw = .{ .height_px = 50, .width_px = 200 } });
                defer view.end();
                const zone = g.fileDropScope("自定义导入", .{ .layout = .{ .shrink = .off } });
                _ = g.text("素材", .{});
                _ = zone.end();
            }
            if (d.modal) {
                const overlay = g.flex(.{ .layout = .{ .layer = .overlay, .placement = .center }, .input = .{ .scope = .modal }, .raw = .{ .width_px = 40, .height_px = 30 } });
                overlay.end();
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: Demo = .{};
    var h = ui.Harness(kit.Gui, *Demo).init(&g, &d, Demo.build, .{ .width = 400, .height = 200 });
    try h.frame();
    const view = try h.get(.{ .component = "scroll_area" });
    const inside = [2]f32{ view.box.x + 10, view.box.y + 10 };
    try std.testing.expect(ui.fileDropTarget(&g.core, &h.arranged.?, inside) != null);
    try std.testing.expect(ui.fileDropTarget(&g.core, &h.arranged.?, .{ inside[0], view.box.y + 65 }) == null);
    d.modal = true;
    try h.frame();
    try std.testing.expect(ui.fileDropTarget(&g.core, &h.arranged.?, inside) == null);
}

test "文件接收区：混合批次分别返回、单选取首个合格项、重开后丢弃旧结果" {
    var g = kit.testGui();
    defer g.deinit();
    g.beginFrame(.{});
    const first = g.fileDrop("图纸", .{});
    g.endFrame();
    const token = g.core.currentState(ui.FileInput.Zone, first.response.id).?.token;
    const entries = [_]ui.FileInput.Entry{
        .{ .path = "a.csv", .mime = "text/csv" },
        .{ .path = "a.PNG", .mime = "image/png" },
        .{ .path = "b.jpg", .mime = "image/jpeg" },
        .{ .path = "absent.png", .problem = .unreadable },
    };
    const input: ui.Input = .{ .file_drag = token, .file_batch = .{ .target = token, .entries = &entries } };
    g.beginFrame(input);
    const one = g.fileDrop("图纸", .{ .accept = "IMAGE/*" });
    try std.testing.expect(g.core.nodeById(one.response.id).?.flags.open);
    try std.testing.expect(one.response.committed);
    try std.testing.expectEqual(1, one.selection.?.accepted.len);
    try std.testing.expectEqualStrings("a.PNG", one.selection.?.accepted[0].name());
    try std.testing.expectEqual(2, one.selection.?.rejected.len);
    g.endFrame();
    g.beginFrame(input);
    const many = g.fileDrop("图纸", .{ .accept = "image/*", .directory = true });
    try std.testing.expectEqual(2, many.selection.?.accepted.len);
    g.endFrame();
    g.beginFrame(.{});
    g.endFrame();
    g.beginFrame(input);
    const remounted = g.fileDrop("图纸", .{});
    try std.testing.expectEqual(one.response.id, remounted.response.id);
    try std.testing.expect(remounted.selection == null);
    try std.testing.expect(!g.core.nodeById(remounted.response.id).?.flags.open);
    g.endFrame();
}
