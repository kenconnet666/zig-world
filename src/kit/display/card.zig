//! 卡片：把一组相关内容放在一块表面上，可选的页头、页脚和正文之间有分隔线。对照 vue-tsx-pro display/Card。
//!
//!   var c = g.card(.{ .title = "岩石材质" });     // 有 title 时页头是这行标题，接着进正文
//!   defer c.end();
//!   ...正文...
//!
//!   var c = g.card(.{});                          // 自己写页头、页脚：按顺序开各段（不要的省掉）
//!   defer c.end();
//!   { const h = c.header(.{}); defer h.end(); ... }   // 参数是这一段的部件属性（同 propsHeader）
//!   { const b = c.body(.{}); defer b.end(); ... }
//!   { const f = c.footer(.{}); defer f.end(); ... }   // 页脚默认靠结束边横排、间距 sm
//!
//!   var c = g.card(.{ .title = "超时最久的项目", .extra = true });   // 页头结束边的操作：先开 extra
//!   { const x = c.extra(); defer x.end(); _ = g.link("全部", .{}); }
//!   ...正文...
//!
//! 没有 title、也不开各段时，内容直接放在卡片里（卡片自己带内边距），等于只有正文。
//! 默认值同 vue-tsx-pro：surface 样式、内边距 lg、圆角 lg；padding = none 时正文贴边，页头、页脚仍留 sm / md。
//! extra 和标题排在一行（两端对齐、放不下换行）。loading 时正文换成几行扫光的骨架（页头、页脚照常），卡片带 a11y.busy，
//! 很快完成的不闪；正文的内容照常建、收起来（不占地方、点不到、读屏不念）。
//! 和 vue-tsx-pro 的不同（写法）：页头 / 页脚是按顺序开的段，不是传进来的插槽；title 是页头只有一行标题时的简写；
//! extra 要先声明（`.extra = true`）再开。
//!
//! effect 是装饰（官网、活动页、欢迎页的卡片），光是根上的 raw.light（盖在内容上、不占排版、不接收指针、读屏看不到、
//! 不被卡片自己的裁剪裁掉，所以不像对面那样多套一层 frame）：
//! - spotlight：一团 20em 的淡品牌色光跟着指针，边框一圈（md 4px）里另有一团 12em 的亮光，靠近边框处把边框点亮；
//! - beam：一段 80px 的光（头是 chart5、中段品牌色、尾部透明）沿边框 6 秒走一圈；
//! - tilt：悬停时放大到 1.02 倍，带一层跟随指针的高光。
//! 指针位置带阻尼，离开时位置不动、光淡出；减少动态效果时不放大、流光停在起点。
//! 和对面的不同（自己定的）：tilt 的三维旋转（perspective rotateX / rotateY）要把子树画到离屏贴图再按透视贴回来，
//! 和 Z12 的 Viewport（界面里合成三维视口的贴图）是同一件事，到时一起做；高光没有 soft-light 混合，用 accent_soft 半透明叠上去。
//! 对面“并排的几张卡片光在它们之间传递”也没做（只跟悬停的那张）。
const ui = @import("ui");
const Gui = @import("../root.zig").Gui;
const skeleton = @import("../feedback/skeleton.zig");
const tween = @import("../motion/tween.zig");
const delayed_loading = @import("../motion/delayed_loading.zig");

pub const Part = enum {
    root,
    header,
    title,
    /// 页头结束边的操作
    extra,
    body,
    footer,
    /// 加载中收起来的正文内容
    stash,
    pub const component = "card";
};

pub const Variant = enum { surface, outline, elevated, ghost };
/// 装饰效果
pub const Effect = enum { tilt, spotlight, beam };
pub const Padding = enum { none, xs, sm, md, lg, xl };
pub const Look = struct { variant: Variant = .surface, padding: Padding = .lg, radius: ui.Radius = .lg };

pub const Own = struct {
    title: ?[]const u8 = null,
    variant: ?Variant = null,
    padding: ?Padding = null,
    radius: ?ui.Radius = null,
    /// 页头结束边有操作（和 title 一起用）：接着先开 `c.extra()`
    extra: ?bool = null,
    /// 正文加载中：换成几行扫光的骨架，卡片带 a11y.busy
    loading: ?bool = null,
    /// 加载中骨架的行数，默认 3
    skeleton_lines: ?u32 = null,
    /// 装饰效果：tilt 悬停放大带高光、spotlight 聚光、beam 流光边框
    effect: ?Effect = null,
};

