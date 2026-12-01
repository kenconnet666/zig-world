# 文字（Z4）方案

用户 2026-11-30 定：
- Unicode 数据：同意下载 UCD（待定 2 的 A）。
- 整形：先把几个候选库都克隆下来看过，再把对比给用户定（待定 1 还没定）。

plan.md Z4 原定：OpenType 解析自己写（参考 fontations）；整形移植 kb_text_shape；Unicode 数据从 UCD 生成 Zig 表。
动手前核对本机资源（2026-11-30）发现两处要用户定。

## 本机已有的

| 东西 | 位置 | 许可 | 说明 |
|---|---|---|---|
| harfrust 0.15.0 | `%USERPROFILE%\.cargo\registry\src\…\harfrust-0.15.0` | MIT | HarfBuzz 整形的 Rust 移植，3.86 万行；表解析用 read-fonts |
| read-fonts 0.46 / skrifa 0.49（fontations） | 同上；`C:\code\refs\fontations` | MIT / Apache-2.0 | OpenType 表解析、轮廓、度量 |
| unicode-segmentation 1.13 | 同上 | MIT / Apache-2.0 | 字素 / 词 / 句分段，表由 UCD 生成 |
| UCD 18.0.0（不全） | `C:\code\refs\jdk\src\java.base\share\data\unicodedata` | Unicode | 有 UnicodeData、Scripts、GraphemeBreakProperty、emoji-data、DerivedCoreProperties；**没有 LineBreak、EastAsianWidth、WordBreakProperty、BidiBrackets、DerivedBidiClass 和换行测试** |
| kb_text_shape | 没有 | 待核对 | 要从网上克隆 |

## 待定 1：整形移植哪个

- **A. 移植 harfrust（推荐）**：本机就有、MIT、HarfBuzz 级别（所有文字、AAT、USE 等）。分步移植：先通用 OpenType 路径（GSUB / GPOS 查找、默认整形器、标记定位）——中文、拉丁、符号、表情都够；阿拉伯、印度系等复杂整形器后补。表解析一并参考 read-fonts（它本来就用）。代价：量大，全移完约 3 万行 Zig。
- **B. 按原计划移植 kb_text_shape**：单文件 C、体量小，但要联网克隆、许可待核对，成熟度不如 HarfBuzz 系。
- **C. 先自己写最小整形**（cmap + GSUB 连字 / ccmp + GPOS 字距 / 标记），复杂文字以后再移植 A 或 B。最快出结果，但等于写一套以后要扔的。

## 待定 2：Unicode 数据从哪来

换行（UAX #14）、东亚宽度、词分段、双向（UAX #9）要的 LineBreak.txt、EastAsianWidth.txt、WordBreakProperty.txt、
DerivedBidiClass.txt、BidiBrackets.txt、BidiMirroring.txt 和对应的测试文件本机没有文本版。

- **A. 下载 UCD（推荐）**：从 unicode.org 下载 `UCD.zip`（Unicode 18.0.0，约 7 MB，Unicode 许可），解出要用的 txt 进
  `third_party/unicode`，`tools/gen/unicode` 生成 Zig 表。要用户同意下载。
- **B. 只用本机的**：JDK 的 UCD 加 unicode-segmentation 的表；换行和双向先自己按规则近似，没有官方测试文件对照。不推荐。

## 不用等的

不论上面怎么定都要做、可以先做的：OpenType 表解析（cmap、hmtx / hhea、name、OS/2、glyf / loca、CFF、GSUB / GPOS 的表结构），
从注册表读系统字体名 → 文件、按回退链逐字查 cmap 选字体。参考 read-fonts。
