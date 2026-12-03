// 一段 8 秒的过场：方块的位置有三个关键帧（拖着改时刻，按帧吸附），镜头轨道是切换点，字幕轨道是几段字。
// 播放按钮让播放头走起来；拖时间尺或空白处定位，← → 一帧、Shift 一秒；选中关键帧时 Alt + ← → 挪它
const kit = @import("kit");
pub const source = @embedFile("cutscene.zig");

const TT = kit.track_timeline;
const duration = 8;
const track_names = [_][]const u8{ "position", "camera", "subtitle" };
const item_names = [_][]const u8{ "k0", "k1", "k2", "wide", "close", "s1", "s2" };

const State = struct {
    time: f64 = 0,
    playing: bool = false,
    last: f64 = 0,
    selected: ?TT.Selection = null,
    keys: [3]TT.Item = .{ .{ .key = .{ .id = 0, .time = 0 } }, .{ .key = .{ .id = 1, .time = 3 } }, .{ .key = .{ .id = 2, .time = 6.5 } } },
};

const camera = [_]TT.Item{ .{ .marker = .{ .id = 3, .time = 0, .label = "全景" } }, .{ .marker = .{ .id = 4, .time = 4, .label = "近景" } } };
const subtitles = [_]TT.Item{ .{ .clip = .{ .id = 5, .start = 0.5, .end = 3, .label = "天快黑了" } }, .{ .clip = .{ .id = 6, .start = 4.5, .end = 7.5, .label = "回营地吧" } } };

pub fn demo(g: *kit.Gui) void {
    const s = g.state(State, g.core.scopeId(0), .{});
    const now = g.input().time;
    if (s.playing) {
        s.time = @min(duration, s.time + (now - s.last));
        s.last = now;
        if (s.time >= duration) s.playing = false else g.core.wakeAt(now + 1.0 / 60.0);
    }
    const tracks = [_]TT.Track{
        .{ .id = 0, .label = "方块 · 位置", .items = &s.keys },
        .{ .id = 1, .label = "镜头", .items = &camera },
        .{ .id = 2, .label = "字幕", .items = &subtitles },
    };
    const card = g.card(.{ .padding = .none, .variant = .outline });
    defer card.end();
    {
        const tb = g.toolbar("过场", .{ .docked = .top });
        defer tb.end();
        if (g.iconButton(if (s.playing) "暂停" else "播放", if (s.playing) &kit.lucide.pause else &kit.lucide.play, .{ .size = .sm, .variant = .ghost }).clicked) {
            s.playing = !s.playing;
            if (s.playing and s.time >= duration) s.time = 0;
            s.last = now;
            g.core.wakeAt(now);
        }
        _ = g.small(g.fmt("{d:.2} / {d:.2} s", .{ s.time, @as(f64, duration) }), .{ .tone = .muted, .text = .{ .tabular = .on } });
        g.flex(.{ .layout = .{ .grow = .on } }).end();
        const status = if (s.selected) |sel| if (sel.item) |it| g.fmt("选中 {s} · {s}", .{ track_names[sel.track], item_names[it] }) else g.fmt("选中轨道 {s}", .{track_names[sel.track]}) else "没有选中";
        _ = g.small(status, .{ .tone = .muted });
    }
    var tl = g.trackTimeline("过场的轨道", &tracks, &s.time, &s.selected, .{ .duration = duration, .frame_rate = 24 });
    defer tl.end();
    if (tl.moved) |mv| s.keys[mv.item].key.time = mv.time;
}