pub const docs = .{
    .extra = "页头结束边有操作（和 title 一起用）：接着先开 c.extra()，和标题排在一行、放不下换行",
    .loading = "正文加载中：换成几行扫光的骨架（页头、页脚照常），卡片带 a11y.busy；很快完成时不闪",
    .skeleton_lines = "加载中骨架的行数，默认 3",
    .effect = "装饰效果：tilt 悬停时放大、带跟随指针的高光（三维倾斜还没做）；spotlight 一团光跟着指针、靠近边框处点亮边框；beam 一段品牌色到紫色的光沿边框循环流动。光不占排版、不接收指针、读屏看不到；减少动态效果时不放大、流光不动",
    .title = "页头的标题（页头只有一行标题时的简写）；不写没有页头",
    .variant = "样式：surface 表面色加细边框，outline 只有边框，elevated 浮起的表面加阴影，ghost 没有底色和边框",
    .padding = "内边距档位（页头、正文、页脚各自的）；none 时正文贴边（表格、列表），页头、页脚仍留 sm / md",
    .radius = "圆角",
};

pub const Props = ui.PropsOf(@This());

/// 一条淡边框（只画在某一边）
fn muted(comptime sides: ui.Sides) ui.Border {
    return .{ .width = .xxs, .color = .border_muted, .sides = sides };
}

/// 某一档内边距落到页头、正文、页脚和根（不开各段时内容直接在根里）上
fn pad(comptime s: ui.Space) ui.PartDivs(Part) {
    const d: ui.KitDiv = .{ .layout = .{ .padding = .{ .all = s } } };
    return .{ .root = d, .header = d, .body = d, .footer = d };
}

/// 加载中收起来的内容：不占地方、点不到、读屏不念
const stashed: ui.KitDiv = .{ .layout = .{ .direction = .column, .overflow = .clip, .padding = .{ .all = .none }, .min_height = .none, .shrink = .on }, .input = .{ .inert = .on }, .a11y = .{ .hidden = .on }, .raw = .{ .height_px = 0 } };

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{
        .root = .{
            .layout = .{ .direction = .column, .min_width = .none, .overflow = .clip },
            .look = .{ .foreground = .text, .border = .{ .width = .xxs, .color = .transparent } },
            .a11y = .{ .role = .group },
        },
        .header = .{ .layout = .{ .direction = .column }, .look = .{ .border = muted(.bottom) } },
        // 同对面 header 传一段文字：正文字重（要粗的标题在 c.header() 里写 heading）
        .title = .{ .a11y = .{ .role = .heading } },
        .extra = .{ .layout = .{ .direction = .row, .align_items = .center, .gap = .xs } },
        .stash = stashed,
        // 正文撑开：网格里被拉齐的几张卡片，页脚都贴着底边
        .body = .{ .layout = .{ .direction = .column, .grow = .on } },
        .footer = .{ .layout = .{ .direction = .row, .justify = .end, .align_items = .center, .gap = .sm }, .look = .{ .border = muted(.top) } },
    },
    .variants = .{
        .variant = .{
            .surface = .{ .root = .{ .look = .{ .background = .surface, .border = .{ .color = .border } } } },
            .outline = .{ .root = .{ .look = .{ .border = .{ .color = .border } } } },
            // 一圈弱边框：深色主题里阴影看不见，卡片仍和页面分得开
            .elevated = .{ .root = .{ .look = .{ .background = .surface_raised, .border = .{ .color = .border_muted }, .shadow = .md } } },
        },
        .padding = .{
            .none = .{
                .root = .{ .layout = .{ .padding = .{ .all = .none } } },
                .header = .{ .layout = .{ .padding = .{ .y = .sm, .x = .md } } },
                .body = .{ .layout = .{ .padding = .{ .all = .none } } },
                .footer = .{ .layout = .{ .padding = .{ .y = .sm, .x = .md } } },
            },
            .xs = pad(.xs),
            .sm = pad(.sm),
            .md = pad(.md),
            .lg = pad(.lg),
            .xl = pad(.xl),
        },
        .radius = ui.axisTable(Part, .root, "look", "radius", ui.Radius),
    },
};

