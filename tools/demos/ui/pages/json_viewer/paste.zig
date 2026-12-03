// 粘贴 JSON 看结构：解析出错时提示；“生成 5000 条”看大数据下的虚拟滚动与搜索
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("paste.zig");

const initial =
    \\{
    \\  "name": "zig-world",
    \\  "private": true,
    \\  "workspaces": ["src/*", "tools/*"],
    \\  "engines": { "zig": ">=0.17.1" }
    \\}
;

const State = struct {
    text: std.ArrayList(u8) = .empty,
    /// 上次解析的文字（的散列）和结果
    hash: ?u64 = null,
    parsed: ?std.json.Parsed(std.json.Value) = null,
    err: ?[]const u8 = null,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.text.deinit(gpa);
        if (s.parsed) |p| p.deinit();
    }
};

fn big(gpa: std.mem.Allocator, out: *std.ArrayList(u8)) void {
    out.clearRetainingCapacity();
    out.append(gpa, '[') catch return;
    const levels = [_][]const u8{ "info", "warn", "error" };
    for (0..5000) |i| {
        if (i > 0) out.append(gpa, ',') catch return;
        out.print(gpa, "{{\"id\":{d},\"level\":\"{s}\",\"message\":\"job-{d} finished in {d} ms\"}}", .{ i + 1, levels[i % 3], i % 37, (i * 7) % 1000 }) catch return;
    }
    out.append(gpa, ']') catch return;
}

pub fn demo(g: *kit.Gui) void {
    const gpa = g.core.gpa;
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.hash == null and s.text.items.len == 0) s.text.appendSlice(gpa, initial) catch return;
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    // 文字变了才重新解析
    const h = std.hash.Wyhash.hash(0, s.text.items);
    if (s.hash != h) {
        s.hash = h;
        if (s.parsed) |p| p.deinit();
        s.parsed = null;
        s.err = null;
        if (std.json.parseFromSlice(std.json.Value, gpa, s.text.items, .{ .parse_numbers = false })) |p| s.parsed = p else |e| s.err = @errorName(e);
    }
    {
        const f = g.field("JSON", .{ .err = s.err });
        defer f.end();
        _ = g.textarea("JSON", &s.text, .{ .rows = 5 });
    }
    {
        const row = g.flex(.{ .layout = .{ .gap = .xs } });
        defer row.end();
        if (g.button("生成 5000 条", .{ .size = .sm, .variant = .soft }).clicked) big(gpa, &s.text);
        if (g.button("还原", .{ .size = .sm, .variant = .ghost, .tone = .neutral }).clicked) {
            s.text.clearRetainingCapacity();
            s.text.appendSlice(gpa, initial) catch {};
        }
    }
    if (s.parsed) |*p| g.jsonViewer("解析结果", &p.value, .{ .max_height_px = 288 });
}
