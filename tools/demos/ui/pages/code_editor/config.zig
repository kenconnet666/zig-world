// JSON 配置：改动即时校验（std.json），格式不对时说出在哪儿，点一下跳过去（goTo 定位并聚焦）
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("config.zig");

const initial =
    \\{
    \\  "name": "采购审批",
    \\  "steps": ["提交", "部门经理", "财务复核"],
    \\  "timeoutDays": 3,
    \\}
;

const State = struct {
    code: std.ArrayList(u8) = .empty,
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.code.deinit(gpa);
    }
};

const Check = union(enum) { fields: usize, failed: struct { message: []const u8, line: usize, column: usize } };

/// 解析一遍：对的说有几个字段，错的说错在第几行第几列
fn check(a: std.mem.Allocator, code: []const u8) Check {
    var scanner: std.json.Scanner = .initCompleteInput(a, code);
    var diag: std.json.Diagnostics = .{};
    scanner.enableDiagnostics(&diag);
    const value = std.json.parseFromTokenSourceLeaky(std.json.Value, a, &scanner, .{}) catch |err| return .{ .failed = .{
        .message = a.print("{t}（第 {d} 行第 {d} 列）", .{ err, diag.getLine(), diag.getColumn() }) catch "",
        .line = diag.getLine(),
        .column = diag.getColumn(),
    } };
    return .{ .fields = if (value == .object) value.object.count() else 0 };
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    if (s.code.items.len == 0) s.code.appendSlice(g.gpa(), initial) catch @panic("OOM");
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm } });
    defer col.end();
    const editor = g.codeEditor("流程配置（JSON）", &s.code, .{ .lang = .json, .height_px = 224 });
    switch (check(g.core.arena(), s.code.items)) {
        .fields => |n| _ = g.text(g.fmt("格式正确，{d} 个字段", .{n}), .{ .size = .sm, .tone = .muted }),
        .failed => |f| {
            var alert = g.alert(.{ .tone = .danger, .title = "JSON 格式不对", .description = f.message });
            defer alert.end();
            alert.action();
            if (g.button(g.fmt("跳到第 {d} 行", .{f.line}), .{ .variant = .link, .size = .sm }).clicked) editor.goTo(f.line, f.column);
        },
    }
}
