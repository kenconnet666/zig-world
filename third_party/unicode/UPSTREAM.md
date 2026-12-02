# Unicode Character Database

数据版本为 18.0.0，许可见同目录的 LICENSE.txt。保留原始文件内容和署名。[Unicode 18.0.0 数据归档](https://www.unicode.org/Public/18.0.0/ucd/)

- `GraphemeBreakProperty.txt` 和 `GraphemeBreakTest.txt` 来自上游的 `auxiliary/`。
- `emoji-data.txt` 来自上游的 `emoji/`，使用 Extended_Pictographic 属性。
- `DerivedCoreProperties.txt` 提供 Indic_Conjunct_Break 属性。

`zig build gen-unicode` 生成运行时查表数据，`zig build test-text` 执行原版扩展字素簇边界用例。
