//! 高度场形状：地形。高度按块（block_size × block_size 个采样）量化成 bits_per_sample 位，每块的高度范围存在
//! 分层网格（每层 2×2 一组的最小 / 最大值）里；查询时自顶向下走网格，到最细一层再把块解压成顶点、分成 4 份测三角形。
//! 移植自 JoltPhysics 56d45090 Jolt/Physics/Collision/Shape/HeightFieldShape.cpp（MIT）。
//!
//! 和上游不同（自己定的）：
//! - 三块数据（范围网格、采样、活动边）各是一个切片，不合成一次分配；
//! - GetHeights / SetHeights / GetMaterials / SetMaterials 的行步长不能为负（倒着的数据先自己翻过来）；
//! - 遍历给访问者每组 4 个子节点的有效掩码（上游在每个访问者里用 min_y ≤ max_y 自己判断）：
//!   负缩放会把无效的反向盒子翻成有效的，掩码不受缩放影响；
//! - 设置里校验采样数、材质下标数和 sample_count 对得上（上游假定对得上）；
//! - 还没移植：GetTrianglesStart / Next、软体顶点碰撞。
const std = @import("std");
const math = @import("core").math;
const geometry = @import("../geometry/root.zig");
const active_edges_mod = @import("../collision/active_edges.zig");
const MassProperties = @import("mass.zig").MassProperties;
const query = @import("query.zig");
const scale_helpers = @import("scale.zig");
const shape = @import("shape.zig");
const Box4 = geometry.Box4;
const aabox4 = geometry.aabox4;
const Mask = aabox4.Mask;
const Allocator = std.mem.Allocator;
const Vec3 = math.Vec3;
const Vec4 = math.Vec4;
const Mat4 = math.Mat4;
const Aabb = math.Aabb;
const Face = geometry.convex_support.Face;
const SubShapeId = query.SubShapeId;
const SubShapeIdCreator = query.SubShapeIdCreator;
const U4 = @Vector(4, u32);

/// 这个高度表示"这里是洞"
pub const no_collision_value = std.math.floatMax(f32);
pub const stack_size = 128;
pub const max_bits_per_sample = 16;
const large_float: f32 = 1.0e15;

/// 网格里的位置编成一个 u32：level << 28 | y << 14 | x
const num_bits_xy = 14;
const mask_bits_xy = (1 << num_bits_xy) - 1;
const level_shift = 2 * num_bits_xy;

/// 量化成 16 位时：洞
const no_collision16: u16 = 0xffff;
/// 量化成 16 位时的最大高度
const max_height16: u16 = 0xfffe;

/// 每层网格第一个范围块的下标：1 + 4 + 16 + …
const grid_offsets = [_]u32{ 0, 1, 5, 21, 85, 341, 1365, 5461, 21845, 87381, 349525, 1398101, 5592405, 22369621, 89478485 };

/// 2×2 个块的高度范围（左上、右上、左下、右下）
const RangeBlock = struct {
    min: [4]u16,
    max: [4]u16,
};

pub const Settings = struct {
    /// sample_count² 个高度，行优先：(x, y) 在 y * sample_count + x；no_collision_value 是洞
    samples: []const f32 = &.{},
    /// 曲面是 offset + scale * (x, samples[y * sample_count + x], y)，x、y ∈ [0, sample_count - 1]
    sample_count: u32 = 0,
    offset: Vec3 = @splat(0),
    scale: Vec3 = @splat(1),
    /// 人为的最小 / 最大高度：量化范围至少包住它们，之后 setHeights 可以设到这个范围
    min_height_value: f32 = large_float,
    max_height_value: f32 = -large_float,
    /// 比 materials 长时预留这么多材质，之后 setMaterials 加新材质不用重新分配
    materials_capacity: u32 = 0,
    /// 每块 block_size² 个采样，加速结构只剔除到块 [2, 8]；大的省内存、查询慢。运行时还会再分一次，实际块大小是一半
    block_size: u32 = 2,
    /// 每个采样几位 [1, 16]（相对它所在块的范围量化，实际精度更高）
    bits_per_sample: u32 = 8,
    /// (sample_count - 1)² 个材质下标（为空时都是 0）
    material_indices: []const u8 = &.{},
    /// (x, y) 格子的材质是 materials[material_indices[x + y * (sample_count - 1)]]
    materials: []const shape.Material = &.{},
    /// 两个三角形夹角大于它（余弦小于它）时公共边是活动边（凹边总是非活动）。默认 cos(5°)
    active_edge_cos_threshold: f32 = 0.996195,

    pub const MinMax = struct {
        min: f32,
        max: f32,
        /// (高度 - min) * quantization_scale 量化成 16 位
        quantization_scale: f32,
    };

    /// 采样的最小 / 最大值（不算洞；没有采样时 min = FLT_MAX、max = -FLT_MAX，也考虑 min_height_value / max_height_value）
    pub fn minMax(s: Settings) MinMax {
        var lo = s.min_height_value;
        var hi = s.max_height_value;
        for (s.samples) |h| if (h != no_collision_value) {
            lo = @min(lo, h);
            hi = @max(hi, h);
        };
        // 最小高度差，避免除以 0
        const diff = @max(hi - lo, 1.0e-6);
        return .{ .min = lo, .max = hi, .quantization_scale = @as(f32, max_height16) / diff };
    }

    /// 按 block_size、sample_count、samples 算压缩后绝对误差不超过 max_error（不含 scale.y）要每个采样几位 [1, 16]。
    pub fn bitsPerSampleForError(s: Settings, max_error: f32) u32 {
        var bits: u32 = 1;
        const mm = s.minMax();
        if (!(mm.min < mm.max)) return bits;
        const n = s.sample_count;
        const bs = s.block_size;
        var y: u32 = 0;
        while (y < n) : (y += bs) {
            var x: u32 = 0;
            while (x < n) : (x += bs) {
                // 块的范围，多取一圈（和建分层网格一样）
                var bmin = std.math.floatMax(f32);
                var bmax = -std.math.floatMax(f32);
                for (x..@min(x + bs + 1, n)) |bx| for (y..@min(y + bs + 1, n)) |by| {
                    const h = s.samples[by * n + bx];
                    if (h != no_collision_value) {
                        bmin = @min(bmin, h);
                        bmax = @max(bmax, h);
                    }
                };
                if (!(bmin < bmax)) continue;
                // 块的最小 / 最大值先量化再反量化
                bmin = mm.min + @floor((bmin - mm.min) * mm.quantization_scale) / mm.quantization_scale;
                bmax = mm.min + @ceil((bmax - mm.min) * mm.quantization_scale) / mm.quantization_scale;
                const bh = bmax - bmin;
                for (x..@min(x + bs, n)) |bx| for (y..@min(y + bs, n)) |by| {
                    const h = s.samples[by * n + bx];
                    if (h == no_collision_value) continue;
                    while (true) {
                        const mask: f32 = @floatFromInt((@as(u32, 1) << @intCast(bits)) - 1);
                        const q = std.math.clamp(@floor((h - bmin) * mask / bh), 0, mask - 1);
                        const dq = bmin + (q + 0.5) * bh / mask;
                        if (@abs(dq - h) <= max_error) break;
                        bits += 1;
                        if (bits == max_bits_per_sample) return max_bits_per_sample;
                    }
                };
            }
        }
        return bits;
    }
};

