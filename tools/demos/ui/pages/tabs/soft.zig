// 浅色底：像分段控件；手动切换（方向键只移焦点，Enter / 空格才切换）；标签可带图标
const kit = @import("kit");
pub const source = @embedFile("soft.zig");

const View = enum { preview, code, split };

const snippet =
    \\_ = g.button("保存", .{ .tone = .success, .icon = &kit.lucide.check });
;

pub fn demo(g: *kit.Gui) void {
    const L = kit.lucide;
    const view = g.state(View, g.core.scopeId(0), .preview);
    var t = g.tabs(View, view, .{ .variant = .soft, .size = .sm, .activation = .manual, .label = "查看方式" });
    defer t.end();
    _ = t.tab("预览", .preview, .{ .icon = &L.eye });
    _ = t.tab("代码", .code, .{ .icon = &L.code_xml });
    _ = t.tab("并排（宽屏）", .split, .{ .icon = &L.square_split_horizontal, .disabled = true });
    if (t.panel(.preview)) |p| {
        defer p.end();
        const box = g.flex(.{ .layout = .{ .padding = .{ .all = .lg } }, .look = .{ .radius = .{ .all = .md }, .background = .fill } });
        defer box.end();
        g.prose("这里是效果。activation = .manual：方向键只移动焦点，按 Enter / 空格才切换。", .{});
    }
    if (t.panel(.code)) |p| {
        defer p.end();
        g.codeBlock(snippet, .{ .lang = .zig });
    }
}
