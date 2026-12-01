//! 大岛拆分：约束很多的岛按"组里的约束不碰同一个动态物体"分成若干组，组里的约束可以并行解，
//! 组和组之间按顺序解（每组每次迭代分成 16 个一批，各线程领批）。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/LargeIslandSplitter.h / .cpp（MIT）。
//! 做法见 Chen 等 "High-Performance Physical Simulations on Next-Generation Architecture with Many Cores" 的并行化一节。
//!
//! 组里的约束互不碰同一个动态物体，所以批怎么分给线程都不影响结果：拆分后的求解和线程数无关、逐位相同。
//!
//! 和上游不同（自己定的）：
//! - 每组在 `indices` 里是一段：先关节约束（活动约束的下标）、后接触（上游是两个区间）；一批里也是约束在前，和上游一样。
//! - 内存从每步 arena 分配（上游 TempAllocator）。
//! - 位置迭代次数是 0 的大岛：上游等不到"最后一批"，包围盒和睡眠就不更新了；这里调用方在岛循环里按普通岛处理它
//!   （`world.zig` 的位置求解看岛的位置迭代次数）。
const std = @import("std");
const IslandBuilder = @import("island_builder.zig").IslandBuilder;
const contacts_mod = @import("contact_manager.zig");
const ConstraintManager = @import("constraint.zig").ConstraintManager;
const body_mod = @import("../body/root.zig");
const Bodies = body_mod.Bodies;
const BodyId = body_mod.BodyId;

/// 编号的下标（无效编号——固定到世界——是 none）
fn idx(id: BodyId) u32 {
    return if (id.isInvalid()) body_mod.none else id.index;
}
const Allocator = std.mem.Allocator;
const Atomic = std.atomic.Value;

const SplitMask = u32;
pub const num_splits = @bitSizeOf(SplitMask);
/// 放不进并行组的约束都进这一组，由一个线程整批解
pub const non_parallel_split = num_splits - 1;
/// 约束 + 接触多于这个数的岛才拆
pub const large_island_threshold = 128;
/// 约束 + 接触少于这个数的组并进不并行的那组（太小的组不值得同步）
const split_combine_threshold = 32;
/// 一批的约束数
const batch_size = 16;

/// 一组：在 `indices` 里的一段，[begin, mid) 是关节约束、[mid, end) 是接触
const Split = struct {
    begin: u32 = 0,
    mid: u32 = 0,
    end: u32 = 0,

    fn len(s: Split) u32 {
        return s.end - s.begin;
    }
};

/// 状态字：高 16 位迭代号、中 16 位组号、低 32 位组里下一个没人领的约束
const iteration_shift = 48;
const split_shift = 32;
const item_mask: u64 = 0xffff_ffff;

fn iterationOf(status: u64) u32 {
    return @intCast(status >> iteration_shift);
}
fn splitOf(status: u64) u32 {
    return @intCast((status >> split_shift) & 0xffff);
}
fn itemOf(status: u64) u32 {
    return @intCast(status & item_mask);
}

