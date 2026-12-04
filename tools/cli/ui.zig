//! zw ui：不开窗口跑演示（以后是文档站）的某一页，看节点树、节点属性、读屏树，和 vue-tsx-pro 文档站导出的计算样式对照，
//! 离屏截图出 PNG。各命令共用：页面、视口和缩放、主题文件、交互（悬停 / 按住 / 键盘焦点某个节点、再过多少秒）。
//!
//! 节点查询写成 `组件[.部件][:文字][#第几个]`：`button:保存`、`button.label:保存`、`icon#2`、`.spinner_icon`。
const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");
const gfx2d = @import("ui").gfx2d;
const gpu = @import("gpu").vulkan;
const text = @import("text");
const platform = @import("platform");
const core = @import("core");
const panel = @import("panel");
const args = @import("args.zig");
const image_diff = @import("image_diff.zig");
const Ctx = @import("main.zig").Ctx;

pub const name = "ui";
pub const summary = "无头跑界面的某一页：节点树、属性、读屏树、和 vue-tsx-pro 对照（计算样式、逐像素）、离屏截图";
pub const commands = .{ Pages, Tree, Node, A11y, Clipboard, Compare, Diff, Shot, Soak };

const Page = panel.Page;

/// 各命令共用的参数。视口默认 1920×1080（这台机器 4K 200% 的逻辑尺寸）：文档站带两侧栏时正文够 54rem，
/// 示例分两列（用户 2026-12-01 定：默认用两列的宽屏）；`ui diff` 把同一个视口传给对面的截图脚本
const Common = struct {
    width: f32 = 1920,
    height: f32 = 1080,
    scale: f32 = 1,
    theme: ?[]const u8 = null,
    hover: ?[]const u8 = null,
    press: ?[]const u8 = null,
    drag_by: ?[2]f32 = null,
    release: bool = false,
    reduced_motion: bool = false,
    deny_copy: bool = false,
    focus: ?[]const u8 = null,
    click: ?[]const u8 = null,
    double_click: ?[]const u8 = null,
    right_click: ?[]const u8 = null,
    keys: ?[]const u8 = null,
    type_text: ?[]const u8 = null,
    time: f64 = 0,
    settle: f64 = 1,
    fixed_text: bool = false,
    dark: bool = false,
};

const common_docs = .{
    .page = "哪一页（zw ui pages 列出）",
    .width = "视口宽（逻辑像素）",
    .height = "视口高（逻辑像素）",
    .scale = "缩放（DPI / 96；这台机器 4K 200% 是 2）",
    .theme = "主题文件（jsonc，同演示的 --theme）",
    .hover = "悬停在这个节点上（查询）",
    .press = "在这个节点上按住主按钮（查询；看按下的样子、波纹）",
    .drag_by = "配合 --press，按住后沿 x,y 移动多少逻辑像素",
    .release = "松开 --press 按住的指针，再按 --time 观察放下动画",
    .reduced_motion = "按系统的减少动效设置构建和绘制",
    .deny_copy = "让无头剪贴板拒绝写入，检查失败反馈",
    .focus = "键盘焦点移到这个节点（查询；画焦点环）",
    .click = "先点一下这个节点再看（查询；展开代码、切换页面这类）",
    .double_click = "在节点中心双击后再看（查询；打开树节点或在文字框中选词）",
    .right_click = "在节点中心点右键后再看（查询；看右键菜单）",
    .keys = "点击或聚焦后依次按键，逗号分隔，如 down,enter、tab,shift_tab 或 escape",
    .type_text = "点击或聚焦后输入已提交的文字，在 --keys 之前执行",
    .time = "交互之后再过多少秒（看过渡、波纹、延迟出现的转圈）",
    .settle = "加载后、交互之前先跑多少秒（一次性的进场、描线动画走完；要看它们写 0）",
    .fixed_text = "用定宽的假文字排版（同无头测试，结果确定；默认用系统字体）",
    .dark = "暗色主题（没给 --theme 时；主题文件里写 scheme）",
};

// ───────────── 命令 ─────────────

const Pages = struct {
    pub const name = "pages";
    pub const summary = "列出能看的页（演示和文档的页面）";
    pub const Args = struct {};
    pub const docs = .{};
    pub fn run(c: *Ctx, _: Args) !void {
        inline for (@typeInfo(Page).@"enum".field_names) |p| try c.out.print("{s}\n", .{p});
    }
};

const Tree = struct {
    pub const name = "tree";
    pub const summary = "节点树：组件.部件「文字」、位置尺寸（逻辑像素）、交互状态；--props 加上和默认不同的属性";
    pub const Args = args.Merge(struct {
        page: Page = .material,
        query: ?[]const u8 = null,
        depth: u16 = 64,
        props: bool = false,
    }, Common);
    pub const positional = .{ "page", "query" };
    pub const docs = .{
        .query = "只看这个节点的子树（查询）",
        .depth = "最多往下几层",
        .props = "每个节点列出和默认值不同的属性（Div 的各分组）",
    };
    pub const common_docs = ui_common_docs;
    pub fn run(c: *Ctx, a: Args) !void {
        const s = try Scene.create(c, a.page, common(a));
        defer s.destroy();
        const nodes = s.uiCore().nodes.items;
        var start: usize = 0;
        var end: usize = nodes.len;
        if (a.query) |q| {
            const f = try s.get(c, q);
            start = f.index;
            end = start + 1;
            while (end < nodes.len and nodes[end].depth > nodes[start].depth) end += 1;
        }
        const base = nodes[start].depth;
        for (start..end) |i| {
            const n = &nodes[i];
            if (n.depth - base > a.depth) continue;
            try c.out.splatByteAll(' ', 2 * (n.depth - base));
            try s.writeIdentity(c.out, i);
            try c.out.writeAll("\n");
            if (a.props) {
                var buf: std.Io.Writer.Allocating = .init(c.arena);
                try diff(&buf.writer, "", n.props.*, ui.Div{});
                if (buf.written().len > 0) {
                    try c.out.splatByteAll(' ', 2 * (n.depth - base) + 4);
                    try c.out.print("{s}\n", .{buf.written()});
                }
            }
        }
    }
};

