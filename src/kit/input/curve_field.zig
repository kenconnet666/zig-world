//! 曲线编辑：一条从左到右的曲线由几个关键帧（x, y）定，拖关键帧改形状——粒子的大小随寿命、动画的缓动、音量包络。
//! 横轴是 0 到 1（走过的比例），纵轴的范围给定或按关键帧自动定。对照 vue-tsx-pro input/CurveField（参考 Unity 的 AnimationCurve、Blender 的 Curve Widget）。
//!
//!   var size: kit.curve_field.Curve = .init(&.{ .{ .x = 0, .y = 0.2 }, .{ .x = 0.3, .y = 1 }, .{ .x = 1, .y = 0 } });
//!   const r = g.curveField("大小随寿命", &size, .{ .interpolation = .smooth, .y_min = 0, .y_max = 1.2 });
//!   if (r.committed) history.record(size);           // 一次操作结束（松开、按键、加删）：拖动中不记
//!   const half = size.evaluate(0.5, .smooth);         // 曲线上取值，和画的一样
//!
//! 同对面：
//! - 拖关键帧改位置（左右不越过相邻的帧，顺序不变），空处双击加一帧，右键或 Delete 删一帧（至少留一个）；没给 y_min / y_max 时
//!   纵轴按关键帧自动定（0 和最小值～1 和最大值的 1.1 倍），拖动期间冻住不跳。
//! - 键盘：关键帧按顺序各占一个 Tab 位置；←→ 挪横坐标、↑↓ 挪纵坐标（x_step、y_step，Shift 十倍），Delete / Backspace 删除，
//!   Insert 在这一帧和下一帧中间加一帧（取曲线在那里的值）。读屏念“关键帧 x 0.3，y 1”。
//! - 插值：linear 折线（默认）、smooth 单调三次（Fritsch–Carlson，不冲过头）、step 阶梯；`Curve.evaluate` 按同样的规则取值。
//! - 外观：高 6em、圆角 md、浅底；曲线 2px（不随拉伸变粗），范围跨过 0 时一条 y = 0 的线；关键帧 0.75em 的圆点、一圈 2px 表面色，
//!   点击范围比画出来的大（离中心 12px 内都算，WCAG 2.5.8 的 24px）。颜色按色调（同 StatusDot）。
//!
//! 和 vue-tsx-pro 的不同：值是定长的 `Curve`（最多 32 帧，不用分配器、能整个复制给撤销），对面是 CurveKey 数组；
//! 结果是这一帧的 changed / committed（对面是 onValueCommit）；读屏没有角色描述（内核还没有 roledescription），“关键帧”写在名称里。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;
const field_mod = @import("field.zig");
const dot = @import("../base/status_dot.zig");

pub const Part = enum {
    root,
    /// y = 0 的线（纵轴范围跨过 0 时）
    axis,
    /// 曲线（铺满根节点的路径）
    line,
    key,
    pub const component = "curve_field";
};

pub const Interpolation = enum { linear, smooth, step };
pub const Tone = dot.Tone;
pub const Look = struct { disabled: bool = false, locked: bool = false };

pub const Own = struct {
    interpolation: ?Interpolation = null,
    y_min: ?f32 = null,
    y_max: ?f32 = null,
    x_step: ?f32 = null,
    y_step: ?f32 = null,
    tone: ?Tone = null,
    disabled: ?bool = null,
    readonly: ?bool = null,
    invalid: ?bool = null,
};

pub const docs = .{
    .interpolation = "关键帧之间怎么连：linear 折线（默认）、smooth 单调的三次插值（平滑、两帧之间不超出它们的范围）、step 阶梯",
    .y_min = "纵轴的下限；不写时取 0 和关键帧里最小的",
    .y_max = "纵轴的上限；不写时取 1 和关键帧里最大的（再留一成的空）；两端都写了时拖动和按键不超出",
    .x_step = "横坐标对齐的步长（拖动、方向键），默认 0.01",
    .y_step = "纵坐标对齐的步长；不写时取纵轴范围的百分之一附近的整步长（1、2、5 乘 10 的幂）",
    .tone = "曲线和关键帧的色调（同 StatusDot），默认 accent",
    .disabled = "不可用",
    .readonly = "只读：能聚焦、读屏念坐标，拖动与按键不改值",
    .invalid = "校验未通过（跟着所在的 Field）",
};