/// 一个拆开的岛
const Splits = struct {
    splits: [num_splits]Split,
    /// 拆的是哪个岛（排序后的岛号）
    island: u32,
    /// 并行组的个数（不含不并行的那组）
    num_splits: u32,
    /// 这个阶段要做的迭代数（速度阶段多一次：第 0 次是热启动）；开始领批之前写好，领批的线程读
    num_iterations: u32,
    num_velocity_steps: u32,
    num_position_steps: u32,
    status: Atomic(u64) align(std.atomic.cache_line),
    items_processed: Atomic(u32),

    /// 还没拆好：谁也领不到
    fn resetStatus(s: *Splits) void {
        s.status.store(item_mask, .monotonic);
    }

    /// 放出第一批（没有并行组时直接从不并行的那组开始）
    fn startFirstBatch(s: *Splits) void {
        const split: u64 = if (s.num_splits > 0) 0 else non_parallel_split;
        s.status.store(split << split_shift, .release);
    }

    fn fetchNextBatch(s: *Splits) union(enum) { waiting, done, batch: struct { split: Split, first_iteration: bool } } {
        // 先只读看看有没有活（不用原子加去抢，也免得做完了还有线程在处理时计数溢出）
        {
            const status = s.status.load(.acquire);
            if (status == item_mask) return .waiting;
            // 迭代数在放出第一批之前写好，所以要先判断上面那个
            if (iterationOf(status) >= s.num_iterations) return .done;
            const item = itemOf(status);
            const split = splitOf(status);
            if (split == non_parallel_split) {
                // 不并行的组整个是一批，领到第 0 个的线程做
                if (item != 0) return .waiting;
            } else if (item >= s.splits[split].len()) return .waiting;
        }
        const status = s.status.fetchAdd(batch_size, .acquire);
        const iteration = iterationOf(status);
        if (iteration >= s.num_iterations) return .done;
        const split_index = splitOf(status);
        const split = s.splits[split_index];
        const begin = itemOf(status);
        if (split_index == non_parallel_split) {
            if (begin != 0) return .waiting;
            return .{ .batch = .{ .split = split, .first_iteration = iteration == 0 } };
        }
        if (begin >= split.len()) return .waiting;
        const end = @min(begin + batch_size, split.len());
        const b = split.begin + begin;
        const e = split.begin + end;
        return .{ .batch = .{ .split = .{ .begin = b, .mid = std.math.clamp(split.mid, b, e), .end = e }, .first_iteration = iteration == 0 } };
    }

    /// 做完一批：这组的都做完了就换下一组（或者下一次迭代）
    fn markBatchProcessed(s: *Splits, num_processed: u32) BatchResult {
        // 领到批的线程还没交回时，没人会换组 / 换迭代，可以直接读
        const status = s.status.load(.monotonic);
        var split_index = splitOf(status);
        const items_in_split = s.splits[split_index].len();
        var iteration = iterationOf(status);
        const last_iteration = iteration + 1 == s.num_iterations;
        std.debug.assert(num_processed > 0); // 交回 0 个会乱
        // 要在读状态之后加：加完之后别的线程可能马上换组
        const total = s.items_processed.fetchAdd(num_processed, .acq_rel) + num_processed;
        if (total >= items_in_split) {
            std.debug.assert(total == items_in_split);
            s.items_processed.store(0, .release);
            // 下一个非空的组
            while (true) {
                if (split_index == non_parallel_split) {
                    split_index = 0;
                    iteration += 1;
                } else split_index += 1;
                if (split_index >= s.num_splits) split_index = non_parallel_split;
                if (iteration >= s.num_iterations or s.splits[split_index].len() > 0) break;
            }
            s.status.store((@as(u64, iteration) << iteration_shift) | (@as(u64, split_index) << split_shift), .release);
        }
        return .{ .last_iteration = last_iteration, .final_batch = iteration >= s.num_iterations };
    }
};

pub const BatchResult = struct {
    /// 这批是这个阶段最后一次迭代里的（速度阶段要存冲量）
    last_iteration: bool,
    /// 整个岛这个阶段做完了（位置阶段要更新包围盒和睡眠）
    final_batch: bool,
};

/// 领到的一批
pub const Batch = struct {
    split_island: u32,
    /// 关节约束（活动约束的下标），先解
    constraints: []u32,
    contacts: []u32,
    /// 速度阶段的第 0 次迭代是热启动
    first_iteration: bool,
};

pub const Fetch = union(enum) {
    /// 以后还会有活（还在拆，或者别的线程正在做这组的最后几批）
    waiting,
    /// 全做完了
    done,
    batch: Batch,
};