const Soak = struct {
    pub const name = "soak";
    pub const summary = "反复切页：每轮把几页各建几帧（构建、排版、画布录制），看界面和文字的堆会不会一直涨";
    pub const details =
        \\  只记这边的堆（组件状态、排版缓存、字形和路径库、帧 arena），不含驱动、窗口系统和显存；实窗的进程占用用 zw gpu usage 量。
        \\  缓存都有上限时，现存的字节在前几轮之后应该不再涨。
    ;
    pub const Args = args.Merge(struct {
        pages: []const u8 = "data_table,table,material",
        rounds: u32 = 60,
        frames: u32 = 3,
    }, Common);
    pub const docs = .{
        .pages = "轮流切的页，逗号分隔（zw ui pages 列出）",
        .rounds = "切几轮",
        .frames = "每页建几帧",
    };
    pub const common_docs = ui_common_docs;
    pub fn run(c: *Ctx, a: Args) !void {
        var list: std.ArrayList(Page) = .empty;
        var it = std.mem.splitScalar(u8, a.pages, ',');
        while (it.next()) |raw| {
            const n = std.mem.trim(u8, raw, " ");
            try list.append(c.arena, std.meta.stringToEnum(Page, n) orelse {
                try c.err.print("Unknown page: {s}\n", .{n});
                return error.UnknownPage;
            });
        }
        if (list.items.len == 0 or a.rounds == 0) return error.NothingToRun;
        // 场景里的分配（字体库、画布、界面）都记账
        var counting: core.Counting = .{ .child = c.gpa };
        var cc = c.*;
        cc.gpa = counting.allocator();
        const s = try Scene.setup(&cc, list.items[0], common(a));
        defer s.destroy();
        const kib = struct {
            fn f(bytes: usize) f64 {
                return @as(f64, @floatFromInt(bytes)) / 1024;
            }
        }.f;
        try c.out.print("{s:>6}  {s:>12}  {s:>12}\n", .{ "round", "live KiB", "peak KiB" });
        var after_first: usize = 0;
        for (0..a.rounds) |r| {
            for (list.items) |p| {
                s.driver.app.page = p;
                for (0..a.frames) |_| try s.h.frame();
            }
            if (r == 0) after_first = counting.live;
            if (r < 5 or (r + 1) % 10 == 0 or r + 1 == a.rounds) try c.out.print("{d:>6}  {d:>12.1}  {d:>12.1}\n", .{ r + 1, kib(counting.live), kib(counting.peak) });
        }
        const grown = @as(f64, @floatFromInt(counting.live)) - @as(f64, @floatFromInt(after_first));
        try c.out.print("after round 1 -> last: {d:.1} -> {d:.1} KiB (change {d:.1} KiB over {d} rounds)\n", .{ kib(after_first), kib(counting.live), grown / 1024, a.rounds - 1 });
    }
};

const Clipboard = struct {
    pub const name = "clipboard";
    pub const summary = "打印交互写入无头剪贴板的文字";
    pub const Args = args.Merge(struct { page: Page = .material }, Common);
    pub const positional = .{"page"};
    pub const docs = .{};
    pub const common_docs = ui_common_docs;

    pub fn run(c: *Ctx, a: Args) !void {
        const s = try Scene.create(c, a.page, common(a));
        defer s.destroy();
        try c.out.print("{s}\n", .{s.driver.clipboard orelse return error.NoClipboardWrite});
    }
};

const Node = struct {
    pub const name = "node";
    pub const summary = "一个节点的全部信息：盒子、内边距、边框、字号、合并后的属性、这一帧的颜色和圆角、光标";
    pub const Args = args.Merge(struct { page: Page = .material, query: []const u8 = "" }, Common);
    pub const positional = .{ "page", "query" };
    pub const required = .{"query"};
    pub const docs = .{ .query = "节点（查询）" };
    pub const common_docs = ui_common_docs;
    pub fn run(c: *Ctx, a: Args) !void {
        const s = try Scene.create(c, a.page, common(a));
        defer s.destroy();
        const f = try s.get(c, a.query);
        try s.writeIdentity(c.out, f.index);
        try c.out.writeAll("\n");
        const css = try s.computed(c.arena, f.index, f.node.flags);
        for (css.keys(), css.values()) |k, v| try c.out.print("  {s:<24} {s}\n", .{ k, v });
        try c.out.writeAll("  属性（和默认不同的）：\n");
        var buf: std.Io.Writer.Allocating = .init(c.arena);
        try diff(&buf.writer, "", f.node.props.*, ui.Div{});
        var it = std.mem.splitScalar(u8, buf.written(), ' ');
        while (it.next()) |p| if (p.len > 0) try c.out.print("    {s}\n", .{p});
    }
};

const A11y = struct {
    pub const name = "a11y";
    pub const summary = "读屏树（UIA 看到的）：角色「名字」、值、状态、位置";
    pub const Args = args.Merge(struct { page: Page = .material }, Common);
    pub const positional = .{"page"};
    pub const docs = .{};
    pub const common_docs = ui_common_docs;
    pub fn run(c: *Ctx, a: Args) !void {
        const s = try Scene.create(c, a.page, common(a));
        defer s.destroy();
        const tr = try ui.a11y.Tree.create(c.gpa);
        defer tr.release();
        try ui.a11y.build(tr, s.uiCore(), &s.h.arranged.?, .{ a.width * a.scale, a.height * a.scale }, s.h.interaction.focused);
        if (tr.nodes.items.len > 0) try writeA11y(c.out, tr, 0, 0, a.scale);
    }

    fn writeA11y(w: *std.Io.Writer, tr: *const ui.a11y.Tree, i: u32, depth: usize, scale: f32) !void {
        const n = &tr.nodes.items[i];
        try w.splatByteAll(' ', 2 * depth);
        try w.print("{t}「{s}」", .{ n.role, n.name });
        if (n.description.len != 0) try w.print(" 说明「{s}」", .{n.description});
        inline for (.{ "position_in_set", "size_of_set", "hierarchy_level" }) |field| {
            if (@field(n, field)) |value| try w.print(" {s}={d}", .{ field, value });
        }
        if (n.current != .unset) try w.print(" current={t}", .{n.current});
        if (n.isLive()) try w.print(" live={t}", .{n.live});
        if (n.value) |v| {
            try w.print(" 值「{s}」", .{v});
            if (n.actions.set_value) try w.writeAll(" writable");
        }
        inline for (.{ "disabled", "busy", "focusable", "required", "invalid", "offscreen" }) |flag| {
            if (@field(n, flag)) try w.print(" {s}", .{flag});
        }
        inline for (.{ "checked", "expanded", "selected" }) |tri| {
            if (@field(n, tri) != .unset) try w.print(" {s}={t}", .{ tri, @field(n, tri) });
        }
        if (tr.focus == n.id and n.id != 0) try w.writeAll(" 焦点");
        try w.print("  {d},{d} {d}×{d}\n", .{ px(n.bounds.x, scale), px(n.bounds.y, scale), px(n.bounds.w, scale), px(n.bounds.h, scale) });
        var ch = n.first_child;
        while (ch != ui.a11y.none) : (ch = tr.nodes.items[ch].next_sibling) try writeA11y(w, tr, ch, depth + 1, scale);
    }
};

