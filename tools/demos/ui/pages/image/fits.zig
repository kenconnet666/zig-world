//! 同一张图的五种放法，所有缩略图共用一次解码和一次纹理上传。
const ui = @import("ui");
const kit = @import("kit");
const pictures = @import("root.zig");
pub const source = @embedFile("fits.zig");

pub fn demo(g: *kit.Gui) void {
    const pic = g.state(pictures.Drawing, g.core.scopeId(0), .{});
    if (pic.source() == .loading) pic.load(g.core.gpa, pictures.bracket);
    const row = g.flex(.{ .layout = .{ .wrap = .on, .gap = .lg } });
    defer row.end();
    for ([_]ui.ImageFit{ .cover, .contain, .fill, .none, .scale_down }) |fit| {
        const col = g.key(@backingInt(fit)).flex(.{ .layout = .{ .direction = .column, .gap = .xs, .align_items = .center } });
        defer col.end();
        _ = g.image(pic.source(), g.fmt("显示器支架（{s}）", .{@tagName(fit)}), .{ .fit = fit, .raw = .{ .width_px = 140, .height_px = 140 } });
        _ = g.small(@tagName(fit), .{ .tone = .muted });
    }
}
