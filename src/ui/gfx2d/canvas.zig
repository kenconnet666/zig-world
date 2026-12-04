//! 二维画布：界面和工具都画在它上面。录一帧的图元（圆角矩形、阴影、线段、条带、扇区、矢量路径），交给渲染器一次画完。
//! 只有数据，不碰 GPU：界面内核、文字、图标只依赖它，热重载模块和测试都不用带上图形后端。移植自 world_engine `crates/canvas`。
//!
//! 坐标是物理像素（左上角原点、y 向下），颜色是线性空间。图元按添加顺序叠放，后加的在上面。
//! 整个落在裁剪区外的图元录的时候就剔掉（滚动区里屏外的行在这里去掉）。
const std = @import("std");
const math = @import("core").math;
const Vec2 = math.Vec2;
const geometry = @import("geometry.zig");
const Rect = geometry.Rect;
const Color = geometry.Color;
const outline = @import("outline.zig");
const path_mod = @import("path.zig");
const vector_mod = @import("vector.zig");

/// 四个圆角半径（像素）：左上、右上、右下、左下
pub const Radii = struct {
    top_left: f32 = 0,
    top_right: f32 = 0,
    bottom_right: f32 = 0,
    bottom_left: f32 = 0,

    pub fn all(r: f32) Radii {
        return .{ .top_left = r, .top_right = r, .bottom_right = r, .bottom_left = r };
    }

    fn array(r: Radii) [4]f32 {
        return .{ r.top_left, r.top_right, r.bottom_right, r.bottom_left };
    }
};

pub const Fill = union(enum) {
    solid: Color,
    /// 线性渐变：angle 是弧度，0 从左到右，π/2 从上到下。同浏览器在 sRGB 空间（预乘）插值，半透明处按 sRGB 空间混合的等效不透明度画
    linear: struct { from: Color, to: Color, angle: f32 },
    /// 横向光带（骨架屏的扫光）：center 按矩形宽度归一化，超出边缘自然消失
    highlight_band: struct { base: Color, highlight: Color, center: f32 },
    /// 色相彩虹（红黄绿青蓝品红再回到红，饱和度、明度拉满，同 CSS 七段的 linear-gradient）：angle 同 linear
    hue: f32,
    /// 棋盘格（垫在半透明颜色下面）：cell 是一格的边长（像素），从矩形左上角起排，左上角那格是 b
    checker: struct { a: Color, b: Color, cell: f32 },
    /// 径向渐变（圆）：center 是局部坐标，到 radius 处变成 to；同浏览器在 sRGB 空间（预乘）插值
    radial: struct { from: Color, to: Color, center: Vec2, radius: f32 },
    /// 沿边框走的光带（流光）：头部在周长的 head（0～1，从顶边中点顺时针），往后 length 长；
    /// 头是 head_color、中段 color、尾部透明。配 RectStyle.ring 只在边框那一圈露出来
    beam: struct { head_color: Color, color: Color, head: f32, length: f32 },
};

pub const RectStyle = struct {
    fill: Fill,
    radii: Radii = .{},
    /// 边框：宽度（像素）和颜色，画在盒子里面
    border: ?struct { width: f32, color: Color, dashed: bool = false } = null,
    /// 只画离外边这么宽的一圈（局部单位，按圆角）：填充只在这一圈里露出来（同 CSS mask 用内容盒减去边框盒）；和 border 不同时用
    ring: ?f32 = null,
};

/// 路径的摆放：像素 = 路径坐标 × scale + translate（字形的 y 向上时 scale.y 取负）
pub const PathTransform = struct {
    scale: Vec2 = .{ 1, 1 },
    translate: Vec2 = .{ 0, 0 },

    pub fn apply(t: PathTransform, p: Vec2) Vec2 {
        return p * t.scale + t.translate;
    }
};

/// 局部坐标里的环形扇区。零角向右，正扫角顺时针；内半径为零时是饼图扇区
pub const Sector = struct {
    inner: f32,
    outer: f32,
    start: f32,
    sweep: f32,
    corner: f32 = 0,

    fn valid(s: Sector) bool {
        return std.math.isFinite(s.inner) and std.math.isFinite(s.outer) and std.math.isFinite(s.start) and std.math.isFinite(s.sweep) and std.math.isFinite(s.corner) and s.inner >= 0 and s.outer > s.inner and s.sweep != 0;
    }

    fn edges(s: Sector) [4]f32 {
        const start = @mod(s.start, std.math.tau);
        const end = start + std.math.clamp(s.sweep, -std.math.tau, std.math.tau);
        const a = if (s.sweep > 0) start else end;
        const b = if (s.sweep > 0) end else start;
        return .{ @cos(a), @sin(a), @cos(b), @sin(b) };
    }

    fn cornerRadius(s: Sector) f32 {
        return @min(@max(s.corner, 0), (s.outer - s.inner) * 0.5, s.inner * @sin(@min(@abs(s.sweep), std.math.pi) * 0.5));
    }

    /// 点击判断：和片元着色器同样的轮廓（孔、圆角、超过半圈）
    pub fn contains(s: Sector, p: Vec2) bool {
        if (!s.valid()) return false;
        const radius = math.length(p);
        const radial = if (s.inner == 0) s.outer - radius else @min(s.outer - radius, radius - s.inner);
        if (radial < 0 or @abs(s.sweep) >= std.math.tau) return radial >= 0;
        const e = s.edges();
        const a = e[0] * p[1] - e[1] * p[0];
        const b = p[0] * e[3] - p[1] * e[2];
        const angular = if (@abs(s.sweep) > std.math.pi) @max(a, b) else @min(a, b);
        const corner = s.cornerRadius();
        return angular >= 0 and (corner == 0 or math.length(Vec2{ @max(corner - radial, 0), @max(corner - angular, 0) }) <= corner);
    }
};