const Compare = struct {
    pub const name = "compare";
    pub const summary = "和 vue-tsx-pro 对照：浏览器 MCP 的 states 工具导出的 JSON（默认和各伪类状态）对节点的计算样式逐项比";
    pub const details =
        \\  比的是两边都有的属性：尺寸、内边距、边框宽和颜色、圆角、字号、字重、文字色、底色、不透明度、光标、最小高度、间距、
        \\  换行、下划线、焦点环（outline）、过渡时长。数值差 0.5px 以内、颜色每通道差 1 以内算一致。
        \\  JSON 里的 hover / focus-visible / active 对到 Zig 的悬停 / 键盘焦点 / 按下。
    ;
    pub const Args = args.Merge(struct { page: Page = .material, query: []const u8 = "", vue: []const u8 = "", node: u16 = 0, all: bool = false }, Common);
    pub const positional = .{ "page", "query", "vue" };
    pub const required = .{ "query", "vue" };
    pub const docs = .{
        .query = "Zig 这边的节点（查询）",
        .vue = "states 工具导出的 JSON 文件（docs/vue-ref/<组件>/*.json）",
        .node = "比 JSON 里的第几个节点（先序，0 是根）",
        .all = "一致的也列出来（默认只列不同的）",
    };
    pub const common_docs = ui_common_docs;
    pub fn run(c: *Ctx, a: Args) !void {
        const s = try Scene.create(c, a.page, common(a));
        defer s.destroy();
        const f = try s.get(c, a.query);
        const json_text = try std.Io.Dir.cwd().readFileAlloc(c.io, a.vue, c.arena, .limited(16 << 20));
        var diag: core.jsonc.Diagnostic = .{};
        const doc = core.jsonc.parse(c.arena, json_text, &diag) catch {
            try c.err.print("{s}: {s}\n", .{ a.vue, diag.message() });
            return error.BadJson;
        };
        var same: usize = 0;
        var differ: usize = 0;
        const states = [_]struct { key: []const u8, label: []const u8, flags: ui.Flags }{
            .{ .key = "", .label = "默认", .flags = .{} },
            .{ .key = "hover", .label = ":hover（悬停）", .flags = .{ .hovered = true } },
            .{ .key = "focus-visible", .label = ":focus-visible（键盘焦点）", .flags = .{ .focus_visible = true } },
            // 浏览器里强制的 :active 不带 :hover（states 工具一次只强制一个伪类）
            .{ .key = "active", .label = ":active（按下）", .flags = .{ .pressed = true } },
        };
        for (states) |st| {
            const list = if (st.key.len == 0) doc.get("nodes") else if (doc.get("states")) |m| m.get(st.key) else null;
            const nodes = (list orelse continue).data.array;
            if (a.node >= nodes.len) return error.NodeOutOfRange;
            const vn = &nodes[a.node];
            const styles = vn.get("styles") orelse continue;
            var flags = st.flags;
            flags.disabled = f.node.flags.disabled;
            const zig = try s.computed(c.arena, f.index, flags);
            try c.out.print("{s}\n", .{st.label});
            for (styles.data.object) |m| {
                // 尺寸不随状态变：只在默认状态里比
                if (st.key.len > 0 and (std.mem.eql(u8, m.key, "width") or std.mem.eql(u8, m.key, "height"))) continue;
                const ours = zig.get(m.key) orelse continue;
                const theirs = m.value.data.string;
                const ok = cssEqual(m.key, theirs, ours);
                if (ok) same += 1 else differ += 1;
                if (!ok or a.all) try c.out.print("  {s} {s:<26} vue {s:<28} zig {s}\n", .{ if (ok) "✓" else "✗", m.key, theirs, ours });
            }
        }
        try c.out.print("{d} 项一致，{d} 项不同\n", .{ same, differ });
    }
};

const Shot = struct {
    pub const name = "shot";
    pub const summary = "离屏截图出 PNG（不开窗口，Vulkan 画到离屏图像再读回）；--crop 只截某个节点，--subtree 只画某个节点的子树（同组件导出图片）";
    pub const Args = args.Merge(struct { page: Page = .material, out: []const u8 = "zw-shot.png", crop: ?[]const u8 = null, subtree: ?[]const u8 = null, pad: f32 = 8 }, Common);
    pub const positional = .{"page"};
    pub const docs = .{
        .out = "输出的 PNG 路径",
        .crop = "只截这个节点（查询）四周加 --pad",
        .subtree = "只画这个节点（查询）的子树：走 ui.paintSubtree，和组件“导出图片”一样（底色是表面色，祖先的裁剪、别的浮层不算）",
        .pad = "截节点时四周多留的逻辑像素",
    };
    pub const common_docs = ui_common_docs;
    pub fn run(c: *Ctx, a: Args) !void {
        const s = try Scene.create(c, a.page, common(a));
        defer s.destroy();
        const w: u32 = @intFromFloat(@round(a.width * a.scale));
        const h: u32 = @intFromFloat(@round(a.height * a.scale));
        if (a.subtree) |q| {
            const shot = try renderSubtree(c, s, w, h, (try s.get(c, q)).id());
            try writePng(c, a.out, shot.w, shot.h, shot.rgba);
            try c.out.print("{s}  {d}×{d}（物理像素，子树）\n", .{ a.out, shot.w, shot.h });
            return;
        }
        const full = try render(c, s, w, h);

        // 裁剪范围（物理像素）
        var x0: u32 = 0;
        var y0: u32 = 0;
        var x1: u32 = w;
        var y1: u32 = h;
        if (a.crop) |q| {
            const f = try s.get(c, q);
            const p = a.pad * a.scale;
            x0 = clampPx(f.box.x - p, w);
            y0 = clampPx(f.box.y - p, h);
            x1 = clampPx(f.box.x + f.box.w + p, w);
            y1 = clampPx(f.box.y + f.box.h + p, h);
        }
        const cw = x1 - x0;
        const ch = y1 - y0;
        const rgba = try c.arena.alloc(u8, @as(usize, cw) * ch * 4);
        for (0..ch) |yy| @memcpy(rgba[yy * cw * 4 ..][0 .. cw * 4], full[((y0 + yy) * w + x0) * 4 ..][0 .. cw * 4]);
        try writePng(c, a.out, cw, ch, rgba);
        try c.out.print("{s}  {d}×{d}（物理像素，{d} 个节点）\n", .{ a.out, cw, ch, s.uiCore().nodes.items.len });
    }

    fn clampPx(v: f32, max: u32) u32 {
        return @intFromFloat(std.math.clamp(@round(v), 0, @as(f32, @floatFromInt(max))));
    }
};