const Self = @This();

/// 卡片的作用域：`var c = g.card(.{}); defer c.end();`，各段按页头、正文、页脚的顺序开
pub const Card = struct {
    g: *Gui,
    root: ui.El(Self),
    /// 开过段（页头 / 正文 / 页脚）：根不再带内边距
    sectioned: bool = false,
    /// 有 title 时自动开着的正文
    auto_body: ?ui.El(Self) = null,
    /// 加载中正文收起来的那一层（关正文前先关它）
    stash: ?ui.El(Self) = null,
    /// 显示骨架（加载中、过了防闪的延迟）
    skeleton: bool = false,
    /// 出现过骨架之后换回内容：正文这一帧的不透明度（淡入中）
    fade: ?f32 = null,
    lines: u32 = 3,
    /// 等着 extra() 的页头
    open_header: ?ui.El(Self) = null,
    /// 没有标题、内容直接在卡片里时的收起层：骨架到 end 里还没分段时才放（分了段就放在正文里）
    root_stash: bool = false,

    /// 页头结束边的操作（card 写了 `.extra = true` 时紧接着开）：`defer x.end()` 后接着写正文
    pub fn extra(c: *Card) Extra {
        const h = c.open_header orelse @panic("card: extra() 要配 .title 和 .extra = true");
        c.open_header = null;
        const el = h.child(.extra, "");
        // 页头的操作链接（“全部”）悬停才有下划线（同对面 LinkUnderlineScope hover）
        return .{ .card = c, .header = h, .el = el, .links = c.g.provider(.{ .link = .{ .underline = .hover } }) };
    }

    /// 页头；o 是这一段的部件属性（同 vue-tsx-pro 的 propsHeader），不改写 `.{}`
    pub fn header(c: *Card, o: ui.KitDiv) ui.Scope(Self) {
        return c.section(.header, &o);
    }
    pub fn body(c: *Card, o: ui.KitDiv) ui.Scope(Self) {
        return c.section(.body, &o);
    }
    /// 页脚：默认靠结束边横排、间距 sm；`.{ .layout = .{ .justify = .between } }` 把操作分到两侧
    pub fn footer(c: *Card, o: ui.KitDiv) ui.Scope(Self) {
        return c.section(.footer, &o);
    }

    pub fn end(c: Card) void {
        if (c.open_header) |h| h.close();
        if (c.stash) |s| s.close();
        // 内容直接在卡片里：骨架放在收起的内容后面
        if (c.root_stash and !c.sectioned) {
            _ = c.g.core.key(0x5E1E);
            skeleton.skeletonText(c.g, .{ .lines = c.lines });
        }
        if (c.auto_body) |b| b.close();
        c.root.close();
    }

    /// 正文的内容写在哪：加载中时先放骨架，内容收进一层不占地方的里面
    fn fill(c: *Card, host: ui.El(Self)) ui.El(Self) {
        if (!c.skeleton) return host;
        const g = c.g;
        _ = g.core.key(0x5E1E);
        skeleton.skeletonText(g, .{ .lines = c.lines });
        _ = g.core.key(0x57A5);
        const s = host.child(.stash, "");
        c.stash = s;
        return s;
    }

    fn closeOpen(c: *Card) void {
        if (c.open_header) |h| {
            h.close();
            c.open_header = null;
        }
        if (c.stash) |s| {
            s.close();
            c.stash = null;
        }
        if (c.auto_body) |b| {
            b.close();
            c.auto_body = null;
        }
    }

    fn section(c: *Card, comptime p: Part, o: *const ui.KitDiv) ui.Scope(Self) {
        c.closeOpen();
        if (!c.sectioned) {
            c.sectioned = true;
            c.root.patchRoot(&.{ .layout = .{ .padding = .{ .all = .none } } });
        }
        _ = c.g.core.key(@intFromEnum(p));
        const el = c.root.child(p, "");
        if (!ui.isEmpty(o.*)) el.patchRoot(o);
        if (p == .body) if (c.fade) |op| el.patchRoot(&.{ .raw = .{ .opacity = op } });
        // 加载中的正文：这一段里放骨架，返回收起来的那一层（正文本身在下一段或 end 里关）
        if (p == .body and c.skeleton) {
            c.auto_body = el;
            const s = c.fill(el);
            c.stash = null;
            return s.scope();
        }
        return el.scope();
    }

    /// 没有各段时自动开的正文
    fn autoBody(c: *Card) void {
        _ = c.g.core.key(@intFromEnum(Part.body));
        const b = c.root.child(.body, "");
        if (c.fade) |op| b.patchRoot(&.{ .raw = .{ .opacity = op } });
        c.auto_body = b;
        _ = c.fill(b);
    }
};

