//! 轨道时间轴（剪辑、动画、过场编辑的那种）：左边一列轨道名，右边上面是时间尺、下面每条轨道一行——关键帧（菱形）、片段（条）、
//! 标记（竖线加名字），一根播放头竖穿所有轨道。对照 vue-tsx-pro input/TrackTimeline。
//!
//!   var tl = g.trackTimeline("过场", tracks, &app.time, &app.selected, .{ .duration = 10, .frame_rate = 30 });
//!   defer tl.end();
//!   if (tl.moved) |mv| app.moveKey(mv.track, mv.item, mv.time, mv.phase == .end);   // 拖关键帧（或 Alt + ←→）
//!
//! 同对面：
//! - 轨道是 `Track{ id, label, items }`；项是 key（time）、clip（start、end，没有 end 时按名字的宽度）、marker（time）。
//! - 拖时间尺或空白处移播放头，拖关键帧改它的时刻（移过 2px 才算拖），都按帧吸附；点轨道名选中轨道，点项选中项。
//!   关键帧 movable = false 时只能选不能拖。拖动中 `moved.phase` 是 move，松开是 end（撤销按 end 记）。
//! - 开了 `detail` 时整个轨道区换成调用方的内容（选中轨道的曲线编辑器），写在 `tl.end()` 之前；时间尺和播放头照旧。
//! - 键盘（时间轴能聚焦）：← → 一帧（Shift 一秒）、Home / End 到头尾；选中关键帧时 Alt + ← → 挪它一帧。
//! - 外观：字号 sm；每行高 1.75em、底边一条淡线，左右两栏逐行对齐；关键帧是正文色的菱形（选中品牌色、外面一圈浅品牌色），
//!   片段是品牌色浅底的圆角条，标记是品牌色竖线加名字，选中的片段 / 标记有品牌色细框；播放头是危险色的细线。
//!
//! 和 vue-tsx-pro 的不同：轨道和项的标识是 u64（对面是字符串）；拖动的结果是这一帧的 `moved`（对面是 onItemMove）；
//! detail 是作用域里写的内容（对面是 VNode）。未做（记下）：从右往左排版。
const std = @import("std");
const ui = @import("ui");
const kit = @import("../root.zig");
const Gui = kit.Gui;

pub const Part = enum {
    root,
    /// 轨道名一列
    labels,
    /// 轨道名一列顶上对着时间尺的空格
    corner,
    label,
    /// 右边（时间尺与各行）
    lanes,
    ruler,
    tick,
    tick_text,
    /// 换掉轨道区的内容（detail）
    detail,
    lane,
    /// 关键帧（点击、拖动的对象）和它里面的菱形、选中时外面的一圈
    key,
    key_mark,
    key_ring,
    clip,
    marker,
    playhead,
    pub const component = "track_timeline";
};

pub const Look = struct {};

pub const Own = struct {
    /// 总长（秒）
    duration: ?f64 = null,
    /// 每秒几帧：拖动、键盘按帧吸附
    frame_rate: ?f64 = null,
    /// 轨道名那一列的宽（em）
    label_width_em: ?f32 = null,
    /// 轨道区换成调用方的内容（写在 end 之前）
    detail: ?bool = null,
};

pub const docs = .{
    .duration = "总长（秒），默认 10",
    .frame_rate = "每秒几帧：拖动、键盘按帧吸附，默认 30",
    .label_width_em = "轨道名那一列的宽（em），默认 14",
    .detail = "轨道区换成调用方的内容（选中轨道的曲线编辑器），写在 end 之前；时间尺、播放头照旧",
};

pub const managed = .{ .root = .{ .a11y = .{.role} } };
pub const Props = ui.PropsOf(@This());

/// 一行（轨道名、时间尺、轨道）的高度与底边线：左右两栏逐行对齐
const row_em: f32 = 1.75;
const row_border: ui.KitDiv = .{ .look = .{ .border = .{ .width = .xxs, .color = .border_muted, .sides = .bottom } } };

/// 片段、标记的高（按它们自己的 xs 字号）：同对面在一行的内容里（行高 1.75em、扣掉 1px 底边线）上下各留 0.2em / 0.15em；
/// 字号 13 / 12 时是 17px / 18.15px
const clip_em: f32 = (row_em * 13 - 1) / 12 - 0.4;
const marker_em: f32 = (row_em * 13 - 1) / 12 - 0.3;