const Diff = struct {
    pub const name = "diff";
    pub const summary = "和 vue-tsx-pro 文档站同尺寸逐像素比：出“我们 | 对面 | 差异”三联图和差异最大的区域";
    pub const details =
        \\  对面的截图由 vue-tsx-pro 的 scripts/docs/shot.mjs 截视口（Playwright，固定时钟、减少动效、按 --dark 选主题），
        \\  先开着它的文档站开发服务器（pnpm -C apps/docs dev，端口 5174）；给了 --ref 时直接用那张截图。
        \\  两边用同一个视口（--width、--height，逻辑像素）和缩放（--scale 就是浏览器的 deviceScaleFactor）。
        \\  一个像素任一通道差超过 --tolerance 算不同；差异图里红是我们这边更深（多画了、偏深），
        \\  蓝是对面更深（我们缺了、偏浅），其余是对面截图的淡灰底。区域：按 --cell 的格子统计，相连的差异格合成一块，
        \\  按差异像素数从多到少列出（逻辑像素坐标）。大块的是整体错位或缺东西，零散的小块多半是字形。
    ;
    pub const Args = args.Merge(struct {
        page: Page = .button,
        url: ?[]const u8 = null,
        ref: ?[]const u8 = null,
        out: []const u8 = "zw-diff.png",
        vue_root: []const u8 = "C:/Users/lionheart/IdeaProjects/vue-tsx-pro",
        tolerance: u8 = 40,
        cell: u16 = 16,
        regions: u16 = 12,
        region: ?[]const u8 = null,
    }, Common);
    pub const positional = .{"page"};
    pub const docs = .{
        .url = "对面文档站的路径（默认取这一页登记的，如 /components/button）",
        .ref = "直接用这张截图当对面（PNG，尺寸要和视口 × 缩放一致）",
        .out = "三联图的 PNG 路径",
        .vue_root = "vue-tsx-pro 仓库的根目录（跑它的截图脚本）",
        .tolerance = "一个通道差多少以内算相同（0～255）",
        .cell = "统计区域的格子大小（物理像素）",
        .regions = "最多列出几块区域",
        .region = "只比这一块（x,y,w,h，逻辑像素）：看细节时用，三联图和单图都只有这一块",
    };
    pub const common_docs = ui_common_docs;
    pub fn run(c: *Ctx, a: Args) !void {
        var options = common(a);
        // 网页参考固定为减少动效。静态对照应看到内容；显式指定时间则保留调用方的动画设置。
        if (options.time == 0) options.reduced_motion = true;
        const s = try Scene.create(c, a.page, options);
        defer s.destroy();
        const w: u32 = @intFromFloat(@round(a.width * a.scale));
        const h: u32 = @intFromFloat(@round(a.height * a.scale));

        // 对面：给了截图就用，没给就让 vue-tsx-pro 的脚本截一张视口
        const ref_path = a.ref orelse blk: {
            const url = a.url orelse panel.vuePath(a.page) orelse {
                try c.err.print("这一页在 vue-tsx-pro 没有对应的页，用 --url 或 --ref 给\n", .{});
                return error.NoReference;
            };
            // 脚本在 vue-tsx-pro 的目录里跑：相对路径先按这边的当前目录变成绝对路径（不然图写进对面的仓库、这边读不到）
            const rel = try c.arena.print("{s}.ref.png", .{a.out[0 .. std.mem.findLast(u8, a.out, ".png") orelse a.out.len]});
            const file = if (std.Io.Dir.path.isAbsolute(rel)) rel else try std.Io.Dir.path.join(c.arena, &.{ try std.Io.Dir.cwd().realPathFileAlloc(c.io, ".", c.arena), rel });
            const script = try c.arena.print("{s}/scripts/docs/shot.mjs", .{a.vue_root});
            const r = try std.process.run(c.gpa, c.io, .{ .argv = &.{
                "node",
                script,
                url,
                "viewport",
                if (a.dark) "--themes=dark" else "--themes=light",
                try c.arena.print("--width={d}", .{a.width}),
                try c.arena.print("--height={d}", .{a.height}),
                try c.arena.print("--scale={d}", .{a.scale}),
                try c.arena.print("--file={s}", .{file}),
            }, .cwd = .{ .path = a.vue_root } });
            defer c.gpa.free(r.stdout);
            defer c.gpa.free(r.stderr);
            if (!r.term.success()) {
                try c.err.print("vue-tsx-pro 的截图脚本失败（开发服务器开着吗？）：\n{s}{s}\n", .{ r.stdout, r.stderr });
                return error.ReferenceShotFailed;
            }
            break :blk file;
        };
        const png_bytes = try std.Io.Dir.cwd().readFileAlloc(c.io, ref_path, c.arena, .limited(256 << 20));
        const theirs = try core.png.decode(c.gpa, png_bytes);
        defer theirs.deinit(c.gpa);
        if (theirs.width != w or theirs.height != h) {
            try c.err.print("尺寸不一致：对面 {d}×{d}，这边 {d}×{d}（视口 × 缩放）\n", .{ theirs.width, theirs.height, w, h });
            return error.SizeMismatch;
        }

        const full_ours = try render(c, s, w, h);
        // 只比一块：两边都裁到这一块（物理像素），区域坐标仍按整页报
        var area: [4]u32 = .{ 0, 0, w, h };
        if (a.region) |spec| {
            var it = std.mem.splitScalar(u8, spec, ',');
            for (&area) |*v| {
                const part = it.next() orelse return error.BadRegion;
                const lv = try std.fmt.parseFloat(f32, std.mem.trim(u8, part, " "));
                v.* = @intFromFloat(@max(@round(lv * a.scale), 0));
            }
            area[0] = @min(area[0], w - 1);
            area[1] = @min(area[1], h - 1);
            area[2] = @max(@min(area[2], w - area[0]), 1);
            area[3] = @max(@min(area[3], h - area[1]), 1);
        }
        const ours = try crop(c.arena, full_ours, w, area);
        const ref = try crop(c.arena, theirs.rgba, w, area);
        const r = try image_diff.compare(c.gpa, .{ .width = area[2], .height = area[3], .rgba = ours }, .{ .width = area[2], .height = area[3], .rgba = ref }, a.tolerance, a.cell);
        defer image_diff.deinit(r, c.gpa);
        for (r.regions) |*g| {
            g.x += area[0];
            g.y += area[1];
        }
        try writePng(c, a.out, r.triptych_width, area[3], r.triptych);
        // 两边也各存一张（三联图太宽，看细节时并排看）
        const stem = a.out[0 .. std.mem.findLast(u8, a.out, ".png") orelse a.out.len];
        try writePng(c, try c.arena.print("{s}.ours.png", .{stem}), area[2], area[3], ours);
        if (a.region != null) try writePng(c, try c.arena.print("{s}.theirs.png", .{stem}), area[2], area[3], ref);
        const pct = @as(f64, @floatFromInt(r.differing)) * 100 / @as(f64, @floatFromInt(r.total));
        try c.out.print("{s}  我们 | 对面（{s}）| 差异\n", .{ a.out, ref_path });
        try c.out.print("不同的像素 {d} / {d}（{d:.2}%），{d} 块区域\n", .{ r.differing, r.total, pct, r.regions.len });
        for (r.regions[0..@min(r.regions.len, a.regions)]) |g| {
            try c.out.print("  {d},{d} {d}×{d}  {d} 像素\n", .{ px(@floatFromInt(g.x), a.scale), px(@floatFromInt(g.y), a.scale), px(@floatFromInt(g.w), a.scale), px(@floatFromInt(g.h), a.scale), g.pixels });
        }
    }
};