/// 页头结束边的操作：`defer x.end()`，结束后接着是正文
pub const Extra = struct {
    card: *Card,
    header: ui.El(Self),
    el: ui.El(Self),
    links: ui.ProviderScope,

    pub fn end(x: Extra) void {
        x.links.end();
        x.el.close();
        x.header.close();
        x.card.autoBody();
    }
};

pub fn card(g: *Gui, o: Props) Card {
    const m = g.resolve(@This(), o);
    const title = m.title orelse "";
    const el = g.open(@This(), title, &m, g.recipeParts(@TypeOf(recipe), &recipe, ui.lookOf(Look, m)));
    const loading = m.loading orelse false;
    var c: Card = .{ .g = g, .root = el, .skeleton = delayed_loading.shown(g, el.id(), loading), .lines = m.skeleton_lines orelse 3 };
    if (loading) el.patchRoot(&.{ .a11y = .{ .busy = .on } });
    if (m.effect) |e| effectLayers(g, el, e);
    // 出现过骨架之后，换回正文时淡入（同对面 shimmerStyles.reveal；一开始就有内容的不播）
    c.fade = tween.reveal(g, g.state(tween.Reveal, el.id() ^ 0x2E7E_0000, .{}), c.skeleton);
    if (title.len > 0) {
        c.sectioned = true;
        el.patchRoot(&.{ .layout = .{ .padding = .{ .all = .none } } });
        _ = g.core.key(@intFromEnum(Part.header));
        const h = el.child(.header, "");
        h.leaf(.title, title);
        if (m.extra orelse false) {
            // 标题在起始边、extra 在结束边，放不下换行
            h.patchRoot(&.{ .layout = .{ .direction = .row, .wrap = .on, .align_items = .center, .justify = .between, .gap = .sm } });
            c.open_header = h;
            return c;
        }
        h.close();
        c.autoBody();
    } else if (c.skeleton) {
        // 内容直接在卡片里：先收起来，骨架在 end 里放（到时还没分段的话）
        _ = g.core.key(0x57A5);
        c.stash = el.child(.stash, "");
        c.root_stash = true;
    }
    return c;
}

/// 流光走一圈的时长（秒）、光带长度（逻辑像素）、边框那一圈的宽（同对面 borderWidths.md）；悬停时的放大倍数
const beam_period: f64 = 6;
const beam_length: f32 = 80;
const ring_px: f32 = 4;
const tilt_scale: f32 = 1.02;

/// 跨帧：阻尼后的指针位置（盒子里的比例 0～1）、光的强度过渡、上一帧的时刻
pub const Track = struct { x: f32 = 0.5, y: f32 = 0.5, strength: tween.State = .{}, last: f64 = 0 };

/// 指针在卡片上时位置跟过去（指数阻尼）、强度缓到 1；离开时位置不动、强度缓到 0。返回这一帧的强度
fn track(g: *Gui, t: *Track, rect: ?[4]f32, settle: f64) f32 {
    const in = g.input();
    const now = in.time;
    const dt: f32 = @floatCast(std.math.clamp(now - t.last, 0, 0.1));
    t.last = now;
    var inside = false;
    var target: [2]f32 = .{ t.x, t.y };
    if (rect) |r| if (r[2] > 0 and r[3] > 0) {
        target = .{ (in.pointer[0] - r[0]) / r[2], (in.pointer[1] - r[1]) / r[3] };
        inside = in.hover_deep != 0 and target[0] >= 0 and target[0] <= 1 and target[1] >= 0 and target[1] <= 1;
    };
    const strength: f32 = @floatCast(tween.step(g, &t.strength, if (inside) 1 else 0, .{ .duration = settle }));
    if (inside) {
        // 刚进来（光还没亮）时直接到位，不从上次离开的地方滑过来
        const k: f32 = if (strength < 0.01 or g.core.reduced_motion) 1 else 1 - @exp(-dt / @as(f32, @floatCast(settle / 3)));
        t.x += (target[0] - t.x) * k;
        t.y += (target[1] - t.y) * k;
        if (@abs(target[0] - t.x) > 1e-3 or @abs(target[1] - t.y) > 1e-3) g.core.wakeAt(now + 1.0 / 60.0);
    }
    return strength;
}