/// 关键帧菱形的外接正方形：0.7em 的方块转 45°（同对面）的对角线
const key_em: f32 = 0.7 * std.math.sqrt2;

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{ .layout = .{ .direction = .row, .min_width = .none }, .text = .{ .size = .sm }, .input = .{ .focusable = .on }, .look = .{ .ring_place = .inset }, .states = .{ .focus = .{ .ring = .accent } }, .a11y = .{ .role = .group } },
        .labels = .{ .layout = .{ .direction = .column, .min_width = .none, .shrink = .off } },
        .corner = .{ .layout = .{ .shrink = .off }, .look = row_border.look, .a11y = .{ .hidden = .on }, .raw = .{ .height_em = row_em } },
        .label = .{ .layout = .{ .shrink = .off, .padding = .{ .x = .sm }, .min_width = .none }, .look = row_border.look, .text = .{ .truncate = .on, .wrap = .off, .line_height = .none }, .input = .{ .cursor = .pointer }, .states = .{ .hover = .{ .background = .fill_hover } }, .raw = .{ .height_em = row_em, .padding_y_em = (row_em - 1) / 2 } },
        .lanes = .{ .layout = .{ .direction = .column, .grow = .on, .min_width = .none }, .input = .{ .cursor = .text } },
        .ruler = .{ .layout = .{ .shrink = .off }, .look = .{ .foreground = .text_muted, .border = row_border.look.border }, .raw = .{ .height_em = row_em } },
        .tick = .{ .layout = .{ .position = .absolute, .direction = .row, .align_items = .center, .padding = .{ .left = .xxs } }, .look = .{ .border = .{ .width = .xxs, .color = .border, .sides = .left } }, .raw = .{ .top_pct = 0, .height_pct = 100 } },
        .tick_text = .{ .text = .{ .size = .xs, .wrap = .off } },
        .lane = .{ .layout = .{ .shrink = .off }, .look = row_border.look, .raw = .{ .height_em = row_em } },
        .detail = .{ .layout = .{ .direction = .column, .min_width = .none } },
        // 中心对准时刻和轨道的竖直中线；菱形和选中的一圈都是实心矢量
        .key = .{ .layout = .{ .position = .absolute, .align_items = .center, .justify = .center }, .input = .{ .cursor = .resize_x }, .raw = .{ .top_pct = 50, .translate_pct = .{ -50, -50 }, .width_em = key_em + 0.45, .height_em = key_em + 0.45 } },
        .key_mark = .{ .look = .{ .foreground = .text }, .a11y = .{ .hidden = .on }, .raw = .{ .width_em = key_em, .height_em = key_em, .fill_vector = true } },
        .key_ring = .{ .layout = .{ .position = .absolute, .width = .fill, .height = .fill }, .look = .{ .foreground = .accent_soft }, .a11y = .{ .hidden = .on }, .raw = .{ .fill_vector = true } },
        .clip = .{ .layout = .{ .position = .absolute, .direction = .row, .align_items = .center, .padding = .{ .x = .xs }, .overflow = .clip }, .look = .{ .background = .accent_soft, .radius = .{ .all = .sm } }, .text = .{ .size = .xs, .wrap = .off }, .input = .{ .cursor = .pointer }, .raw = .{ .top_pct = 50, .translate_pct = .{ 0, -50 }, .height_em = clip_em } },
        .marker = .{ .layout = .{ .position = .absolute, .direction = .row, .align_items = .center, .padding = .{ .left = .xs } }, .look = .{ .border = .{ .width = .xs, .color = .accent, .sides = .left } }, .text = .{ .size = .xs, .wrap = .off }, .input = .{ .cursor = .pointer }, .raw = .{ .top_pct = 50, .translate_pct = .{ 0, -50 }, .height_em = marker_em } },
        .playhead = .{ .layout = .{ .position = .absolute }, .look = .{ .background = .danger }, .a11y = .{ .hidden = .on }, .raw = .{ .top_pct = 0, .height_pct = 100, .width_px = 1 } },
    },
};

const Self = @This();

