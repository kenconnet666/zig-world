//! 列表类输入共用的选项模型（Select、Listbox，以后的 Combobox）：选项、显示顺序（分组）、跳过不可用的项、
//! 单选 / 多选的选择模型、按字母跳转。对照 vue-tsx-pro input/select/list-state、utils/data/selection。
const std = @import("std");
const ui = @import("ui");

/// 一个选项（同对面的 ListboxOption）
pub fn Option(comptime T: type) type {
    return struct {
        value: T,
        label: []const u8,
        icon: ?*const ui.Vector = null,
        /// 文字下面的说明（小一号、次要色）
        description: ?[]const u8 = null,
        /// 分组名：同组的排在一起，组前有标题
        group: ?[]const u8 = null,
        disabled: bool = false,
    };
}

/// 值指针 P（`*T` 或 `*?T`）里的 T
pub fn Value(comptime P: type) type {
    const C = @typeInfo(P).pointer.child;
    return switch (@typeInfo(C)) {
        .optional => |o| o.child,
        else => C,
    };
}

pub fn eql(comptime T: type, a: T, b: T) bool {
    if (T == []const u8) return std.mem.eql(u8, a, b);
    return std.meta.eql(a, b);
}

/// 值的散列（字符串按内容，其余按字节）：跨帧记“还是不是同一个值”、按值缓存文字时用
pub fn hashValue(comptime T: type, v: T) u64 {
    return if (T == []const u8) std.hash.Wyhash.hash(1, v) else std.hash.Wyhash.hash(1, std.mem.asBytes(&v));
}

pub fn indexOfValue(comptime T: type, items: []const Option(T), v: T) ?usize {
    for (items, 0..) |it, i| if (eql(T, it.value, v)) return i;
    return null;
}

/// 选项匹配搜索词吗：文字包含它（忽略 ASCII 大小写）；with_description 时说明包含也算（按编号搜：编号放在说明里）
pub fn matches(comptime T: type, it: Option(T), query: []const u8, with_description: bool) bool {
    if (query.len == 0 or std.ascii.findIgnoreCase(it.label, query) != null) return true;
    if (with_description) if (it.description) |d| return std.ascii.findIgnoreCase(d, query) != null;
    return false;
}

/// 显示顺序：搜索词过滤后，没有分组的在前、各组按第一次出现的顺序、组内保持原顺序（同对面 list-state 的 grouped）
pub fn displayOrder(comptime T: type, a: std.mem.Allocator, items: []const Option(T), query: []const u8) []usize {
    return displayOrderWith(T, a, items, query, false);
}

/// 同 displayOrder，with_description 时说明匹配也留下
pub fn displayOrderWith(comptime T: type, a: std.mem.Allocator, items: []const Option(T), query: []const u8, with_description: bool) []usize {
    var shown: std.ArrayList(usize) = .empty;
    for (items, 0..) |it, i| {
        if (matches(T, it, query, with_description)) shown.append(a, i) catch @panic("OOM");
    }
    var out = std.ArrayList(usize).initCapacity(a, shown.items.len) catch @panic("OOM");
    for (shown.items) |i| if (items[i].group == null) out.appendAssumeCapacity(i);
    var k: usize = 0;
    while (k < shown.items.len) : (k += 1) {
        const g = items[shown.items[k]].group orelse continue;
        // 这一组第一次出现时把整组接上
        const first = for (shown.items[0..k]) |j| {
            if (items[j].group) |h| if (std.mem.eql(u8, g, h)) break false;
        } else true;
        if (!first) continue;
        for (shown.items[k..]) |j| if (items[j].group) |h| if (std.mem.eql(u8, g, h)) out.appendAssumeCapacity(j);
    }
    return out.items;
}

/// 不可用的跳过：从位置 at 起朝 dir 找第一个可用的（找不到再朝反方向）
pub fn nearestEnabled(comptime T: type, items: []const Option(T), order: []const usize, at: usize, dir: i2) ?usize {
    if (order.len == 0) return null;
    var p: isize = @intCast(@min(at, order.len - 1));
    const d: isize = if (dir < 0) -1 else 1;
    for (0..2) |pass| {
        var q = p;
        const step = if (pass == 0) d else -d;
        while (q >= 0 and q < order.len) : (q += step) if (!items[order[@intCast(q)]].disabled) return @intCast(q);
        p = @intCast(@min(at, order.len - 1));
    }
    return null;
}