/// 按效果给根加光（和悬停时的放大）
fn effectLayers(g: *Gui, el: ui.El(Self), effect: Effect) void {
    const now = g.input().time;
    if (effect == .beam) {
        const head: f32 = if (g.core.reduced_motion) 0 else @floatCast(@mod(now, beam_period) / beam_period);
        if (!g.core.reduced_motion) g.core.wakeAt(now + 1.0 / 60.0);
        el.patchRoot(&.{ .raw = .{ .light = .{ .kind = .beam, .color = .accent, .head_color = .chart5, .ring_px = ring_px, .head = head, .length_px = beam_length } } });
        return;
    }
    // 倾斜慢一点（对面 duration lg 带回弹），聚光快（sm）
    const t = g.state(Track, el.id() ^ 0xEFFE_C700, .{});
    const strength = track(g, t, g.core.lastRect(el.id()), if (effect == .tilt) 0.3 else 0.15);
    if (strength <= 0) return;
    const x = t.x * 100;
    const y = t.y * 100;
    switch (effect) {
        .tilt => el.patchRoot(&.{ .raw = .{
            .scale = if (g.core.reduced_motion) null else 1 + (tilt_scale - 1) * strength,
            .light = .{ .color = .accent_soft, .color_alpha = 0.5, .x_pct = x, .y_pct = y, .stop = 0.6, .opacity = strength },
        } }),
        .spotlight => el.patchRoot(&.{ .raw = .{
            .light = .{ .color = .accent, .color_alpha = 0.16, .x_pct = x, .y_pct = y, .size_em = 20, .stop = 0.7, .opacity = strength },
            .light_top = .{ .color = .accent, .color_alpha = 0.85, .x_pct = x, .y_pct = y, .size_em = 12, .stop = 0.7, .ring_px = ring_px, .opacity = strength },
        } }),
        .beam => unreachable,
    }
}

// ───────────── 测试 ─────────────

const std = @import("std");
const kit = @import("../root.zig");

test "卡片：extra 和标题在一行、靠结束边；loading 时正文换成骨架、内容收起来、卡片 busy，页头照常" {
    const D = struct {
        loading: bool = false,
        fn build(g: *Gui, d: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md }, .raw = .{ .width_px = 400 } });
            defer col.end();
            {
                var c = g.card(.{ .title = "超时最久的项目", .extra = true });
                defer c.end();
                {
                    const x = c.extra();
                    defer x.end();
                    _ = g.link("全部超时", .{});
                }
                _ = g.text("PO-2026-0276", .{});
            }
            var c = g.card(.{ .title = "本月说明", .loading = d.loading });
            defer c.end();
            _ = g.text("每月 5 日更新", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 600 });
    const t = std.testing;
    try h.frame();
    const title = try h.get(.{ .component = "card", .part = "title", .text = "超时最久的项目" });
    const link = try h.get(.{ .component = "link", .text = "全部超时" });
    try t.expectApproxEqAbs(title.box.y + title.box.h / 2, link.box.y + link.box.h / 2, 2);
    try t.expect(link.box.x > 300);
    const body_text = try h.get(.{ .component = "text", .text = "PO-2026-0276" });
    try t.expect(body_text.box.y > title.box.y + title.box.h);
    // 加载中：过了延迟出骨架、内容收起来
    d.loading = true;
    try h.frame();
    try h.advance(0.3);
    try t.expect(h.count(.{ .component = "skeleton_text", .part = "line" }) == 3);
    try t.expectEqual(ui.Switch.on, (try h.get(.{ .component = "card", .part = "root", .text = "本月说明" })).node.props.a11y.busy);
    try t.expectApproxEqAbs(@as(f32, 0), (try h.get(.{ .component = "card", .part = "stash" })).box.h, 0.5);
}

