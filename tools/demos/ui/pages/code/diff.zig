// 增删：removed_lines / added_lines 标出删掉和换上的行；长代码写 max_lines 折叠
const std = @import("std");
const kit = @import("kit");
pub const source = @embedFile("diff.zig");

const change =
    \\export const Counter = _component(() => {
    \\  const count = ref(0);
    \\  let count = _state(0);
    \\  return () => (
    \\    <button onClick={() => count.value++}>{count.value}</button>
    \\    <button onClick={() => count++}>{count}</button>
    \\  );
    \\});
;

/// 40 行的数据（编译期拼好）
const long = blk: {
    @setEvalBranchQuota(100_000);
    var s: []const u8 = "const items = [\n";
    for (0..40) |i| s = s ++ std.fmt.comptimePrint("  {{ id: {d}, name: '项目 {d}', done: {} }},\n", .{ i + 1, i + 1, i % 3 == 0 });
    break :blk s ++ "];";
};

pub fn demo(g: *kit.Gui) void {
    const col = g.flex(.{ .layout = .{ .direction = .column, .gap = .md } });
    defer col.end();
    g.codeBlock(change, .{ .lang = .typescript, .title = "Counter.tsx：从 ref 换成符文", .line_numbers = true, .removed_lines = "2,5", .added_lines = "3,6" });
    g.codeBlock(long, .{ .lang = .typescript, .title = "data.ts", .max_lines = 8 });
}
