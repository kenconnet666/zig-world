//! IDE 的界面应用（给 src/host 跑，约定见 host 的文件头）：编译期插件表里的插件按 kernel 的生命周期启动，外壳是 ide.shell。
//! 插件和外壳都不碰文件系统：资源管理器要打开的文件、保存命令要写的文档由这里读写。
const std = @import("std");
const kit = @import("kit");
const core = @import("core");
const ide = @import("ide");

/// 编译期插件表（自己定的：先放登记表和两个内置插件；Zig、agent、图形编辑这些插件和用户讨论了再加）
const Kernel = core.kernel.App(&.{ ide.RegistryPlugin, @import("explorer.zig"), @import("code.zig") });

/// 宿主每帧传进来的上下文（窗口的字段同文档站，宿主按名字填）
pub const Ctx = struct {
    ui: *kit.Gui,
    borderless: bool = false,
    maximized: bool = false,
    resizable: bool = true,
    chrome_root: ?u32 = null,
    window_action: ?kit.title_bar.Action = null,
    window_fullscreen: ?bool = null,
    fullscreen_request: ?bool = null,
    theme: ?*kit.ThemeChoice = null,

    pub fn pluginUnloading(c: *Ctx) void {
        c.ui.core.forgetPluginData();
    }
};

pub const App = struct {
    /// 插件的状态在里面（init 拿到的是最终地址，所以放在堆上、不搬动）；第一帧启动
    kernel: ?*Kernel = null,
    shell: ?ide.Shell = null,
};

fn io() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

pub fn update(app: *App, ctx: *Ctx) void {
    const g = ctx.ui;
    const gpa = g.gpa();
    const k = app.kernel orelse blk: {
        const k = gpa.create(Kernel) catch return;
        k.* = .init(gpa);
        k.start();
        app.kernel = k;
        // 一开始就显示资源管理器（同 VS Code）
        app.shell = .{ .gpa = gpa, .left = "explorer" };
        break :blk k;
    };
    const reg = k.kernel.service(ide.Registry) orelse return;
    const shell = &app.shell.?;
    // 资源管理器要打开的文件：读出来交给外壳（按扩展名选编辑器）
    const requests = reg.takeOpenRequests();
    defer {
        for (requests) |p| gpa.free(p);
        gpa.free(requests);
    }
    for (requests) |p| {
        const bytes = std.Io.Dir.cwd().readFileAlloc(io(), p, gpa, .limited(16 << 20)) catch |err| {
            std.log.warn("open {s}: {t}", .{ p, err });
            continue;
        };
        defer gpa.free(bytes);
        shell.open(reg, p, bytes) catch |err| std.log.warn("open {s}: {t}", .{ p, err });
    }
    if (shell.takeSave()) |doc| save(reg, doc);
    ide.shell(g, reg, shell);
}

/// 把文档用它的编辑器给的内容写回磁盘，成功后清 dirty
fn save(reg: *ide.Registry, doc: *ide.Document) void {
    const e = reg.editor(doc.editor) orelse return;
    const contents = e.contents orelse return;
    std.Io.Dir.cwd().writeFile(io(), .{ .sub_path = doc.path, .data = contents(e.ctx, doc.state) }) catch |err| {
        std.log.warn("save {s}: {t}", .{ doc.path, err });
        return;
    };
    doc.dirty = false;
}

pub fn deinit(app: *App, ctx: *Ctx) void {
    const k = app.kernel orelse return;
    if (app.shell) |*s| if (k.kernel.service(ide.Registry)) |reg| s.deinit(reg);
    k.deinit();
    ctx.ui.gpa().destroy(k);
    app.* = .{};
}