test "卡片效果：spotlight 的光和边框光跟着指针、离开淡出；beam 的光带随时间走；tilt 悬停放大" {
    const D = struct {
        fn build(g: *Gui, _: *@This()) void {
            const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md }, .raw = .{ .width_px = 300 } });
            defer col.end();
            inline for (.{ .{ "聚光", Effect.spotlight }, .{ "流光", Effect.beam }, .{ "倾斜", Effect.tilt } }) |e| {
                var c = g.card(.{ .title = e[0], .effect = e[1] });
                defer c.end();
                _ = g.text("正文", .{});
            }
            _ = g.button("别处", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 600, .height = 600 });
    const t = std.testing;
    try h.frame();
    try h.frame();
    const spot_q: ui.Query = .{ .component = "card", .part = "root", .text = "聚光" };
    // 没悬停：聚光没有光；流光一直有，只在边框一圈
    try t.expect((try h.get(spot_q)).node.props.raw.light == null);
    const beam0 = (try h.get(.{ .component = "card", .part = "root", .text = "流光" })).node.props.raw.light.?;
    try t.expect(beam0.kind == .beam);
    try t.expectEqual(@as(f32, 4), beam0.ring_px);
    // 指针移到聚光卡片左上角附近：光亮起来、中心在指针处，边框那一层只在一圈里
    const box = (try h.get(spot_q)).box;
    h.pointer.x = box.x + box.w * 0.25;
    h.pointer.y = box.y + box.h * 0.5;
    try h.frame();
    try h.advance(0.5);
    const lit = (try h.get(spot_q)).node.props.raw;
    try t.expectApproxEqAbs(@as(f32, 25), lit.light.?.x_pct, 1);
    try t.expectApproxEqAbs(@as(f32, 50), lit.light.?.y_pct, 1);
    try t.expectApproxEqAbs(@as(f32, 1), lit.light.?.opacity, 0.01);
    try t.expectEqual(@as(f32, 4), lit.light_top.?.ring_px);
    try t.expectEqual(@as(f32, 0), lit.light.?.ring_px);
    // 流光走了一段
    const beam1 = (try h.get(.{ .component = "card", .part = "root", .text = "流光" })).node.props.raw.light.?;
    try t.expect(beam1.head > beam0.head);
    // 离开：淡出到没有
    try h.hover(.{ .component = "button", .text = "别处" });
    try h.advance(0.5);
    try t.expect((try h.get(spot_q)).node.props.raw.light == null);
    // 倾斜：悬停时放大到 1.02 倍
    try h.hover(.{ .component = "card", .part = "title", .text = "倾斜" });
    try h.advance(0.5);
    const tilt = (try h.get(.{ .component = "card", .part = "root", .text = "倾斜" })).node.props.raw;
    try t.expectApproxEqAbs(@as(f32, 1.02), tilt.scale.?, 1e-3);
    try t.expect(tilt.light != null);
}

test "卡片效果：画出来有流光（沿边框的光带，只在外边一圈）" {
    const D = struct {
        fn build(g: *Gui, _: *@This()) void {
            var c = g.card(.{ .title = "企业版", .extra = true, .effect = .beam });
            defer c.end();
            {
                const x = c.extra();
                defer x.end();
                _ = g.badge("推荐", .{});
            }
            _ = g.text("正文", .{});
        }
    };
    var g = kit.testGui();
    defer g.deinit();
    var canvas: ui.gfx2d.Canvas = .init(std.testing.allocator);
    defer canvas.deinit();
    const palette = ui.light_palette;
    var d: D = .{};
    var h = ui.Harness(Gui, *D).init(&g, &d, D.build, .{ .width = 400, .height = 300, .paint = .{ .canvas = &canvas, .palette = &palette } });
    try h.frame();
    try h.frame();
    var beams: usize = 0;
    for (canvas.prims.items) |p| if (p.info[2] == 6 and p.info[1] == 4) {
        beams += 1;
    };
    try std.testing.expectEqual(@as(usize, 1), beams);
}