/// 轨道上的一项
pub const Item = union(enum) {
    /// 关键帧：一个时刻，画成菱形
    key: struct {
        id: u64,
        time: f64,
        /// 悬停提示；不写时是时刻（“1.25 s”）
        label: ?[]const u8 = null,
        /// 能拖着改时刻
        movable: bool = true,
    },
    /// 片段：一段时间，画成条（字幕、声音、动画剪辑）
    clip: struct {
        id: u64,
        start: f64,
        /// 结束；不写时条按名字的宽度
        end: ?f64 = null,
        label: []const u8 = "",
    },
    /// 标记：一个时刻的竖线加名字（镜头切换、事件）
    marker: struct {
        id: u64,
        time: f64,
        label: []const u8 = "",
    },

    pub fn id(it: Item) u64 {
        return switch (it) {
            inline else => |x| x.id,
        };
    }
};

pub const Track = struct {
    id: u64,
    label: []const u8,
    items: []const Item,
};

/// 选中的轨道和项（只选了轨道时 item 是 null）
pub const Selection = struct { track: u64, item: ?u64 = null };

/// 拖了一个关键帧（或 Alt + 方向键）：新的时刻；拖动中 phase 是 move，松开是 end
pub const Move = struct { track: u64, item: u64, time: f64, phase: enum { move, end } };

/// 跨帧：上一帧轨道区的 id；正在拖的关键帧和它最后的时刻
const State = struct {
    lanes: u64 = 0,
    seeking: bool = false,
    drag: ?struct { track: u64, item: u64, last: f64, moved: bool } = null,
};

const diamond: ui.Vector = .{ .cmds = &.{ .{ .move = .{ 12, 0 } }, .{ .line = .{ 24, 12 } }, .{ .line = .{ 12, 24 } }, .{ .line = .{ 0, 12 } }, .close } };

/// 时间尺的刻度间隔（秒）：总长越长越稀（同对面）
fn tickStep(duration: f64) f64 {
    return if (duration <= 10) 1 else if (duration <= 60) 5 else if (duration <= 300) 30 else 60;
}

/// 打开着的时间轴：`defer tl.end()`；开了 detail 时 end 之前写的是轨道区的内容
pub const TrackTimeline = struct {
    g: *Gui,
    el: ui.El(Self),
    lanes: ui.El(Self),
    detail: ?ui.El(Self),
    time: f64,
    duration: f64,
    /// 这一帧拖了一个关键帧（或 Alt + 方向键）
    moved: ?Move = null,

    pub fn end(tl: TrackTimeline) void {
        if (tl.detail) |d| d.close();
        // 播放头竖穿时间尺和各行
        _ = tl.g.core.key(0x9A1D);
        tl.lanes.leafWith(.playhead, "", &.{ .raw = .{ .left_pct = pct(tl.time, tl.duration) } });
        tl.lanes.close();
        tl.el.close();
    }
};

fn pct(t: f64, duration: f64) f32 {
    return if (duration > 0) @floatCast(t / duration * 100) else 0;
}