/// 离屏画这一页（不开窗口，Vulkan 画到离屏图像再读回），返回整帧 RGBA（物理像素，在 arena 里）
fn render(c: *Ctx, s: *Scene, w: u32, h: u32) ![]u8 {
    return (try renderWith(c, s, w, h, null)).rgba;
}

/// 同宿主处理“导出图片”：先正常画一帧，再把 id 的子树画进同一个画布、离屏读回（底色是表面色）
fn renderSubtree(c: *Ctx, s: *Scene, w: u32, h: u32, id: u64) !Rendered {
    return renderWith(c, s, w, h, id);
}

const Rendered = struct { rgba: []u8, w: u32, h: u32 };

fn renderWith(c: *Ctx, s: *Scene, w: u32, h: u32, subtree: ?u64) !Rendered {
    var dev: gpu.Device = undefined;
    try dev.init(c.gpa, c.io, .{ .app_name = "zw" });
    defer dev.deinit();
    var frames = try gpu.FrameLoop.init(&dev);
    defer frames.deinit(&dev);
    const format: gpu.vk.Format = .b8g8r8a8_srgb;
    var renderer = try gfx2d.Renderer.init(&dev, .{ .color_format = format });
    defer {
        dev.waitIdle();
        renderer.deinit(&dev);
    }
    var bitmaps: gfx2d.BitmapCache = .init(c.gpa, &dev);
    defer bitmaps.deinit();
    s.canvas.begin(w, h);
    const opts: ui.PaintOptions = .{ .palette = &s.palette, .metrics = &s.h.options.metrics, .text = s.h.options.text, .now = s.h.time, .reduced_motion = s.h.options.reduced_motion, .bitmaps = &bitmaps };
    try ui.paint(s.uiCore(), s.h.arranged.?, &s.canvas, opts);
    var size: [2]u32 = .{ w, h };
    var bg = s.palette.get(.background);
    if (subtree) |id| {
        size = (try ui.paintSubtree(s.uiCore(), s.h.arranged.?, .{ .node = id }, &s.canvas, opts)) orelse return error.EmptySubtree;
        bg = s.palette.get(.surface);
    }
    const rgba = try renderer.capture(c.arena, &dev, &frames, &s.canvas, format, gfx2d.Color.srgb(@intCast(bg >> 24), @intCast((bg >> 16) & 0xFF), @intCast((bg >> 8) & 0xFF), 1));
    if (dev.validationErrors() > 0) try c.err.print("验证层报了 {d} 个错误\n", .{dev.validationErrors()});
    return .{ .rgba = rgba, .w = size[0], .h = size[1] };
}

/// 从整幅 RGBA（宽 stride 像素）里裁出 x,y,w,h 这一块
fn crop(a: std.mem.Allocator, rgba: []const u8, stride: u32, area: [4]u32) ![]u8 {
    const out = try a.alloc(u8, @as(usize, area[2]) * area[3] * 4);
    for (0..area[3]) |yy| @memcpy(out[yy * area[2] * 4 ..][0 .. area[2] * 4], rgba[((area[1] + yy) * stride + area[0]) * 4 ..][0 .. area[2] * 4]);
    return out;
}

fn writePng(c: *Ctx, path: []const u8, w: u32, h: u32, rgba: []const u8) !void {
    const png = try core.png.encode(c.gpa, w, h, rgba);
    defer c.gpa.free(png);
    try std.Io.Dir.cwd().writeFile(c.io, .{ .sub_path = path, .data = png });
}

const ui_common_docs = common_docs;

fn common(a: anytype) Common {
    var out: Common = .{};
    inline for (@typeInfo(Common).@"struct".field_names) |f| @field(out, f) = @field(a, f);
    return out;
}

// ───────────── 场景：一页界面跑在无头工具里 ─────────────

const Driver = struct {
    app: panel.App = .{},
    pctx: panel.Ctx,

    clipboard: ?[]u8 = null,
    deny_copy: bool,

    fn build(g: *kit.Gui, d: *Driver) void {
        panel.update(&d.app, &d.pctx);
        if (g.core.takeCopy()) |text_to_copy| {
            if (d.deny_copy) return g.core.finishCopy(error.AccessDenied);
            const next = g.gpa().dupe(u8, text_to_copy) catch |err| return g.core.finishCopy(err);
            if (d.clipboard) |previous| g.gpa().free(previous);
            d.clipboard = next;
            g.core.finishCopy(null);
        }
    }
};

