# rider-theme-pack

- 上游：https://github.com/JetBrains/rider-theme-pack
- 提交：`b4209211062d1700292cb015f4bc29c2e5aa930b`（2026-12-04 克隆）
- 许可：Apache-2.0（`LICENSE` 是上游原文）
- 拷了哪些：`src/main/resources/*.theme.json` → `themes/`，`src/main/resources/colorSchemes/*.xml` → `colorSchemes/`，没有改。
  不要的：Gradle 构建、截图、图标。
- 自己加的：`catalog.zig`（把上面的文件 `@embedFile` 进程序）。
- 用在哪里：`src/ide/jetbrains_theme.zig` 把界面主题和配色方案转换成组件库的主题（颜色令牌），IDE 的“切换主题”用。
- 同步上游：看上游这两个目录的差异，重新拷贝，文件增减时改 `catalog.zig`，更新上面的提交号。