pub const managed = .{ .root = .{ .a11y = .{.role} }, .key = .{ .a11y = .{ .role, .label } } };
pub const Props = ui.PropsOf(@This());

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .width = .fill, .min_width = .none },
            .look = .{ .radius = .{ .all = .md }, .background = .fill },
            .input = .{ .cursor = .crosshair },
            .a11y = .{ .role = .group },
            .raw = .{ .height_em = 6 },
        },
        .axis = .{ .layout = .{ .position = .absolute }, .look = .{ .border = .{ .width = .xxs, .color = .border, .sides = .top } }, .a11y = .{ .hidden = .on }, .raw = .{ .left_pct = 0, .width_pct = 100, .height_px = 0 } },
        .line = .{ .layout = .{ .position = .absolute }, .input = .{ .passthrough = .on }, .a11y = .{ .hidden = .on }, .raw = .{ .left_pct = 0, .top_pct = 0, .width_pct = 100, .height_pct = 100 } },
        .key = .{
            .layout = .{ .position = .absolute },
            .look = .{ .radius = .{ .all = .full }, .border = .{ .width = .xs, .color = .surface } },
            .input = .{ .focusable = .on, .cursor = .grab },
            .a11y = .{ .role = .button },
            .states = .{ .focus = .{ .ring = .accent } },
            .raw = .{ .width_em = 0.75, .height_em = 0.75, .translate_pct = .{ -50, -50 } },
        },
    },
    .variants = .{
        .disabled = .{ .@"true" = .{ .root = .{ .look = .{ .opacity = .disabled }, .input = .{ .cursor = .not_allowed } } } },
        .locked = .{ .@"true" = .{ .root = .{ .input = .{ .cursor = .default } }, .key = .{ .input = .{ .cursor = .unset } } } },
    },
};

const Self = @This();

/// 一个关键帧：横坐标 x（0～1，走过的比例）、纵坐标 y
pub const Key = struct { x: f32, y: f32 };

pub const max_keys = 32;

/// 一条曲线：关键帧按 x 从小到大，至少一个、最多 32 个
pub const Curve = struct {
    buf: [max_keys]Key = undefined,
    len: u8 = 0,

    /// 一条 y = 1 的水平线（同对面的默认值）
    pub const default: Curve = .init(&.{ .{ .x = 0, .y = 1 }, .{ .x = 1, .y = 1 } });

    /// 从任意顺序的关键帧建（排好序、x 夹到 0～1、多于 32 个的丢掉）
    pub fn init(keys: []const Key) Curve {
        var out: Curve = .{};
        for (keys[0..@min(keys.len, max_keys)]) |k| _ = out.insert(k);
        return out;
    }

    pub fn items(c: *const Curve) []const Key {
        return c.buf[0..c.len];
    }

    /// 按 x 插入（同 x 的插在后面），返回下标；满了返回 null
    pub fn insert(c: *Curve, key: Key) ?usize {
        if (c.len >= max_keys) return null;
        var k = key;
        k.x = std.math.clamp(k.x, 0, 1);
        var at: usize = c.len;
        for (c.items(), 0..) |x, i| if (x.x > k.x) {
            at = i;
            break;
        };
        @memmove(c.buf[at + 1 .. c.len + 1], c.buf[at..c.len]);
        c.buf[at] = k;
        c.len += 1;
        return at;
    }

    pub fn remove(c: *Curve, index: usize) void {
        if (index >= c.len) return;
        @memmove(c.buf[index .. c.len - 1], c.buf[index + 1 .. c.len]);
        c.len -= 1;
    }

    /// 曲线在 x 处的值（关键帧范围外取两头的值），和画的一样（同对面 evaluateCurve）
    pub fn evaluate(c: *const Curve, x: f32, interpolation: Interpolation) f32 {
        const k = c.items();
        if (k.len == 0) return 0;
        if (x <= k[0].x) return k[0].y;
        if (x >= k[k.len - 1].x) return k[k.len - 1].y;
        var i: usize = 0;
        while (k[i + 1].x < x) i += 1;
        const a = k[i];
        const b = k[i + 1];
        if (interpolation == .step) return a.y;
        const span = b.x - a.x;
        const u = if (span > 0) (x - a.x) / span else 0;
        if (interpolation == .linear) return a.y + (b.y - a.y) * u;
        // 三次 Hermite
        const ta = tangent(k, i);
        const tb = tangent(k, i + 1);
        const sq = u * u;
        const cu = sq * u;
        return (2 * cu - 3 * sq + 1) * a.y + (cu - 2 * sq + u) * span * ta + (-2 * cu + 3 * sq) * b.y + (cu - sq) * span * tb;
    }
};