const Scene = struct {
    gpa: std.mem.Allocator,
    fonts: platform.FontList,
    library: text.Library,
    canvas: gfx2d.Canvas,
    simple: ui.ShapedText,
    loaded: ?*kit.LoadedTheme = null,
    default_theme: kit.Theme = .{},
    u: kit.Gui,
    driver: Driver,
    h: ui.Harness(kit.Gui, *Driver),
    palette: ui.Palette,
    scale: f32,

    /// 建一页并跑到要看的状态：两帧（排好版）→ 跑 settle 秒（一次性的进场、描线动画走完，同对面截图时的样子）
    /// → 键盘焦点 → 悬停 → 按住 → 过 time 秒
    fn create(c: *Ctx, page: Page, o: Common) !*Scene {
        if ((o.drag_by != null or o.release) and o.press == null) {
            try c.err.writeAll("--drag-by and --release require --press\n");
            return error.MissingPress;
        }
        const s = try setup(c, page, o);
        // 之后的交互出错（查询找不到节点）时整个销毁，不漏字体、界面的内存
        errdefer s.destroy();
        try s.h.frame();
        try s.h.frame();
        if (o.settle > 0) try s.h.run(o.settle);
        if (o.click) |q| {
            _ = try s.get(c, q);
            try s.h.click(try parseQuery(q));
            try s.h.frame();
        }
        if (o.right_click) |q| {
            _ = try s.get(c, q);
            try s.h.rightClick(try parseQuery(q));
            try s.h.frame();
        }
        if (o.double_click) |q| {
            _ = try s.get(c, q);
            try s.h.doubleClick(try parseQuery(q));
            try s.h.frame();
        }
        if (o.focus) |q| try s.h.frameWith(.{ .focus = (try s.get(c, q)).id() });
        if (o.hover) |q| try s.h.hover(try parseQuery(q));
        if (o.press) |q| try s.h.pressAt(try parseQuery(q));
        if (o.drag_by) |delta| {
            s.h.pointer.x += delta[0] * o.scale;
            s.h.pointer.y += delta[1] * o.scale;
            try s.h.advance(1.0 / 60.0);
        }
        if (o.type_text) |typed| {
            try s.h.typeText(typed);
            try s.h.frame();
        }
        if (o.keys) |sequence| {
            var keys = std.mem.splitScalar(u8, sequence, ',');
            while (keys.next()) |key_name| {
                const key = std.meta.stringToEnum(ui.HarnessKey, std.mem.trim(u8, key_name, " ")) orelse {
                    try c.err.print("Unknown key: {s}\n", .{key_name});
                    return error.UnknownKey;
                };
                try s.h.press(key);
                try s.h.frame();
            }
        }
        if (o.release) try s.h.release();
        if (o.time > 0) try s.h.run(o.time);
        return s;
    }

    /// 建好字体、画布、主题、界面和无头驱动（还没跑帧）
    fn setup(c: *Ctx, page: Page, o: Common) !*Scene {
        const gpa = c.gpa;
        const s = try gpa.create(Scene);
        errdefer gpa.destroy(s);
        s.gpa = gpa;
        s.scale = o.scale;
        s.fonts = try platform.systemFonts(gpa);
        errdefer s.fonts.deinit();
        s.library = .init(gpa, c.io);
        errdefer s.library.deinit();
        s.canvas = .init(gpa);
        errdefer s.canvas.deinit();
        s.simple = try .init(gpa, &s.library, &s.fonts, &s.canvas);
        errdefer s.simple.deinit();
        s.default_theme = .{};
        s.loaded = null;
        const scheme: ui.Scheme = if (o.dark) .dark else .light;
        var metrics = scheme.metrics();
        s.palette = scheme.palette();
        if (o.theme) |path| {
            const src = try std.Io.Dir.cwd().readFileAlloc(c.io, path, c.arena, .limited(4 << 20));
            var diag: core.jsonc.Diagnostic = .{};
            s.loaded = kit.LoadedTheme.parse(gpa, src, null, &diag) catch |e| {
                try c.err.print("{s}: {s}\n", .{ path, diag.message() });
                return e;
            };
            metrics = s.loaded.?.metrics;
            s.palette = s.loaded.?.palette;
        }
        metrics.scale = o.scale;
        s.u = .init(gpa, if (s.loaded) |l| &l.components else &s.default_theme, &kit.zh_cn);
        s.driver = .{ .pctx = .{ .ui = &s.u, .page = page }, .deny_copy = o.deny_copy };
        s.h = .init(&s.u, &s.driver, Driver.build, .{
            .width = o.width * o.scale,
            .height = o.height * o.scale,
            .metrics = metrics,
            .reduced_motion = o.reduced_motion,
            .text = if (o.fixed_text) ui.FixedText.backend else s.simple.backend(),
            .paint = .{ .canvas = &s.canvas, .palette = &s.palette },
        });
        return s;
    }

    fn destroy(s: *Scene) void {
        if (s.driver.clipboard) |copied| s.gpa.free(copied);
        panel.deinit(&s.driver.app, &s.driver.pctx);
        s.u.deinit();
        if (s.loaded) |l| l.destroy();
        s.simple.deinit();
        s.canvas.deinit();
        s.library.deinit();
        s.fonts.deinit();
        s.gpa.destroy(s);
    }

    fn uiCore(s: *Scene) *ui.Core {
        return s.h.core();
    }

    fn get(s: *Scene, c: *Ctx, q: []const u8) !@TypeOf(s.h.get(.{}) catch unreachable) {
        return s.h.get(try parseQuery(q)) catch {
            try c.err.print("没找到节点：{s}（zw ui tree 看有哪些）\n", .{q});
            return error.NodeNotFound;
        };
    }

    /// 组件.部件「文字」 x,y w×h [状态]
    fn writeIdentity(s: *Scene, w: *std.Io.Writer, i: usize) !void {
        const n = &s.uiCore().nodes.items[i];
        const b = s.h.arranged.?.boxes[i];
        try w.print("{s}.{s}", .{ n.component, n.part });
        if (n.text.len > 0) try w.print("「{s}」", .{n.text});
        if (n.vector != null) try w.writeAll(" 图标");
        try w.print("  {d},{d} {d}×{d}", .{ px(b.x, s.scale), px(b.y, s.scale), px(b.w, s.scale), px(b.h, s.scale) });
        inline for (.{ "hovered", "pressed", "focus_visible", "disabled", "selected", "open" }) |flag| {
            if (@field(n.flags, flag)) try w.print(" [{s}]", .{flag});
        }
    }

    /// 节点在给定交互状态下、按 CSS 计算样式的名字和写法换算出来的值（和 vue-tsx-pro 导出的对照用）
    fn computed(s: *Scene, a: std.mem.Allocator, i: usize, flags: ui.Flags) !std.array_hash_map.String([]const u8) {
        var out: std.array_hash_map.String([]const u8) = .empty;
        const nodes = s.uiCore().nodes.items;
        const n = &nodes[i];
        const arr = s.h.arranged.?;
        const m = &s.h.options.metrics;
        const look = n.props.lookFor(flags);
        const b = arr.boxes[i];
        const l = arr.layouts[i];
        const k = s.scale;
        const put = struct {
            fn f(o: *std.array_hash_map.String([]const u8), al: std.mem.Allocator, key: []const u8, comptime fmt: []const u8, v: anytype) !void {
                try o.put(al, key, try al.print(fmt, v));
            }
        }.f;
        try put(&out, a, "width", "{d}px", .{px(b.w, k)});
        try put(&out, a, "height", "{d}px", .{px(b.h, k)});
        inline for (.{ "top", "right", "bottom", "left" }) |side| {
            try put(&out, a, "padding-" ++ side, "{d}px", .{px(@field(l.padding, side), k)});
            try put(&out, a, "border-" ++ side ++ "-width", "{d}px", .{px(@field(l.border, side), k)});
        }
        const radii = ui.radiiOf(look, b, arr.font_px[i], m, arr.attach[i]);
        inline for (.{ .{ "top-left", "top_left" }, .{ "top-right", "top_right" }, .{ "bottom-left", "bottom_left" }, .{ "bottom-right", "bottom_right" } }) |corner| {
            try put(&out, a, "border-" ++ corner[0] ++ "-radius", "{d}px", .{px(@field(radii, corner[1]), k)});
        }
        try put(&out, a, "font-size", "{d}px", .{px(arr.font_px[i], k)});
        // 继承的字重、行高、字体：取排版算好的（和文字后端量、画用的是同一份）
        const ts = arr.text_style[i];
        try put(&out, a, "line-height", "{d}px", .{px(ts.size * ts.line_height, k)});
        try out.put(a, "font-family", if (ts.family == .mono) "mono" else "ui");
        try put(&out, a, "font-weight", "{d}", .{@as(u32, switch (ts.weight) {
            .light => 300,
            .unset, .regular => 400,
            .medium => 500,
            .semibold => 600,
            .bold => 700,
        })});
        try out.put(a, "color", try cssColor(a, s.palette.get(foreground(nodes, i, flags))));
        try out.put(a, "background-color", try cssColor(a, s.palette.get(look.background)));
        try out.put(a, "border-top-color", try cssColor(a, if (look.border.color == .unset) s.palette.get(foreground(nodes, i, flags)) else s.palette.get(look.border.color)));
        try put(&out, a, "opacity", "{d}", .{m.opacity.get(look.opacity)});
        const cursor: ui.Cursor = if (flags.disabled and (n.props.input.cursor != .unset or n.props.input.focusable == .on)) .not_allowed else n.props.input.cursor;
        try out.put(a, "cursor", switch (cursor) {
            .unset => "auto",
            .default => "default",
            .pointer => "pointer",
            .text => "text",
            .grab => "grab",
            .grabbing => "grabbing",
            .resize_x => "ew-resize",
            .resize_y => "ns-resize",
            .resize_nwse => "nwse-resize",
            .resize_nesw => "nesw-resize",
            .copy => "copy",
            .not_allowed => "not-allowed",
            .busy => "wait",
            .crosshair => "crosshair",
            .help => "help",
            .move => "move",
        });
        try put(&out, a, "column-gap", "{d}px", .{px(m.space_em.get(n.props.layout.gap) * arr.font_px[i], k)});
        try out.put(a, "white-space", if (inherited(nodes, i, "wrap") == .off) "nowrap" else "normal");
        try out.put(a, "text-decoration-line", switch (look.decoration) {
            .underline, .dotted => "underline",
            .strikethrough => "line-through",
            else => "none",
        });
        if (look.ring != .unset) {
            try out.put(a, "outline-style", "solid");
            try put(&out, a, "outline-width", "{d}px", .{m.focus_ring_width});
            try put(&out, a, "outline-offset", "{d}px", .{m.focus_ring_offset});
            try out.put(a, "outline-color", try cssColor(a, s.palette.get(look.ring)));
        } else try out.put(a, "outline-style", "none");
        const mo = n.props.motion;
        if (mo.transition == .colors or mo.transition == .all) {
            const d: f32 = switch (mo.duration) {
                .unset, .instant => 0,
                .fast => 0.12,
                .normal => 0.2,
                .slow => 0.3,
            };
            try put(&out, a, "transition-duration", "{d}s", .{d});
        }
        return out;
    }
};