pub fn positionOf(order: []const usize, item: ?usize) ?usize {
    const i = item orelse return null;
    return std.mem.findScalar(usize, order, i);
}

/// ↑↓ / Page 移动高亮：从当前高亮项走 step 步（没有高亮时从头或尾算起）、夹在两端，落到不可用的就朝走的方向找最近的可用项。
/// 返回新的高亮项（items 的下标）；step 为 0 或没有可选的项时返回 null
pub fn stepActive(comptime T: type, items: []const Option(T), order: []const usize, active: ?usize, step: isize) ?usize {
    if (step == 0 or order.len == 0) return null;
    const n: isize = @intCast(order.len);
    const target: isize = if (positionOf(order, active)) |c| @as(isize, @intCast(c)) + step else if (step > 0) step - 1 else n + step;
    const p = nearestEnabled(T, items, order, @intCast(std.math.clamp(target, 0, n - 1)), if (step > 0) 1 else -1) orelse return null;
    return order[p];
}

/// 单选的选择模型：值是 `*T` 或 `*?T`
pub fn Single(comptime P: type) type {
    return struct {
        value: P,
        changed: bool = false,
        pub const T = Value(P);
        pub const multiple = false;
        pub const optional = @typeInfo(@typeInfo(P).pointer.child) == .optional;
        const S = @This();
        pub fn get(s: *const S) ?T {
            return s.value.*;
        }
        pub fn count(s: *const S) usize {
            return @intFromBool(s.get() != null);
        }
        pub fn at(s: *const S, _: usize) T {
            return s.get().?;
        }
        pub fn isSelected(s: *const S, v: T) bool {
            return if (s.get()) |x| eql(T, v, x) else false;
        }
        /// 再选已选的一项不取消（同原生 select；要清空用清空按钮）
        pub fn pick(s: *S, v: T) void {
            if (s.isSelected(v)) return;
            s.value.* = v;
            s.changed = true;
        }
        /// 切换：再点已选的一项取消（只有可空的值能取消，required 时不取消；同对面 Listbox 的单选）
        pub fn toggle(s: *S, v: T, required: bool) void {
            if (s.isSelected(v)) {
                if (!required) s.clear();
            } else s.pick(v);
        }
        pub fn clear(s: *S) void {
            if (optional and s.get() != null) {
                s.value.* = null;
                s.changed = true;
            }
        }
        pub fn removeAt(_: *S, _: usize) void {}
    };
}

/// 多选的选择模型：已选的值按选中的顺序放在调用方的列表里
pub fn Many(comptime E: type) type {
    return struct {
        list: *std.ArrayList(E),
        gpa: std.mem.Allocator,
        changed: bool = false,
        pub const T = E;
        pub const multiple = true;
        pub const optional = true;
        const S = @This();
        pub fn count(s: *const S) usize {
            return s.list.items.len;
        }
        pub fn at(s: *const S, k: usize) T {
            return s.list.items[k];
        }
        fn find(s: *const S, v: T) ?usize {
            for (s.list.items, 0..) |x, k| if (eql(T, v, x)) return k;
            return null;
        }
        pub fn isSelected(s: *const S, v: T) bool {
            return s.find(v) != null;
        }
        /// 切换：已选的取消、没选的加在末尾
        pub fn pick(s: *S, v: T) void {
            if (s.find(v)) |k| _ = s.list.orderedRemove(k) else s.list.append(s.gpa, v) catch @panic("OOM");
            s.changed = true;
        }
        pub fn toggle(s: *S, v: T, _: bool) void {
            s.pick(v);
        }
        pub fn clear(s: *S) void {
            if (s.list.items.len == 0) return;
            s.list.clearRetainingCapacity();
            s.changed = true;
        }
        pub fn removeAt(s: *S, k: usize) void {
            _ = s.list.orderedRemove(k);
            s.changed = true;
        }
    };
}

