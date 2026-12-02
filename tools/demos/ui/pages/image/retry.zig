//! 加载中、失败与成功的图片保持相同尺寸。重试进入加载态，再交给解码器。
const kit = @import("kit");
const pictures = @import("root.zig");
pub const source = @embedFile("retry.zig");

pub fn demo(g: *kit.Gui) void {
    const ready = g.state(pictures.Drawing, g.core.scopeId(1), .{});
    if (ready.source() == .loading) ready.load(g.core.gpa, pictures.bracket);
    const missing = g.state(pictures.Drawing, g.core.scopeId(2), .{});
    const retry_at = g.state(?f64, g.core.scopeId(3), null);
    if (missing.source() == .loading) {
        if (retry_at.*) |when| {
            if (g.input().time >= when) {
                missing.load(g.core.gpa, pictures.plate);
                retry_at.* = null;
            } else g.core.wakeAt(when);
        } else missing.load(g.core.gpa, pictures.plate[0..8]);
    }
    const row = g.flex(.{ .layout = .{ .wrap = .on, .gap = .md } });
    defer row.end();
    const opts: kit.image.Props = .{ .raw = .{ .width_px = 180, .height_px = 135 } };
    _ = g.key(1).image(ready.source(), "显示器支架", opts);
    _ = g.key(2).image(.loading, "正在等待图纸", opts);
    if (g.key(3).image(missing.source(), "检修口盖板", opts)) {
        missing.failed = false;
        retry_at.* = g.input().time + 0.3;
        g.core.wakeAt(retry_at.*.?);
    }
}