/// 单调三次插值在第 i 帧的切线：两边斜率异号或有一边平时为 0，否则取调和平均（Fritsch–Carlson，不冲过头）
fn tangent(k: []const Key, i: usize) f32 {
    const slope = struct {
        fn f(keys: []const Key, j: usize) f32 {
            const a = keys[j];
            const b = keys[j + 1];
            return if (b.x > a.x) (b.y - a.y) / (b.x - a.x) else 0;
        }
    }.f;
    if (i == 0) return slope(k, 0);
    if (i == k.len - 1) return slope(k, i - 1);
    const s0 = slope(k, i - 1);
    const s1 = slope(k, i);
    if (s0 * s1 <= 0) return 0;
    return 2 * s0 * s1 / (s0 + s1);
}

/// raw 附近的整步长：1、2、5 乘 10 的幂（键盘挪出来的值是 1.01 而不是 1.0111；同对面）
fn niceStep(raw: f32) f32 {
    if (!(raw > 0)) return 0.01;
    const power = std.math.pow(f32, 10, @floor(std.math.log10(raw)));
    const m = raw / power;
    return (if (m < 1.5) @as(f32, 1) else if (m < 3.5) @as(f32, 2) else if (m < 7.5) @as(f32, 5) else 10) * power;
}

/// 去掉浮点尾差（同对面的 round(v * 1e6) / 1e6）
fn tidy(v: f32) f32 {
    return @round(v * 1e6) / 1e6;
}

fn snap(v: f32, step: f32) f32 {
    return tidy(if (step > 0) @round(v / step) * step else v);
}

pub const Result = struct {
    id: u64,
    /// 这一帧值变了（拖动中每帧都算）
    changed: bool = false,
    /// 一次操作结束（松开、按键、加删）：撤销按它记
    committed: bool = false,
};

/// 跨帧：上一帧各关键帧的 id；正在拖的、拖动期间冻住的纵轴范围；焦点要跟过去的帧
const State = struct {
    keys: [max_keys]u64 = @splat(0),
    dragging: ?usize = null,
    frozen: ?[2]f32 = null,
    moved: bool = false,
    refocus: ?usize = null,
};

