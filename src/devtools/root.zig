//! devtools：开发工具的底层库（不碰界面），IDE 插件（LSP、DAP、Git、Zig）和 agent（mat）共用；用户 2026-12-05 定整理时合成一个包，
//! 插件目录只留插件（docs/plan.md §3.2）。
//! - rpc：子进程 + `Content-Length` 分帧的消息传输，继承的环境变量；
//! - term：伪终端（ConPTY）+ 屏幕模拟 + 按键；
//! - toolchain：Zig 工具链的封装（找 zig / zls、编译器诊断、后台构建、构建图、调试构建、PDB 修补）。
pub const rpc = @import("rpc.zig");
pub const term = @import("term/root.zig");
pub const toolchain = @import("toolchain/root.zig");

test {
    _ = rpc;
    _ = term;
    _ = toolchain;
}