/// 已经登记进 bindless 表的贴图（格式 R8G8B8A8_SRGB，像素是预乘过的：见 `render.premultiplySrgb`）
pub const Texture = struct {
    /// bindless 表里的采样图像下标
    index: u32,
    width: u32,
    height: u32,
};

/// 位图怎么放进框里（和 CSS object-fit 一致）
pub const ImageFit = enum {
    cover,
    contain,
    fill,
    none,
    scale_down,

    fn fitted(f: ImageFit, bounds: Rect, natural: Vec2) Rect {
        const fx = bounds.width() / natural[0];
        const fy = bounds.height() / natural[1];
        const s: f32 = switch (f) {
            .fill => return bounds,
            .cover => @max(fx, fy),
            .contain => @min(fx, fy),
            .none => 1,
            .scale_down => @min(1, fx, fy),
        };
        const extent = natural * @as(Vec2, @splat(s));
        return .fromOriginSize(bounds.center() - extent * @as(Vec2, @splat(0.5)), extent);
    }
};

/// 位图在框里的取景：缩放、平移（原图固有尺寸的单位）、顺时针转几个直角
pub const ImageView = struct {
    fit: ImageFit = .cover,
    zoom: f32 = 1,
    pan: Vec2 = .{ 0, 0 },
    quarter_turns: u2 = 0,

    pub fn naturalSize(v: ImageView, t: Texture) Vec2 {
        const w: f32 = @floatFromInt(t.width);
        const h: f32 = @floatFromInt(t.height);
        return if (v.quarter_turns % 2 == 1) .{ h, w } else .{ w, h };
    }
};

/// 一个图元，和着色器 canvas.slang 里的 `Prim` 一一对应（144 字节）。渲染器整块上传，不读里面的值
pub const Prim = extern struct {
    rect: [4]f32 = @splat(0),
    clip: [4]f32 = @splat(0),
    color: [4]f32 = @splat(0),
    color2: [4]f32 = @splat(0),
    radii: [4]f32 = @splat(0),
    params: [4]f32 = @splat(0),
    extra: [4]f32 = @splat(0),
    info: [4]u32 = @splat(0),
    /// 横向渐隐遮罩（物理像素 x）：左边从 [0] 到 [1] 由透明渐到不透明，右边从 [2] 到 [3] 由不透明渐到透明；
    /// 两端相等的一边没有渐隐。由裁剪栈带着（pushClipFadeX），push 时填进来
    fade_x: [4]f32 = @splat(0),

    /// 实际会画到的范围：和着色器 vsMain 的外扩一致（抗锯齿 1 像素，阴影再加模糊和扩展）
    fn coverage(p: Prim) Rect {
        const margin: f32 = if (p.info[0] == kind_shadow) p.params[0] * 1.5 + p.params[1] + 1 else 1;
        return Rect.inflate(.{ .min = .{ p.rect[0], p.rect[1] }, .max = .{ p.rect[2], p.rect[3] } }, margin);
    }
};

comptime {
    std.debug.assert(@sizeOf(Prim) == 144);
}

pub const kind_rect = 0;
pub const kind_shadow = 1;
pub const kind_path = 2;
pub const kind_line = 3;
pub const kind_band = 4;
pub const kind_arc = 5;
pub const kind_bitmap = 6;
/// 背景模糊：渲染器画到它时先把已经画好的拷下来，它再按高斯模糊采样那张图（同 CSS backdrop-filter: blur）
pub const kind_blur = 7;

/// 交给渲染器的一份绘制列表（只读）
pub const DrawList = struct {
    prims: []const Prim,
    /// 画面尺寸（物理像素）
    size: Vec2,
};

const Xform = struct { offset: Vec2, scale: f32 };

