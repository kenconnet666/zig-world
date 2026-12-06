# truck

- 上游：https://github.com/ricosjp/truck
- 提交：`94a2088`
- 许可：Apache-2.0（`LICENSE`，原文保留；移植来的文件头写 `移植自 truck 94a2088 <crate>/<文件>（Apache-2.0）`）
- 用法：**移植成 Zig**（`src/physics/cad`，用户 2026-12-05 定：移植 truck 做 B-rep），方案和取舍见 docs/design/cad.md。
  这里的源码只作移植和同步上游时的对照（docs/third-party.md 第 1 条），**不编译**。

## 拷了什么

`git archive 94a2088 LICENSE README.md truck-base truck-geotrait truck-geometry truck-topology truck-modeling truck-shapeops truck-meshalgo truck-polymesh truck-stepio truck-derivers`
（本机 `C:\code\refs\truck`），**没有改任何文件**，同步上游时整个替换。
没拷：渲染（platform、rendimpl）、js 绑定、assembly、drafting、示例页生成器、docker。
`truck-derivers` 是过程宏（给枚举派生曲线 / 曲面 trait），不移植，留着看派生出的语义（Zig 里用 `inline else` 分派）。

## 移植到了哪里

进度记在 docs/design/cad.md §4。
