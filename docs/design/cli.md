# 调试命令行 zw

用户 2026-12-01 定：给项目加一个 CLI 包，方便调试和别的有用的功能，对整个项目都能用；命令按组分（项目大）。
具体怎么分组、写法是自己定的（下面写了理由）。

## 用法

```powershell
zig build zw                          # 列出各组
zig build zw -- ui                    # 列出 ui 组的命令
zig build zw -- ui tree --help        # 看参数
zig build zw -- ui shot buttons --crop "button:outline" --press "button:outline" --time 0.1 --out a.png
```

开发构建不走安装（同 docs/environment.md）；程序在仓库根目录跑，相对路径相对仓库根。要栈回溯时加 `-Dllvm`。

## 组和命令

按包分组（`zw <组> <命令>`），组名就是包名，一个组一个文件（`tools/cli/<组>.zig`）。

| 组 | 命令 | 做什么 |
|---|---|---|
| ui | pages / tree / node / a11y / compare / shot | 不开窗口跑演示（以后是文档站）的某一页：节点树、某节点的全部信息（盒子、换算成 CSS 写法的计算样式、和默认不同的属性）、读屏树、和 vue-tsx-pro 导出的计算样式逐项对照、离屏截图出 PNG |
| gpu | info | 建设备，打印型号、驱动、显存、可选功能、验证层 |
| theme | check / tokens | 检查主题文件（报行列号和路径）；打印 token 取值（可叠主题文件、按名字筛） |

`ui` 各命令共用的参数：视口（逻辑像素）、缩放（默认 2，同这台机器）、主题文件、交互（`--hover` / `--press` / `--focus` 某个节点，
`--time` 再过多少秒）、`--fixed-text`（用无头测试的定宽假文字，结果确定）。节点查询写成 `组件[.部件][:文字][#第几个]`。

`ui compare` 是组件对照的主要工具：浏览器 MCP 的 `states` 工具在 vue-tsx-pro 文档站导出 JSON（`docs/components/<组件>/*.json`），
这里把同一个组件节点在默认、悬停、键盘焦点、按下下的样式换算成 CSS 的名字和写法逐项比，只列不同的（`--all` 全列）。

还没做、按需要加的组：`text`（字体、回退链选到的字形、量文字）、`nav`（读 obj 建导航网格、统计、找路）、`mesh`（网格布尔、检查流形）、
`phys`（跑场景、统计）、`live`（开发构建开命名管道，连正在跑的程序看实时节点树、点击打字、截图、帧时间和 GPU 时间）。

## 写法（自己定的）

- 一个命令是一个结构体：`name`、`summary`、`Args`（参数就是字段，默认值即默认参数）、`docs`（每个参数一句，漏写编译不过）、
  `run(ctx, args)`；可选 `positional`（按位置给的参数）、`required`、`details`。解析和帮助由 `args.zig` 在编译期按 `Args` 生成，
  命令不手写解析。几个命令共用的参数写成一个结构体，用 `args.Merge` 拼进去，说明放 `common_docs`。
- 理由：和组件库的 `Own` + `docs` 同一个套路（类型就是文档），加参数只改一处；不用第三方的参数解析库。
- 输出是给人和 agent 读的纯文字：逻辑像素、CSS 的写法、只列有用的（差异、和默认不同的）。
- 离屏渲染用 `FrameLoop.beginOffscreen` / `endOffscreen`（画到一张图像、结束时读回），PNG 编码在 `core/png.zig`（标准库的 zlib）。
