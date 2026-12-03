//! 整形的缓冲区：进来是码点（每个一项，簇号默认是序号），整形后每项是一个字形和它的位置。
//! 对照 HarfBuzz 的 hb_buffer_t（harfrust buffer.rs）的语义：项的簇号、掩码（特性位和字形标志）、方向 / 脚本 / 语言、缓冲区标志、
//! 上下文（前后文，只给整形器看，不出现在结果里）。替换时用的“输出缓冲区”在 GSUB 阶段加（T2）。
const std = @import("std");
const tags = @import("tags.zig");

pub const Direction = enum(u3) {
    invalid,
    ltr,
    rtl,
    ttb,
    btt,

    pub fn horizontal(d: Direction) bool {
        return d == .ltr or d == .rtl;
    }
    pub fn backward(d: Direction) bool {
        return d == .rtl or d == .btt;
    }
};

/// 簇怎么合并（同 HarfBuzz 的 cluster level）
pub const ClusterLevel = enum(u2) {
    /// 单调、按字素合并（默认）
    monotone_graphemes,
    /// 单调、按字符
    monotone_characters,
    /// 不单调、按字符
    characters,
    /// 不单调、按字素
    graphemes,
};

pub const Flags = packed struct(u16) {
    beginning_of_text: bool = false,
    end_of_text: bool = false,
    preserve_default_ignorables: bool = false,
    remove_default_ignorables: bool = false,
    do_not_insert_dotted_circle: bool = false,
    verify: bool = false,
    produce_unsafe_to_concat: bool = false,
    produce_safe_to_insert_tatweel: bool = false,
    _pad: u8 = 0,
};

/// 结果里每个字形的标志（同 HarfBuzz 的 hb_glyph_flags_t）
pub const GlyphFlags = struct {
    pub const unsafe_to_break: u32 = 0x1;
    pub const unsafe_to_concat: u32 = 0x2;
    pub const safe_to_insert_tatweel: u32 = 0x4;
    pub const defined: u32 = 0x7;
};

pub const GlyphInfo = struct {
    /// 整形前是码点，整形后是字形号
    codepoint: u32,
    /// 低 3 位是字形标志，其余是特性掩码
    mask: u32 = 0,
    cluster: u32,
    /// 整形过程中各阶段临时存的属性（Unicode 属性、连字、音节……），T2 起按用途分配
    var1: u32 = 0,
    var2: u32 = 0,
};

pub const GlyphPosition = struct {
    x_advance: i32 = 0,
    y_advance: i32 = 0,
    x_offset: i32 = 0,
    y_offset: i32 = 0,
};

pub const Buffer = struct {
    gpa: std.mem.Allocator,
    info: std.ArrayList(GlyphInfo) = .empty,
    pos: std.ArrayList(GlyphPosition) = .empty,
    direction: Direction = .invalid,
    script: ?tags.Tag = null,
    language: ?[]const u8 = null,
    cluster_level: ClusterLevel = .monotone_graphemes,
    flags: Flags = .{},
    /// 找不到字形的码点换成这个（默认 0）
    not_found: u32 = 0,
    /// 找不到字形的变体选择符换成这个；null 是去掉（同 HarfBuzz 的默认）
    not_found_variation_selector: ?u32 = null,
    /// 前后文（最多各 5 个码点，同 HarfBuzz）
    pre_context: std.ArrayList(u21) = .empty,
    post_context: std.ArrayList(u21) = .empty,

    pub fn init(gpa: std.mem.Allocator) Buffer {
        return .{ .gpa = gpa };
    }

    pub fn deinit(b: *Buffer) void {
        b.info.deinit(b.gpa);
        b.pos.deinit(b.gpa);
        b.pre_context.deinit(b.gpa);
        b.post_context.deinit(b.gpa);
    }

    pub fn clear(b: *Buffer) void {
        const gpa = b.gpa;
        b.info.clearRetainingCapacity();
        b.pos.clearRetainingCapacity();
        b.pre_context.clearRetainingCapacity();
        b.post_context.clearRetainingCapacity();
        const info = b.info;
        const pos = b.pos;
        const pre = b.pre_context;
        const post = b.post_context;
        b.* = .{ .gpa = gpa, .info = info, .pos = pos, .pre_context = pre, .post_context = post };
    }

    pub fn len(b: *const Buffer) usize {
        return b.info.items.len;
    }

    /// 加一个码点，簇号是现在的个数
    pub fn add(b: *Buffer, cp: u21) !void {
        try b.info.append(b.gpa, .{ .codepoint = cp, .cluster = @intCast(b.info.items.len) });
    }

    pub fn addSlice(b: *Buffer, cps: []const u21) !void {
        for (cps) |cp| try b.add(cp);
    }

    /// 前文：保留最后 5 个（同 HarfBuzz 的 CONTEXT_LENGTH）
    pub fn setPreContext(b: *Buffer, cps: []const u21) !void {
        b.pre_context.clearRetainingCapacity();
        const start = cps.len -| 5;
        // 存成离正文最近的在前
        var i = cps.len;
        while (i > start) {
            i -= 1;
            try b.pre_context.append(b.gpa, cps[i]);
        }
    }

    pub fn setPostContext(b: *Buffer, cps: []const u21) !void {
        b.post_context.clearRetainingCapacity();
        try b.post_context.appendSlice(b.gpa, cps[0..@min(cps.len, 5)]);
    }

    /// 位置数组和字形数组一样长（整形前清零）
    pub fn clearPositions(b: *Buffer) !void {
        try b.pos.resize(b.gpa, b.info.items.len);
        @memset(b.pos.items, .{});
    }
};