pub fn trackTimeline(g: *Gui, label: []const u8, tracks: []const Track, time: *f64, selected: *?Selection, o: Props) TrackTimeline {
    const m = g.resolve(@This(), o);
    const duration = @max(0, m.duration orelse 10);
    const fr = if ((m.frame_rate orelse 30) > 0) m.frame_rate orelse 30 else 30;
    const el = g.open(@This(), label, &m, g.recipeParts(@TypeOf(recipe), &recipe, .{}));
    el.patchRoot(&.{ .a11y = .{ .label = label } });
    const s = g.state(State, el.id() ^ 0x7A1E_0000, .{});
    const in = g.input();
    const snap = struct {
        fn f(t: f64, rate: f64, dur: f64) f64 {
            return std.math.clamp(@round(t * rate) / rate, 0, dur);
        }
    }.f;
    // 指针的横坐标换成时刻（按上一帧轨道区的位置，吸附到帧）
    const pointer_time: ?f64 = if (g.core.lastRect(s.lanes)) |r| if (r[2] > 0) snap(@as(f64, (in.pointer[0] - r[0]) / r[2]) * duration, fr, duration) else null else null;
    var tl: TrackTimeline = .{ .g = g, .el = el, .lanes = undefined, .detail = null, .time = time.*, .duration = duration };

    // ─── 按住时间尺或空白处：播放头跟着指针 ───
    if (in.press_started and s.lanes != 0 and in.pressed == s.lanes) s.seeking = true;
    if (in.pressed == 0) s.seeking = false;
    if (s.seeking) if (pointer_time) |t| {
        time.* = t;
    };
    // ─── 拖关键帧：移过 2px 才算拖，松开时 phase end ───
    if (s.drag) |*dr| {
        if (in.pressed == 0) {
            if (dr.moved) tl.moved = .{ .track = dr.track, .item = dr.item, .time = dr.last, .phase = .end };
            s.drag = null;
        } else if (pointer_time) |t| {
            if (!dr.moved and @abs(in.pointer[0] - in.press_point[0]) > 2 * g.core.media.scale) dr.moved = true;
            if (dr.moved and t != dr.last) {
                dr.last = t;
                tl.moved = .{ .track = dr.track, .item = dr.item, .time = t, .phase = .move };
            }
        }
    }
    // ─── 键盘 ───
    if (in.focused == el.id()) keyboard(g, &tl, tracks, time, selected.*, fr);
    tl.time = time.*;

    // ─── 左栏：轨道名 ───
    {
        _ = g.core.key(0x1AB);
        const labels = el.childWith(.labels, "", &.{ .raw = .{ .width_em = m.label_width_em orelse 14 } });
        defer labels.close();
        labels.leaf(.corner, "");
        for (tracks) |track| {
            const on = if (selected.*) |sel| sel.track == track.id else false;
            _ = g.core.key(0x1AB0_0000 ^ track.id);
            const id = labels.leafId(.label, track.label, if (on) &.{ .look = .{ .background = .accent_soft, .foreground = .accent_text }, .states = .{ .hover = .{ .background = .accent_soft } } } else null);
            if (in.clicked != 0 and in.clicked == id) selected.* = .{ .track = track.id };
            g.tooltip(.{ .id = id }, track.label, .{});
        }
    }

    // ─── 右栏：时间尺、各行 ───
    _ = g.core.key(0x1A7E5);
    const lanes = el.child(.lanes, "");
    s.lanes = lanes.id();
    tl.lanes = lanes;
    {
        _ = g.core.key(0x2B1E2);
        const ruler = lanes.child(.ruler, "");
        defer ruler.close();
        const step = tickStep(duration);
        var k: usize = 0;
        while (@as(f64, @floatFromInt(k)) * step <= duration) : (k += 1) {
            const t = @as(f64, @floatFromInt(k)) * step;
            _ = g.core.key(0x71C0_0000 + @as(u64, k));
            const tick = ruler.childWith(.tick, "", &.{ .raw = .{ .left_pct = pct(t, duration) } });
            tick.leaf(.tick_text, g.core.fmt("{d}s", .{t}));
            tick.close();
        }
    }
    if (m.detail orelse false) {
        _ = g.core.key(0xDE7A);
        tl.detail = lanes.child(.detail, "");
        return tl;
    }
    for (tracks) |track| {
        _ = g.core.key(0x1A0E_0000 ^ track.id);
        const lane = lanes.child(.lane, "");
        defer lane.close();
        for (track.items) |entry| itemNode(g, s, el.id(), lane, track, entry, selected, duration);
    }
    return tl;
}

