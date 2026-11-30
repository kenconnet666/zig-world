//! 界面内核（L3）：节点树、属性合并、排版、命中测试、焦点、滚动、浮层、动画、读屏树。不知道有哪些组件（组件库在 kit）。
//! 见 docs/plan.md Z6。
pub const layout = @import("layout/root.zig");

test {
    _ = layout;
}