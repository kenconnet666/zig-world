//! 端口和进程（同 Rust 版 mat 的 shell/procs.rs）：谁在监听哪个端口（进程号、名字、命令行），按进程树结束进程。
//! 起因：开发服务器的子进程（vite）在父进程（pnpm）被停掉后还占着端口，下次启动报“端口被占用”。
const std = @import("std");
const Allocator = std.mem.Allocator;
const tool = @import("../tool.zig");
const pwsh = @import("pwsh.zig");

extern "kernel32" fn GetProcessId(process: std.os.windows.HANDLE) callconv(.winapi) u32;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;

/// 子进程的进程号（std.process.Child.id 在 Windows 上是句柄）
pub fn pidOf(child: *const std.process.Child) ?u32 {
    const h = child.id orelse return null;
    const pid = GetProcessId(h);
    return if (pid == 0) null else pid;
}

/// 结束进程和它的子进程（taskkill /T /F）
pub fn killTree(gpa: Allocator, io: std.Io, pid: u32) void {
    var buf: [16]u8 = undefined;
    const s = std.mem.print(&buf, "{d}", .{pid}) catch return;
    const r = std.process.run(gpa, io, .{ .argv = &.{ "taskkill", "/PID", s, "/T", "/F" } }) catch return;
    gpa.free(r.stdout);
    gpa.free(r.stderr);
}

fn processExists(gpa: Allocator, io: std.Io, pid: u32) bool {
    var buf: [32]u8 = undefined;
    const filter = std.mem.print(&buf, "PID eq {d}", .{pid}) catch return false;
    const r = std.process.run(gpa, io, .{ .argv = &.{ "tasklist", "/FI", filter, "/NH", "/FO", "CSV" } }) catch return false;
    defer {
        gpa.free(r.stdout);
        gpa.free(r.stderr);
    }
    var qbuf: [16]u8 = undefined;
    const quoted = std.mem.print(&qbuf, "\"{d}\"", .{pid}) catch return false;
    return std.mem.find(u8, r.stdout, quoted) != null;
}

// ───────────── ports ─────────────

pub const PortsArgs = struct {
    port: ?u16 = null,
    filter: ?[]const u8 = null,
    pub const docs = .{
        .port = "Only this port. Default: all listening TCP ports of non-system processes.",
        .filter = "Only processes whose name or command line contains this text (e.g. \"vite\", \"node\").",
    };
};

pub const ports_definition = tool.define(.{
    .name = "ports",
    .title = "端口",
    .description = "List listening TCP ports with their process id, name and command line (optionally one port or a name filter), to find which leftover process holds a port.",
    .read_only = true,
}, PortsArgs, ports);

fn ports(ctx: *tool.Ctx, args: PortsArgs) ![]const u8 {
    const a = ctx.arena;
    const port_filter = if (args.port) |p| try a.print(" -LocalPort {d}", .{p}) else "";
    const text_filter = try std.mem.replaceOwned(u8, a, args.filter orelse "", "'", "''");
    // 一行一个：端口|地址|进程号|名字|命令行（命令行截到 300 字）
    const script = try a.print(
        \\$conns = Get-NetTCPConnection -State Listen{s} -ErrorAction SilentlyContinue | Sort-Object LocalPort -Unique
        \\$procs = @{{}}; Get-CimInstance Win32_Process | ForEach-Object {{ $procs[[int]$_.ProcessId] = $_ }}
        \\foreach ($c in $conns) {{
        \\  $p = $procs[[int]$c.OwningProcess]
        \\  $name = if ($p) {{ $p.Name }} else {{ '?' }}
        \\  $cmd = if ($p -and $p.CommandLine) {{ $p.CommandLine }} else {{ '' }}
        \\  if ($c.OwningProcess -le 4) {{ continue }}
        \\  if ('{s}' -and -not ($name + ' ' + $cmd).ToLower().Contains('{s}'.ToLower())) {{ continue }}
        \\  if ($cmd.Length -gt 300) {{ $cmd = $cmd.Substring(0, 300) + '…' }}
        \\  "{{0}}|{{1}}|{{2}}|{{3}}|{{4}}" -f $c.LocalPort, $c.LocalAddress, $c.OwningProcess, $name, $cmd
        \\}}
    , .{ port_filter, text_filter, text_filter });
    const result = try pwsh.run(ctx, .{ .command = script, .session = "mat-system", .timeout_ms = 60_000 });
    var lines = std.mem.splitScalar(u8, result, '\n');
    const status = lines.next() orelse "";
    if (!std.mem.startsWith(u8, status, "成功")) return ctx.fail("查端口失败：{s}", .{result});
    var out: std.ArrayList(u8) = .empty;
    var n: usize = 0;
    var body: std.ArrayList(u8) = .empty;
    while (lines.next()) |l| {
        if (std.mem.findScalar(u8, l, '|') == null) continue;
        var f = std.mem.splitScalar(u8, l, '|');
        const port = f.next() orelse "";
        const addr = f.next() orelse "";
        const pid = f.next() orelse "";
        const name = f.next() orelse "";
        const cmd = f.rest();
        try body.print(a, "- {s}（{s}）  进程 {s} {s}\n    {s}\n", .{ port, addr, pid, name, cmd });
        n += 1;
    }
    if (n == 0) return if (args.port) |p| a.print("没有进程在监听端口 {d}", .{p}) else "没有监听中的端口（或都被过滤掉了）";
    try out.print(a, "监听中的端口（{d} 个）：\n{s}", .{ n, body.items });
    return out.items;
}

// ───────────── kill_process ─────────────

pub const KillArgs = struct {
    pid: u32,
    pub const docs = .{ .pid = "Process id to end, together with its child processes." };
};

pub const kill_definition = tool.define(.{
    .name = "kill_process",
    .title = "结束进程",
    .description = "End a process and its child processes (taskkill /T /F). Only for processes you started yourself, such as an orphaned dev server found with ports.",
    .destructive = true,
}, KillArgs, kill);

fn kill(ctx: *tool.Ctx, args: KillArgs) ![]const u8 {
    if (args.pid <= 4 or args.pid == GetCurrentProcessId()) return ctx.fail("不能结束进程 {d}", .{args.pid});
    if (!processExists(ctx.gpa, ctx.io, args.pid)) return ctx.print("进程 {d} 本来就不在", .{args.pid});
    killTree(ctx.gpa, ctx.io, args.pid);
    // taskkill 返回后进程要一会儿才真正消失：最多等 2 秒、边等边看
    const t0 = std.Io.Clock.awake.now(ctx.io);
    while (processExists(ctx.gpa, ctx.io, args.pid) and t0.untilNow(ctx.io, .awake).nanoseconds < 2 * std.time.ns_per_s)
        ctx.io.sleep(.fromMilliseconds(150), .awake) catch {};
    return if (processExists(ctx.gpa, ctx.io, args.pid)) ctx.print("进程 {d} 还在（可能没有权限）", .{args.pid}) else ctx.print("已结束进程 {d} 和它的子进程", .{args.pid});
}
