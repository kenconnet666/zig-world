//! 撤销重做：记下一份状态的各个版本，撤销、重做时把记下的版本交回给调用方写回去。对照 vue-tsx-pro utils/data/history
//!（参考 VueUse 的 useManualRefHistory 和 ProseMirror 的 history）。
//!
//!   var h: kit.History(Doc) = .init(gpa, doc, .{});            // 起点；Doc 有指针时给 .clone / .free
//!   rename(&doc, name); try h.commit(doc, "改名称", .{ .merge = node_id, .now = t });   // 同一个键、间隔 0.5 秒内合成一步
//!   h.begin("移动节点");  …拖动中随便改…  try h.end(doc);    // 松开时记一步；Esc 时 doc = h.cancel()
//!   if (h.undo()) |v| doc = v;                                  // 交回的是历史里的版本（借用，要长期保存自己复制）
//!
//! 记的是快照（同对面：不做补丁）。没有指针的值直接复制；带指针的（属性面板的 Value、文档树）由调用方给 clone / free，
//! 不可变的、结构共享的值（property.apply 的结果在一个长寿的 arena 里）clone 可以就是原样返回。
//! 保存点：markSaved 记下当前这一步，dirty 表示现在和保存时不同（撤销回保存点时又变回 false）。
//! 快捷键（Ctrl+Z、Ctrl+Shift+Z / Ctrl+Y）由使用方接到命令表上。
//!
//! 和 vue-tsx-pro 的不同：不读写状态（没有 read / write 回调），commit / end 把当前值传进来、undo / redo 把要写回的值交出去；
//! 时间由调用方给（`now`，秒，通常是 g.input().time），测试里不用等。
const std = @import("std");

pub fn Options(comptime T: type) type {
    return struct {
        /// 最多记多少步（不算起点），超出时丢掉最早的
        limit: usize = 100,
        /// 同一个 merge 键的连续提交，间隔不超过多少秒就合成一步
        merge_window: f64 = 0.5,
        /// 记下一个版本时怎样复制、丢掉时怎样释放；不写时是按值复制（T 里不能有指针）
        clone: ?*const fn (std.mem.Allocator, T) std.mem.Allocator.Error!T = null,
        free: ?*const fn (std.mem.Allocator, T) void = null,
        /// 和上一步是否相同（相同就不记）；不写时是 std.meta.eql
        eql: ?*const fn (T, T) bool = null,
    };
}

pub const CommitOptions = struct {
    /// 合并的键（对象和字段的散列）：和上一步的键相同、间隔在 merge_window 以内时并进上一步（逐字输入、连续微调）
    merge: ?u64 = null,
    /// 现在的时刻（秒）
    now: f64 = 0,
};

