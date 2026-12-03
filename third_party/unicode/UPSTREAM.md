# Unicode Character Database

数据版本为 18.0.0，许可见同目录的 LICENSE.txt。保留原始文件内容和署名。[Unicode 18.0.0 数据归档](https://www.unicode.org/Public/18.0.0/ucd/)

- `GraphemeBreakProperty.txt` 和 `GraphemeBreakTest.txt` 来自上游的 `auxiliary/`。
- `emoji-data.txt` 来自上游的 `emoji/`，使用 Extended_Pictographic 属性。
- `DerivedCoreProperties.txt` 提供 Indic_Conjunct_Break 属性。
- 整形用：`UnicodeData.txt`（一般类别、组合类、规范分解）、`Scripts.txt` 和 `PropertyValueAliases.txt`（脚本，取 ISO 15924 四字母代码）、
  `BidiMirroring.txt`（镜像字符）、`DerivedNormalizationProps.txt`（Full_Composition_Exclusion：哪些分解不能反过来组合）、
  `ArabicShaping.txt`（连写类型）、`IndicSyllabicCategory.txt` 和 `IndicPositionalCategory.txt`（USE 类别、印度系类别）、
  `Blocks.txt`（印度系类别只看哪些区块、元音符号按区块定位置）。

- 双向和换行：`DerivedBidiClass.txt`（来自上游的 `extracted/`，Bidi_Class 含 @missing 默认值）、`BidiBrackets.txt`（成对括号）、
  `LineBreak.txt`、`EastAsianWidth.txt`；对照用例 `BidiTest.txt`、`BidiCharacterTest.txt`、`LineBreakTest.txt`（来自上游的 `auxiliary/`）。

`zig build gen-unicode` 生成运行时查表数据（`src/text/unicode/grapheme_data.zig`、`data.zig`、`segment_data.zig`），`zig build test-text` 执行原版扩展字素簇边界用例，
`zig build test-segment` 执行双向和换行的对照用例。
