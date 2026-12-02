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

/// 按字母跳转：停手超过这么久（秒）重新开始攒字（同 React Aria 的 typeahead）
pub const typeahead_reset = 1.0;

/// 按字母跳转攒的字（放在组件的状态里）
pub const Typeahead = struct {
    typed: [32]u8 = undefined,
    len: u8 = 0,
    at: f64 = 0,

    /// 这一帧打的字：按顺序从 cur（的下一项）起找以它开头的可用项，返回它在 order 里的位置。
    /// 同一个字重复按时在同一个字母开头的项间轮换（同原生 select）
    pub fn find(t: *Typeahead, comptime T: type, items: []const Option(T), order: []const usize, cur: ?usize, typed: []const u8, now: f64) ?usize {
        if (typed.len == 0 or (t.len == 0 and std.mem.eql(u8, typed, " "))) return null;
        if (now - t.at > typeahead_reset) t.len = 0;
        t.at = now;
        const n = @min(typed.len, t.typed.len - t.len);
        @memcpy(t.typed[t.len..][0..n], typed[0..n]);
        t.len += @intCast(n);
        const all = t.typed[0..t.len];
        const repeated = n > 0 and all.len % n == 0 and for (0..all.len / n) |k| {
            if (!std.mem.eql(u8, all[k * n ..][0..n], typed[0..n])) break false;
        } else true;
        const word = if (repeated) all[0..n] else all;
        const start = if (cur) |c| (if (repeated) c + 1 else c) else 0;
        for (0..order.len) |k| {
            const p = (start + k) % order.len;
            const it = items[order[p]];
            if (!it.disabled and std.ascii.startsWithIgnoreCase(it.label, word)) return p;
        }
        return null;
    }
};