pub const Canvas = struct {
    gpa: std.mem.Allocator,
    prims: std.ArrayList(Prim) = .empty,
    clips: std.ArrayList(Rect) = .empty,
    /// 和 clips 一一对应：那一层裁剪里的横向渐隐（见 Prim.fade_x；内层的普通裁剪沿用外层的）
    fades: std.ArrayList([4]f32) = .empty,
    /// 当前变换：点 × scale + offset；栈里留着外层的
    offset: Vec2 = .{ 0, 0 },
    scale: f32 = 1,
    transforms: std.ArrayList(Xform) = .empty,
    size: Vec2 = .{ 0, 0 },
    /// 所有路径（字形、图标、形状）的曲线和条带数据，跨帧保留
    outlines: outline.OutlineStore,
    /// 录制中第一次分配失败（之后的图元丢掉）；渲染器看到就记日志
    out_of_memory: bool = false,
    /// 半透明的底色、边框、填充当它叠在这个底色上换算（见 Color.premultipliedOver；绘制时设成主题的表面色）
    backdrop: Color = .white,
    /// 描好边的矢量图标在路径库里的 id：键是图标数据的内容散列和线宽（不用地址：热重载的插件卸掉后新版装在同一地址）。
    /// 空路径存 null，不再重描
    vectors: std.AutoHashMapUnmanaged(u64, ?outline.OutlineId) = .empty,
    /// 路径库的预算（字节）：每帧开始时超过就整体清空，这一帧画到的再重新加（只留下还在用的字形、图标）。
    /// 默认 32 MB：界面常用的几千个字形加图标远在这之下，超了多半是翻过大量不同的字（日志、多语言文档）
    outline_budget: usize = 32 << 20,

    pub fn init(gpa: std.mem.Allocator) Canvas {
        return .{ .gpa = gpa, .outlines = .init(gpa) };
    }

    pub fn deinit(c: *Canvas) void {
        c.prims.deinit(c.gpa);
        c.clips.deinit(c.gpa);
        c.fades.deinit(c.gpa);
        c.transforms.deinit(c.gpa);
        c.outlines.deinit();
        c.vectors.deinit(c.gpa);
    }

    /// 开始新一帧：清空图元，记下画面尺寸（物理像素）。缓冲保留容量，稳定后每帧不分配
    pub fn begin(c: *Canvas, width: u32, height: u32) void {
        c.prims.clearRetainingCapacity();
        c.clips.clearRetainingCapacity();
        c.fades.clearRetainingCapacity();
        c.transforms.clearRetainingCapacity();
        c.offset = .{ 0, 0 };
        c.scale = 1;
        c.size = .{ @floatFromInt(width), @floatFromInt(height) };
        c.out_of_memory = false;
        if (c.outlines.bytes() > c.outline_budget) {
            c.outlines.reset();
            c.vectors.clearRetainingCapacity();
        }
    }

    pub fn drawList(c: *const Canvas) DrawList {
        return .{ .prims = c.prims.items, .size = c.size };
    }

    // ─── 变换和裁剪 ───

    /// 之后画的（以及之后压入的裁剪区）都平移 d，直到 popTransform；平移叠加。动画里让元素滑动用，不影响排版
    pub fn pushOffset(c: *Canvas, d: Vec2) void {
        c.transforms.append(c.gpa, .{ .offset = c.offset, .scale = c.scale }) catch {
            c.out_of_memory = true;
            return;
        };
        c.offset += d * @as(Vec2, @splat(c.scale));
    }

    /// 绕当前坐标系里的支点等比缩放之后的图元（外层裁剪区不动）
    pub fn pushScaleAbout(c: *Canvas, pivot: Vec2, factor: f32) void {
        c.transforms.append(c.gpa, .{ .offset = c.offset, .scale = c.scale }) catch {
            c.out_of_memory = true;
            return;
        };
        if (std.math.isFinite(factor) and factor > 0) {
            c.offset += pivot * @as(Vec2, @splat(c.scale * (1 - factor)));
            c.scale *= factor;
        }
    }

    /// 弹出 pushOffset / pushScaleAbout；弹多了没事
    pub fn popTransform(c: *Canvas) void {
        const x = c.transforms.pop() orelse return;
        c.offset = x.offset;
        c.scale = x.scale;
    }

    fn point(c: *const Canvas, p: Vec2) Vec2 {
        return p * @as(Vec2, @splat(c.scale)) + c.offset;
    }

    /// 局部矩形 → 当前画布上的物理像素矩形
    pub fn mapRect(c: *const Canvas, r: Rect) Rect {
        return .{ .min = c.point(r.min), .max = c.point(r.max) };
    }

    /// 之后的图元只画在这个矩形里（和外层取交集；矩形跟着当前变换走）
    pub fn pushClip(c: *Canvas, r: Rect) void {
        c.appendClip(c.clip().intersect(c.mapRect(r)), c.fade());
    }

    /// 同 pushClip，并且左右两端各渐隐 start / end（局部单位）：横向滚动的列表还能往哪头滚，哪头淡出（同 CSS mask-image 的
    /// linear-gradient）。渐隐按这个矩形自己的边算，里面再压的裁剪不改变它
    pub fn pushClipFadeX(c: *Canvas, r: Rect, start: f32, end: f32) void {
        const m = c.mapRect(r);
        c.appendClip(c.clip().intersect(m), .{ m.min[0], m.min[0] + @max(start, 0) * c.scale, m.max[0] - @max(end, 0) * c.scale, m.max[0] });
    }

    fn appendClip(c: *Canvas, r: Rect, f: [4]f32) void {
        c.clips.append(c.gpa, r) catch {
            c.out_of_memory = true;
            return;
        };
        c.fades.append(c.gpa, f) catch {
            _ = c.clips.pop();
            c.out_of_memory = true;
        };
    }

    /// 当前的横向渐隐（没有时全是 0）
    fn fade(c: *const Canvas) [4]f32 {
        return c.fades.last() orelse @splat(0);
    }

    /// 只夹紧水平范围，垂直方向沿用外层
    pub fn pushClipX(c: *Canvas, left: f32, right: f32) void {
        var r = c.clip();
        r.min[0] = @max(r.min[0], c.point(.{ left, 0 })[0]);
        r.max[0] = @min(r.max[0], c.point(.{ right, 0 })[0]);
        c.appendClip(r, c.fade());
    }

    pub fn popClip(c: *Canvas) void {
        _ = c.clips.pop();
        _ = c.fades.pop();
    }

    pub fn clip(c: *const Canvas) Rect {
        return c.clips.last() orelse .{ .max = c.size };
    }

    /// 局部矩形有没有部分落在当前裁剪区里：一行字、一个节点整体在屏外时调用方整个跳过（比逐个图元剔除省得多）
    pub fn visible(c: *const Canvas, r: Rect) bool {
        return !c.mapRect(r).inflate(1).intersect(c.clip()).isEmpty();
    }

    fn push(c: *Canvas, prim: Prim) void {
        // 整个落在裁剪区外的不画
        const cl: Rect = .{ .min = .{ prim.clip[0], prim.clip[1] }, .max = .{ prim.clip[2], prim.clip[3] } };
        if (cl.isEmpty() or prim.coverage().intersect(cl).isEmpty()) return;
        var p = prim;
        p.fade_x = c.fade();
        c.prims.append(c.gpa, p) catch {
            c.out_of_memory = true;
        };
    }

    // ─── 图元 ───

    /// 矩形（圆角、边框、渐变）
    pub fn rect(c: *Canvas, r: Rect, style: RectStyle) void {
        var color: [4]f32 = undefined;
        var color2: [4]f32 = @splat(0);
        var gradient: u32 = 0;
        var param: f32 = 0;
        var extra: [2]f32 = @splat(0);
        const m = c.mapRect(r);
        // 半透明的底色、边框按叠在画布底色上、在 sRGB 空间混合换算（Color.premultipliedOver）
        switch (style.fill) {
            .solid => |col| color = c.over(col),
            // 着色器在 sRGB 空间插值：两端直接给 sRGB 的预乘色
            .linear => |l| {
                color = l.from.srgbPremultiplied();
                color2 = l.to.srgbPremultiplied();
                gradient = 1;
                param = l.angle;
            },
            .highlight_band => |h| {
                color = c.over(h.base);
                color2 = c.over(h.highlight);
                gradient = 2;
                param = h.center;
            },
            .hue => |angle| {
                color = .{ 1, 0, 0, 1 };
                gradient = 3;
                param = angle;
            },
            .checker => |k| {
                color = k.a.browserBlended().premultiplied();
                color2 = k.b.browserBlended().premultiplied();
                gradient = 4;
                param = @max(k.cell * c.scale, 1);
            },
            // 中心换成相对矩形左上角的物理像素
            .radial => |g| {
                color = g.from.srgbPremultiplied();
                color2 = g.to.srgbPremultiplied();
                gradient = 5;
                param = g.radius * c.scale;
                extra = c.point(g.center) - m.min;
            },
            .beam => |b| {
                color = b.color.srgbPremultiplied();
                color2 = b.head_color.srgbPremultiplied();
                gradient = 6;
                param = b.length * c.scale;
                extra = .{ b.head - @floor(b.head), 0 };
            },
        }
        const bw: f32, const bc: [4]f32 = if (style.ring) |w| .{ w, @splat(0) } else if (style.border) |b| .{ b.width, c.over(b.color) } else .{ 0, @splat(0) };
        const edge: u32 = if (style.ring != null) 4 else @intFromBool(if (style.border) |b| b.dashed else false);
        const max_r = @max(@min(m.width(), m.height()) * 0.5, 0);
        var radii = style.radii.array();
        for (&radii) |*x| x.* = std.math.clamp(x.* * c.scale, 0, max_r);
        c.push(.{ .rect = m.toArray(), .clip = c.clip().toArray(), .color = color, .color2 = color2, .radii = radii, .params = .{ bw * c.scale, param, extra[0], extra[1] }, .extra = bc, .info = .{ kind_rect, edge, gradient, 0 } });
    }

    /// 一条单边的虚线，一次提交整条；片元着色器按线宽分段。
    pub fn dashedRule(c: *Canvas, r: Rect, horizontal: bool, col: Color) void {
        c.push(.{ .rect = c.mapRect(r).toArray(), .clip = c.clip().toArray(), .color = c.over(col), .info = .{ kind_rect, if (horizontal) 2 else 3, 0, 0 } });
    }

    /// 半透明色叠在画布的底色（backdrop）上、按浏览器的 sRGB 混合换成的预乘色；不透明的原样
    fn over(c: *const Canvas, col: Color) [4]f32 {
        return col.premultipliedOver(c.backdrop);
    }

    pub fn fillRect(c: *Canvas, r: Rect, color: Color, radius: f32) void {
        c.rect(r, .{ .fill = .{ .solid = color }, .radii = .all(radius) });
    }

    /// 背景模糊（同 CSS backdrop-filter: blur(radius)）：矩形（圆角）里画的是它下面已经画好的内容模糊后的样子。
    /// radius 是局部单位（高斯的 σ，同 CSS blur() 的长度）；这个节点自己的底色要在它之后画
    pub fn backdropBlur(c: *Canvas, r: Rect, radii: Radii, radius: f32) void {
        if (radius <= 0 or r.isEmpty()) return;
        const m = c.mapRect(r);
        const max_r = @max(@min(m.width(), m.height()) * 0.5, 0);
        var rr = radii.array();
        for (&rr) |*x| x.* = std.math.clamp(x.* * c.scale, 0, max_r);
        c.push(.{ .rect = m.toArray(), .clip = c.clip().toArray(), .color = .{ 1, 1, 1, 1 }, .radii = rr, .params = .{ radius * c.scale, 0, 0, 0 }, .info = .{ kind_blur, 0, 0, 0 } });
    }

    /// 从 origin（宿主局部坐标）扩大的圆，按宿主的圆角裁切（按下时的水波纹）
    pub fn ripple(c: *Canvas, bounds: Rect, radii: Radii, origin: Vec2, radius: f32, color: Color) void {
        if (radius <= 0 or color.a <= 0 or bounds.isEmpty()) return;
        const max = @min(bounds.width(), bounds.height()) * 0.5;
        var rr = radii.array();
        for (&rr) |*x| x.* = std.math.clamp(x.*, 0, max) * c.scale;
        c.push(.{ .rect = c.mapRect(bounds).toArray(), .clip = c.clip().toArray(), .color = c.over(color), .radii = rr, .params = .{ origin[0] * c.scale, origin[1] * c.scale, radius * c.scale, 0 }, .info = .{ kind_rect, 0, 0, 1 } });
    }

    /// 圆端线段（图表里不断更新的线，只进本帧图元缓冲）
    pub fn line(c: *Canvas, from: Vec2, to: Vec2, width: f32, color: Color) void {
        if (!std.math.isFinite(width) or width <= 0 or color.a <= 0) return;
        const a = c.point(from);
        const b = c.point(to);
        const radius = width * c.scale * 0.5;
        if (!finite(a) or !finite(b) or !std.math.isFinite(radius)) return;
        const pad: Vec2 = @splat(radius);
        c.push(.{ .rect = (Rect{ .min = @min(a, b) - pad, .max = @max(a, b) + pad }).toArray(), .clip = c.clip().toArray(), .color = color.premultiplied(), .params = .{ a[0], a[1], b[0], b[1] }, .extra = .{ radius, 0, 0, 0 }, .info = .{ kind_line, 0, 0, 0 } });
    }

    /// 从左到右的条带：上边从 top_left 到 top_right，下边 y 从 bottom_left_y 到 bottom_right_y（面积图）；相邻条带按半开区间拼接
    pub fn band(c: *Canvas, top_left: Vec2, top_right: Vec2, bottom_left_y: f32, bottom_right_y: f32, color: Color) void {
        c.fillBand(top_left, top_right, bottom_left_y, bottom_right_y, false, color);
    }

    /// 从上到下的条带，左右边界沿纵轴插值
    pub fn verticalBand(c: *Canvas, left_top: Vec2, left_bottom: Vec2, right_top_x: f32, right_bottom_x: f32, color: Color) void {
        c.fillBand(left_top, left_bottom, right_top_x, right_bottom_x, true, color);
    }

    fn fillBand(c: *Canvas, start: Vec2, end: Vec2, far_start: f32, far_end: f32, vertical: bool, color: Color) void {
        const swap = struct {
            fn f(p: Vec2, v: bool) Vec2 {
                return if (v) .{ p[1], p[0] } else p;
            }
        }.f;
        const a = swap(c.point(start), vertical);
        const b = swap(c.point(end), vertical);
        const far0 = if (vertical) c.point(.{ far_start, start[1] })[0] else c.point(.{ start[0], far_start })[1];
        const far1 = if (vertical) c.point(.{ far_end, end[1] })[0] else c.point(.{ end[0], far_end })[1];
        if (!finite(a) or !finite(b) or !std.math.isFinite(far0) or !std.math.isFinite(far1) or b[0] <= a[0] or far0 < a[1] or far1 < b[1] or (far0 == a[1] and far1 == b[1]) or color.a <= 0) return;
        const mn = swap(.{ a[0], @min(a[1], b[1]) }, vertical);
        const mx = swap(.{ b[0], @max(far0, far1) }, vertical);
        c.push(.{ .rect = .{ mn[0], mn[1], mx[0], mx[1] }, .clip = c.clip().toArray(), .color = color.premultiplied(), .params = .{ a[1], b[1], far0, far1 }, .info = .{ kind_band, @intFromBool(vertical), 0, 0 } });
    }

    /// 圆弧（宽 width 的环形扇区），零角向右、顺时针为正，弧度
    pub fn arc(c: *Canvas, center: Vec2, radius: f32, width: f32, start: f32, sweep: f32, color: Color) void {
        if (radius <= 0 or width <= 0) return;
        c.sector(center, .{ .inner = @max(radius - width * 0.5, 0), .outer = radius + width * 0.5, .start = start, .sweep = sweep }, color, null);
    }

    pub fn sector(c: *Canvas, center: Vec2, s: Sector, color: Color, border: ?struct { width: f32, color: Color }) void {
        if (!s.valid()) return;
        const ctr = c.point(center);
        const outer = s.outer * c.scale;
        if (!finite(ctr) or !std.math.isFinite(outer) or outer <= 0) return;
        const inner = s.inner * c.scale;
        const half = (outer - inner) * 0.5;
        const stroke: f32, const stroke_color: Color = if (border) |b| .{ b.width, b.color } else .{ 0, .transparent };
        if (color.a <= 0 and (stroke <= 0 or stroke_color.a <= 0)) return;
        const pad: Vec2 = @splat(outer);
        c.push(.{
            .rect = (Rect{ .min = ctr - pad, .max = ctr + pad }).toArray(),
            .clip = c.clip().toArray(),
            .color = color.premultiplied(),
            .color2 = stroke_color.premultiplied(),
            .params = .{ ctr[0], ctr[1], inner + half, half },
            .radii = .{ s.cornerRadius() * c.scale, @max(stroke, 0) * c.scale, 0, 0 },
            .extra = s.edges(),
            .info = .{ kind_arc, @intFromBool(inner == 0), @intFromBool(@abs(s.sweep) > std.math.pi), @intFromBool(@abs(s.sweep) >= std.math.tau) },
        });
    }

    /// 盒子阴影：blur 是模糊半径（同 CSS，约 2σ），spread 向外扩展；偏移直接体现在 r 上
    pub fn shadow(c: *Canvas, r: Rect, radii: Radii, color: Color, blur: f32, spread: f32) void {
        var rr = radii.array();
        for (&rr) |*x| x.* *= c.scale;
        c.push(.{ .rect = c.mapRect(r).toArray(), .clip = c.clip().toArray(), .color = color.premultiplied(), .radii = rr, .params = .{ @max(blur, 0) * c.scale, spread * c.scale, 0, 0 }, .info = .{ kind_shadow, 0, 0, 0 } });
    }

    /// 画一条已经加进 `outlines` 的路径
    pub fn path(c: *Canvas, id: outline.OutlineId, xf: PathTransform, color: Color) void {
        var m = xf;
        m.translate = c.point(m.translate);
        m.scale *= @as(Vec2, @splat(c.scale));
        const a = m.apply(id.bounds.min);
        const b = m.apply(id.bounds.max);
        c.push(.{ .rect = (Rect{ .min = @min(a, b), .max = @max(a, b) }).toArray(), .clip = c.clip().toArray(), .color = color.premultiplied(), .radii = .{ m.scale[0], m.scale[1], m.translate[0], m.translate[1] }, .info = .{ kind_path, id.word, 0, 0 } });
    }

    /// 矢量图标：画布（v.size 见方）缩放到 box，线宽 stroke_width 是图标画布的单位（lucide 默认 2）；
    /// angle 不为 0 时绕 box 中心旋转（转圈）。第一次画某个图标、某个线宽时描边加进路径库，之后直接引用
    pub fn vector(c: *Canvas, v: *const vector_mod.Vector, box: Rect, stroke_width: f32, color: Color, angle: f32) void {
        c.drawVector(v, box, stroke_width, color, angle, 1);
    }

    /// 描线动画中的矢量图标：每条子路径只画前 progress（0～1，对勾一笔画出）。进度按 1/32 取整后缓存，
    /// 一个图标动画一次最多加 32 条路径
    pub fn vectorProgress(c: *Canvas, v: *const vector_mod.Vector, box: Rect, stroke_width: f32, color: Color, progress: f32) void {
        c.drawVector(v, box, stroke_width, color, 0, @round(std.math.clamp(progress, 0, 1) * 32) / 32);
    }

    /// 实心的矢量形状：同 `vector`，但闭合的子路径直接填满不描边（浮层的箭头）
    pub fn fillVector(c: *Canvas, v: *const vector_mod.Vector, box: Rect, color: Color, angle: f32) void {
        c.drawVector(v, box, null, color, angle, 1);
    }

    /// 任意路径（节点的 shape：图表的折线和面积、曲线、连线）：cmds 的坐标是画布单位、相对 origin；
    /// stroke_width 是 null 时填充（非零环绕），否则描边（圆角拐角、圆头）；progress < 1 时只描前一段（折线的入场动画，按 1/32 取整）；
    /// dash 是虚线的实线段长、间隔长（画布单位）。轮廓按内容散列缓存：数据和尺寸不变时不重算，位置变了（滚动）只换平移
    pub fn shapePath(c: *Canvas, cmds: []const vector_mod.Cmd, origin: Vec2, stroke_width: ?f32, color: Color, progress: f32, dash: ?vector_mod.Dash) void {
        const p = if (progress >= 1) 1 else @round(std.math.clamp(progress, 0, 1) * 32) / 32;
        if (p <= 0 or color.a <= 0) return;
        const id = c.outlineOf(cmds, 0, stroke_width, 0.2, p, dash) orelse return;
        if (color.a >= 1) return c.path(id, .{ .scale = .{ 1, 1 }, .translate = origin }, color);
        // 半透明的填充（面积、区间带、框选的底）：预乘色在这里按画布底色换算好，着色器只乘覆盖率（info.z = 1），
        // 不再按文字的办法把不透明度和覆盖率一起换算
        const before = c.prims.items.len;
        c.path(id, .{ .scale = .{ 1, 1 }, .translate = origin }, color);
        if (c.prims.items.len > before) {
            const last = &c.prims.items[c.prims.items.len - 1];
            last.color = c.over(color);
            last.info[2] = 1;
        }
    }

    /// 一组命令描边或填充后在路径库里的 id（按命令、画布大小、线宽、精度、进度的散列缓存；空路径是 null）
    fn outlineOf(c: *Canvas, cmds: []const vector_mod.Cmd, size: f32, stroke_width: ?f32, tolerance: f32, progress: f32, dash: ?vector_mod.Dash) ?outline.OutlineId {
        var h: std.hash.Wyhash = .init(0);
        h.update(std.mem.sliceAsBytes(cmds));
        h.update(std.mem.asBytes(&size));
        const w_key: f32 = stroke_width orelse -1;
        h.update(std.mem.asBytes(&w_key));
        h.update(std.mem.asBytes(&tolerance));
        if (progress < 1) h.update(std.mem.asBytes(&progress));
        if (dash) |d| h.update(std.mem.asBytes(&d));
        const gop = c.vectors.getOrPut(c.gpa, h.final()) catch {
            c.out_of_memory = true;
            return null;
        };
        if (!gop.found_existing) {
            gop.value_ptr.* = null;
            var b: path_mod.Builder = .init(c.gpa, tolerance);
            defer b.deinit();
            if (stroke_width) |w| vector_mod.strokeStyled(&b, cmds, w, tolerance, progress, dash) catch {} else vector_mod.fill(&b, cmds);
            if (b.finish()) |curves| {
                gop.value_ptr.* = c.outlines.add(curves) catch null;
            } else |_| {}
        }
        return gop.value_ptr.*;
    }

    /// stroke_width 是 null 时填充；progress < 1 时只描前一段（描线动画）
    fn drawVector(c: *Canvas, v: *const vector_mod.Vector, box: Rect, stroke_width: ?f32, color: Color, angle: f32, progress: f32) void {
        if (progress <= 0) return;
        const id = c.outlineOf(v.cmds, v.size, stroke_width, 0.01, progress, null) orelse return;
        const k = box.width() / v.size;
        const xf: PathTransform = .{ .scale = .{ k, k }, .translate = box.min };
        if (angle == 0) c.path(id, xf, color) else c.rotatedPath(id, xf, color, (box.min + box.max) * @as(Vec2, @splat(0.5)), angle);
    }

    /// 缩放后的路径绕画布坐标系里的支点旋转（加载转圈的图标）
    pub fn rotatedPath(c: *Canvas, id: outline.OutlineId, xf: PathTransform, color: Color, pivot: Vec2, angle: f32) void {
        if (angle == 0) return c.path(id, xf, color);
        const s = @sin(angle);
        const co = @cos(angle);
        const corners = [_]Vec2{ id.bounds.min, id.bounds.max, .{ id.bounds.min[0], id.bounds.max[1] }, .{ id.bounds.max[0], id.bounds.min[1] } };
        var mn: Vec2 = @splat(std.math.floatMax(f32));
        var mx: Vec2 = @splat(-std.math.floatMax(f32));
        for (corners) |p| {
            const d = xf.apply(p) - pivot;
            const q = c.point(pivot + Vec2{ co * d[0] - s * d[1], s * d[0] + co * d[1] });
            mn = @min(mn, q);
            mx = @max(mx, q);
        }
        const off = c.point(xf.translate);
        const pv = c.point(pivot);
        c.push(.{ .rect = (Rect{ .min = mn, .max = mx }).toArray(), .clip = c.clip().toArray(), .color = color.premultiplied(), .radii = .{ xf.scale[0] * c.scale, xf.scale[1] * c.scale, off[0], off[1] }, .extra = .{ co, s, pv[0], pv[1] }, .info = .{ kind_path, id.word, 0, 1 } });
    }

    /// 位图：框和圆角是当前画布坐标；原图一个像素不缩放时占 pixel_scale 个坐标单位。超出框的部分裁掉
    pub fn image(c: *Canvas, bounds: Rect, tex: Texture, view: ImageView, pixel_scale: f32, radii: Radii, opacity: f32) void {
        if (!std.math.isFinite(view.zoom) or view.zoom <= 0 or !finite(view.pan) or bounds.isEmpty() or !finite(bounds.min) or !finite(bounds.max)) return;
        if (!std.math.isFinite(pixel_scale) or pixel_scale <= 0 or !std.math.isFinite(opacity) or opacity <= 0 or tex.width == 0 or tex.height == 0) return;
        const natural = view.naturalSize(tex) * @as(Vec2, @splat(pixel_scale));
        const extent = view.fit.fitted(.fromOriginSize(.{ 0, 0 }, bounds.size()), natural).size() * @as(Vec2, @splat(view.zoom));
        const placed = c.mapRect(.fromOriginSize(bounds.center() + view.pan * @as(Vec2, @splat(pixel_scale)) - extent * @as(Vec2, @splat(0.5)), extent));
        const frame = c.mapRect(bounds);
        const shown = placed.intersect(frame);
        if (shown.isEmpty() or !finite(placed.size())) return;
        const max_radius = 0.5 * @min(frame.width(), frame.height());
        var rr = radii.array();
        for (&rr) |*r| r.* = std.math.clamp(r.* * c.scale, 0, max_radius);
        c.push(.{
            .rect = shown.toArray(),
            .clip = c.clip().toArray(),
            .radii = rr,
            .params = placed.toArray(),
            .extra = frame.toArray(),
            .color = .{ @floatFromInt(view.quarter_turns), 0, 0, @min(opacity, 1) },
            .info = .{ kind_bitmap, tex.index, tex.width, tex.height },
        });
    }
};

