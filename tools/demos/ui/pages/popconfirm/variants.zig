// 色调与图标、位置与箭头、取消的结果
const kit = @import("kit");
pub const source = @embedFile("variants.zig");

const L = kit.lucide;
const State = struct { undo: bool = false, send: bool = false, archive: bool = false, last: []const u8 = "点按钮试试；点外面或按 Esc 等于取消" };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    {
        const row = g.flex(.{ .layout = .{ .gap = .sm, .wrap = .on } });
        defer row.end();
        {
            const r = g.button("撤回（warning）", .{ .variant = .outline, .tone = .neutral, .icon = &L.undo_2 });
            switch (g.popconfirm(r, &s.undo, "撤回这次提交？", .{ .description = "撤回后审批流程回到草稿，审批人的意见会保留。", .confirm_text = "撤回" })) {
                .confirm => s.last = "已撤回",
                .cancel => s.last = "取消了撤回",
                .none => {},
            }
        }
        {
            const r = g.button("群发（accent、箭头）", .{ .icon = &L.send });
            switch (g.popconfirm(r, &s.send, "发送给全部 248 位客户？", .{ .tone = .accent, .icon = &L.send, .confirm_text = "发送", .placement = .bottom, .arrow = true })) {
                .confirm => s.last = "已发送",
                .cancel => s.last = "取消了发送",
                .none => {},
            }
        }
        const r = g.button("归档（不显示图标）", .{ .variant = .soft, .tone = .neutral, .icon = &L.archive });
        switch (g.popconfirm(r, &s.archive, "归档这个项目？", .{ .no_icon = true, .tone = .neutral, .confirm_text = "归档", .placement = .right })) {
            .confirm => s.last = "已归档",
            .cancel => s.last = "取消了归档",
            .none => {},
        }
    }
    _ = g.small(s.last, .{ .tone = .muted, .a11y = .{ .live = .polite } });
}
