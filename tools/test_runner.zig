//! 测试程序的入口（替换 Zig 自带的 test runner，build.zig 的 testOf 用它）。
//! 移植自 Zig 0.17.1 lib/compiler/test_runner.zig（MIT，Copyright (c) Zig contributors），和上游不同（自己定的）：
//! - 终端模式（直接运行测试程序，不带 --listen=-）按 `--test-filter=<名字里的一段>` 在**运行时**挑测试（可以给多个，满足一个就跑）。
//!   上游的过滤只在编译期（`zig build -Dtest-filter=…` 编进程序），换一次过滤就要重编；mat check 让常驻构建只编译
//!   `build-test-<包>`（不带过滤、带全部测试），换过滤时直接带参数再跑一次这个程序，不用重编；
//! - 终端模式只打印失败、跳过、泄漏和慢（超过 3 秒）的测试，最后一行是 `zw-tests: …` 摘要（mat 读它）；
//! - 不支持模糊测试（`zig build --fuzz`）：这个仓库没有模糊测试，`std.testing.fuzz` 只跑给定的语料。
//! 和 zig build 通信的服务模式（`--listen=-`，`zig build test-xxx` 用）照上游。
const builtin = @import("builtin");
const std = @import("std");
const Io = std.Io;
const testing = std.testing;

comptime {
    if (builtin.fuzz) @compileError("tools/test_runner.zig 不支持模糊测试");
}

pub const std_options: std.Options = .{
    .logFn = log,
};

var log_err_count: usize = 0;
var fba: std.heap.FixedBufferAllocator = .init(&fba_buffer);
var fba_buffer: [64 * 1024]u8 = undefined;
var stdin_buffer: [4096]u8 = undefined;
var stdout_buffer: [4096]u8 = undefined;
var stdin_reader: Io.File.Reader = undefined;
var stdout_writer: Io.File.Writer = undefined;
const runner_io: Io = Io.Threaded.global_single_threaded.io();

/// 慢测试的门槛（终端模式里报出来）
const slow_ns = 3 * std.time.ns_per_s;

pub fn main(init: std.process.Init.Minimal) void {
    const args = init.args.toSlice(fba.allocator()) catch |err| std.debug.panic("unable to parse command line args: {t}", .{err});
    var listen = false;
    var filters: std.ArrayList([]const u8) = .empty;
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--listen=-")) {
            listen = true;
        } else if (std.mem.startsWith(u8, arg, "--seed=")) {
            testing.random_seed = std.fmt.parseUnsigned(u32, arg["--seed=".len..], 0) catch @panic("unable to parse --seed command line argument");
        } else if (std.mem.startsWith(u8, arg, "--test-filter=")) {
            filters.append(fba.allocator(), arg["--test-filter=".len..]) catch @panic("too many --test-filter arguments");
        } else if (std.mem.startsWith(u8, arg, "--cache-dir")) {
            // 只有模糊测试用
        } else std.debug.panic("unrecognized command line argument: {s}", .{arg});
    }
    if (listen) {
        mainServer(init) catch |err| std.debug.panic("internal test runner failure: {t}", .{err});
    } else mainTerminal(init, filters.items);
}

/// 每个测试开始前：新的检查泄漏的分配器和 Io
fn beginTest(init: std.process.Init.Minimal) void {
    testing.allocator_instance = .init(std.heap.page_allocator, .{ .canary = 0xc3a701ba, .check_write_after_free = true });
    testing.io_instance = .init(testing.allocator, .{ .argv0 = .init(init.args), .environ = init.environ });
    testing.environ = init.environ;
    log_err_count = 0;
}

/// 测试结束：返回泄漏数
fn endTest() usize {
    testing.io_instance.deinit();
    return testing.allocator_instance.deinit();
}

