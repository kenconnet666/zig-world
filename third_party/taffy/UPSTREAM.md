# Taffy

- 上游：https://github.com/DioxusLabs/taffy
- 版本：v0.16.0（提交 `497de49`，"Prepare for Taffy v0.16.0 release (#1420)"）
- 许可：MIT（`LICENSE`，原文保留）
- 本机参考副本：`C:\code\refs\taffy`

## 拷了什么

- `fixtures/flex/`：上游 `tests/xml/flex/*.xml` 原样拷来（2760 个，700 个用例 × border-box / content-box × ltr / rtl）。
  每个文件是输入（节点树和样式）加期望布局，期望值是上游 gentest 在 Chrome 里跑 `test_fixtures/flex/*.html` 量出来的。
  没有改任何文件，同步上游时整个替换。
- `fixtures/grid/`、`fixtures/gridflex/`：上游 `tests/xml/grid/`、`tests/xml/gridflex/` 原样拷来（2368 个、44 个），来历同上。

## 用法

弹性盒和网格排版是移植成 Zig 的（`src/ui/layout/`，见各文件开头），不编上游的 Rust。
`src/ui/layout/tests.zig` 读这些 XML、建树、排版、和期望值逐节点比（误差 0.1 像素，和上游 `tests/xml.rs` 一样）。
用不到的用例（块布局、flex-wrap: balance、具名网格线、没写 position 的 static 定位）在测试里列出并写明原因。
