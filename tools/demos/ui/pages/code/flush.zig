// 嵌在已有外框的容器里：flush 去掉代码块自己的边框、圆角和底色，几段代码共用一个外框
const kit = @import("kit");
pub const source = @embedFile("flush.zig");

const query =
    \\db.queryable(User)
    \\  .where((u) => u.age.ge(18))
    \\  .toList();
;

pub fn demo(g: *kit.Gui) void {
    var card = g.card(.{ .variant = .outline, .padding = .none });
    defer card.end();
    g.codeBlock(query, .{ .flush = true, .title = "TypeScript", .lang = .typescript });
    _ = g.separator(.{});
    g.codeBlock("SELECT * FROM t_user WHERE age >= $1;", .{ .flush = true, .title = "SQL" });
}
