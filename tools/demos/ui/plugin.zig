//! 演示的界面插件（DLL）的入口：只导出 `panel` 模块。界面代码放在单独的模块里，程序和插件导入的是同一个模块，
//! 两边的类型名一样（形状散列里有类型名；DLL 的根文件里的类型名会是 `root.X`）。
const hot = @import("core").hot;
const panel = @import("panel");

comptime {
    hot.exportPlugin(panel.App, panel.Ctx, panel.update, panel.deinit);
}