pub const HeightField = struct {
    offset: Vec3,
    scale: Vec3,
    /// 向上取整到 block_size 的倍数
    sample_count: u32,
    block_size: u32,
    bits_per_sample: u8,
    /// (1 << bits_per_sample) - 1，也是"洞"的采样值
    sample_mask: u16,
    /// 整个高度场量化后的范围（算包围盒）
    min_sample: u16 = no_collision16,
    max_sample: u16 = no_collision16,
    /// 分层网格：第 level 层从 grid_offsets[level] 开始；没有碰撞时三块都是空的
    range_blocks: []RangeBlock = &.{},
    /// bits_per_sample 位一个采样，末尾多 2 字节（一次读 3 字节）
    height_samples: []u8 = &.{},
    /// (sample_count - 1)² 个 3 位活动边标志，末尾多 1 字节（一次读 2 字节）
    active_edges: []u8 = &.{},
    materials: std.ArrayList(shape.Material) = .empty,
    /// 每个材质下标 bits_per_material_index 位，末尾多 1 字节
    material_indices: std.ArrayList(u8) = .empty,
    bits_per_material_index: u32 = 0,

    pub const has_sub_shapes = true;

    pub const Error = Allocator.Error || error{
        InvalidBlockSize,
        InvalidBitsPerSample,
        /// 采样数不是 sample_count²
        InvalidSampleCount,
        SampleCountTooLow,
        SampleCountTooHigh,
        /// 子形状编号放不下
        SubShapeIdOverflow,
        TooManyMaterials,
        InvalidMaterialIndex,
        /// 材质下标数不是 (sample_count - 1)²，或者没有材质却给了下标
        InvalidMaterialIndexCount,
    };

    pub fn initAlloc(gpa: Allocator, s: Settings) Error!HeightField {
        if (s.block_size < 2 or s.block_size > 8) return error.InvalidBlockSize;
        if (s.bits_per_sample < 1 or s.bits_per_sample > max_bits_per_sample) return error.InvalidBitsPerSample;
        const bs = s.block_size;
        var self: HeightField = .{
            .offset = s.offset,
            .scale = s.scale,
            .sample_count = ((s.sample_count + bs - 1) / bs) * bs,
            .block_size = bs,
            .bits_per_sample = @intCast(s.bits_per_sample),
            .sample_mask = @intCast((@as(u32, 1) << @intCast(s.bits_per_sample)) - 1),
        };
        errdefer self.deinit(gpa);

        const num_blocks = self.numBlocks();
        if (num_blocks < 2) return error.SampleCountTooLow;
        if (num_blocks > (1 << num_bits_xy)) return error.SampleCountTooHigh;
        if (self.subShapeIdBits() > SubShapeId.max_bits) return error.SubShapeIdOverflow;
        // 尺寸的检查在前面：太大的高度场不用真的给采样就能报错
        if (s.samples.len != @as(usize, s.sample_count) * s.sample_count) return error.InvalidSampleCount;
        if (s.materials.len > 256) return error.TooManyMaterials;
        if (s.materials.len > 0) {
            if (s.material_indices.len != 0 and s.material_indices.len != @as(usize, s.sample_count - 1) * (s.sample_count - 1)) return error.InvalidMaterialIndexCount;
            for (s.material_indices) |m| if (m >= s.materials.len) return error.InvalidMaterialIndex;
        } else if (s.material_indices.len != 0) return error.InvalidMaterialIndexCount;
        try self.materials.ensureTotalCapacity(gpa, @max(s.materials.len, s.materials_capacity));
        self.materials.appendSliceAssumeCapacity(s.materials);

        const mm = s.minMax();
        if (mm.min > mm.max) {
            // 整个高度场都是洞：什么都不存
            self.materials.clearRetainingCapacity();
            return self;
        }
        try self.allocateBuffers(gpa);

        // 量化成 16 位（向下取整得到下界，夹到 max - 1 好让 +1 是上界）
        const n = self.sample_count;
        const in_n = s.sample_count;
        const quantized = try gpa.alloc(u16, @as(usize, n) * n);
        defer gpa.free(quantized);
        for (0..n) |y| for (0..n) |x| {
            const h = if (x < in_n and y < in_n) s.samples[y * in_n + x] else no_collision_value;
            quantized[y * n + x] = if (h == no_collision_value) no_collision16 else quantize(mm.quantization_scale * (h - mm.min), max_height16 - 1);
        };

        // 取样位置时总是加 0.5 降低平均误差；为了能精确表示 min（整个高度场是平的时很重要），把 min 往下挪半格
        const min_value = mm.min - 0.5 / (mm.quantization_scale * @as(f32, @floatFromInt(self.sample_mask)));
        self.offset[1] += self.scale[1] * min_value;
        self.scale[1] /= mm.quantization_scale;

        // 分层网格：先按 2 的幂个块算（好往上合并），存的时候去掉多出来的
        const max_level = maxLevel(num_blocks);
        const Range = struct { min: u16, max: u16 };
        const num_blocks_pow2 = std.math.ceilPowerOfTwoAssert(u32, num_blocks);
        // levels[i] 是 2^i × 2^i 的网格，最后一层是最细的
        var levels: [num_bits_xy + 1][]Range = undefined;
        var allocated: usize = 0;
        defer for (levels[0..allocated]) |lv| gpa.free(lv);
        for (0..max_level + 1) |l| {
            const side = @as(usize, 1) << @intCast(l);
            levels[l] = try gpa.alloc(Range, side * side);
            allocated += 1;
        }
        {
            const finest = levels[max_level];
            for (0..num_blocks_pow2) |by| for (0..num_blocks_pow2) |bx| {
                var r: Range = .{ .min = 0xffff, .max = 0 };
                // 内部的块多取一圈：三角形连到下一块，下一块的高度也要算进来
                const max_bx = if (bx == num_blocks_pow2 - 1) bs else bs + 1;
                const max_by = if (by == num_blocks_pow2 - 1) bs else bs + 1;
                for (0..max_by) |dy| for (0..max_bx) |dx| {
                    const sx = bx * bs + dx;
                    const sy = by * bs + dy;
                    if (sx < n and sy < n) {
                        const h = quantized[sy * n + sx];
                        if (h != no_collision16) {
                            r.min = @min(r.min, h);
                            r.max = @max(r.max, h + 1); // +1：真实值在 [min, max) 里
                        }
                    }
                };
                finest[by * num_blocks_pow2 + bx] = r;
            };
        }
        var l = max_level;
        while (l > 0) : (l -= 1) {
            const src = levels[l];
            const dst = levels[l - 1];
            const side = @as(usize, 1) << @intCast(l - 1);
            for (0..side) |y| for (0..side) |x| {
                var r: Range = .{ .min = 0xffff, .max = 0 };
                for (0..2) |dy| for (0..2) |dx| {
                    const sr = src[(y * 2 + dy) * side * 2 + x * 2 + dx];
                    r.min = @min(r.min, sr.min);
                    r.max = @max(r.max, sr.max);
                };
                dst[y * side + x] = r;
            };
        }
        self.min_sample = levels[0][0].min;
        self.max_sample = levels[0][0].max;

        // 存成 2×2 一组的范围块（不存 1×1 那层，最细一层只存非 2 的幂个）
        const max_stride = (num_blocks + 1) >> 1;
        var cur: usize = 0;
        for (1..max_level + 1) |lvl| {
            std.debug.assert(cur == grid_offsets[lvl - 1]);
            const in_n2 = @as(u32, 1) << @intCast(lvl - 1);
            const out_n = @min(in_n2, max_stride);
            for (0..out_n) |y| for (0..out_n) |x| {
                var rb: RangeBlock = undefined;
                for (0..2) |dy| for (0..2) |dx| {
                    const src = levels[lvl][(y * 2 + dy) * 2 * in_n2 + (x * 2 + dx)];
                    rb.min[dy * 2 + dx] = src.min;
                    rb.max[dy * 2 + dx] = src.max;
                };
                self.range_blocks[cur] = rb;
                cur += 1;
            };
        }
        std.debug.assert(cur == self.range_blocks.len);

        // 按块的范围量化采样：把范围分成 sample_mask 段取中点（比取段的下端误差小），sample_mask 留给"洞"
        @memset(self.height_samples, 0);
        const finest = levels[max_level];
        var bit: usize = 0;
        for (0..n) |y| for (0..n) |x| {
            const h = if (x < in_n and y < in_n) s.samples[y * in_n + x] else no_collision_value;
            var v: u32 = self.sample_mask;
            if (h != no_collision_value) {
                const r = finest[(y / bs) * num_blocks_pow2 + x / bs];
                std.debug.assert(r.min < r.max);
                const h_min = min_value + @as(f32, @floatFromInt(r.min)) / mm.quantization_scale;
                const h_delta = @as(f32, @floatFromInt(r.max - r.min)) / mm.quantization_scale;
                v = quantize((h - h_min) * @as(f32, @floatFromInt(self.sample_mask)) / h_delta, self.sample_mask - 1);
            }
            self.writeBits24(bit, v, 0);
            bit += self.bits_per_sample;
        };

        // 活动边：先全设成活动（填充部分和 x = 0、y = 最后一行不更新），再清掉非活动的
        @memset(self.active_edges, 0xff);
        try self.calculateActiveEdges(gpa, 0, 0, in_n - 1, in_n - 1, s.samples, 0, 0, in_n, s.scale[1], s.active_edge_cos_threshold);

        if (self.materials.items.len > 1 or s.materials_capacity > 1) try self.storeMaterialIndices(gpa, s);
        return self;
    }

    pub fn deinit(self: *HeightField, gpa: Allocator) void {
        gpa.free(self.range_blocks);
        gpa.free(self.height_samples);
        gpa.free(self.active_edges);
        self.materials.deinit(gpa);
        self.material_indices.deinit(gpa);
        self.* = undefined;
    }

    /// 向下取整后夹到 [0, max]（先在浮点里夹，避免超范围转整数）
    fn quantize(v: f32, max: u32) u16 {
        return @intFromFloat(std.math.clamp(@floor(v), 0, @as(f32, @floatFromInt(max))));
    }

    fn allocateBuffers(self: *HeightField, gpa: Allocator) Allocator.Error!void {
        const num_blocks = self.numBlocks();
        const max_stride = (num_blocks + 1) >> 1;
        const n: usize = self.sample_count;
        self.range_blocks = try gpa.alloc(RangeBlock, grid_offsets[maxLevel(num_blocks) - 1] + max_stride * max_stride);
        self.height_samples = try gpa.alloc(u8, (n * n * self.bits_per_sample + 7) / 8 + 2);
        self.active_edges = try gpa.alloc(u8, ((n - 1) * (n - 1) * 3 + 7) / 8 + 1);
    }

    /// 在 bit 处写 v（最多 16 位，跨 3 字节）；clear_mask 不为 0 时先清掉这些位
    fn writeBits24(self: *HeightField, bit: usize, v: u32, clear_mask: u32) void {
        const byte = bit >> 3;
        const shift: u5 = @intCast(bit & 7);
        const p = self.height_samples[byte..][0..3];
        var word: u32 = @as(u32, p[0]) | (@as(u32, p[1]) << 8) | (@as(u32, p[2]) << 16);
        word &= ~(clear_mask << shift);
        word |= v << shift;
        p.* = .{ @truncate(word), @truncate(word >> 8), @truncate(word >> 16) };
    }

    pub fn numBlocks(self: *const HeightField) u32 {
        return self.sample_count / self.block_size;
    }

    /// 网格有几层（最细一层的 2×2 范围块覆盖 num_blocks 个块）
    fn maxLevel(num_blocks: u32) u32 {
        return 32 - @clz(num_blocks - 1);
    }

    /// 最细一层范围块的起点和每行个数
    fn finestOffsetStride(self: *const HeightField) struct { offset: u32, stride: u32 } {
        const nb = self.numBlocks();
        return .{ .offset = grid_offsets[maxLevel(nb) - 1], .stride = (nb + 1) >> 1 };
    }

    fn rangeBlockIndex(bx: u32, by: u32, offset: u32, stride: u32) struct { block: u32, index: u2 } {
        return .{ .block = offset + (by >> 1) * stride + (bx >> 1), .index = @intCast(((by & 1) << 1) + (bx & 1)) };
    }

    /// 块 (bx, by) 把采样解码到 16 位的偏移和比例
    fn blockOffsetAndScale(self: *const HeightField, bx: u32, by: u32, offset: u32, stride: u32) struct { offset: f32, scale: f32 } {
        const r = rangeBlockIndex(bx, by, offset, stride);
        const b = &self.range_blocks[r.block];
        return .{ .offset = @floatFromInt(b.min[r.index]), .scale = @as(f32, @floatFromInt(b.max[r.index] - b.min[r.index])) / @as(f32, @floatFromInt(self.sample_mask)) };
    }

    fn heightSample(self: *const HeightField, x: u32, y: u32) u16 {
        std.debug.assert(x < self.sample_count and y < self.sample_count);
        const bit = (@as(usize, y) * self.sample_count + x) * self.bits_per_sample;
        const p = self.height_samples[bit >> 3 ..][0..3];
        const word: u32 = @as(u32, p[0]) | (@as(u32, p[1]) << 8) | (@as(u32, p[2]) << 16);
        return @as(u16, @truncate(word >> @intCast(bit & 7))) & self.sample_mask;
    }

    /// 已知块的偏移和比例时取位置（加 0.5 降低误差，见 initAlloc）
    fn positionIn(self: *const HeightField, x: u32, y: u32, block_offset: f32, block_scale: f32, no_collision: *bool) Vec3 {
        const h = self.heightSample(x, y);
        no_collision.* = h == self.sample_mask;
        return self.offset + self.scale * Vec3{ @floatFromInt(x), block_offset + (0.5 + @as(f32, @floatFromInt(h))) * block_scale, @floatFromInt(y) };
    }

    /// 采样 (x, y) 的位置（形状坐标系）
    pub fn position(self: *const HeightField, x: u32, y: u32) Vec3 {
        if (self.height_samples.len == 0) return self.offset + self.scale * Vec3{ @floatFromInt(x), 0, @floatFromInt(y) };
        const os = self.finestOffsetStride();
        const b = self.blockOffsetAndScale(x / self.block_size, y / self.block_size, os.offset, os.stride);
        var nc: bool = undefined;
        return self.positionIn(x, y, b.offset, b.scale, &nc);
    }

    /// 采样 (x, y) 是不是洞
    pub fn isNoCollision(self: *const HeightField, x: u32, y: u32) bool {
        return self.height_samples.len == 0 or self.heightSample(x, y) == self.sample_mask;
    }

    pub const SurfacePoint = struct { position: Vec3, sub_shape_id: SubShapeId };

    /// 把形状坐标系里的点沿 y 投到曲面上；点在高度场外或落在洞里时返回 null。
    pub fn projectOntoSurface(self: *const HeightField, local: Vec3) ?SurfacePoint {
        if (self.height_samples.len == 0) return null;
        const ip = (local - self.offset) / self.scale;
        const last: f32 = @floatFromInt(self.sample_count - 1);
        var x_frac = ip[0];
        if (!(x_frac >= 0 and x_frac < last)) return null;
        var y_frac = ip[2];
        if (!(y_frac >= 0 and y_frac < last)) return null;
        const x: u32 = @intFromFloat(@floor(x_frac));
        const y: u32 = @intFromFloat(@floor(y_frac));
        x_frac -= @floatFromInt(x);
        y_frac -= @floatFromInt(y);
        // 对角线上的两个点有一个是洞就没有高度
        if (self.isNoCollision(x, y) or self.isNoCollision(x + 1, y + 1)) return null;
        if (y_frac >= x_frac) {
            // 左下的三角形
            if (self.isNoCollision(x, y + 1)) return null;
            const v1 = self.position(x, y);
            const v2 = self.position(x, y + 1);
            const v3 = self.position(x + 1, y + 1);
            return .{ .position = v1 + math.scale(v2 - v1, y_frac) + math.scale(v3 - v2, x_frac), .sub_shape_id = self.encode(.{}, x, y, 0) };
        }
        // 右上的三角形
        if (self.isNoCollision(x + 1, y)) return null;
        const v1 = self.position(x, y);
        const v2 = self.position(x + 1, y + 1);
        const v3 = self.position(x + 1, y);
        return .{ .position = v1 + math.scale(v2 - v3, y_frac) + math.scale(v3 - v1, x_frac), .sub_shape_id = self.encode(.{}, x, y, 1) };
    }

    /// 能编码的高度范围（setHeights 的值会夹到这里）
    pub fn minHeightValue(self: *const HeightField) f32 {
        return self.offset[1];
    }
    pub fn maxHeightValue(self: *const HeightField) f32 {
        return self.offset[1] + self.scale[1] * @as(f32, max_height16);
    }

    /// 取一块高度（解压后的，和建的时候给的略有不同）。x、y、size 都要是 block_size 的倍数；out 第 r 行从 r * stride 开始。
    pub fn getHeights(self: *const HeightField, x0: u32, y0: u32, size_x: u32, size_y: u32, out: []f32, stride: usize) void {
        if (size_x == 0 or size_y == 0) return;
        const bs = self.block_size;
        std.debug.assert(x0 % bs == 0 and y0 % bs == 0 and x0 + size_x <= self.sample_count and y0 + size_y <= self.sample_count);
        if (self.height_samples.len == 0) {
            for (0..size_y) |y| @memset(out[y * stride ..][0..size_x], self.offset[1]);
            return;
        }
        const os = self.finestOffsetStride();
        for (0..size_y / bs) |by| for (0..size_x / bs) |bx| {
            const b = self.blockOffsetAndScale(x0 / bs + @as(u32, @intCast(bx)), y0 / bs + @as(u32, @intCast(by)), os.offset, os.stride);
            // positionIn 的算式展开，内循环少算几次
            const scale = b.scale * self.scale[1];
            const offset = self.offset[1] + self.scale[1] * b.offset + 0.5 * scale;
            for (0..bs) |sy| for (0..bs) |sx| {
                const ox = bx * bs + sx;
                const oy = by * bs + sy;
                const h = self.heightSample(x0 + @as(u32, @intCast(ox)), y0 + @as(u32, @intCast(oy)));
                out[oy * stride + ox] = if (h != self.sample_mask) offset + @as(f32, @floatFromInt(h)) * scale else no_collision_value;
            };
        };
    }

    /// 改一块高度。负 x / y 方向相邻的一块要解压再重新压缩（有些精度损失）；超出 [minHeightValue, maxHeightValue] 的会被夹住。
    /// 和查询并发改是数据竞争。
    pub fn setHeights(self: *HeightField, gpa: Allocator, x0: u32, y0: u32, size_x: u32, size_y: u32, heights_in: []const f32, stride_in: usize, cos_threshold: f32) Allocator.Error!void {
        if (size_x == 0 or size_y == 0) return;
        const bs = self.block_size;
        const n = self.sample_count;
        std.debug.assert(self.height_samples.len > 0);
        std.debug.assert(x0 % bs == 0 and y0 % bs == 0 and x0 + size_x <= n and y0 + size_y <= n);

        // 负方向有块时它的范围受影响，要一起算；正方向的块影响我们的范围，要读进来
        var need_temp = false;
        var ax = x0;
        var ay = y0;
        var asx = size_x;
        var asy = size_y;
        if (x0 > 0) {
            ax -= bs;
            asx += bs;
            need_temp = true;
        }
        if (y0 > 0) {
            ay -= bs;
            asy += bs;
            need_temp = true;
        }
        var hsx = asx;
        var hsy = asy;
        if (x0 + size_x < n) {
            hsx += bs;
            need_temp = true;
        }
        if (y0 + size_y < n) {
            hsy += bs;
            need_temp = true;
        }

        var heights = heights_in;
        var stride = stride_in;
        var temp: []f32 = &.{};
        defer gpa.free(temp);
        if (need_temp) {
            // 周围的高度（会按可能不同的范围重新压缩，有精度损失）：
            // +-----------------+
            // |        2        |
            // |---+---------+---|
            // | 3 |    1    | 4 |
            // |---+---------+---|
            // |        5        |
            // +-----------------+
            temp = try gpa.alloc(f32, @as(usize, hsx) * hsy);
            heights = temp;
            stride = hsx;
            const off_x = x0 - ax;
            const off_y = y0 - ay;
            self.getHeights(ax, ay, hsx, off_y, temp, hsx); // 2
            const area3 = temp[@as(usize, off_y) * hsx ..];
            self.getHeights(ax, y0, off_x, size_y, area3, hsx); // 3
            for (0..size_y) |y| @memcpy(area3[y * hsx + off_x ..][0..size_x], heights_in[y * stride_in ..][0..size_x]); // 1
            const area4_x = x0 + size_x;
            self.getHeights(area4_x, y0, ax + hsx - area4_x, size_y, area3[area4_x - ax ..], hsx); // 4
            const area5_y = y0 + size_y;
            self.getHeights(ax, area5_y, hsx, ay + hsy - area5_y, temp[@as(usize, area5_y - ay) * hsx ..], hsx); // 5
        }

        const nb = self.numBlocks();
        var max_level = maxLevel(nb);
        const os = self.finestOffsetStride();
        var rb_offset = os.offset;
        var rb_stride = os.stride;

        var block_start_x = ax / bs;
        var block_start_y = ay / bs;
        var num_blocks_x = asx / bs;
        var num_blocks_y = asy / bs;
        for (0..num_blocks_y) |by| for (0..num_blocks_x) |bx| {
            const ssx: u32 = @intCast(bx * bs);
            const ssy: u32 = @intCast(by * bs);
            // 块的量化范围（正方向多取一行，连着的三角形）
            var lo: u32 = 0xffff;
            var hi: u32 = 0;
            for (ssy..@min(ssy + bs + 1, n - ay)) |sy| for (ssx..@min(ssx + bs + 1, n - ax)) |sx| {
                const h = heights[sy * stride + sx];
                if (h != no_collision_value) {
                    const q: u32 = quantize((h - self.offset[1]) / self.scale[1], max_height16 - 1);
                    lo = @min(lo, q);
                    hi = @max(hi, q + 1);
                }
            };
            if (lo > hi) {
                lo = no_collision16;
                hi = no_collision16;
            }
            const r = rangeBlockIndex(block_start_x + @as(u32, @intCast(bx)), block_start_y + @as(u32, @intCast(by)), rb_offset, rb_stride);
            self.range_blocks[r.block].min[r.index] = @intCast(lo);
            self.range_blocks[r.block].max[r.index] = @intCast(hi);

            // positionIn 的式子反解出量化值（不含 0.5：量化时向下取整）
            const block_scale = @as(f32, @floatFromInt(hi -% lo)) / @as(f32, @floatFromInt(self.sample_mask));
            const scale = block_scale * self.scale[1];
            const offset = self.offset[1] + @as(f32, @floatFromInt(lo)) * self.scale[1];
            for (ssy..ssy + bs) |sy| for (ssx..ssx + bs) |sx| {
                const h = heights[sy * stride + sx];
                const q: u32 = if (h != no_collision_value) quantize((h - offset) / scale, self.sample_mask - 1) else self.sample_mask;
                const bit = ((ay + sy) * n + ax + sx) * self.bits_per_sample;
                self.writeBits24(bit, q, self.sample_mask);
            };
        };

        // 活动边：四周各多一行（连着的三角形）
        const ae_x = if (x0 > 1) x0 - 2 else 0;
        const ae_y = if (y0 > 1) y0 - 2 else 0;
        const ae_sx = @min(x0 + size_x + 1, n - 1) - ae_x;
        const ae_sy = @min(y0 + size_y + 1, n - 1) - ae_y;
        try self.calculateActiveEdges(gpa, ae_x, ae_y, ae_sx, ae_sy, heights, ax, ay, stride, 1, cos_threshold);

        // 往上更新各层范围块
        var cur_nb = nb;
        while (max_level > 1) {
            // 只有最细一层的每行个数是 (num_blocks + 1) / 2，粗的层都是 1 << level
            const dst_offset = grid_offsets[max_level - 2];
            const dst_stride = @as(u32, 1) << @intCast(max_level - 2);
            // 按 2×2 处理，起点要是偶数
            if (block_start_x & 1 != 0) {
                block_start_x -= 1;
                num_blocks_x += 1;
            }
            if (block_start_y & 1 != 0) {
                block_start_y -= 1;
                num_blocks_y += 1;
            }
            var by = block_start_y;
            while (by < block_start_y + num_blocks_y) : (by += 2) {
                var bx = block_start_x;
                while (bx < block_start_x + num_blocks_x) : (bx += 2) {
                    const src = &self.range_blocks[rangeBlockIndex(bx, by, rb_offset, rb_stride).block];
                    var lo: u16 = 0xffff;
                    var hi: u16 = 0;
                    for (0..4) |i| if (src.min[i] != no_collision16) {
                        lo = @min(lo, src.min[i]);
                        hi = @max(hi, src.max[i]);
                    };
                    const d = rangeBlockIndex(bx >> 1, by >> 1, dst_offset, dst_stride);
                    self.range_blocks[d.block].min[d.index] = lo;
                    self.range_blocks[d.block].max[d.index] = hi;
                }
            }
            max_level -= 1;
            cur_nb = (cur_nb + 1) >> 1;
            block_start_x >>= 1;
            block_start_y >>= 1;
            num_blocks_x = @min((num_blocks_x + 1) >> 1, cur_nb);
            num_blocks_y = @min((num_blocks_y + 1) >> 1, cur_nb);
            rb_offset = dst_offset;
            rb_stride = dst_stride;
        }

        // 整个高度场的范围
        self.min_sample = 0xffff;
        self.max_sample = 0;
        for (0..4) |i| if (self.range_blocks[0].min[i] != no_collision16) {
            self.min_sample = @min(self.min_sample, self.range_blocks[0].min[i]);
            self.max_sample = @max(self.max_sample, self.range_blocks[0].max[i]);
        };
    }

    /// 区域 [x0, x0 + size_x) × [y0, y0 + size_y)（三角形格子坐标）的活动边。heights 的 (0, 0) 是采样 (hx0, hy0)，
    /// heights_scale 把 heights 换成形状里的高度。
    ///
    /// 三角形这样排（e0..e2 存成 0..2 位，只存每格的 A 三角形；B 的边可以从相邻的 A 推出来，高度场的上边和右边总是活动的）：
    ///     x --->
    /// y   +       +
    ///     | \ T1B | \ T2B
    /// |  e0   e2  |   \
    /// |   | T1A \ | T2A \
    /// V   +--e1---+-------+
    fn calculateActiveEdges(self: *HeightField, gpa: Allocator, x0: u32, y0: u32, size_x: u32, size_y: u32, heights: []const f32, hx0: u32, hy0: u32, stride: usize, heights_scale: f32, cos_threshold: f32) Allocator.Error!void {
        if (size_x == 0 or size_y == 0) return;
        // 分块算，限制法线缓冲的大小
        // 显式写 u32：@min 和编译期常量比时结果类型会收窄成 u6，下面的乘法会溢出
        const bsx: u32 = @min(size_x, 44);
        const bsy: u32 = @min(size_y, 44);
        const normals = try gpa.alloc(Vec3, 2 * (bsx + 1) * (bsy + 1));
        defer gpa.free(normals);
        const sx = self.scale[0];
        const sz = self.scale[2];
        const nc = no_collision_value;
        var block_y: u32 = 0;
        while (block_y < size_y) : (block_y += bsy) {
            var block_x: u32 = 0;
            while (block_x < size_x) : (block_x += bsx) {
                const bx_end = @min(block_x + bsx, size_x);
                const by_end = @min(block_y + bsy, size_y);
                // 不是第一块时左边要多一列法线；不是最后一块时下面要多一行
                const nx_start = if (block_x > 0) block_x - 1 else 0;
                const nx_skip: usize = if (block_x > 0) 2 else 0;
                const ny_end = if (by_end < size_y) by_end + 1 else size_y;

                // 三角形法线（缺顶点的三角形法线为 0）
                var on: usize = 0;
                for (block_y..ny_end) |y| for (nx_start..bx_end) |x| {
                    const base = (y0 - hy0 + y) * stride + (x0 - hx0 + x);
                    const h11 = heights[base];
                    const h22 = heights[base + stride + 1];
                    normals[on] = @splat(0);
                    normals[on + 1] = @splat(0);
                    if (h11 != nc and h22 != nc) {
                        const h12 = heights[base + stride];
                        if (h12 != nc) {
                            const a: Vec3 = .{ sx, heights_scale * (h22 - h12), 0 };
                            const b: Vec3 = .{ 0, heights_scale * (h11 - h12), -sz };
                            normals[on] = math.normalize(math.cross(a, b));
                        }
                        const h21 = heights[base + 1];
                        if (h21 != nc) {
                            const a: Vec3 = .{ -sx, heights_scale * (h11 - h21), 0 };
                            const b: Vec3 = .{ 0, heights_scale * (h22 - h21), sz };
                            normals[on + 1] = math.normalize(math.cross(a, b));
                        }
                    }
                    on += 2;
                };
                const pitch: usize = 2 * (bx_end - nx_start);

                var in: usize = 0;
                var bit: usize = 3 * ((@as(usize, y0) + block_y) * (self.sample_count - 1) + x0 + block_x);
                for (block_y..by_end) |y| {
                    in += nx_skip; // 左边多的那列，下面用 in - 1 读
                    for (block_x..bx_end) |x| {
                        const base = (y0 - hy0 + y) * stride + (x0 - hx0 + x);
                        const h11 = heights[base];
                        const h12 = heights[base + stride];
                        const h22 = heights[base + stride + 1];
                        const v11 = h11 != nc;
                        const v12 = h12 != nc;
                        const v22 = h22 != nc;
                        var mask: u16 = 0b111;
                        var flags: u16 = 0;
                        // 边 0：要左边那格的法线，x = 0 时没算，不更新
                        if (x == 0) {
                            mask &= 0b110;
                        } else if (v11 and v12) {
                            if (active_edges_mod.isEdgeActive(normals[in], normals[in - 1], .{ 0, heights_scale * (h12 - h11), sz }, cos_threshold)) flags |= 0b001;
                        }
                        // 边 1：要下一行的法线，最后一行没算，不更新
                        if (y == size_y - 1) {
                            mask &= 0b101;
                        } else if (v12 and v22) {
                            if (active_edges_mod.isEdgeActive(normals[in], normals[in + pitch + 1], .{ sx, heights_scale * (h22 - h12), 0 }, cos_threshold)) flags |= 0b010;
                        }
                        // 边 2：对角线
                        if (v11 and v22) {
                            if (active_edges_mod.isEdgeActive(normals[in], normals[in + 1], .{ -sx, heights_scale * (h11 - h22), -sz }, cos_threshold)) flags |= 0b100;
                        }
                        const byte = bit >> 3;
                        const shift: u4 = @intCast(bit & 7);
                        const p = self.active_edges[byte..][0..2];
                        var word: u16 = @as(u16, p[0]) | (@as(u16, p[1]) << 8);
                        word &= ~(mask << shift);
                        word |= flags << shift;
                        p.* = .{ @truncate(word), @truncate(word >> 8) };
                        in += 2;
                        bit += 3;
                    }
                    bit += 3 * (self.sample_count - 1 - (bx_end - block_x));
                }
            }
        }
    }

    /// 材质下标用尽量少的位存
    fn storeMaterialIndices(self: *HeightField, gpa: Allocator, s: Settings) Allocator.Error!void {
        const in_n1 = s.sample_count - 1;
        const out_n1: usize = self.sample_count - 1;
        const count: u32 = @intCast(@max(self.materials.items.len, s.materials_capacity));
        self.bits_per_material_index = 32 - @clz(count - 1);
        try self.material_indices.appendNTimes(gpa, 0, ((out_n1 * out_n1 * self.bits_per_material_index + 7) >> 3) + 1);
        if (self.materials.items.len <= 1) return;
        for (0..out_n1) |y| for (0..out_n1) |x| {
            const m: u16 = if (x < in_n1 and y < in_n1 and s.material_indices.len > 0) s.material_indices[x + y * in_n1] else 0;
            const bit = (x + y * out_n1) * self.bits_per_material_index;
            const v = m << @intCast(bit & 7);
            self.material_indices.items[bit >> 3] |= @truncate(v);
            self.material_indices.items[(bit >> 3) + 1] |= @truncate(v >> 8);
        };
    }

    fn readMaterialIndex(self: *const HeightField, sample: usize) u8 {
        const bit = sample * self.bits_per_material_index;
        const p = self.material_indices.items[bit >> 3 ..][0..2];
        const word: u16 = @as(u16, p[0]) | (@as(u16, p[1]) << 8);
        return @truncate((word >> @intCast(bit & 7)) & ((@as(u16, 1) << @intCast(self.bits_per_material_index)) - 1));
    }

    /// 取一块材质下标（materials 里的下标）。out 第 r 行从 r * stride 开始。
    pub fn getMaterials(self: *const HeightField, x0: u32, y0: u32, size_x: u32, size_y: u32, out: []u8, stride: usize) void {
        if (size_x == 0 or size_y == 0) return;
        if (self.material_indices.items.len == 0) {
            for (0..size_y) |y| @memset(out[y * stride ..][0..size_x], 0);
            return;
        }
        std.debug.assert(x0 + size_x < self.sample_count and y0 + size_y < self.sample_count);
        const n1: usize = self.sample_count - 1;
        for (0..size_y) |y| for (0..size_x) |x| {
            out[y * stride + x] = self.readMaterialIndex(x0 + x + (y0 + y) * n1);
        };
    }

    /// 改一块材质下标。material_list 不为 null 时 indices 是它里面的下标（新材质追加到 materials 末尾），否则直接是 materials 的下标。
    /// 材质总数超过 256 时返回 error.TooManyMaterials。和查询并发改是数据竞争。
    pub fn setMaterials(self: *HeightField, gpa: Allocator, x0: u32, y0: u32, size_x: u32, size_y: u32, indices: []const u8, stride: usize, material_list: ?[]const shape.Material) (Allocator.Error || error{TooManyMaterials})!void {
        if (size_x == 0 or size_y == 0) return;
        std.debug.assert(x0 + size_x < self.sample_count and y0 + size_y < self.sample_count);

        // 输入下标 → materials 下标
        var remap: [256]u8 = undefined;
        if (material_list) |list| {
            try self.materials.ensureTotalCapacity(gpa, @max(self.materials.items.len, list.len));
            for (list, 0..) |m, i| {
                if (std.mem.findScalar(shape.Material, self.materials.items, m)) |at| {
                    remap[i] = @intCast(at);
                } else {
                    if (self.materials.items.len >= 256) return error.TooManyMaterials;
                    remap[i] = @intCast(self.materials.items.len);
                    try self.materials.append(gpa, m);
                }
            }
        } else for (&remap, 0..) |*r, i| {
            r.* = @truncate(i);
        }
        // 只有一种材质（或没有）时不存下标
        if (self.materials.items.len <= 1) return;

        const n1: usize = self.sample_count - 1;
        const new_bits: u32 = 32 - @clz(@as(u32, @intCast(self.materials.items.len)) - 1);
        std.debug.assert(self.bits_per_material_index <= 8 and new_bits <= 8);
        if (new_bits > self.bits_per_material_index) {
            // 位数变多：数组变长，从后往前搬（不覆盖还没读的）
            const old_bits = self.bits_per_material_index;
            const old_len = self.material_indices.items.len;
            const new_len = ((n1 * n1 * new_bits + 7) >> 3) + 1;
            try self.material_indices.appendNTimes(gpa, 0, new_len -| old_len);
            const data = self.material_indices.items;
            const old_mask: u16 = @intCast((@as(u32, 1) << @intCast(old_bits)) - 1);
            const new_mask: u16 = @intCast((@as(u32, 1) << @intCast(new_bits)) - 1);
            var i: usize = n1 * n1;
            while (i > 0) {
                i -= 1;
                var m: u16 = 0;
                if (old_bits > 0) {
                    const ib = i * old_bits;
                    const ip = data[ib >> 3 ..][0..2];
                    m = ((@as(u16, ip[0]) | (@as(u16, ip[1]) << 8)) >> @intCast(ib & 7)) & old_mask;
                }
                const ob = i * new_bits;
                const op = data[ob >> 3 ..][0..2];
                var word: u16 = @as(u16, op[0]) | (@as(u16, op[1]) << 8);
                word &= ~(new_mask << @intCast(ob & 7));
                word |= m << @intCast(ob & 7);
                op.* = .{ @truncate(word), @truncate(word >> 8) };
            }
            self.bits_per_material_index = new_bits;
        }

        const mask: u16 = @intCast((@as(u32, 1) << @intCast(self.bits_per_material_index)) - 1);
        for (0..size_y) |y| for (0..size_x) |x| {
            const bit = (x0 + x + (y0 + y) * n1) * self.bits_per_material_index;
            const p = self.material_indices.items[bit >> 3 ..][0..2];
            var word: u16 = @as(u16, p[0]) | (@as(u16, p[1]) << 8);
            word &= ~(mask << @intCast(bit & 7));
            word |= @as(u16, remap[indices[y * stride + x]]) << @intCast(bit & 7);
            p.* = .{ @truncate(word), @truncate(word >> 8) };
        };
    }

    /// 格子 (x, y) 的材质
    pub fn materialAt(self: *const HeightField, x: u32, y: u32) shape.Material {
        const mats = self.materials.items;
        if (mats.len == 0) return 0;
        if (mats.len == 1) return mats[0];
        std.debug.assert(x < self.sample_count - 1 and y < self.sample_count - 1);
        return mats[self.readMaterialIndex(x + @as(usize, y) * (self.sample_count - 1))];
    }

    pub fn material(self: *const HeightField, id: SubShapeId) shape.Material {
        const c = self.decode(id);
        return self.materialAt(c.x, c.y);
    }

    /// x、y 和格子里的哪个三角形（多 1 位）
    pub fn subShapeIdBits(self: *const HeightField) u6 {
        return @intCast(2 * (32 - @clz(self.sample_count - 1)) + 1);
    }

    pub fn encode(self: *const HeightField, creator: SubShapeIdCreator, x: u32, y: u32, triangle: u32) SubShapeId {
        return creator.push((x + y * self.sample_count) * 2 + triangle, self.subShapeIdBits()).id;
    }

    pub const Coordinates = struct { x: u32, y: u32, triangle: u32 };

    /// 子形状编号 → 三角形格子坐标（triangle 0 是左下的、1 是右上的）
    pub fn decode(self: *const HeightField, id: SubShapeId) Coordinates {
        const p = id.pop(self.subShapeIdBits());
        std.debug.assert(p.rest.isEmpty());
        const v = p.value >> 1;
        return .{ .x = v % self.sample_count, .y = v / self.sample_count, .triangle = p.value & 1 };
    }

    fn triangleVertices(self: *const HeightField, c: Coordinates) [3]Vec3 {
        const v0 = self.position(c.x, c.y);
        const v2 = self.position(c.x + 1, c.y + 1);
        if (c.triangle == 0) return .{ v0, self.position(c.x, c.y + 1), v2 };
        return .{ v0, v2, self.position(c.x + 1, c.y) };
    }

    pub fn surfaceNormal(self: *const HeightField, id: SubShapeId, _: Vec3) Vec3 {
        const v = self.triangleVertices(self.decode(id));
        return math.normalize(math.cross(v[2] - v[1], v[0] - v[1]));
    }

    pub fn supportingFace(self: *const HeightField, id: SubShapeId, _: Vec3, scale: Vec3, m: Mat4, out: *Face) void {
        const v = self.triangleVertices(self.decode(id));
        const t = m.mul(Mat4.scaling(scale));
        out.append(t.mulPoint(v[0]));
        // 缩放翻成里外颠倒时交换绕序
        if (scale_helpers.isInsideOut(scale)) {
            out.append(t.mulPoint(v[2]));
            out.append(t.mulPoint(v[1]));
        } else {
            out.append(t.mulPoint(v[1]));
            out.append(t.mulPoint(v[2]));
        }
    }

    /// 三角形的活动边标志（B 三角形从相邻的 A 三角形推）
    pub fn edgeFlags(self: *const HeightField, x: u32, y: u32, triangle: u32) u8 {
        std.debug.assert(x < self.sample_count - 1 and y < self.sample_count - 1);
        if (triangle == 0) {
            const bit = 3 * (x + @as(usize, y) * (self.sample_count - 1));
            const p = self.active_edges[bit >> 3 ..][0..2];
            const word: u16 = @as(u16, p[0]) | (@as(u16, p[1]) << 8);
            return @as(u8, @truncate(word >> @intCast(bit & 7))) & 0b111;
        }
        const e0: u8 = if (self.edgeFlags(x, y, 0) & 0b100 != 0) 0b001 else 0; // 对角线
        const e1: u8 = if (x == self.sample_count - 2 or self.edgeFlags(x + 1, y, 0) & 0b001 != 0) 0b010 else 0; // 竖边
        const e2: u8 = if (y == 0 or self.edgeFlags(x, y - 1, 0) & 0b010 != 0) 0b100 else 0; // 横边
        return e0 | e1 | e2;
    }

    pub fn localBounds(self: *const HeightField) Aabb {
        const last: f32 = @floatFromInt(self.sample_count - 1);
        if (self.min_sample == no_collision16) {
            // 整个都是洞：给中心一个点
            const c = self.offset + math.scale(self.scale * Vec3{ last, 0, last }, 0.5);
            return .{ .min = c, .max = c };
        }
        return .{
            .min = self.offset + self.scale * Vec3{ 0, @floatFromInt(self.min_sample), 0 },
            .max = self.offset + self.scale * Vec3{ last, @floatFromInt(self.max_sample), last },
        };
    }

    pub fn innerRadius(_: *const HeightField) f32 {
        return 0;
    }
    pub fn volume(_: *const HeightField) f32 {
        return 0;
    }
    /// 只能当静态物体用，没有质量
    pub fn massProperties(_: *const HeightField) MassProperties {
        return .{};
    }

    // ─── 遍历 ───

    /// 自顶向下走分层网格。visitor（指针）要有：
    /// - `shouldAbort() bool`；
    /// - `shouldVisitNode(stack_top: usize) bool`：栈上这一项还要不要处理；
    /// - `visitRangeBlock(bounds: *const Box4, valid: Mask, ids: *[4]u32, stack_top: usize) usize`：同 bvh 的 visitNodes，
    ///   valid 为假的子节点没有碰撞（包围盒是反的），访问者要排除；
    /// - `visitTriangle(x: u32, y: u32, triangle: u32, v0: Vec3, v1: Vec3, v2: Vec3)`。
    pub fn walk(self: *const HeightField, visitor: anytype) void {
        if (self.height_samples.len == 0) return;
        const n = self.sample_count;
        const bs = self.block_size;
        const bs1 = bs + 1;
        const nb = self.numBlocks();
        const max_level = maxLevel(nb);
        const max_stride = (nb + 1) >> 1;
        const os = self.finestOffsetStride();
        const smin1: U4 = @splat(n - 1);
        const ox: Vec4 = @splat(self.offset[0]);
        const oy: Vec4 = @splat(self.offset[1]);
        const oz: Vec4 = @splat(self.offset[2]);
        const sx: Vec4 = @splat(self.scale[0]);
        const sy: Vec4 = @splat(self.scale[1]);
        const sz: Vec4 = @splat(self.scale[2]);

        var vertices: [9 * 9]Vec3 = undefined;
        var no_coll: [9 * 9]bool = undefined;
        var stack: [stack_size]u32 = undefined;
        stack[0] = 0; // level 0, x 0, y 0
        var top: isize = 0;
        while (top >= 0) {
            const ut: usize = @intCast(top);
            const props = stack[ut];
            const x = props & mask_bits_xy;
            const y = (props >> num_bits_xy) & mask_bits_xy;
            const level = props >> level_shift;
            var pushed: usize = 0;
            if (level >= max_level) {
                // 最细一层：解压块 (x, y) 的顶点（三角形数比采样数少一）
                const min_x = x * bs;
                var max_x = min_x + bs;
                const min_y = y * bs;
                var max_y = min_y + bs;
                var b = self.blockOffsetAndScale(x, y, os.offset, os.stride);
                var k: usize = 0;
                for (min_y..max_y) |vy| {
                    for (min_x..max_x) |vx| {
                        vertices[k] = self.positionIn(@intCast(vx), @intCast(vy), b.offset, b.scale, &no_coll[k]);
                        k += 1;
                    }
                    k += 1; // 最后一列来自下一块
                }
                // 块 (x + 1, y) 的第一列
                var max_x_dec: u32 = 0;
                if (x < nb - 1) {
                    b = self.blockOffsetAndScale(x + 1, y, os.offset, os.stride);
                    k = bs;
                    for (min_y..max_y) |vy| {
                        vertices[k] = self.positionIn(max_x, @intCast(vy), b.offset, b.scale, &no_coll[k]);
                        k += bs1;
                    }
                } else max_x_dec = 1; // 没有下一块，少一列三角形
                // 块 (x, y + 1) 的第一行，和块 (x + 1, y + 1) 的一个采样
                if (y < nb - 1) {
                    b = self.blockOffsetAndScale(x, y + 1, os.offset, os.stride);
                    k = bs * bs1;
                    for (min_x..max_x) |vx| {
                        vertices[k] = self.positionIn(@intCast(vx), max_y, b.offset, b.scale, &no_coll[k]);
                        k += 1;
                    }
                    if (x < nb - 1) {
                        b = self.blockOffsetAndScale(x + 1, y + 1, os.offset, os.stride);
                        vertices[k] = self.positionIn(max_x, max_y, b.offset, b.scale, &no_coll[k]);
                    }
                } else max_y -= 1;
                max_x -= max_x_dec;

                // 运行时再分成 4 份
                const half = bs >> 1;
                const sub_x = max_x - min_x - half;
                const sub_y = max_y - min_y - half;
                const ranges = [4][4]u32{ .{ 0, 0, half, half }, .{ half, 0, sub_x, half }, .{ 0, half, half, sub_y }, .{ half, half, sub_x, sub_y } };
                var box: Box4 = .empty;
                for (ranges, 0..) |r, bi| {
                    var lo: Vec3 = @splat(large_float);
                    var hi: Vec3 = @splat(-large_float);
                    for (0..r[3] + 1) |dy| for (0..r[2] + 1) |dx| {
                        const idx = (r[1] + dy) * bs1 + r[0] + dx;
                        if (!no_coll[idx]) {
                            lo = @min(lo, vertices[idx]);
                            hi = @max(hi, vertices[idx]);
                        }
                    };
                    box.set(bi, .{ .min = lo, .max = hi });
                }
                // 这里不用自己的栈，但让访问者用它的栈记距离，这样没有更近的命中时还能提前结束
                var blocks = [4]u32{ 0, 1, 2, 3 };
                const num = visitor.visitRangeBlock(&box, box.min_y <= box.max_y, &blocks, ut);
                var res = num;
                while (res > 0) {
                    res -= 1;
                    const r = ranges[blocks[res]];
                    const bx0 = min_x + r[0];
                    const by0 = min_y + r[1];
                    for (by0..by0 + r[3]) |vy| for (bx0..bx0 + r[2]) |vx| {
                        const off = (vy - min_y) * bs1 + (vx - min_x);
                        // 两个三角形共用的对角线顶点
                        if (no_coll[off] or no_coll[off + bs1 + 1]) continue;
                        for (0..2) |t| {
                            const third = if (t == 0) off + bs1 else off + 1;
                            if (no_coll[third]) continue;
                            const v0 = vertices[off];
                            const v1 = if (t == 0) vertices[off + bs1] else vertices[off + bs1 + 1];
                            const v2 = if (t == 0) vertices[off + bs1 + 1] else vertices[off + 1];
                            visitor.visitTriangle(@intCast(vx), @intCast(vy), @intCast(t), v0, v1, v2);
                            if (visitor.shouldAbort()) return;
                        }
                    };
                    while (res > 0 and !visitor.shouldVisitNode(ut + res - 1)) res -= 1;
                }
            } else {
                // 子网格：解出 4 个子块的范围
                const stride = @min(@as(u32, 1) << @intCast(level), max_stride); // 最细一层存的不是 2 的幂个
                const rb = &self.range_blocks[grid_offsets[level] + stride * y + x];
                const bmin: Vec4 = @floatFromInt(@as(@Vector(4, u16), rb.min));
                const bmax: Vec4 = @floatFromInt(@as(@Vector(4, u16), rb.max));
                // 没有碰撞的子块范围是反的（包括按 2 的幂建网格时超出边界的那些）；几乎平的高度场 sy 很小，算出来可能不反，用掩码
                const valid = bmin <= bmax;
                const big: Vec4 = @splat(large_float);
                const cell: U4 = @splat(bs << @intCast(max_level - level - 1)); // 内部还有 2×2，层数减一
                const two_x: U4 = @splat(2 * x);
                const two_y: U4 = @splat(2 * y);
                const box: Box4 = .{
                    .min_x = ox + sx * @as(Vec4, @floatFromInt(cell * (two_x + U4{ 0, 1, 0, 1 }))),
                    .max_x = ox + sx * @as(Vec4, @floatFromInt(@min(cell * (two_x + U4{ 1, 2, 1, 2 }), smin1))),
                    .min_y = @select(f32, valid, oy + sy * bmin, big),
                    .max_y = @select(f32, valid, oy + sy * bmax, -big),
                    .min_z = oz + sz * @as(Vec4, @floatFromInt(cell * (two_y + U4{ 0, 0, 1, 1 }))),
                    .max_z = oz + sz * @as(Vec4, @floatFromInt(@min(cell * (two_y + U4{ 1, 1, 2, 2 }), smin1))),
                };
                var ids: [4]u32 = @as(U4, @splat(((level + 1) << level_shift) + (y << (num_bits_xy + 1)) + (x << 1))) + U4{ 0, 1, 1 << num_bits_xy, (1 << num_bits_xy) + 1 };
                pushed = visitor.visitRangeBlock(&box, valid, &ids, ut);
                std.debug.assert(ut + pushed <= stack_size);
                @memcpy(stack[ut..][0..pushed], ids[0..pushed]);
            }
            if (visitor.shouldAbort()) return;
            top += @as(isize, @intCast(pushed)) - 1;
            while (top >= 0 and !visitor.shouldVisitNode(@intCast(top))) top -= 1;
        }
    }

    /// 逐个三角形遍历：visitor 不实现 visitTriangle(x, y, …)，改实现 `visitTriangle(v0, v1, v2, active_edges: u8, id: SubShapeId)`，
    /// 子节点用 `visitNodesMasked(bounds, valid, ids, stack_top)`（和网格的逐个三角形遍历共用访问者）。
    pub fn walkPerTriangle(self: *const HeightField, creator: SubShapeIdCreator, visitor: anytype) void {
        const W = struct {
            inner: @TypeOf(visitor),
            hf: *const HeightField,
            creator: SubShapeIdCreator,
            pub fn shouldAbort(w: *const @This()) bool {
                return w.inner.shouldAbort();
            }
            pub fn shouldVisitNode(w: *const @This(), top: usize) bool {
                return w.inner.shouldVisitNode(top);
            }
            pub fn visitRangeBlock(w: *@This(), b: *const Box4, valid: Mask, ids: *[4]u32, top: usize) usize {
                return w.inner.visitNodesMasked(b, valid, ids, top);
            }
            pub fn visitTriangle(w: *@This(), x: u32, y: u32, t: u32, v0: Vec3, v1: Vec3, v2: Vec3) void {
                w.inner.visitTriangle(v0, v1, v2, w.hf.edgeFlags(x, y, t), w.hf.encode(w.creator, x, y, t));
            }
        };
        var w: W = .{ .inner = visitor, .hf = self, .creator = creator };
        self.walk(&w);
    }

    // ─── 射线和点 ───

    pub fn castRay(self: *const HeightField, _: *const shape.Shape, ray: query.RayCast, creator: SubShapeIdCreator, hit: *query.RayCastResult) bool {
        const V = struct {
            hf: *const HeightField,
            hit: *query.RayCastResult,
            ray: query.RayCast,
            inv: geometry.ray.InvDirection,
            creator: SubShapeIdCreator,
            found: bool = false,
            dist: [stack_size]f32 = undefined,
            pub fn shouldAbort(v: *const @This()) bool {
                return v.hit.fraction <= 0;
            }
            pub fn shouldVisitNode(v: *const @This(), top: usize) bool {
                return v.dist[top] < v.hit.fraction;
            }
            pub fn visitRangeBlock(v: *@This(), b: *const Box4, valid: Mask, ids: *[4]u32, top: usize) usize {
                const d = @select(f32, valid, b.rayDistance(v.ray.origin, v.inv), @as(Vec4, @splat(std.math.floatMax(f32))));
                return aabox4.sortReverseAndKeep(d, v.hit.fraction, ids, v.dist[top..][0..4]);
            }
            pub fn visitTriangle(v: *@This(), x: u32, y: u32, t: u32, v0: Vec3, v1: Vec3, v2: Vec3) void {
                const f = geometry.ray.rayTriangle(v.ray.origin, v.ray.direction, v0, v1, v2);
                if (f < v.hit.fraction) {
                    v.hit.fraction = f;
                    v.hit.sub_shape_id = v.hf.encode(v.creator, x, y, t);
                    v.found = true;
                }
            }
        };
        var v: V = .{ .hf = self, .hit = hit, .ray = ray, .inv = .init(ray.direction), .creator = creator };
        self.walk(&v);
        return v.found;
    }

    pub fn castRayAll(self: *const HeightField, s: *const shape.Shape, ray: query.RayCast, rs: query.RayCastSettings, creator: SubShapeIdCreator, collector: anytype, filter: anytype) void {
        if (!filter.shouldCollide(s, creator.id)) return;
        const V = struct {
            hf: *const HeightField,
            collector: @TypeOf(collector),
            ray: query.RayCast,
            inv: geometry.ray.InvDirection,
            back_face: query.BackFaceMode,
            creator: SubShapeIdCreator,
            dist: [stack_size]f32 = undefined,
            pub fn shouldAbort(v: *const @This()) bool {
                return v.collector.shouldEarlyOut();
            }
            pub fn shouldVisitNode(v: *const @This(), top: usize) bool {
                return v.dist[top] < v.collector.earlyOutFraction();
            }
            pub fn visitRangeBlock(v: *@This(), b: *const Box4, valid: Mask, ids: *[4]u32, top: usize) usize {
                const d = @select(f32, valid, b.rayDistance(v.ray.origin, v.inv), @as(Vec4, @splat(std.math.floatMax(f32))));
                return aabox4.sortReverseAndKeep(d, v.collector.earlyOutFraction(), ids, v.dist[top..][0..4]);
            }
            pub fn visitTriangle(v: *@This(), x: u32, y: u32, t: u32, v0: Vec3, v1: Vec3, v2: Vec3) void {
                // 背面
                if (v.back_face == .ignore_back_faces and math.dot(math.cross(v2 - v0, v1 - v0), v.ray.direction) < 0) return;
                const f = geometry.ray.rayTriangle(v.ray.origin, v.ray.direction, v0, v1, v2);
                if (f < v.collector.earlyOutFraction()) v.collector.addHit(query.RayCastResult{ .fraction = f, .sub_shape_id = v.hf.encode(v.creator, x, y, t), .body = v.collector.bodyId() });
            }
        };
        var v: V = .{ .hf = self, .collector = collector, .ray = ray, .inv = .init(ray.direction), .back_face = rs.back_face_mode_triangles, .creator = creator };
        self.walk(&v);
    }

    /// 高度场没有体积，不测里外
    pub fn collidePoint(_: *const HeightField, _: *const shape.Shape, _: Vec3, _: SubShapeIdCreator, _: anytype, _: anytype) void {}
};