pub fn curveField(g: *Gui, label: []const u8, value: *Curve, o: Props) Result {
    var m = g.resolve(@This(), o);
    const disabled, const readonly = field_mod.inherit(g, &m);
    const locked = disabled or readonly;
    const interpolation = m.interpolation orelse .linear;
    const x_step = m.x_step orelse 0.01;
    const fill = @as(Tone, m.tone orelse .accent).fill();
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{ .disabled = disabled, .locked = locked }));
    defer el.close();
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    var r: Result = .{ .id = el.id() };
    const s = g.state(State, r.id ^ 0xC52_7E00, .{});
    const in = g.input();
    if (value.len == 0) value.* = .default;

    // 纵轴范围：给定的、拖动期间冻住的，或按关键帧自动定
    const range: [2]f32 = s.frozen orelse blk: {
        var lo: f32 = 0;
        var hi: f32 = 1;
        for (value.items()) |k| {
            lo = @min(lo, k.y);
            hi = @max(hi, k.y);
        }
        const low = m.y_min orelse lo;
        const high = m.y_max orelse (hi * 1.1);
        break :blk if (high > low) .{ low, high } else .{ low, low + 1 };
    };
    const y_step = m.y_step orelse niceStep((range[1] - range[0]) / 100);
    const rect = g.core.lastRect(r.id);
    const px = g.core.media.scale;
    const Ctx = struct {
        value: *Curve,
        range: [2]f32,
        x_step: f32,
        y_step: f32,
        y_min: ?f32,
        y_max: ?f32,
        rect: ?[4]f32,

        /// 指针位置（物理像素）换成曲线坐标，按步长对齐
        fn at(c: @This(), p: [2]f32) ?Key {
            const b = c.rect orelse return null;
            if (b[2] <= 0 or b[3] <= 0) return null;
            const x = std.math.clamp((p[0] - b[0]) / b[2], 0, 1);
            const y = c.range[0] + (1 - std.math.clamp((p[1] - b[1]) / b[3], 0, 1)) * (c.range[1] - c.range[0]);
            return .{ .x = snap(x, c.x_step), .y = snap(y, c.y_step) };
        }

        /// 把第 i 帧挪到 key：横坐标夹在相邻两帧之间，纵坐标在两端都给了时夹在范围里；返回变没变
        fn move(c: @This(), i: usize, key: Key) bool {
            const v = c.value;
            const lower = if (i > 0) v.buf[i - 1].x else 0;
            const upper = if (i + 1 < v.len) v.buf[i + 1].x else 1;
            var k: Key = .{ .x = std.math.clamp(key.x, lower, upper), .y = key.y };
            if (c.y_min != null and c.y_max != null) k.y = std.math.clamp(k.y, c.y_min.?, c.y_max.?);
            if (k.x == v.buf[i].x and k.y == v.buf[i].y) return false;
            v.buf[i] = k;
            return true;
        }
    };
    const ctx: Ctx = .{ .value = value, .range = range, .x_step = x_step, .y_step = y_step, .y_min = m.y_min, .y_max = m.y_max, .rect = rect };

    // ─── 拖关键帧：按在关键帧上，或按在空处但离一帧的中心 12px 内（点击范围比画出来的大） ───
    if (in.press_started and !locked) {
        var hit: ?usize = null;
        for (s.keys[0..value.len], 0..) |id, i| if (id != 0 and in.pressed == id) {
            hit = i;
        };
        if (hit == null and in.pressed == r.id) if (rect) |b| {
            var best: f32 = 12 * px;
            for (value.items(), 0..) |k, i| {
                const cx = b[0] + k.x * b[2];
                const cy = b[1] + (1 - (k.y - range[0]) / (range[1] - range[0])) * b[3];
                const d = std.math.hypot(in.pointer[0] - cx, in.pointer[1] - cy);
                if (d <= best) {
                    best = d;
                    hit = i;
                }
            }
        };
        if (hit) |i| {
            s.dragging = i;
            s.frozen = range;
            s.moved = false;
            s.refocus = i;
        }
    }
    if (s.dragging) |i| {
        if (in.pressed == 0 or i >= value.len) {
            if (s.moved) r.committed = true;
            s.dragging = null;
            s.frozen = null;
        } else if (ctx.at(in.pointer)) |k| if (ctx.move(i, k)) {
            s.moved = true;
            r.changed = true;
        };
    }
    // ─── 空处双击：加一帧；右键一帧：删掉（至少留一个） ───
    if (!locked and s.dragging == null and in.clicked != 0 and in.clicked == r.id and in.click_count == 2) if (ctx.at(in.pointer)) |k| {
        if (value.insert(k)) |at| {
            s.refocus = at;
            r.changed = true;
            r.committed = true;
        }
    };
    if (!locked and value.len > 1) for (s.keys[0..value.len], 0..) |id, i| if (id != 0 and g.core.contextMenuIn(id) != null) {
        value.remove(i);
        s.refocus = @min(i, value.len - 1);
        r.changed = true;
        r.committed = true;
        break;
    };
    // ─── 键盘：焦点在关键帧上 ───
    if (!locked and s.refocus == null) for (s.keys[0..value.len], 0..) |id, i| {
        if (id == 0 or in.focused != id) continue;
        var shift = in.shift;
        var remove = false;
        var add = false;
        for (in.edits) |e| {
            if (e.shift) shift = true;
            switch (e.key) {
                .delete, .backspace => remove = true,
                .insert => add = true,
                else => {},
            }
        }
        const k10: f32 = if (shift) 10 else 1;
        const dx: f32 = @floatFromInt(in.arrow[0]);
        const dy: f32 = @floatFromInt(in.arrow[1]);
        const here = value.buf[i];
        if (remove and value.len > 1) {
            value.remove(i);
            s.refocus = @min(i, value.len - 1);
            r.changed = true;
            r.committed = true;
        } else if (add) {
            const x = if (i + 1 < value.len) (here.x + value.buf[i + 1].x) / 2 else @min(1, here.x + 0.1);
            if (value.insert(.{ .x = tidy(x), .y = tidy(value.evaluate(x, interpolation)) })) |at| {
                s.refocus = at;
                r.changed = true;
                r.committed = true;
            }
        } else if (dx != 0 or dy != 0) {
            if (ctx.move(i, .{ .x = tidy(here.x + dx * x_step * k10), .y = tidy(here.y - dy * y_step * k10) })) {
                r.changed = true;
                r.committed = true;
            }
        }
        break;
    };

    // ─── 画：y = 0 的线、曲线（按比例坐标铺满）、关键帧 ───
    const low = range[0];
    const span = range[1] - range[0];
    const yOf = struct {
        fn f(v: f32, l: f32, sp: f32) f32 {
            return 1 - (v - l) / sp;
        }
    }.f;
    if (low < 0 and range[1] > 0) {
        _ = g.core.key(0xA715);
        el.leafWith(.axis, "", &.{ .raw = .{ .top_pct = yOf(0, low, span) * 100 } });
    }
    const a = g.core.arena();
    var cmds: std.ArrayList(ui.PathCmd) = .empty;
    const keys = value.items();
    const add = struct {
        fn f(al: std.mem.Allocator, list: *std.ArrayList(ui.PathCmd), x: f32, y: f32) void {
            list.append(al, if (list.items.len == 0) .{ .move = .{ x, y } } else .{ .line = .{ x, y } }) catch @panic("OOM");
        }
    }.f;
    add(a, &cmds, 0, yOf(keys[0].y, low, span));
    switch (interpolation) {
        .step => for (keys, 0..) |k, i| {
            if (i > 0) add(a, &cmds, k.x, yOf(keys[i - 1].y, low, span));
            add(a, &cmds, k.x, yOf(k.y, low, span));
        },
        // 平滑：取 129 个点连成折线（同对面）
        .smooth => for (0..129) |n| {
            const x = @as(f32, @floatFromInt(n)) / 128;
            add(a, &cmds, x, yOf(value.evaluate(x, .smooth), low, span));
        },
        .linear => for (keys) |k| add(a, &cmds, k.x, yOf(k.y, low, span)),
    }
    add(a, &cmds, 1, yOf(keys[keys.len - 1].y, low, span));
    const shape = a.create(ui.Shape) catch @panic("OOM");
    shape.* = .{ .cmds = cmds.items, .units = .fraction, .stroke = .{ .width = 2, .paint = .{ .color = fill } } };
    _ = g.core.key(0x11E);
    _ = el.shapeLeaf(.line, shape, null);

    for (keys, 0..) |k, i| {
        var d: ui.KitDiv = .{
            .a11y = .{ .label = g.tf(.curve_key, &.{ g.core.fmt("{d}", .{tidy(k.x)}), g.core.fmt("{d}", .{tidy(k.y)}) }) },
            .raw = .{ .left_pct = k.x * 100, .top_pct = yOf(k.y, low, span) * 100 },
        };
        d.look.background = fill;
        if (disabled) d.input.disabled = .on;
        if (s.dragging == i) d.input.cursor = .grabbing;
        _ = g.core.key(0xCE70_0000 + @as(u64, i));
        s.keys[i] = el.leafId(.key, "", &d);
    }
    // 加删、开始拖之后焦点跟着那一帧（它的 id 按下标算）
    if (s.refocus) |i| {
        s.refocus = null;
        if (i < value.len) g.core.requestFocus(s.keys[i]);
    }
    return r;
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "曲线：按 x 插入；三种插值取值（范围外取两头），平滑曲线在极值处不冲过头" {
    var c: Curve = .init(&.{ .{ .x = 1, .y = 0 }, .{ .x = 0, .y = 0.2 }, .{ .x = 0.3, .y = 1 } });
    try testing.expectEqual(@as(f32, 0.3), c.items()[1].x);
    try testing.expectEqual(@as(f32, 0.2), c.evaluate(-1, .linear));
    try testing.expectEqual(@as(f32, 0), c.evaluate(2, .smooth));
    try testing.expectApproxEqAbs(@as(f32, 0.6), c.evaluate(0.15, .linear), 1e-5);
    try testing.expectEqual(@as(f32, 0.2), c.evaluate(0.15, .step));
    // (0.3, 1) 是极大值：两侧都不超过 1
    var x: f32 = 0;
    while (x <= 1) : (x += 0.01) try testing.expect(c.evaluate(x, .smooth) <= 1 + 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0.01), niceStep(1.2 / 100.0), 1e-6);
}

