//! 文件选择：接收与拒绝的文件、目录相对路径、字段状态。
const std = @import("std");
const kit = @import("kit");
const ui = @import("ui");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "FileDrop", "将 CSV 拖到区域，或按 Enter / 空格选择文件。`accept` 同时校验拖入和选择的结果。一次选择一批，重复选择同一文件也会再次通知。", @import("import.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "表单状态", "FileDrop 继承 Field 的必填、错误和说明。只读与禁用区域都跳过键盘焦点，拒绝外部拖放。", @import("states.zig"));
        }
    }
    site.example(g, "文件夹与多选", "文件夹会在后台展开，接收项保留目录名及子路径。多选图片时，合格和不合格的文件分别列出。", @import("folders.zig"));
    site.apiHeading(g);
    site.propsTable(g, kit.file_drop, "FileDrop");
}

/// 保存文件名以供下一帧显示。大目录只预览前八项，数量包括所有文件。
pub const Report = struct {
    text: std.ArrayList(u8) = .empty,
    batches: usize = 0,

    pub fn deinit(s: *Report, gpa: std.mem.Allocator) void {
        s.text.deinit(gpa);
    }

    pub fn show(s: *Report, g: *kit.Gui, result: kit.file_drop.Result) void {
        if (result.selection) |batch| {
            s.text.clearRetainingCapacity();
            switch (batch.status) {
                .cancelled => s.text.appendSlice(g.gpa(), "已取消选择") catch @panic("OOM"),
                .failed => s.text.appendSlice(g.gpa(), "读取文件列表失败") catch @panic("OOM"),
                .selected => {
                    s.batches += 1;
                    s.text.print(g.gpa(), "第 {d} 批，接收 {d} 个，拒绝 {d} 个", .{ s.batches, batch.accepted.len, batch.rejected.len }) catch @panic("OOM");
                    for ([_][]const ui.FileInput.Entry{ batch.accepted, batch.rejected }, [_][]const u8{ "接收", "拒绝" }) |entries, label| {
                        for (entries[0..@min(8, entries.len)]) |f| s.text.print(g.gpa(), "\n{s} · {s}", .{ label, f.displayName(g.core.arena()) }) catch @panic("OOM");
                    }
                },
            }
        }
        if (s.text.items.len != 0) _ = g.small(s.text.items, .{ .tone = .muted, .a11y = .{ .role = .status, .live = .polite } });
    }
};
