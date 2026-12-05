//! IDE 界面应用的热重载插件（DLL）的入口：只导出 `ide_app` 模块（程序和插件导入的是同一个模块，两边的类型名一样）。
//! 换库前的 `unloading` 存会话、停插件内核；`control` 是宿主控制端口里 IDE 自己的工具（ide_documents、ide_apply……）。
const hot = @import("core").hot;
const app = @import("ide_app");

comptime {
    hot.exportPluginWith(app.App, app.Ctx, .{ .update = app.update, .deinit = app.deinit, .unloading = app.unloading, .control = app.controlCall });
}
