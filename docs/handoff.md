# Zig World 组件库交接（2026-12-02）

**主线最近验收的代码是 `a8ab478`。菜单工作保存在 `codex/menu-keyboard-handoff` 的 `f6abba7`，尚待实窗复验。** 用户要求结束本次无人值守执行，Z8～Z11 组件库尚未整体验收。恢复工作时先接菜单分支。

## 主线已验收的内容

- `bfe2609` 补齐 NavList 紧凑链接、计数、当前页定位与 Windows 读屏状态。`3b299b0`、`a8ab478` 接入扩展字素边界、单行横向滚动和失焦后撤销。该发布版通过 571 项测试、界面性能回归及 Vulkan 验证。报价表、万行订单、头像页的明暗六组截图均做过逐像素复核。
- 默认 1800×1440 物理像素窗口下，首页和两个表页的独占驻留为 118.43～121.37 MiB，本地显存为 140.66～142.66 MiB。2,048 个不同汉字的输入框聚焦时，优化后少用 14 MiB 本地显存。采样口径、旧版对照和复测命令见[运行资源记录](design/ui.md#桌面文档站的运行资源)。
- 编辑器核心集以[组件清单](components.md)和[阶段规划](plan.md#z8z11-组件库约-16-天)为准。跨列表拖放由组件返回移动事件，调用方校验并写回两侧。DataTable 编辑提交返回稳定行键、字段和新值，调用方校验并写回。

## 菜单分支的现场

分支包含菜单、子菜单和右键菜单的 Home / End、名称前缀定位、本级焦点循环、窄视口滚动、子菜单指针安全三角、读屏定向展开与收起，以及两个文档示例保存了帧临时字符串的修复。Listbox、Select 也使用这次修改的前缀匹配逻辑。绘制顺序和裁剪的修改还会影响同层嵌套浮层，应一并回归。

| 验证 | 最后一次观察 |
|---|---|
| 网页参考 | Chrome 实际按 End 聚焦“删除”，子菜单 End 聚焦“归档 / 2025”，输入“创”聚焦“创建副本”。在 932×240 CSS 像素视口中，菜单上限 90 px，End 使内容滚至 112 px。 |
| 桌面实窗 | 修复前已从“更多操作”进入子菜单、用 End 到末项，并查看亮色根菜单和子菜单截图。随后通过 Windows UIA 收起子菜单，焦点意外落到窗口。 |
| 最后修复 | 收起时允许上一级等待已请求的焦点交接。修复后 `zig build test-kit -Dtest-filter=反向 -fincremental` 通过 4/4 项。此前组合测试为 268/269，唯一失败发生在反向 Tab 用例。最终分支还需要重跑完整测试和实窗脚本。性能基准在最后的焦点修复前通过。 |

本机证据目录为 `C:\Users\lionheart\.codex\visualizations\2026\12\02\01a23552-a4dd-7583-a0c2-de19b5d3fac8\menu-keyboard`。其中 `verify.py` 是实窗操作脚本，`debug-light-native.log` 是旧失败日志，`focus3.log` 是修复后的定向测试；`web-*-root.png`、`web-*-sub.png` 和 `debug-light-*.png` 是对照截图。仓库内的菜单回归测试随分支保存。

## 接手顺序

1. 在 `C:\code\zig-world` 切到 `codex/menu-keyboard-handoff`。用锁定的 Zig 0.17.1 跑 `zig build test -fincremental --summary all` 和 `zig build bench-ui -Doptimize=ReleaseFast -- --check`。
2. 用 `zig build run-ui-demo -fincremental --verbose -- --page menu --seconds 0.5` 重编宿主。从输出取本次的 `ui-demo.exe`，用证据目录中的脚本跑亮、暗两轮，例如 `uv run --python 3.14 --with comtypes --with pillow -- python verify.py <exe路径> final-light`，再换 `final-dark`。优先确认 UIA 连续两次 Collapse 后，父菜单仍打开、焦点停在“移动到”。继续检查 Shift+Tab、低高度窗口的首尾滚动、同层浮层的裁剪与焦点环。复核新截图后再更新清单、合入主线。
3. 继续按清单推进。Z10 的 PropertyGrid 仍是原型，数字、布尔和枚举行目前显示说明文字；DataTable 的变高行也尚未接入。Z11 的 ProportionBar 已验收，Sparkline 三种画法和缺值断点仍待实现。Workbench、Viewport、TrackTimeline 等编辑器专用项仍在清单中。已明确排除及按需的项目见[范围说明](components.md#4-不做)。

网页组件和文档站位于 `C:\Users\lionheart\IdeaProjects\vue-tsx-pro`，菜单参考是 `packages/ui/src/overlay/Menu.tsx`、`utils/dom/roving-focus.ts` 和 `utils/dom/typeahead.ts`（后两项亦相对 `packages/ui/src`）。该仓库历史上失败的虚拟列表格式检查已由 `4c3f93c3` 修复，[后续 CI 已通过](https://github.com/kenconnet666/vue-tsx-pro/actions/runs/46870945012)。冻结的 Rust 参考在 `C:\code\world_engine`，Zig 0.17.1 完整源码在 `C:\code\refs\zig-0.17.1`。