test "名称定位：同帧多个字符、重复字符轮换、超时、重音、长前缀与禁用项" {
    const a = std.testing.allocator;
    var t: Typeahead = .{};
    defer t.deinit(a);
    const Items = struct { label: []const u8, disabled: bool = false };
    const ls = [_]Items{
        .{ .label = " Export" },                               .{ .label = "Export all" },
        .{ .label = "Édition" },
        .{ .label = "Elevate", .disabled = true },             .{ .label = "Eleven" },
        .{ .label = "方案甲" },
        .{ .label = "方案乙" },
        .{ .label = "abcdefghijklmnopqrstuvwxyz0123456789A" }, .{ .label = "abcdefghijklmnopqrstuvwxyz0123456789B" },
    };
    try std.testing.expectEqual(1, t.find(a, &ls, null, 0, "e", 0));
    try std.testing.expectEqual(4, t.find(a, &ls, null, 1, "E", 0.1));
    try std.testing.expectEqual(0, t.find(a, &ls, null, 4, "ex", 1));
    try std.testing.expectEqual(2, t.find(a, &ls, null, 0, "é", 2));
    try std.testing.expectEqual(5, t.find(a, &ls, null, 2, "方案", 3));
    try std.testing.expectEqual(6, t.find(a, &ls, null, 5, "乙", 3.1));
    try std.testing.expectEqual(8, t.find(a, &ls, null, 6, "abcdefghijklmnopqrstuvwxyz0123456789B", 4));
    try std.testing.expectEqual(null, t.find(a, &ls, null, 8, " ", 5));
}

/// 菜单、列表和下拉框共用名称前缀搜索。输入缓冲属于这一实例，只在收到可打印字符时分配。
pub const Typeahead = struct {
    query: std.ArrayList(u8) = .empty,
    at: f64 = 0,
    first_len: usize = 0,
    repeated: bool = false,

    pub fn deinit(t: *Typeahead, gpa: std.mem.Allocator) void {
        t.query.deinit(gpa);
    }

    pub fn reset(t: *Typeahead) void {
        t.query.clearRetainingCapacity();
    }

    /// order 为 null 表示原顺序。按码点依次处理同一批输入，轮换时从当前项之后开始，继续补全名称时从当前项开始。
    pub fn find(t: *Typeahead, gpa: std.mem.Allocator, items: anytype, order: ?[]const usize, cur: ?usize, typed: []const u8, now: f64) ?usize {
        if (typed.len == 0) return null;
        var chars = (std.unicode.Utf8View.init(typed) catch return null).iterator();
        if (now - t.at >= 0.5) t.reset();
        const count = if (order) |ord| ord.len else items.len;
        var matched: ?usize = null;
        while (chars.nextCodepointSlice()) |ch| {
            if (ch.len == 1 and (std.ascii.isControl(ch[0]) or (ch[0] == ' ' and t.query.items.len == 0))) continue;
            t.at = now;
            if (t.query.items.len == 0) {
                t.first_len = ch.len;
                t.repeated = true;
            } else if (t.repeated) {
                const first = t.query.items[0..t.first_len];
                t.repeated = prefix(gpa, first, ch) and prefix(gpa, ch, first);
            }
            t.query.appendSlice(gpa, ch) catch @panic("OOM");
            const word = if (t.repeated) t.query.items[0..t.first_len] else t.query.items;
            const start = if (matched orelse cur) |p| p + @intFromBool(t.repeated) else 0;
            for (0..count) |k| {
                const p = (start + k) % count;
                const it = items[if (order) |ord| ord[p] else p];
                if (!it.disabled and prefix(gpa, std.mem.trimStart(u8, it.label, &std.ascii.whitespace), word)) {
                    matched = p;
                    break;
                }
            }
        }
        return matched;
    }

    fn prefix(gpa: std.mem.Allocator, label: []const u8, query: []const u8) bool {
        if (std.ascii.startsWithIgnoreCase(label, query)) return true;
        if (ascii(label[0..@min(query.len, label.len)]) and ascii(query)) return false;
        const collator: ui.Collator = .{};
        return collator.startsWith(gpa, label, query) catch false;
    }

    fn ascii(bytes: []const u8) bool {
        for (bytes) |byte| if (!std.ascii.isAscii(byte)) return false;
        return true;
    }
};