fn finite(v: Vec2) bool {
    return std.math.isFinite(v[0]) and std.math.isFinite(v[1]);
}

const testing = std.testing;

test "画布：路径库超预算时下一帧整体清空、代数加一，画到的图标重新加回来" {
    var c: Canvas = .init(testing.allocator);
    defer c.deinit();
    const v: vector_mod.Vector = .{ .size = 24, .cmds = &.{ .{ .move = .{ 2, 2 } }, .{ .line = .{ 22, 22 } } } };
    c.begin(100, 100);
    c.vector(&v, Rect.xywh(0, 0, 24, 24), 2, Color.srgb(255, 255, 255, 1), 0);
    const used = c.outlines.bytes();
    try testing.expect(used > 0);
    c.outline_budget = used - 1;
    c.begin(100, 100);
    try testing.expectEqual(@as(u32, 1), c.outlines.generation);
    try testing.expectEqual(@as(usize, 0), c.outlines.bytes());
    c.vector(&v, Rect.xywh(0, 0, 24, 24), 2, Color.srgb(255, 255, 255, 1), 0);
    try testing.expectEqual(used, c.outlines.bytes());
    try testing.expectEqual(@as(usize, 1), c.prims.items.len);
}

test "画布：缩放绕支点叠加平移，缩放圆角和路径，保留外层裁剪" {
    var c: Canvas = .init(testing.allocator);
    defer c.deinit();
    c.begin(200, 200);
    c.pushClip(Rect.xywh(0, 0, 100, 100));
    c.pushOffset(.{ 10, 0 });
    c.pushScaleAbout(.{ 20, 20 }, 0.5);
    c.pushOffset(.{ 4, 0 });
    const b = Rect.xywh(0, 0, 20, 20);
    try testing.expectEqual(Rect.xywh(22, 10, 10, 10), c.mapRect(b));
    c.fillRect(b, .white, 4);
    try testing.expectEqual([4]f32{ 2, 2, 2, 2 }, c.prims.items[0].radii);
    try testing.expectEqual([4]f32{ 0, 0, 100, 100 }, c.prims.items[0].clip);
    c.pushClip(b);
    const id: outline.OutlineId = .{ .word = 0, .bounds = b };
    c.path(id, .{}, .white);
    try testing.expectEqual([4]f32{ 0.5, 0.5, 22, 10 }, c.prims.items[1].radii);
    try testing.expectEqual(c.prims.items[1].rect, c.prims.items[1].clip);
    c.ripple(b, .all(4), .{ 4, 6 }, 8, .white);
    try testing.expectEqual([4]f32{ 2, 3, 4, 0 }, c.prims.items[2].params);
    c.shadow(b, .all(4), .black, 6, 2);
    try testing.expectEqual([4]f32{ 3, 1, 0, 0 }, c.prims.items[3].params);
    c.rotatedPath(id, .{}, .white, b.center(), std.math.pi / 2.0);
    try testing.expectEqual([4]f32{ 0.5, 0.5, 22, 10 }, c.prims.items[4].radii);
    try testing.expectEqual([2]f32{ 27, 15 }, c.prims.items[4].extra[2..4].*);
    c.popClip();
    c.popTransform();
    c.popTransform();
    try testing.expectEqual(b.translate(.{ 10, 0 }), c.mapRect(b));
    c.popTransform();
    try testing.expectEqual(b, c.mapRect(b));
    c.popTransform(); // 弹多了没事
}

