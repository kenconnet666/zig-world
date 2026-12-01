// 按真实布局拼骨架：文章（配图、标题、段落）、消息列表（头像加两行文字）、看板、表单；自上而下依次扫过
const std = @import("std");
const ui = @import("ui");
const kit = @import("kit");
pub const source = @embedFile("layouts.zig");

const stagger = kit.skeleton.stagger;
const messages = [_][2][]const u8{
    .{ "林小满", "周五的评审材料我放到共享盘了，你看下第三页的数据。" },
    .{ "陈一舟", "收到，下午三点前给你反馈。" },
    .{ "王若曦", "接口文档更新了分页参数，前端记得同步。" },
};
const fields = [_][]const u8{ "姓名", "邮箱", "部门" };

const State = struct {
    loading: bool = true,
    inputs: [3]std.ArrayList(u8) = @splat(.empty),
    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        for (&s.inputs) |*b| b.deinit(gpa);
    }
};

fn column(g: *kit.Gui, gap: ui.Space) ui.Scope(kit.flex) {
    return g.flex(.{ .layout = .{ .direction = .column, .gap = gap } });
}

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const col = column(g, .md);
    defer col.end();
    _ = g.switch_("加载中", &s.loading, .{});
    const grid = g.grid(.{ .layout = .{ .gap = .md, .align_items = .start }, .raw = .{ .min_item_em = 16 }, .a11y = .{ .busy = if (s.loading) .on else .unset } });
    defer grid.end();
    // 文章：配图、标题、段落
    {
        var card = g.card(.{});
        defer card.end();
        const c = column(g, .md);
        defer c.end();
        if (s.loading) {
            g.skeleton(.{ .shape = .image });
            g.skeleton(.{ .shape = .heading, .delay = stagger, .raw = .{ .width_pct = 70 } });
            g.skeletonText(.{ .lines = 3, .delay = 2 * stagger });
        } else {
            // 配图的位置（还没有 Image 组件）
            _ = g.flex(.{ .layout = .{ .width = .fill, .aspect = .video }, .look = .{ .background = .accent_soft, .radius = .{ .all = .md } } });
            _ = g.heading(4, "设计系统的第一年", .{});
            g.prose("从十几个按钮样式收敛到一套 tokens，我们踩过的坑和留下的约定：命名、档位、主题与文档。", .{ .tone = .muted });
        }
    }
    // 消息列表：头像加两行文字，一条消息一档
    {
        var card = g.card(.{});
        defer card.end();
        const c = column(g, .lg);
        defer c.end();
        for (messages, 0..) |msg, i| {
            _ = g.key(i);
            const row = g.flex(.{ .layout = .{ .gap = .md, .align_items = .center } });
            defer row.end();
            const d = @as(f32, @floatFromInt(i)) * stagger;
            if (s.loading) {
                g.skeleton(.{ .shape = .circle, .delay = d });
                const lines = g.flex(.{ .layout = .{ .direction = .column, .gap = .sm, .grow = .on } });
                defer lines.end();
                g.skeleton(.{ .shape = .text, .delay = d, .layout = .{ .width = .unset }, .raw = .{ .width_pct = 35 } });
                g.skeleton(.{ .shape = .text, .delay = d + stagger / 2 });
            } else {
                _ = g.avatar(msg[0], .{});
                const lines = g.flex(.{ .layout = .{ .direction = .column, .min_width = .none } });
                defer lines.end();
                _ = g.text(msg[0], .{ .weight = .semibold });
                _ = g.small(msg[1], .{ .tone = .muted, .text = .{ .wrap = .off }, .layout = .{ .overflow = .clip } });
            }
        }
    }
    // 看板：包着内容的骨架（对面是 Stat、Card 自带的 loading）
    {
        const c = column(g, .md);
        defer c.end();
        {
            var card = g.card(.{});
            defer card.end();
            const v = column(g, .xs);
            defer v.end();
            {
                const sk = g.skeletonScope(s.loading, .{});
                defer sk.end();
                _ = g.text("本月营收", .{ .size = .sm, .tone = .muted });
            }
            const sk = g.skeletonScope(s.loading, .{ .delay = stagger });
            defer sk.end();
            _ = g.text("128.6 万元", .{ .size = .xxl, .weight = .semibold });
        }
        var card = g.card(.{ .title = "本周摘要" });
        defer card.end();
        const sk = g.skeletonScope(s.loading, .{});
        defer sk.end();
        g.prose("新签客户 12 家，续约率 94%，两笔大单进入法务审核。", .{ .tone = .muted });
    }
    // 表单：标签加输入框，一个字段一档
    var card = g.card(.{});
    defer card.end();
    const c = column(g, .lg);
    defer c.end();
    for (fields, 0..) |label, i| {
        _ = g.key(i);
        const f = column(g, .sm);
        defer f.end();
        const d = @as(f32, @floatFromInt(i)) * stagger;
        if (s.loading) {
            g.skeleton(.{ .delay = d, .raw = .{ .width_em = 4, .height_em = 0.875 } });
            g.skeleton(.{ .delay = d + stagger / 2, .layout = .{ .width = .fill, .height = .control }, .look = .{ .radius = .{ .all = .md } } });
        } else {
            _ = g.small(label, .{});
            _ = g.textField(label, &s.inputs[i], .{});
        }
    }
    if (s.loading) g.skeleton(.{ .shape = .button, .delay = 3 * stagger }) else _ = g.button("保存", .{ .layout = .{ .align_self = .start } });
}