pub fn History(comptime T: type) type {
    return struct {
        const Self = @This();
        const Entry = struct { value: T, label: ?[]const u8, merge: ?u64, at: f64 };

        gpa: std.mem.Allocator,
        o: Options(T),
        entries: std.ArrayList(Entry) = .empty,
        current: usize = 0,
        /// 保存点在 entries 里的位置；被 limit 挤掉或在丢掉的重做段里时是 null（之后一直算有改动）
        saved: ?usize = 0,
        /// 进行中的一次连续操作的说明（begin 之后、end / cancel 之前不是 null）
        gesture: ?[]const u8 = null,
        busy: bool = false,

        /// 以 start 为起点（记为已保存）
        pub fn init(gpa: std.mem.Allocator, start: T, o: Options(T)) std.mem.Allocator.Error!Self {
            var h: Self = .{ .gpa = gpa, .o = o };
            try h.entries.append(gpa, .{ .value = try h.copy(start), .label = null, .merge = null, .at = 0 });
            return h;
        }

        pub fn deinit(h: *Self) void {
            for (h.entries.items) |e| h.drop(e.value);
            h.entries.deinit(h.gpa);
        }

        fn copy(h: *Self, v: T) std.mem.Allocator.Error!T {
            return if (h.o.clone) |f| f(h.gpa, v) else v;
        }
        fn drop(h: *Self, v: T) void {
            if (h.o.free) |f| f(h.gpa, v);
        }
        fn same(h: *const Self, a: T, b: T) bool {
            return if (h.o.eql) |f| f(a, b) else std.meta.eql(a, b);
        }

        pub fn canUndo(h: *const Self) bool {
            return h.current > 0;
        }
        pub fn canRedo(h: *const Self) bool {
            return h.current + 1 < h.entries.items.len;
        }
        /// 下一次撤销会撤掉的那一步的说明（按钮提示“撤销 改名称”）
        pub fn undoLabel(h: *const Self) ?[]const u8 {
            return if (h.canUndo()) h.entries.items[h.current].label else null;
        }
        pub fn redoLabel(h: *const Self) ?[]const u8 {
            return if (h.canRedo()) h.entries.items[h.current + 1].label else null;
        }
        /// 现在和保存点不同
        pub fn dirty(h: *const Self) bool {
            return h.saved == null or h.saved.? != h.current;
        }

        /// 把当前值记成新的一步；和上一步相同时不记；连续操作期间不起作用。撤销过再提交会丢掉可以重做的步骤
        pub fn commit(h: *Self, value: T, label: ?[]const u8, o: CommitOptions) std.mem.Allocator.Error!void {
            if (h.busy) return;
            try h.record(value, label, o);
        }

        fn record(h: *Self, value: T, label: ?[]const u8, o: CommitOptions) std.mem.Allocator.Error!void {
            const last = h.entries.items[h.current];
            if (h.same(value, last.value)) return;
            // 丢掉重做段；保存点在里面就不再对应任何一步
            for (h.entries.items[h.current + 1 ..]) |e| h.drop(e.value);
            h.entries.shrinkRetainingCapacity(h.current + 1);
            if (h.saved) |s| if (s > h.current) {
                h.saved = null;
            };
            const v = try h.copy(value);
            // 并进上一步：同一个键、间隔不长，且上一步不是起点或保存点（否则撤销会越过它们）
            const merges = o.merge != null and last.merge != null and last.merge.? == o.merge.? and o.now - last.at <= h.o.merge_window and
                h.current > 0 and (h.saved == null or h.saved.? != h.current);
            if (merges) {
                h.drop(last.value);
                h.entries.items[h.current] = .{ .value = v, .label = last.label orelse label, .merge = o.merge, .at = o.now };
                return;
            }
            try h.entries.append(h.gpa, .{ .value = v, .label = label, .merge = o.merge, .at = o.now });
            h.current += 1;
            if (h.entries.items.len > h.o.limit + 1) {
                h.drop(h.entries.items[0].value);
                _ = h.entries.orderedRemove(0);
                h.current -= 1;
                h.saved = if (h.saved) |s| (if (s == 0) null else s - 1) else null;
            }
        }

        /// 开始一次连续的操作（拖动、调整大小）：期间的 commit 不起作用，end 时记一步、cancel 时回到开始前
        pub fn begin(h: *Self, label: ?[]const u8) void {
            h.gesture = label;
            h.busy = true;
        }

        /// 结束连续操作：有改动就记成一步
        pub fn end(h: *Self, value: T, now: f64) std.mem.Allocator.Error!void {
            if (!h.busy) return;
            h.busy = false;
            defer h.gesture = null;
            try h.record(value, h.gesture, .{ .now = now });
        }

        /// 取消连续操作：交回开始前的值（调用方写回去）
        pub fn cancel(h: *Self) T {
            h.busy = false;
            h.gesture = null;
            return h.entries.items[h.current].value;
        }

        /// 撤销一步：交回要写回的值（历史里的版本）；没有可撤销的是 null
        pub fn undo(h: *Self) ?T {
            if (h.busy or !h.canUndo()) return null;
            h.current -= 1;
            return h.entries.items[h.current].value;
        }

        pub fn redo(h: *Self) ?T {
            if (h.busy or !h.canRedo()) return null;
            h.current += 1;
            return h.entries.items[h.current].value;
        }

        /// 把当前这一步记为已保存
        pub fn markSaved(h: *Self) void {
            h.saved = h.current;
        }

        /// 清空历史，以 value 为新的起点并记为已保存（载入另一份文档）
        pub fn reset(h: *Self, value: T) std.mem.Allocator.Error!void {
            const v = try h.copy(value);
            for (h.entries.items) |e| h.drop(e.value);
            h.entries.clearRetainingCapacity();
            h.entries.appendAssumeCapacity(.{ .value = v, .label = null, .merge = null, .at = 0 });
            h.current = 0;
            h.saved = 0;
            h.busy = false;
            h.gesture = null;
        }
    };
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "撤销重做：记步、相同不记、同键连续提交合并、撤销后提交丢掉重做段、拖动合成一步、取消回到开始前、保存点和 dirty、步数上限" {
    const P = struct { x: i32 = 0, y: i32 = 0 };
    var h: History(P) = try .init(testing.allocator, .{}, .{ .limit = 3 });
    defer h.deinit();
    try testing.expect(!h.canUndo() and !h.dirty());
    try h.commit(.{ .x = 1 }, "移动", .{ .now = 1 });
    try h.commit(.{ .x = 1 }, "移动", .{ .now = 1.1 });
    try testing.expectEqual(@as(usize, 1), h.current);
    // 同键、间隔 0.5 秒内：并进上一步，说明用第一次的
    try h.commit(.{ .x = 2 }, "改 x", .{ .merge = 7, .now = 2 });
    try h.commit(.{ .x = 3 }, "改 x 又一次", .{ .merge = 7, .now = 2.3 });
    try testing.expectEqual(@as(usize, 2), h.current);
    try testing.expectEqualStrings("改 x", h.undoLabel().?);
    // 超过窗口另起一步
    try h.commit(.{ .x = 4 }, "改 x", .{ .merge = 7, .now = 3 });
    try testing.expectEqual(@as(usize, 3), h.current);
    try testing.expectEqual(P{ .x = 3 }, h.undo().?);
    try testing.expectEqual(P{ .x = 4 }, h.redo().?);
    try testing.expect(h.redo() == null);
    // 撤销后提交：丢掉重做段
    _ = h.undo();
    try h.commit(.{ .y = 9 }, "改 y", .{ .now = 4 });
    try testing.expect(!h.canRedo());
    // 拖动：期间的 commit 不记，end 记一步（上限 3 步，最早的被挤掉）
    h.markSaved();
    h.begin("拖动");
    try h.commit(.{ .y = 10 }, "不记", .{ .now = 5 });
    try h.end(.{ .y = 20 }, 6);
    try testing.expectEqualStrings("拖动", h.undoLabel().?);
    try testing.expect(h.dirty());
    try testing.expectEqual(@as(usize, 4), h.entries.items.len);
    // 撤销回保存点：不再 dirty
    try testing.expectEqual(P{ .y = 9 }, h.undo().?);
    try testing.expect(!h.dirty());
    // 取消：交回开始前的值，不记步
    h.begin("拖动");
    try testing.expectEqual(P{ .y = 9 }, h.cancel());
    try testing.expect(!h.busy);
}