test "画布：裁剪嵌套取交集，整个在裁剪区外的不录，压线的保留，阴影的模糊伸进来也保留" {
    var c: Canvas = .init(testing.allocator);
    defer c.deinit();
    c.begin(100, 100);
    c.pushClip(Rect.xywh(10, 10, 50, 50));
    c.pushClip(Rect.xywh(40, 40, 50, 50));
    try testing.expectEqual(Rect.xywh(40, 40, 20, 20), c.clip());
    c.popClip();
    c.popClip();
    c.pushClip(Rect.xywh(0, 0, 100, 50));
    c.fillRect(Rect.xywh(0, 60, 10, 10), .white, 0);
    try testing.expectEqual(0, c.prims.items.len);
    c.fillRect(Rect.xywh(0, 45, 10, 10), .white, 0);
    try testing.expectEqual(1, c.prims.items.len);
    c.shadow(Rect.xywh(0, 56, 10, 10), .{}, .black, 8, 0);
    try testing.expectEqual(2, c.prims.items.len);
    c.shadow(Rect.xywh(0, 80, 10, 10), .{}, .black, 8, 0);
    try testing.expectEqual(2, c.prims.items.len);
}

test "扇区：命中判断和着色器的轮廓一致（孔、超过半圈）" {
    const ring: Sector = .{ .inner = 5, .outer = 10, .start = 0, .sweep = std.math.pi / 2.0 };
    try testing.expect(ring.contains(.{ 5, 5 })); // 右下象限（y 向下，顺时针）
    try testing.expect(!ring.contains(.{ 2, 2 })); // 孔里
    try testing.expect(!ring.contains(.{ -5, 5 }));
    const big: Sector = .{ .inner = 0, .outer = 10, .start = 0, .sweep = 1.5 * std.math.pi };
    try testing.expect(big.contains(.{ -5, -1 }));
    try testing.expect(!big.contains(.{ 5, -1 }));
}

test "横向渐隐：压入后的图元带着渐隐区间，里面再压的普通裁剪沿用；弹出后恢复" {
    var c: Canvas = .init(testing.allocator);
    defer c.deinit();
    c.begin(200, 100);
    c.pushClipFadeX(Rect.xywh(10, 0, 100, 50), 20, 0);
    c.pushClip(Rect.xywh(0, 0, 60, 50));
    c.fillRect(Rect.xywh(10, 0, 40, 10), .white, 0);
    c.popClip();
    c.popClip();
    c.fillRect(Rect.xywh(10, 20, 40, 10), .white, 0);
    // 左边 10～30 渐显，右边不渐隐（两端相等）
    try testing.expectEqual([4]f32{ 10, 30, 110, 110 }, c.prims.items[0].fade_x);
    try testing.expectEqual([4]f32{ 0, 0, 0, 0 }, c.prims.items[1].fade_x);
}