pub const LargeIslandSplitter = struct {
    num_active_bodies: u32 = 0,
    /// 每个活动物体已经进了哪些组
    split_masks: []SplitMask = &.{},
    /// 每个接触 / 关节约束分到的组（拆的时候临时用）
    split_of: []u32 = &.{},
    /// 按组排好的关节约束和接触
    indices: []u32 = &.{},
    next_free: Atomic(u32) = .init(0),
    islands: []Splits = &.{},
    next_split_island: Atomic(u32) = .init(0),

    /// 岛建好之后：数出要拆的岛，分配内存（岛按约束数从多到少排，遇到第一个小岛就停）
    pub fn prepare(s: *LargeIslandSplitter, arena: Allocator, islands: *const IslandBuilder, num_active_bodies: u32) Allocator.Error!void {
        std.debug.assert(s.islands.len == 0 and s.indices.len == 0);
        var num_islands: u32 = 0;
        var total: u32 = 0;
        var island: u32 = 0;
        while (island < islands.num_islands) : (island += 1) {
            const size: u32 = @intCast(islands.contactsInIsland(island).len + islands.constraintsInIsland(island).len);
            if (size < large_island_threshold) break;
            num_islands += 1;
            total += size;
        }
        if (total == 0) return;
        s.num_active_bodies = num_active_bodies;
        s.split_masks = try arena.alloc(SplitMask, num_active_bodies);
        s.split_of = try arena.alloc(u32, total);
        s.indices = try arena.alloc(u32, total);
        s.islands = try arena.alloc(Splits, num_islands);
        for (s.islands) |*i| i.resetStatus();
    }

    /// 两个物体的约束分到哪组：两个都没进过的最小组号（动态的活动物体才算，静态 / 运动学的只读不写）
    fn assignSplit(s: *LargeIslandSplitter, active1: ?u32, active2: ?u32) u32 {
        const m1: SplitMask = if (active1) |a| s.split_masks[a] else 0;
        const m2: SplitMask = if (active2) |a| s.split_masks[a] else 0;
        const split: u32 = @min(@ctz(~(m1 | m2)), non_parallel_split);
        const bit = @as(SplitMask, 1) << @intCast(split);
        if (active1) |a| s.split_masks[a] |= bit;
        if (active2) |a| s.split_masks[a] |= bit;
        return split;
    }

    /// 物体是活动的动态物体时是它的活动序号（要进组），否则 null（静态 / 运动学 / 固定到世界的只读不写）
    fn splitBody(bodies: *const Bodies, index: u32) ?u32 {
        if (index == body_mod.none or bodies.rows.items(.motion_type)[index] != .dynamic or !bodies.isActive(index)) return null;
        return bodies.rows.items(.motion)[index];
    }

    /// 拆一个岛，拆好就放出来让各线程领批；岛不够大返回 false。steps 收集岛里物体和约束的迭代次数覆盖。
    /// 关节约束用活动约束的下标（active_constraints 里是约束表的槽位）
    pub fn splitIsland(s: *LargeIslandSplitter, island: u32, islands: *const IslandBuilder, bodies: *const Bodies, contacts: *const contacts_mod.ContactManager, constraints: *ConstraintManager, active_constraints: []const u32, steps: *contacts_mod.SolverSteps) bool {
        const island_contacts = islands.contactsInIsland(island);
        const island_constraints = islands.constraintsInIsland(island);
        const num_contacts: u32 = @intCast(island_contacts.len);
        const size: u32 = num_contacts + @as(u32, @intCast(island_constraints.len));
        if (size < large_island_threshold) return false;
        // 岛里物体的组清零
        const rows = bodies.rows.slice();
        const motion = rows.items(.motion);
        const types = rows.items(.motion_type);
        const ms = bodies.motions.slice();
        const velocity_steps = ms.items(.num_velocity_steps_override);
        const position_steps = ms.items(.num_position_steps_override);
        for (islands.bodiesInIsland(island)) |id| s.split_masks[motion[id.index]] = 0;

        var counts: [num_splits]u32 = @splat(0);
        var constraint_counts: [num_splits]u32 = @splat(0);
        const offset = s.next_free.fetchAdd(size, .monotonic);
        const split_of = s.split_of[offset..][0..size];
        for (island_contacts, split_of[0..num_contacts]) |ci, *out| {
            const c = &contacts.constraints[ci];
            const dyn1 = types[c.body1] == .dynamic;
            const dyn2 = types[c.body2] == .dynamic;
            const a1: ?u32 = if (dyn1 and bodies.isActive(c.body1)) motion[c.body1] else null;
            const a2: ?u32 = if (dyn2 and bodies.isActive(c.body2)) motion[c.body2] else null;
            std.debug.assert(a1 != null or a2 != null);
            const split = s.assignSplit(a1, a2);
            counts[split] += 1;
            out.* = split;
            if (dyn1) steps.addOverrides(velocity_steps[motion[c.body1]], position_steps[motion[c.body1]]);
            if (dyn2) steps.addOverrides(velocity_steps[motion[c.body2]], position_steps[motion[c.body2]]);
        }
        for (island_constraints, split_of[num_contacts..]) |ci, *out| {
            const c = constraints.at(active_constraints[ci]);
            const split = s.assignSplit(splitBody(bodies, idx(c.body1)), splitBody(bodies, idx(c.body2)));
            counts[split] += 1;
            constraint_counts[split] += 1;
            out.* = split;
            c.addSteps(steps);
        }
        steps.finalize();

        const splits = &s.islands[s.next_split_island.fetchAdd(1, .monotonic)];
        splits.island = island;
        splits.num_splits = 0;
        splits.num_iterations = steps.num_velocity_steps + 1; // 第 0 次是热启动
        splits.num_velocity_steps = steps.num_velocity_steps;
        splits.num_position_steps = steps.num_position_steps;
        splits.items_processed.store(0, .release);

        // 太小的组并进不并行的组；剩下的依次编号，在 indices 里依次排开
        var remap: [num_splits]u32 = undefined;
        var cursor: [num_splits]u32 = undefined;
        var constraint_cursor: [num_splits]u32 = undefined;
        var next = offset;
        for (0..num_splits) |g| {
            if (counts[g] < split_combine_threshold and g < non_parallel_split) {
                remap[g] = non_parallel_split;
                counts[non_parallel_split] += counts[g];
                constraint_counts[non_parallel_split] += constraint_counts[g];
                continue;
            }
            const target: u32 = if (g < non_parallel_split) blk: {
                splits.num_splits += 1;
                break :blk splits.num_splits - 1;
            } else non_parallel_split;
            remap[g] = target;
            splits.splits[target] = .{ .begin = next, .mid = next + constraint_counts[g], .end = next + counts[g] };
            constraint_cursor[target] = next;
            cursor[target] = next + constraint_counts[g];
            next += counts[g];
        }
        // 没用到的并行组清成空的（markBatchProcessed 只看 num_splits 以内的，这里是给调试看的）
        for (splits.num_splits..non_parallel_split) |g| splits.splits[g] = .{};
        for (island_contacts, split_of[0..num_contacts]) |ci, g| {
            const t = remap[g];
            s.indices[cursor[t]] = ci;
            cursor[t] += 1;
        }
        for (island_constraints, split_of[num_contacts..]) |ci, g| {
            const t = remap[g];
            s.indices[constraint_cursor[t]] = ci;
            constraint_cursor[t] += 1;
        }
        if (std.debug.runtime_safety) {
            for (0..num_splits) |g| {
                const t = if (g >= splits.num_splits) non_parallel_split else g;
                std.debug.assert(cursor[t] == splits.splits[t].end and constraint_cursor[t] == splits.splits[t].mid);
                if (t == non_parallel_split) break;
            }
        }
        splits.startFirstBatch();
        return true;
    }

    /// 领一批：在已经拆好的岛里找
    pub fn fetchNextBatch(s: *LargeIslandSplitter) Fetch {
        // 还有岛没拆完就不能说全做完了
        const created = s.next_split_island.load(.acquire);
        var all_done = created == s.islands.len;
        for (s.islands[0..created], 0..) |*splits, i| switch (splits.fetchNextBatch()) {
            .done => {},
            .waiting => all_done = false,
            .batch => |b| return .{ .batch = .{
                .split_island = @intCast(i),
                .constraints = s.indices[b.split.begin..b.split.mid],
                .contacts = s.indices[b.split.mid..b.split.end],
                .first_iteration = b.first_iteration,
            } },
        };
        return if (all_done) .done else .waiting;
    }

    pub fn markBatchProcessed(s: *LargeIslandSplitter, batch: Batch) BatchResult {
        std.debug.assert(batch.split_island < s.next_split_island.load(.monotonic));
        return s.islands[batch.split_island].markBatchProcessed(@intCast(batch.constraints.len + batch.contacts.len));
    }

    /// 拆的是哪个岛
    pub fn islandIndex(s: *const LargeIslandSplitter, split_island: u32) u32 {
        return s.islands[split_island].island;
    }

    /// 速度阶段做完、位置阶段开始前：迭代数换成位置迭代数，从第一批重新放
    pub fn prepareForSolvePositions(s: *LargeIslandSplitter) void {
        for (s.islands) |*splits| {
            splits.num_iterations = splits.num_position_steps;
            splits.startFirstBatch();
        }
    }

    /// 一个子步结束（内存在每步 arena 里，一起释放；出错退出时可能没拆完）
    pub fn reset(s: *LargeIslandSplitter) void {
        s.* = .{};
    }
};