fn mainServer(init: std.process.Init.Minimal) !void {
    stdin_reader = .initStreaming(.stdin(), runner_io, &stdin_buffer);
    stdout_writer = .initStreaming(.stdout(), runner_io, &stdout_buffer);
    var server: std.zig.Server = .{ .in = &stdin_reader.interface, .out = &stdout_writer.interface };
    try server.serveStringMessage(.zig_version, builtin.zig_version_string);
    while (true) {
        const hdr = try server.receiveMessage();
        switch (hdr.tag) {
            .exit => return std.process.exit(0),
            .query_test_metadata => {
                var sa: std.heap.SafeAllocator = .init(std.heap.page_allocator, .{});
                defer if (sa.deinit() != 0) @panic("internal test runner memory leak");
                const gpa = sa.allocator();
                var string_bytes: std.ArrayList(u8) = .empty;
                defer string_bytes.deinit(gpa);
                try string_bytes.append(gpa, 0); // 0 留给 null
                const test_fns = builtin.test_functions;
                const names = try gpa.alloc(u32, test_fns.len);
                defer gpa.free(names);
                const expected_panic_msgs = try gpa.alloc(u32, test_fns.len);
                defer gpa.free(expected_panic_msgs);
                for (test_fns, names, expected_panic_msgs) |test_fn, *name, *expected| {
                    name.* = @intCast(string_bytes.items.len);
                    try string_bytes.ensureUnusedCapacity(gpa, test_fn.name.len + 1);
                    string_bytes.appendSliceAssumeCapacity(test_fn.name);
                    string_bytes.appendAssumeCapacity(0);
                    expected.* = 0;
                }
                try server.serveTestMetadata(.{ .names = names, .expected_panic_msgs = expected_panic_msgs, .string_bytes = string_bytes.items });
            },
            .run_test => {
                beginTest(init);
                const index = try server.receiveBody_u32();
                const test_fn = builtin.test_functions[index];
                try server.serveStringMessage(.test_started, &.{});
                const TestResults = std.zig.Server.Message.TestResults;
                const status: TestResults.Status = if (test_fn.func()) |_| .pass else |err| switch (err) {
                    error.SkipZigTest => .skip,
                    else => s: {
                        if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
                        break :s .fail;
                    },
                };
                const leaks = endTest();
                try server.serveTestResults(.{ .index = index, .flags = .{
                    .status = status,
                    .fuzz = false,
                    .log_err_count = std.math.lossyCast(@FieldType(TestResults.Flags, "log_err_count"), log_err_count),
                    .leak_count = std.math.lossyCast(@FieldType(TestResults.Flags, "leak_count"), leaks),
                } });
            },
            else => {
                std.debug.print("unsupported message: {x}\n", .{@backingInt(hdr.tag)});
                std.process.exit(1);
            },
        }
    }
}

fn matches(name: []const u8, filters: []const []const u8) bool {
    if (filters.len == 0) return true;
    for (filters) |f| if (std.mem.find(u8, name, f) != null) return true;
    return false;
}

fn mainTerminal(init: std.process.Init.Minimal, filters: []const []const u8) void {
    var passed: usize = 0;
    var skipped: usize = 0;
    var failed: usize = 0;
    var leaked: usize = 0;
    var logged: usize = 0;
    var matched: usize = 0;
    const t0 = Io.Clock.awake.now(runner_io);
    for (builtin.test_functions) |test_fn| {
        if (!matches(test_fn.name, filters)) continue;
        matched += 1;
        beginTest(init);
        testing.log_level = .warn;
        const start = Io.Clock.awake.now(runner_io);
        const result = test_fn.func();
        const ns = start.durationTo(Io.Clock.awake.now(runner_io)).nanoseconds;
        if (result) |_| {
            passed += 1;
        } else |err| switch (err) {
            error.SkipZigTest => {
                skipped += 1;
                std.debug.print("SKIP {s}\n", .{test_fn.name});
            },
            else => {
                failed += 1;
                std.debug.print("FAIL {s}（{t}）\n", .{ test_fn.name, err });
                if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
            },
        }
        if (log_err_count != 0) {
            logged += 1;
            std.debug.print("LOGGED-ERRORS {s}（{d} 条 error 日志）\n", .{ test_fn.name, log_err_count });
        }
        if (endTest() != 0) {
            leaked += 1;
            std.debug.print("LEAK {s}\n", .{test_fn.name});
        }
        if (ns > slow_ns) std.debug.print("SLOW {s}（{d:.1} s）\n", .{ test_fn.name, @as(f64, @floatFromInt(ns)) / std.time.ns_per_s });
    }
    const total_ms = @divTrunc(t0.durationTo(Io.Clock.awake.now(runner_io)).nanoseconds, std.time.ns_per_ms);
    std.debug.print("zw-tests: {d} passed; {d} skipped; {d} failed; {d} leaked; {d} logged errors; {d} matched of {d}; {d} ms\n", .{ passed, skipped, failed, leaked, logged, matched, builtin.test_functions.len, total_ms });
    if (failed != 0 or leaked != 0 or logged != 0) std.process.exit(1);
}

pub fn log(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    if (@backingInt(level) <= @backingInt(std.log.Level.err)) log_err_count +|= 1;
    if (@backingInt(level) <= @backingInt(testing.log_level)) {
        std.debug.print("[" ++ @tagName(scope) ++ "] (" ++ @tagName(level) ++ "): " ++ format ++ "\n", args);
    }
}

/// std.testing.fuzz 调到这里：不做模糊测试，只跑给定的语料和一个空输入
pub fn fuzz(
    context: anytype,
    comptime testOne: fn (context: @TypeOf(context), *testing.Smith) anyerror!void,
    options: testing.FuzzInputOptions,
) anyerror!void {
    for (options.corpus) |input| {
        var smith: testing.Smith = .{ .in = input };
        try testOne(context, &smith);
    }
    var smith: testing.Smith = .{ .in = "" };
    try testOne(context, &smith);
}
