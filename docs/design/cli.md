# 调试命令行 zw

用户 2026-12-01 定：给项目加一个 CLI 包，方便调试和别的有用的功能，对整个项目都能用；命令按组分（项目大）。
具体怎么分组、写法是自己定的（下面写了理由）。

## 用法

```powershell
zig build zw                          # 列出各组
zig build zw -- ui                    # 列出 ui 组的命令
zig build zw -- ui tree --help        # 看参数
zig build zw -- ui shot button --crop "button:outline" --press "button:outline" --time 0.1 --out a.png
zig build zw -- ui diff button --out d.png   # 和 vue-tsx-pro 文档站同尺寸逐像素比
```

开发构建不走安装（同 docs/environment.md）；程序在仓库根目录跑，相对路径相对仓库根。要栈回溯时加 `-Dllvm`。

## 组和命令

按包分组（`zw <组> <命令>`），组名就是包名，一个组一个文件（`tools/cli/<组>.zig`）。

| 组 | 命令 | 做什么 |
|---|---|---|
| ui | pages / tree / node / a11y / clipboard / compare / diff / shot / soak | 不开窗口跑文档站的某一页：节点树、某节点的全部信息（盒子、换算成 CSS 写法的计算样式、和默认不同的属性）、读屏树、和 vue-tsx-pro 导出的计算样式逐项对照、和 vue-tsx-pro 文档站同尺寸逐像素比、离屏截图出 PNG、反复切页看这边的堆会不会一直涨（soak） |
| theme | check / tokens | 检查主题文件（报行列号和路径）；打印 token 取值（可叠主题文件、按名字筛） |
| text | fonts / glyph / measure | 回退链里的字体；每个字选到哪个字体、字形号、前进宽度；用界面的文字后端量宽高 |
| gpu | info / usage / hold | 查看显卡能力；`zw gpu usage <PID> --sample-ms 3000` 量正在运行的进程的单核 CPU、工作集、独占驻留、私有提交和主显示适配器的本地 / 非本地显存（MiB），可见、最小化和恢复后都能复测；`zw gpu hold <阶段>` 按阶段建显卡这一套（驱动库 → 实例 → 设备 → 窗口 → 交换链 → 呈现）后停住，配合 usage 量每一步的占用 |
| phys | drop | 方块堆倒塌（同 bench-physics，可调物体数、步数、线程数）：每步耗时、各阶段、醒着的物体、步进的错误 |
| nav | build / path | 读 OBJ 或演示网格建瓦片导航网格、统计；两点找路（最近多边形、拉直路点、总长） |
| mesh | info / bool | 读 OBJ 检查流形、体积面积亏格；两个网格做并 / 差 / 交并写出 OBJ |

`ui` 各命令共用的参数：视口（逻辑像素，默认 1920×1080：这台机器的逻辑尺寸，文档站示例分两列，用户 2026-12-01 定）、缩放（默认 1）、主题文件、交互（`--click` / `--double-click` / `--hover` / `--press` / `--focus` 某个节点，
`--press` 后可用 `--drag-by x,y` 沿逻辑像素拖动，`--release` 松手，`--reduced-motion` 验证减少动效；`--type-text` 输入已提交的文字、`--keys down,enter` 依次按键、`--time` 再过多少秒：按 60 帧每秒跑满，每帧也画，延迟显示的浮层进场动画走完）、`--fixed-text`（用无头测试的定宽假文字，结果确定）。节点查询写成 `组件[.部件][:文字][#第几个]`。

桌面标题栏可用 `zw ui shot title_bar --crop title_bar.root:资源编辑器` 查看页内预览，`zw ui a11y title_bar` 查看窗口按钮名称和禁用状态。运行 `zig build run-ui-demo -fincremental -- --page title_bar --borderless` 可操作真窗口的拖动、双击、系统菜单和贴靠布局；加 `--fixed-size` 验证固定尺寸窗口。

右键菜单用 `--right-click <查询>` 弹出后再截图或看节点树。`ui clipboard` 读取本次交互写入的内存剪贴板。`--deny-copy` 可和 `ui a11y`、`ui shot` 一起检查失败反馈。

`ui compare` 是组件对照的主要工具：浏览器 MCP 的 `states` 工具在 vue-tsx-pro 文档站导出 JSON（`docs/components/<组件>/*.json`），
这里把同一个组件节点在默认、悬停、键盘焦点、按下下的样式换算成 CSS 的名字和写法逐项比，只列不同的（`--all` 全列）。

`ui diff` 是整页对照（用户 2026-12-01 定：文档站和网页两边窗口一样大、像素级对齐，有理由的不同先记下、后面再改）：
调 vue-tsx-pro 的 `scripts/docs/shot.mjs <路径> viewport`（Playwright，固定时钟、减少动效、同一视口和像素比）截对面的视口，
这边静态对照也启用减少动效，避免截到淡入起点的空图；显式传 `--time` 时按指定的动画时刻绘制。离屏画同一页，逐像素比（`tools/cli/image_diff.zig`）：出“我们 | 对面 | 差异”三联图（红是我们更深、蓝是对面更深）、
两边各一张单图（`.ours.png`、`.ref.png`）和按格子合并的差异区域（逻辑像素坐标，按差异像素数排）。先开着 vue-tsx-pro 文档站的
开发服务器（`pnpm -C apps/docs dev`，端口 5174）；每页对应的路径登记在 `tools/demos/ui/panel.zig` 的 `info`。

还没做、按需要加的：`live` 组（开发构建开命名管道，连正在跑的程序看实时节点树、点击打字、截图、帧时间和 GPU 时间）；
各组用到什么加什么（三维渲染开始后加 `render`，编辑器有场景后加 `scene`）。

## 写法（自己定的）

- 一个命令是一个结构体：`name`、`summary`、`Args`（参数就是字段，默认值即默认参数）、`docs`（每个参数一句，漏写编译不过）、
  `run(ctx, args)`；可选 `positional`（按位置给的参数）、`required`、`details`。解析和帮助由 `args.zig` 在编译期按 `Args` 生成，
  命令不手写解析。几个命令共用的参数写成一个结构体，用 `args.Merge` 拼进去，说明放 `common_docs`。
- 理由：和组件库的 `Own` + `docs` 同一个套路（类型就是文档），加参数只改一处；不用第三方的参数解析库。
- 输出是给人和 agent 读的纯文字：逻辑像素、CSS 的写法、只列有用的（差异、和默认不同的）。
- 离屏渲染用 `FrameLoop.beginOffscreen` / `endOffscreen`（画到一张图像、结束时读回），PNG 编解码在 `core/png.zig`（标准库的 zlib）。
