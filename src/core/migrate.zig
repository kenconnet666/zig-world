//! 按字段名搬状态：把旧版本类型的值搬到新版本类型（插件重启保留状态、存档升级，docs/design/lifecycle.md）。
//! 两个类型编译期都已知时用这里；跨 DLL 的热重载拿不到旧类型，要靠运行时的类型描述（Z7 做，规则和这里一致）。
//!
//! 规则（自己定的）：
//! - 同一个类型直接拷贝；结构体按字段名递归，新字段用默认值（没有默认值是编译错误），旧字段丢掉；
//! - 枚举和带标签的联合按成员名；整数放得下才搬，浮点和整数互转；`T` → `?T` 自动包一层；等长数组逐个搬；
//! - 搬不了的字段（类型对不上、枚举成员没了、整数越界、指针类型变了）用新类型的默认值，记进 `Report`。
const std = @import("std");

pub const Report = struct {
    /// 新类型里新加的字段（用了默认值）
    added: u32 = 0,
    /// 旧类型里有、新类型里没有的字段
    dropped: u32 = 0,
    /// 同名但搬不了、退回默认值的字段
    reset: u32 = 0,
};

/// 把 `old` 搬成 `New`。顶层搬不了时返回 null（结构体里的字段搬不了只退回该字段的默认值）。
pub fn migrate(comptime New: type, old: anytype, report: *Report) ?New {
    const Old = @TypeOf(old);
    if (Old == New) return old;
    switch (@typeInfo(New)) {
        .@"struct" => |info| {
            if (@typeInfo(Old) != .@"struct") return null;
            const old_info = @typeInfo(Old).@"struct";
            var out: New = undefined;
            inline for (info.field_names, info.field_types, info.field_attrs) |name, FT, attrs| {
                const default = comptime attrs.defaultValue(FT);
                if (comptime hasField(old_info.field_names, name)) {
                    if (migrate(FT, @field(old, name), report)) |v| {
                        @field(out, name) = v;
                    } else if (default) |d| {
                        @field(out, name) = d;
                        report.reset += 1;
                    } else return null;
                } else if (default) |d| {
                    @field(out, name) = d;
                    report.added += 1;
                } else @compileError("migrate: new field " ++ @typeName(New) ++ "." ++ name ++ " needs a default value");
            }
            inline for (old_info.field_names) |name| if (comptime !hasField(info.field_names, name)) {
                report.dropped += 1;
            };
            return out;
        },
        .@"enum" => return switch (@typeInfo(Old)) {
            .@"enum" => std.meta.stringToEnum(New, @tagName(old)),
            else => null,
        },
        .@"union" => |info| {
            if (@typeInfo(Old) != .@"union" or info.tag_type == null) return null;
            switch (old) {
                inline else => |payload, tag| {
                    inline for (info.field_names, info.field_types) |name, FT| {
                        if (comptime std.mem.eql(u8, name, @tagName(tag))) {
                            if (FT == void) return @unionInit(New, name, {});
                            if (@TypeOf(payload) == void) return null;
                            const v = migrate(FT, payload, report) orelse return null;
                            return @unionInit(New, name, v);
                        }
                    }
                    return null;
                },
            }
        },
        .int => return switch (@typeInfo(Old)) {
            .int => std.math.cast(New, old),
            .float => blk: {
                // 在 f64 里按半开区间 [min, max + 1) 比：maxInt 可能不能精确表示（转 f64 时入到 2^n），用 < 不会放过 2^n
                const x: f64 = @floatCast(old);
                const lo: f64 = @floatFromInt(std.math.minInt(New));
                const hi: f64 = @as(f64, @floatFromInt(std.math.maxInt(New))) + 1;
                break :blk if (std.math.isFinite(x) and x == @trunc(x) and x >= lo and x < hi) @as(New, @intFromFloat(x)) else null;
            },
            else => null,
        },
        .float => return switch (@typeInfo(Old)) {
            .float => @floatCast(old),
            .int => @floatFromInt(old),
            else => null,
        },
        .optional => |info| return switch (@typeInfo(Old)) {
            .optional => if (old) |v| (if (migrate(info.child, v, report)) |m| @as(New, m) else null) else @as(New, null),
            else => if (migrate(info.child, old, report)) |m| @as(New, m) else null,
        },
        .array => |info| {
            const old_info = switch (@typeInfo(Old)) {
                .array => |a| a,
                else => return null,
            };
            if (old_info.len != info.len) return null;
            var out: New = undefined;
            for (old, &out) |o, *n| n.* = migrate(info.child, o, report) orelse return null;
            return out;
        },
        // 指针、切片和其他：类型完全一致才搬（上面已经处理），否则退回默认值
        else => return null,
    }
}

fn hasField(comptime names: []const [:0]const u8, comptime name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

const testing = std.testing;

test "搬状态：同名字段递归搬，新字段用默认值，旧字段丢掉，搬不了的退回默认值" {
    const ToolV1 = enum { select, move, scale, rotate };
    const ToolV2 = enum { select, move, rotate }; // scale 删了
    const PanelV1 = struct { width: u32, visible: bool };
    const PanelV2 = struct { width: u16 = 300, visible: bool = true, pinned: bool = false };
    const V1 = struct {
        zoom: f64,
        tool: ToolV1,
        other_tool: ToolV1,
        panel: PanelV1,
        history: [3]i32,
        selected: u32,
        obsolete: u8,
    };
    const V2 = struct {
        zoom: f32 = 1,
        tool: ToolV2 = .select,
        other_tool: ToolV2 = .select,
        panel: PanelV2 = .{},
        history: [3]i64 = .{ 0, 0, 0 },
        selected: ?u32 = null,
        grid: bool = true,
    };

    var report: Report = .{};
    const old: V1 = .{ .zoom = 2.5, .tool = .move, .other_tool = .scale, .panel = .{ .width = 99_999, .visible = false }, .history = .{ 1, -2, 3 }, .selected = 7, .obsolete = 1 };
    const new = migrate(V2, old, &report).?;
    try testing.expectEqual(2.5, new.zoom);
    try testing.expectEqual(.move, new.tool);
    try testing.expectEqual(.select, new.other_tool); // scale 没了，退回默认值
    try testing.expectEqual(300, new.panel.width); // 99999 放不进 u16，退回默认值
    try testing.expectEqual(false, new.panel.visible);
    try testing.expectEqual([3]i64{ 1, -2, 3 }, new.history);
    try testing.expectEqual(7, new.selected.?);
    try testing.expectEqual(true, new.grid);
    try testing.expectEqual(Report{ .added = 2, .dropped = 1, .reset = 2 }, report); // added：grid、pinned
}

test "搬状态：联合按成员名，可空和浮点整数互转" {
    const A = union(enum) { idle, drag: struct { x: f32 } };
    const B = union(enum) { idle, drag: struct { x: i32, y: i32 = 0 } };
    var report: Report = .{};
    try testing.expectEqual(B{ .drag = .{ .x = 3 } }, migrate(B, A{ .drag = .{ .x = 3 } }, &report).?);
    try testing.expectEqual(null, migrate(B, A{ .drag = .{ .x = 3.5 } }, &report)); // 不是整数，搬不了
    // `A.idle` 传给 anytype 时是标签枚举，不是联合，要写成 @as(A, .idle)
    try testing.expectEqual(B.idle, migrate(B, @as(A, .idle), &report).?);
    try testing.expectEqual(@as(?u8, null), migrate(?u8, @as(?u32, null), &report).?);
    try testing.expectEqual(@as(?u8, 5), migrate(?u8, @as(u32, 5), &report).?);
}
