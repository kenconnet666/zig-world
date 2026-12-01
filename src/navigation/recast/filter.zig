//! 高度场的过滤（上游 RecastFilter.cpp）：能跨过去的低矮障碍标成可走、悬崖边的区间标成不可走、头顶太低的区间标成不可走。
//! 移植自 recastnavigation 9f4ce64 Recast/Source/RecastFilter.cpp（zlib）。
const std = @import("std");
const hf_mod = @import("heightfield.zig");
const Heightfield = hf_mod.Heightfield;
const null_area = hf_mod.null_area;

const max_heightfield_height = 0xffff;

/// 不可走的区间，上沿离下面可走区间的上沿不超过 walkable_climb 时标成可走（路沿、台阶）。
/// 会抵消 filterLedgeSpans 的效果，两个都用时先调这个（上游 rcFilterLowHangingWalkableObstacles）
pub fn filterLowHangingWalkableObstacles(walkable_climb: i32, hf: *Heightfield) void {
    for (hf.spans) |first| {
        var prev: ?*hf_mod.Span = null;
        var prev_walkable = false;
        var prev_area: u8 = null_area;
        var s = first;
        while (s) |sp| : ({
            prev = sp;
            s = sp.next;
        }) {
            const walkable = sp.area != null_area;
            if (!walkable and prev_walkable and @as(i32, sp.smax) - @as(i32, prev.?.smax) <= walkable_climb) sp.area = prev_area;
            // 记原来的可走性，免得连续好几个不可走的都被标成可走
            prev_walkable = walkable;
            prev_area = sp.area;
        }
    }
}

/// 悬崖边的区间标成不可走：有邻居可以过去但落差超过 walkable_climb，或者可达的邻居之间高差太大（陡坡）（上游 rcFilterLedgeSpans）
pub fn filterLedgeSpans(walkable_height: i32, walkable_climb: i32, hf: *Heightfield) void {
    const x_size = hf.width;
    const z_size = hf.height;
    var z: i32 = 0;
    while (z < z_size) : (z += 1) {
        var x: i32 = 0;
        while (x < x_size) : (x += 1) {
            var s = hf.spans[@intCast(x + z * x_size)];
            while (s) |sp| : (s = sp.next) {
                if (sp.area == null_area) continue;
                const floor: i32 = sp.smax;
                const ceiling: i32 = if (sp.next) |n| n.smin else max_heightfield_height;
                // 到最低的可通过邻居的落差
                var lowest_diff: i32 = max_heightfield_height;
                // 可达邻居的最低、最高地面
                var lowest_floor: i32 = sp.smax;
                var highest_floor: i32 = sp.smax;
                for (0..4) |d| {
                    const dir: u2 = @intCast(d);
                    const nx = x + hf_mod.dirOffsetX(dir);
                    const nz = z + hf_mod.dirOffsetZ(dir);
                    // 出界的邻居
                    if (nx < 0 or nz < 0 or nx >= x_size or nz >= z_size) {
                        lowest_diff = -walkable_climb - 1;
                        break;
                    }
                    var ns = hf.spans[@intCast(nx + nz * x_size)];
                    // 最多往下走到邻居最下面的区间下面
                    var n_ceiling: i32 = if (ns) |n| n.smin else max_heightfield_height;
                    if (@min(ceiling, n_ceiling) - floor >= walkable_height) {
                        lowest_diff = -walkable_climb - 1;
                        break;
                    }
                    while (ns) |n| : (ns = n.next) {
                        const n_floor: i32 = n.smax;
                        n_ceiling = if (n.next) |nn| nn.smin else max_heightfield_height;
                        // 重叠得不够高，过不去
                        if (@min(ceiling, n_ceiling) - @max(floor, n_floor) < walkable_height) continue;
                        const diff = n_floor - floor;
                        lowest_diff = @min(lowest_diff, diff);
                        if (@abs(diff) <= walkable_climb) {
                            lowest_floor = @min(lowest_floor, n_floor);
                            highest_floor = @max(highest_floor, n_floor);
                        } else if (diff < -walkable_climb) {
                            // 已经知道是悬崖了
                            break;
                        }
                    }
                }
                if (lowest_diff < -walkable_climb) {
                    sp.area = null_area;
                } else if (highest_floor - lowest_floor > walkable_climb) {
                    // 邻居之间高差太大：陡坡
                    sp.area = null_area;
                }
            }
        }
    }
}

/// 头顶空间不到 walkable_height 的区间标成不可走（上游 rcFilterWalkableLowHeightSpans）
pub fn filterWalkableLowHeightSpans(walkable_height: i32, hf: *Heightfield) void {
    for (hf.spans) |first| {
        var s = first;
        while (s) |sp| : (s = sp.next) {
            const floor: i32 = sp.smax;
            const ceiling: i32 = if (sp.next) |n| n.smin else max_heightfield_height;
            if (ceiling - floor < walkable_height) sp.area = null_area;
        }
    }
}