test "曲线编辑：关键帧按比例定位；拖动不越过相邻的帧、松开 committed；双击加、右键删；键盘挪动、Insert、Delete" {
    const D = struct {
        v: Curve = .init(&.{ .{ .x = 0, .y = 0.2 }, .{ .x = 0.3, .y = 1 }, .{ .x = 1, .y = 0 } }),
        commits: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            if (g.curveField("大小随寿命", &d.v, .{ .interpolation = .smooth, .y_min = 0, .y_max = 1.2, .raw = .{ .width_px = 400 } }).committed) d.commits += 1;
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 500, .height = 300 });
    for (0..2) |_| try h.frame();
    const root = try h.get(.{ .component = "curve_field", .part = "root" });
    try testing.expectApproxEqAbs(@as(f32, 84), root.box.h, 0.5);
    const keys = try h.all(.{ .component = "curve_field", .part = "key" });
    try testing.expectEqual(@as(usize, 3), keys.len);
    try testing.expectEqualStrings("关键帧 x 0.3，y 1", keys[1].node.props.a11y.label.?);
    // 第 2 帧的中心在 30%、(1.2 - 1) / 1.2 处
    const c = keys[1].center();
    try testing.expectApproxEqAbs(root.box.x + 120, c[0], 0.5);
    try testing.expectApproxEqAbs(root.box.y + root.box.h / 6, c[1], 0.5);
    const line = try h.get(.{ .component = "curve_field", .part = "line" });
    try testing.expectEqual(@as(usize, 131), line.node.shape.?.cmds.len);
    // 拖第 2 帧到最右边：停在第 3 帧的 x（1），纵坐标跟着指针；松开 committed 一次
    h.pointer.x, h.pointer.y = .{ c[0] + 6, c[1] + 6 };
    h.pointer.down = true;
    try h.frame();
    h.pointer.x, h.pointer.y = .{ root.box.x + root.box.w + 50, root.box.y + root.box.h / 2 };
    try h.frame();
    try testing.expectEqual(@as(f32, 1), d.v.items()[1].x);
    try testing.expectApproxEqAbs(@as(f32, 0.6), d.v.items()[1].y, 1e-4);
    try testing.expectEqual(@as(u32, 0), d.commits);
    h.pointer.down = false;
    try h.frame();
    try testing.expectEqual(@as(u32, 1), d.commits);
    // 焦点在第 2 帧：← 挪 0.01、↑ 挪一个 y_step（0.01）
    try h.frame();
    try h.press(.left);
    try testing.expectApproxEqAbs(@as(f32, 0.99), d.v.items()[1].x, 1e-5);
    try h.press(.up);
    try testing.expectApproxEqAbs(@as(f32, 0.61), d.v.items()[1].y, 1e-5);
    // Insert：在它和第 3 帧中间加一帧；Delete 删掉新加的
    try h.press(.insert);
    try testing.expectEqual(@as(u8, 4), d.v.len);
    try testing.expectApproxEqAbs(@as(f32, 0.995), d.v.items()[2].x, 1e-5);
    try h.frame();
    try h.press(.delete);
    try testing.expectEqual(@as(u8, 3), d.v.len);
    // 空处双击加一帧；右键删掉它
    try h.frame();
    h.pointer.x, h.pointer.y = .{ root.box.x + 300, root.box.y + root.box.h - 10 };
    try h.doubleClick(.{ .component = "curve_field", .part = "root" });
    try testing.expectEqual(@as(u8, 4), d.v.len);
    try h.frame();
    try h.rightClick(.{ .component = "curve_field", .part = "key", .nth = 2 });
    try h.frame();
    try testing.expectEqual(@as(u8, 3), d.v.len);
}