fn itemNode(g: *Gui, s: *State, root: u64, lane: ui.El(Self), track: Track, entry: Item, selected: *?Selection, duration: f64) void {
    const in = g.input();
    const active = if (selected.*) |sel| sel.track == track.id and sel.item == entry.id() else false;
    _ = g.core.key(0x17E0_0000 ^ entry.id() ^ (track.id << 32));
    switch (entry) {
        .key => |k| {
            var d: ui.KitDiv = .{ .raw = .{ .left_pct = pct(k.time, duration) } };
            if (!k.movable) d.input.cursor = .pointer;
            const key = lane.childWith(.key, "", &d);
            if (active) key.vectorLeaf(.key_ring, &diamond, null);
            key.vectorLeaf(.key_mark, &diamond, if (active) &.{ .look = .{ .foreground = .accent } } else null);
            key.close();
            // 按下：选中它，能拖时之后的移动改它的时刻
            if (in.press_started and in.pressed == key.id()) {
                selected.* = .{ .track = track.id, .item = k.id };
                if (k.movable) s.drag = .{ .track = track.id, .item = k.id, .last = k.time, .moved = false };
                g.core.requestFocus(root);
            }
            g.tooltip(key.response(), k.label orelse g.core.fmt("{d:.2} s", .{k.time}), .{});
        },
        .clip => |c| {
            var d: ui.KitDiv = .{ .raw = .{ .left_pct = pct(c.start, duration) } };
            if (c.end) |e| d.raw.width_pct = pct(e - c.start, duration);
            if (active) d.look.ring = .accent;
            const id = lane.leafId(.clip, c.label, &d);
            if (in.press_started and in.pressed == id) selected.* = .{ .track = track.id, .item = c.id };
            if (c.label.len > 0) g.tooltip(.{ .id = id }, c.label, .{});
        },
        .marker => |mk| {
            var d: ui.KitDiv = .{ .raw = .{ .left_pct = pct(mk.time, duration) } };
            if (active) d.look.ring = .accent;
            const id = lane.leafId(.marker, mk.label, &d);
            if (in.press_started and in.pressed == id) selected.* = .{ .track = track.id, .item = mk.id };
            if (mk.label.len > 0) g.tooltip(.{ .id = id }, mk.label, .{});
        },
    }
}

/// ← → 一帧（Shift 一秒），Home / End；选中关键帧时 Alt + ← → 挪它一帧
fn keyboard(g: *Gui, tl: *TrackTimeline, tracks: []const Track, time: *f64, selected: ?Selection, fr: f64) void {
    const in = g.input();
    const dur = tl.duration;
    var shift = in.shift;
    var target: ?f64 = null;
    for (in.edits) |e| {
        if (e.shift) shift = true;
        switch (e.key) {
            .home => target = 0,
            .end => target = dur,
            else => {},
        }
    }
    const arrow: f64 = @floatFromInt(in.arrow[0]);
    if (arrow != 0 and in.alt) {
        const sel = selected orelse return;
        const item = sel.item orelse return;
        for (tracks) |track| if (track.id == sel.track) for (track.items) |entry| if (entry == .key and entry.key.id == item and entry.key.movable) {
            tl.moved = .{ .track = track.id, .item = item, .time = std.math.clamp(@round((entry.key.time + arrow / fr) * fr) / fr, 0, dur), .phase = .end };
            return;
        };
        return;
    }
    if (arrow != 0) target = time.* + arrow * (if (shift) 1 else 1 / fr);
    if (target) |t| time.* = std.math.clamp(@round(t * fr) / fr, 0, dur);
}

// ───────────── 测试 ─────────────

const testing = std.testing;

