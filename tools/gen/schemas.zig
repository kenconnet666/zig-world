//! 从类型生成资源文件的 JSON Schema（编辑器里补全、悬停看说明、写错标红）：`zig build gen-schemas`。
//! 类型改了（加了组件、档位、参数）重新跑一遍，生成的文件提交进仓库。
const std = @import("std");
const kit = @import("kit");
const mech = @import("mech");

const outputs = .{
    .{ "docs/theme.schema.json", kit.theme_file.writeSchema },
    .{ "docs/mech.schema.json", mech.document.writeSchema },
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var out: std.Io.Writer.Allocating = .init(init.gpa);
    defer out.deinit();
    inline for (outputs) |o| {
        out.clearRetainingCapacity();
        try o[1](&out.writer);
        try out.writer.writeByte('\n');
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = o[0], .data = out.written() });
        std.debug.print("{s}: {d} bytes\n", .{ o[0], out.written().len });
    }
}
