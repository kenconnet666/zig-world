# Zig World 组件库交接（2026-12-02）

**主线已合入菜单键盘导航（`f6abba7`，合并提交在 master）。** Z8～Z11 组件库在按[组件清单](components.md)推进，尚未整体验收；每轮先修正、整理再做新组件（用户 2026-12-02 定）。

## 主线已验收的内容

- `bfe2609` 补齐 NavList 紧凑链接、计数、当前页定位与 Windows 读屏状态。`3b299b0`、`a8ab478` 接入扩展字素边界、单行横向滚动和失焦后撤销。报价表、万行订单、头像页的明暗六组截图均做过逐像素复核。
- 菜单、子菜单和右键菜单：Home / End、名称前缀定位（0.5 秒重新开始，同对面 typeahead.ts；非 ASCII 用系统排序规则比前缀）、本级焦点循环、窄视口滚动、子菜单指针安全三角、读屏定向展开与收起；同层嵌套浮层按排版树顺序绘制和命中，每棵浮层子树单独收尾滚动条和焦点环。Listbox、Select 共用同一前缀匹配。验收：574 项测试、界面基准，`verify.py` 亮、暗两轮实窗脚本全部断言通过（UIA 连续两次 Collapse 后父菜单仍开、焦点在“移动到”；1864×480 窗口里 End / Home 首尾滚动），截图与网页参考逐张比过。Home 后菜单留 6.25% 的滚动是内边距被滚走，同浏览器的 scrollIntoView(nearest)。
- 半透明的字和图标按浏览器的 sRGB 混合换算（见 [environment.md](environment.md) 的字体一节）：不可用菜单项的字白底上 189 → 与浏览器的 143 一致。
- 默认 1800×1440 物理像素窗口下，首页和两个表页的独占驻留为 118.43～121.37 MiB，本地显存为 140.66～142.66 MiB。采样口径、旧版对照和复测命令见[运行资源记录](design/ui.md#桌面文档站的运行资源)。
- 编辑器核心集以[组件清单](components.md)和[阶段规划](plan.md#z8z11-组件库约-16-天)为准。跨列表拖放由组件返回移动事件，调用方校验并写回两侧。DataTable 编辑提交返回稳定行键、字段和新值，调用方校验并写回。

## 实窗脚本

菜单的实窗操作脚本在 `C:\Users\lionheart\.codex\visualizations\2026\12\02\01a23552-a4dd-7583-a0c2-de19b5d3fac8\menu-keyboard\verify.py`（依赖同级 `nav-list\nav_uia.py`）：
`zig build run-ui-demo -fincremental --verbose -- --page menu --seconds 0.5` 取 `ui-demo.exe` 路径，再
`uv run --python 3.14 --with comtypes --with pillow -- python verify.py <exe> final-light`（换 `final-dark` 跑暗色）。

## 接下来

按清单推进。Z10 的 PropertyGrid 已按两层数据模型做完（property.zig + property_grid.zig）；DataTable 的变高行尚未接入。Z11 的折线 / 面积 / 组合图、Sparkline、CurveField 已经用内核的 node.shape 画；Diagram 已做（视口缩放用内核子树缩放 raw.zoom，用户 2026-12-03 定），剩连线、路由、端口、小地图等。Viewport 属于 Z12 编辑器骨架。剩下的是各 [~] 组件的“未做”。已明确排除及按需的项目见[范围说明](components.md#4-不做)。

网页组件和文档站位于 `C:\Users\lionheart\IdeaProjects\vue-tsx-pro`。冻结的 Rust 参考在 `C:\code\world_engine`，Zig 0.17.1 完整源码在 `C:\code\refs\zig-0.17.1`。
