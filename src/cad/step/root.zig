//! STEP（ISO 10303-21）读写：`write.zig` 把实体写成 AP214 的文件，`read.zig` 读回来（`part21.zig` 是交换文件的分词和解析）。
const write_mod = @import("write.zig");
pub const Body = write_mod.Body;
pub const Options = write_mod.Options;
pub const write = write_mod.write;

test {
    _ = write_mod;
}
