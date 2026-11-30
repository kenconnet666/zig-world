//! 固定上限的对象池：无锁地取 / 还对象（只有要开新页时短暂加锁），还可以把一批对象串起来一次原子操作全还回去。
//! 宽相四叉树的节点用它（几棵树共用一个池）。
//! 移植自 JoltPhysics 56d45090 Jolt/Core/FixedSizeFreeList.h / .inl（MIT）。
//! 和上游不同（自己定的）：开新页用原子自旋锁（Zig 0.17 的锁要 io，这条路径很少走、很短）；对象没有析构函数。
const std = @import("std");
const Allocator = std.mem.Allocator;
const Atomic = std.atomic.Value;

pub const invalid_index: u32 = 0xffffffff;

pub fn FixedFreeList(comptime T: type) type {
    return struct {
        const Self = @This();

        /// 对象在用时 next_free 是自己的下标，空闲（或在一批待还的对象里）时是下一个空闲对象
        pub const Storage = struct {
            object: T,
            next_free: Atomic(u32),
        };
        const page_align: std.mem.Alignment = .fromByteUnits(@max(@alignOf(Storage), std.atomic.cache_line));

        gpa: Allocator,
        page_size: u32,
        page_shift: u5,
        object_mask: u32,
        pages: []?[*]align(page_align.toByteUnits()) Storage,
        /// 已经分配了页的对象数（只在锁里改；不加锁读时 acquire，保证看到页指针）
        num_allocated: Atomic(u32) = .init(0),
        page_lock: Atomic(bool) align(std.atomic.cache_line) = .init(false),
        /// 每次 CAS 都换一个标签，避免 ABA
        allocation_tag: Atomic(u32) = .init(1),
        /// 低 32 位：第一个空闲对象；高 32 位：标签
        first_free_and_tag: Atomic(u64) = .init(invalid_index),
        /// 空闲链表空了时从没用过的对象里取
        first_free_in_new_page: Atomic(u32) = .init(0),

        /// 一批要还的对象（串成链表，一次 CAS 还回去）
        pub const Batch = struct {
            first: u32 = invalid_index,
            last: u32 = invalid_index,
            count: u32 = 0,
        };

        /// 最多 max_objects 个对象，按 page_size（2 的幂）个一页按需分配。
        pub fn init(gpa: Allocator, max_objects: u32, page_size: u32) Allocator.Error!Self {
            std.debug.assert(page_size > 0 and std.math.isPowerOfTwo(page_size));
            const num_pages = (max_objects + page_size - 1) / page_size;
            const pages = try gpa.alloc(?[*]align(page_align.toByteUnits()) Storage, num_pages);
            @memset(pages, null);
            return .{ .gpa = gpa, .page_size = page_size, .page_shift = @intCast(@ctz(page_size)), .object_mask = page_size - 1, .pages = pages };
        }

        pub fn deinit(self: *Self) void {
            const n = self.num_allocated.load(.monotonic) / self.page_size;
            for (self.pages[0..n]) |p| self.gpa.free(p.?[0..self.page_size]);
            self.gpa.free(self.pages);
            self.* = undefined;
        }

        fn storage(self: *const Self, index: u32) *Storage {
            return &self.pages[index >> self.page_shift].?[index & self.object_mask];
        }

        pub fn get(self: *const Self, index: u32) *T {
            return &self.storage(index).object;
        }

        fn lockPages(self: *Self) void {
            while (self.page_lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.atomic.spinLoopHint();
        }

        /// 取一个对象并初始化成 value；满了（达到 max_objects）返回 invalid_index。
        pub fn construct(self: *Self, value: T) u32 {
            while (true) {
                const ft = self.first_free_and_tag.load(.acquire);
                var first: u32 = @truncate(ft);
                if (first == invalid_index) {
                    // 空闲链表空了：用一个从没用过的对象
                    first = self.first_free_in_new_page.fetchAdd(1, .monotonic);
                    if (first >= self.num_allocated.load(.acquire)) {
                        // 开新页
                        self.lockPages();
                        defer self.page_lock.store(false, .release);
                        var n = self.num_allocated.load(.monotonic);
                        while (first >= n) {
                            const next_page = n / self.page_size;
                            if (next_page == self.pages.len) return invalid_index; // 满了
                            const page = self.gpa.alignedAlloc(Storage, page_align, self.page_size) catch return invalid_index;
                            self.pages[next_page] = page.ptr;
                            n += self.page_size;
                            self.num_allocated.store(n, .release); // release：读到新值的线程也看得到页指针
                        }
                    }
                    const s = self.storage(first);
                    s.object = value;
                    s.next_free.store(first, .release);
                    return first;
                }
                const next = self.storage(first).next_free.load(.acquire);
                const new_ft = @as(u64, next) | (@as(u64, self.allocation_tag.fetchAdd(1, .monotonic)) << 32);
                if (self.first_free_and_tag.cmpxchgWeak(ft, new_ft, .release, .monotonic) == null) {
                    const s = self.storage(first);
                    s.object = value;
                    s.next_free.store(first, .release);
                    return first;
                }
            }
        }

        /// 把对象加进一批（不动对象本身，只串链表）
        pub fn addToBatch(self: *Self, batch: *Batch, index: u32) void {
            const nf = &self.storage(index).next_free;
            std.debug.assert(nf.load(.monotonic) == index); // 不能已经在空闲链表里
            nf.store(invalid_index, .release);
            if (batch.first == invalid_index) {
                batch.first = index;
            } else {
                self.storage(batch.last).next_free.store(index, .release);
            }
            batch.last = index;
            batch.count += 1;
        }

        /// 一次还回一批
        pub fn destructBatch(self: *Self, batch: *Batch) void {
            if (batch.first == invalid_index) return;
            self.pushList(batch.first, batch.last);
            batch.* = .{};
        }

        pub fn destruct(self: *Self, index: u32) void {
            std.debug.assert(index != invalid_index);
            self.pushList(index, index);
        }

        /// 把 first..last 这段链表接到空闲链表头上
        fn pushList(self: *Self, first: u32, last: u32) void {
            const tail = &self.storage(last).next_free;
            while (true) {
                const ft = self.first_free_and_tag.load(.acquire);
                tail.store(@truncate(ft), .release);
                const new_ft = @as(u64, first) | (@as(u64, self.allocation_tag.fetchAdd(1, .monotonic)) << 32);
                if (self.first_free_and_tag.cmpxchgWeak(ft, new_ft, .release, .monotonic) == null) return;
            }
        }
    };
}

test "对象池：取、还、按批还，满了返回无效下标，多线程同时取还不丢" {
    const L = FixedFreeList(u64);
    var l = try L.init(std.testing.allocator, 10, 4);
    defer l.deinit();
    // 上限 10 个、每页 4 个：按页向上取整是 3 页 12 个
    var ids: [12]u32 = undefined;
    for (&ids, 0..) |*id, i| {
        id.* = l.construct(i);
        try std.testing.expect(id.* != invalid_index);
    }
    try std.testing.expectEqual(invalid_index, l.construct(99));
    for (ids, 0..) |id, i| try std.testing.expectEqual(@as(u64, i), l.get(id).*);
    var batch: L.Batch = .{};
    for (ids[0..5]) |id| l.addToBatch(&batch, id);
    l.destructBatch(&batch);
    l.destruct(ids[5]);
    // 还回去的能再取出来
    var seen = std.AutoHashMap(u32, void).init(std.testing.allocator);
    defer seen.deinit();
    for (0..6) |_| {
        const id = l.construct(7);
        try std.testing.expect(id != invalid_index);
        try seen.put(id, {});
    }
    try std.testing.expectEqual(6, seen.count());

    // 多线程：4 个线程各自反复取还
    var big = try FixedFreeList(u32).init(std.testing.allocator, 1024, 64);
    defer big.deinit();
    const Worker = struct {
        fn run(list: *FixedFreeList(u32), tag: u32) void {
            var mine: [64]u32 = undefined;
            for (0..200) |_| {
                for (&mine) |*m| m.* = list.construct(tag);
                for (mine) |m| {
                    std.debug.assert(m != invalid_index);
                    std.debug.assert(list.get(m).* == tag); // 别的线程没拿到同一个对象
                }
                for (mine) |m| list.destruct(m);
            }
        }
    };
    var threads: [4]std.Thread = undefined;
    for (&threads, 0..) |*t, i| t.* = try std.Thread.spawn(.{}, Worker.run, .{ &big, @as(u32, @intCast(i)) });
    for (threads) |t| t.join();
}
