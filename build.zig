//! 构建脚本。开发构建用自带后端（增量编译要它），发布构建走 LLVM；开发时用 `zig build <步骤> -fincremental --watch`，
//! 不走安装步骤（Windows 上安装步骤复制 exe 很慢，见 docs/environment.md）。
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const self_hosted = optimize == .debug;
    const test_step = b.step("test", "跑全部测试");

    // ─── 原型：组件写法（prototypes/ui-sketch），对应的正式模块做完后删 ───
    const sketch_root = "prototypes/ui-sketch/src/";
    const sketch = b.addExecutable(.{
        .name = "ui-sketch",
        .root_module = b.createModule(.{ .root_source_file = b.path(sketch_root ++ "main.zig"), .target = target, .optimize = optimize }),
        .use_llvm = !self_hosted,
        .use_lld = !self_hosted,
    });
    b.step("run-sketch", "运行组件原型的演示").dependOn(&b.addRunArtifact(sketch).step);

    const sketch_bench = b.addExecutable(.{
        .name = "ui-sketch-bench",
        .root_module = b.createModule(.{ .root_source_file = b.path(sketch_root ++ "bench.zig"), .target = target, .optimize = optimize }),
        .use_llvm = !self_hosted,
        .use_lld = !self_hosted,
    });
    b.step("bench-sketch", "组件原型的构建阶段基准（加 -Doptimize=fast）").dependOn(&b.addRunArtifact(sketch_bench).step);

    const sketch_tests = b.addTest(.{
        .root_module = b.createModule(.{ .root_source_file = b.path(sketch_root ++ "main.zig"), .target = target, .optimize = optimize }),
        .use_llvm = !self_hosted,
        .use_lld = !self_hosted,
    });
    test_step.dependOn(&b.addRunArtifact(sketch_tests).step);

    // ─── 原型：SIMD 和 ECS 存储的实测（prototypes/simd-ecs） ───
    const ecs = b.addExecutable(.{
        .name = "simd-ecs",
        .root_module = b.createModule(.{ .root_source_file = b.path("prototypes/simd-ecs/main.zig"), .target = target, .optimize = optimize }),
        .use_llvm = !self_hosted,
        .use_lld = !self_hosted,
    });
    b.step("bench-ecs", "SIMD 和 ECS 存储的实测（加 -Doptimize=fast -Dcpu=x86_64_v3）").dependOn(&b.addRunArtifact(ecs).step);
}