test "轨道时间轴：初始布局逐行对齐、项按时刻摆放；按时间尺移播放头、拖关键帧按帧吸附（move → end）、点轨道名和项选中；键盘" {
    const D = struct {
        keys: [2]Item = .{ .{ .key = .{ .id = 1, .time = 2 } }, .{ .key = .{ .id = 2, .time = 6, .movable = false } } },
        clips: [2]Item = .{ .{ .clip = .{ .id = 3, .start = 1, .end = 4, .label = "开场白" } }, .{ .marker = .{ .id = 4, .time = 8, .label = "切镜" } } },
        time: f64 = 0,
        selected: ?Selection = null,
        last_move: ?Move = null,
        ends: u32 = 0,
        fn build(g: *Gui, d: *@This()) void {
            const tracks = [_]Track{ .{ .id = 10, .label = "位置", .items = &d.keys }, .{ .id = 11, .label = "字幕", .items = &d.clips } };
            var tl = g.trackTimeline("过场", &tracks, &d.time, &d.selected, .{ .duration = 10, .frame_rate = 10 });
            defer tl.end();
            if (tl.moved) |mv| {
                d.last_move = mv;
                d.keys[0].key.time = mv.time;
                if (mv.phase == .end) d.ends += 1;
            }
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    // 宽 14em（字号 13 → 182）+ 轨道区 500
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 682, .height = 300 });
    for (0..2) |_| try h.frame();
    const lanes = try h.get(.{ .component = "track_timeline", .part = "lanes" });
    try testing.expectApproxEqAbs(@as(f32, 182), lanes.box.x, 0.5);
    try testing.expectApproxEqAbs(@as(f32, 500), lanes.box.w, 0.5);
    const label_rows = try h.all(.{ .component = "track_timeline", .part = "label" });
    const lane_rows = try h.all(.{ .component = "track_timeline", .part = "lane" });
    try testing.expectEqual(lane_rows[1].box.y, label_rows[1].box.y);
    try testing.expectApproxEqAbs(@as(f32, 22.75), lane_rows[0].box.h, 0.5);
    // 十一个刻度（0s～10s）；关键帧中心在 20%，片段从 10% 到 40%
    try testing.expectEqual(@as(usize, 11), h.count(.{ .component = "track_timeline", .part = "tick" }));
    const key = (try h.all(.{ .component = "track_timeline", .part = "key" }))[0];
    try testing.expectApproxEqAbs(lanes.box.x + 100, key.box.x + key.box.w / 2, 0.6);
    const clip = try h.get(.{ .component = "track_timeline", .part = "clip", .text = "开场白" });
    try testing.expectApproxEqAbs(lanes.box.x + 50, clip.box.x, 0.6);
    try testing.expectApproxEqAbs(@as(f32, 150), clip.box.w, 0.6);
    // 按时间尺的 50%：播放头到 5s
    const ruler = try h.get(.{ .component = "track_timeline", .part = "ruler" });
    h.pointer.x = lanes.box.x + 250;
    h.pointer.y = ruler.box.y + ruler.box.h / 2;
    h.pointer.down = true;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try testing.expectEqual(@as(f64, 5), d.time);
    // 拖第一个关键帧到 3.04s 处 → 吸附到 3.0；中间 phase move、松开 end
    const kc = key.center();
    h.pointer.x, h.pointer.y = kc;
    h.pointer.down = true;
    try h.frame();
    try testing.expectEqual(@as(?u64, 1), d.selected.?.item);
    h.pointer.x = lanes.box.x + 152;
    try h.frame();
    try testing.expectEqual(@as(f64, 3), d.last_move.?.time);
    try testing.expect(d.last_move.?.phase == .move);
    h.pointer.down = false;
    try h.frame();
    try testing.expectEqual(@as(u32, 1), d.ends);
    try h.frame();
    try testing.expectEqual(ui.Color.accent, (try h.get(.{ .component = "track_timeline", .part = "key_mark" })).node.props.look.foreground);
    // 不能拖的关键帧：只选中
    const fixed = (try h.all(.{ .component = "track_timeline", .part = "key" }))[1];
    h.pointer.x, h.pointer.y = fixed.center();
    h.pointer.down = true;
    try h.frame();
    h.pointer.x += 60;
    try h.frame();
    h.pointer.down = false;
    try h.frame();
    try testing.expectEqual(@as(?u64, 2), d.selected.?.item);
    try testing.expectEqual(@as(u32, 1), d.ends);
    // 点轨道名选中轨道、点片段选中项
    try h.click(.{ .component = "track_timeline", .part = "label", .text = "字幕" });
    try testing.expectEqual(@as(u64, 11), d.selected.?.track);
    try testing.expect(d.selected.?.item == null);
    try h.click(.{ .component = "track_timeline", .part = "clip", .text = "开场白" });
    try testing.expectEqual(@as(?u64, 3), d.selected.?.item);
    // 键盘：焦点在时间轴上。→ 一帧、Shift+→ 一秒、End
    d.time = 5;
    d.selected = .{ .track = 10, .item = 1 };
    try h.frameWith(.{ .focus = (try h.get(.{ .component = "track_timeline", .part = "root" })).id() });
    try h.press(.right);
    try testing.expectApproxEqAbs(@as(f64, 5.1), d.time, 1e-9);
    try h.frameWith(.{ .arrow = .{ 1, 0 }, .edits = &.{.{ .key = .right, .shift = true }} });
    try testing.expectApproxEqAbs(@as(f64, 6.1), d.time, 1e-9);
    // Alt + ←：选中的关键帧挪一帧（3.0 → 2.9）
    try h.press(.alt_left);
    try testing.expectApproxEqAbs(@as(f64, 2.9), d.keys[0].key.time, 1e-9);
    try h.press(.end);
    try testing.expectEqual(@as(f64, 10), d.time);
}