/// 文字色：沿祖先找这一帧显示的第一个写了的（同 CSS color 的继承）；都没写是正文色
fn foreground(nodes: []const ui.Node, i: usize, flags: ui.Flags) ui.Color {
    var j = i;
    var f = flags;
    while (true) {
        const c = nodes[j].props.lookFor(f).foreground;
        if (c != .unset) return c;
        if (nodes[j].parent == std.math.maxInt(u32)) return .text;
        j = nodes[j].parent;
        f = nodes[j].flags;
    }
}

fn inherited(nodes: []const ui.Node, i: usize, comptime field: []const u8) @FieldType(@FieldType(ui.Div, "text"), field) {
    var j = i;
    while (true) {
        const v = @field(nodes[j].props.text, field);
        if (v != .unset) return v;
        if (nodes[j].parent == std.math.maxInt(u32)) return .unset;
        j = nodes[j].parent;
    }
}

fn cssColor(a: std.mem.Allocator, c: ui.Rgba) ![]const u8 {
    const r = c >> 24;
    const g = (c >> 16) & 0xFF;
    const b = (c >> 8) & 0xFF;
    const al = c & 0xFF;
    if (al == 255) return a.print("rgb({d}, {d}, {d})", .{ r, g, b });
    return a.print("rgba({d}, {d}, {d}, {d})", .{ r, g, b, @round(@as(f32, @floatFromInt(al)) / 255 * 100) / 100 });
}

/// 物理像素 → 逻辑像素（保留一位小数）
fn px(v: f32, scale: f32) f32 {
    return @round(v / scale * 10) / 10;
}

fn parseQuery(s: []const u8) !ui.Query {
    var q: ui.Query = .{};
    var rest = s;
    if (std.mem.findScalarLast(u8, rest, '#')) |h| {
        if (std.fmt.parseInt(usize, rest[h + 1 ..], 10)) |nth| {
            q.nth = nth;
            rest = rest[0..h];
        } else |_| {}
    }
    if (std.mem.findScalar(u8, rest, ':')) |colon| {
        q.text = rest[colon + 1 ..];
        rest = rest[0..colon];
    }
    if (std.mem.findScalar(u8, rest, '.')) |dot| {
        if (dot + 1 < rest.len) q.part = rest[dot + 1 ..];
        rest = rest[0..dot];
    }
    if (rest.len > 0) q.component = rest;
    return q;
}

// ───────────── 对照的比较 ─────────────

fn cssEqual(key: []const u8, theirs: []const u8, ours: []const u8) bool {
    if (std.mem.find(u8, key, "color") != null) return colorClose(theirs, ours);
    if (std.mem.endsWith(u8, theirs, "px") or (std.mem.endsWith(u8, theirs, "s") and std.mem.startsWith(u8, key, "transition"))) {
        // 多个值的（transition-duration: 0.12s, 0.12s）只比第一个
        const first = theirs[0 .. std.mem.findScalar(u8, theirs, ',') orelse theirs.len];
        return numberClose(first, ours);
    }
    if (std.mem.eql(u8, key, "opacity") or std.mem.eql(u8, key, "font-weight")) return numberClose(theirs, ours);
    return std.mem.eql(u8, theirs, ours);
}

fn number(s: []const u8) ?f64 {
    var t = std.mem.trim(u8, s, " ");
    inline for (.{ "px", "s" }) |unit| if (std.mem.endsWith(u8, t, unit)) {
        t = t[0 .. t.len - unit.len];
    };
    return std.fmt.parseFloat(f64, t) catch null;
}

fn numberClose(a: []const u8, b: []const u8) bool {
    const x = number(a) orelse return false;
    const y = number(b) orelse return false;
    return @abs(x - y) <= 0.5 + 1e-6 or (@abs(x) < 10 and @abs(x - y) < 0.01);
}

fn colorClose(a: []const u8, b: []const u8) bool {
    const x = parseColor(a) orelse return std.mem.eql(u8, a, b);
    const y = parseColor(b) orelse return false;
    // 全透明的颜色不论 RGB 都一样
    if (x[3] == 0 and y[3] == 0) return true;
    for (0..3) |i| if (@abs(x[i] - y[i]) > 1.01) return false;
    return @abs(x[3] - y[3]) < 0.02;
}

fn parseColor(s: []const u8) ?[4]f64 {
    const open = std.mem.findScalar(u8, s, '(') orelse return null;
    const close = std.mem.findScalarLast(u8, s, ')') orelse return null;
    var out: [4]f64 = .{ 0, 0, 0, 1 };
    var it = std.mem.splitScalar(u8, s[open + 1 .. close], ',');
    var k: usize = 0;
    while (it.next()) |part| : (k += 1) {
        if (k >= 4) return null;
        out[k] = std.fmt.parseFloat(f64, std.mem.trim(u8, part, " ")) catch return null;
    }
    return if (k >= 3) out else null;
}

// ───────────── 属性的差异（和默认值不同的字段） ─────────────

fn diff(w: *std.Io.Writer, comptime prefix: []const u8, v: anytype, d: @TypeOf(v)) !void {
    const T = @TypeOf(v);
    switch (@typeInfo(T)) {
        .@"struct" => |info| inline for (info.field_names) |f| {
            const p = if (prefix.len == 0) f else prefix ++ "." ++ f;
            try diff(w, p, @field(v, f), @field(d, f));
        },
        .@"enum" => if (v != d) {
            if (std.enums.tagName(T, v)) |tag| try w.print("{s}={s} ", .{ prefix, tag }) else try w.print("{s}={d} ", .{ prefix, @backingInt(v) });
        },
        .optional => if (v) |x| {
            const P = @TypeOf(x);
            // 字段都有默认值的结构（渐变、光层）按字段展开：{any} 的空格会被当成属性之间的分隔
            if (P == []const u8) try w.print("{s}=「{s}」 ", .{ prefix, x }) else if (comptime allDefaults(P)) try diff(w, prefix, x, P{}) else try w.print("{s}={any} ", .{ prefix, x });
        },
        .bool, .int, .float => if (v != d) try w.print("{s}={any} ", .{ prefix, v }),
        else => {},
    }
}

fn allDefaults(comptime T: type) bool {
    if (@typeInfo(T) != .@"struct") return false;
    const info = @typeInfo(T).@"struct";
    inline for (info.field_types, info.field_attrs) |FT, attrs| if (attrs.defaultValue(FT) == null) return false;
    return true;
}

test "查询：组件.部件:文字#第几个" {
    const q = try parseQuery("button.label:保存#2");
    try std.testing.expectEqualStrings("button", q.component.?);
    try std.testing.expectEqualStrings("label", q.part.?);
    try std.testing.expectEqualStrings("保存", q.text.?);
    try std.testing.expectEqual(@as(usize, 2), q.nth);
    const r = try parseQuery(".spinner_icon");
    try std.testing.expect(r.component == null);
    try std.testing.expectEqualStrings("spinner_icon", r.part.?);
}

test "对照：颜色每通道差 1 以内、透明色一律相等、像素差 0.5 以内、多个时长只比第一个" {
    try std.testing.expect(cssEqual("background-color", "rgb(62, 99, 221)", "rgb(62, 100, 221)"));
    try std.testing.expect(!cssEqual("background-color", "rgb(62, 99, 221)", "rgb(70, 99, 221)"));
    try std.testing.expect(cssEqual("border-top-color", "rgba(0, 0, 0, 0)", "rgba(255, 255, 255, 0)"));
    try std.testing.expect(cssEqual("padding-top", "3.5px", "3.5px"));
    try std.testing.expect(cssEqual("width", "79.4px", "79px"));
    try std.testing.expect(cssEqual("transition-duration", "0.12s, 0.12s, 0.12s", "0.12s"));
    try std.testing.expect(!cssEqual("cursor", "pointer", "default"));
}
