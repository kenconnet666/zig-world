# 文字（Z4）方案

用户 2026-11-30 定：
- Unicode 数据：同意下载 UCD（待定 2 的 A）。
- 整形：看过候选库的对比后，用户定**移植 harfrust**（待定 1 的 A）。
  用户 2026-12-02 定：组件库这轮修正整理之后就做（先于剩下的组件），**一次移完整个 harfrust**（全部整形器、AAT、可变字体）
  并做双向（UAX #9）和换行（UAX #14）；harfrust 的测试（HarfBuzz 的整形用例）整个移过来当验收。做完换掉 `ui/simple_text.zig`。
  用户 2026-12-02 定：**不机械照搬**，按能力筛选、选合适的方式自己做出同样的功能（结果和 HarfBuzz 用例一致即可，结构、数据布局按我们自己的 `src/text` 和 Zig 的长处来）。

plan.md Z4 原定：OpenType 解析自己写（参考 fontations）；整形移植 kb_text_shape；Unicode 数据从 UCD 生成 Zig 表。
动手前核对本机资源（2026-11-30）发现两处要用户定。

## 已接入的字素分段

`zig build gen-unicode` 从仓库内 Unicode 18.0.0 的 Grapheme_Cluster_Break、Indic_Conjunct_Break 与 Extended_Pictographic 属性生成两级查询表。111 个不同的页加页索引共 32768 字节。`text.Graphemes` 顺序返回借用的 UTF-8 切片，执行扩展字素簇规则，包括 CRLF、组合音标、区域指示符、表情 ZWJ 序列和 Unicode 18 修订的 GB9c。`Graphemes.floor` 和 `ceil` 将任意 UTF-8 字节偏移吸附到两侧的字素边界，单行与多行编辑共用。`zig build test-text` 遍历官方 GraphemeBreakTest 的 853 条用例，同时核对每个字素内各字节的正向与反向定位。[Unicode 文本分段规范](https://www.unicode.org/reports/tr29/#Grapheme_Cluster_Boundary_Rules)

界面文字叶子的 `text.truncate = .on` 按单行量尺寸，绘制时在字素簇边界保留放得下的最长前缀，再绘制省略号并按内容盒裁剪。读屏快照保留原文，可编辑文字保留光标定位。完整整形、双向排版和多行截断仍待实现。

## 本机已有的

| 东西 | 位置 | 许可 | 说明 |
|---|---|---|---|
| harfrust 0.15.0 | `%USERPROFILE%\.cargo\registry\src\…\harfrust-0.15.0` | MIT | HarfBuzz 整形的 Rust 移植，3.86 万行；表解析用 read-fonts |
| read-fonts 0.46 / skrifa 0.49（fontations） | 同上；`C:\code\refs\fontations` | MIT / Apache-2.0 | OpenType 表解析、轮廓、度量 |
| unicode-segmentation 1.13 | 同上 | MIT / Apache-2.0 | 字素 / 词 / 句分段，表由 UCD 生成 |
| UCD 18.0.0（不全） | `C:\code\refs\jdk\src\java.base\share\data\unicodedata` | Unicode | 有 UnicodeData、Scripts、GraphemeBreakProperty、emoji-data、DerivedCoreProperties；**没有 LineBreak、EastAsianWidth、WordBreakProperty、BidiBrackets、DerivedBidiClass 和换行测试** |
| kb_text_shape | 没有 | 待核对 | 要从网上克隆 |

## 待定 1：整形移植哪个

### 候选库对比（2026-11-30 克隆到 `C:\code\refs` 看过）

| 库 | 语言 / 规模 | 许可 | 覆盖 | 测试 | 维护 | 移植成 Zig |
|---|---|---|---|---|---|---|
| HarfBuzz（`refs/harfbuzz`） | C++，src 19 万行（含子集化、绘制、CFF……） | Old MIT | 标准：全部文字、30 个整形器文件、AAT（morx/kerx）、可变字体、Graphite | 7260 条整形用例（`test/shape/data`），所有人的对照基准 | 很活跃 | 不移：C++ 模板重、量最大；当对照（编 C++ 比结果，和 Jolt 的做法一样） |
| harfrust（`refs/harfrust`） | Rust，4.6 万行 | MIT | 对齐 HarfBuzz 15.2.0：全部 OpenType 整形器、AAT、可变字体；不做 Graphite | 7022 个测试（HarfBuzz 的整形用例移过来的），少数已知差异记在 HARFBUZZ.md | Google Fonts 主导，很活跃 | 量大；表解析靠 read-fonts，要并进我们自己的 `src/text`；测试可以整个移过来当验收 |
| rustybuzz（`refs/rustybuzz`） | Rust，2.6 万行 | MIT | 较旧的 HarfBuzz，自带 ttf-parser | 移了 HarfBuzz 的用例 | 2026-07 之后少了，已被 harfrust 取代 | 不选 |
| kb_text_shape（`refs/kb`） | C 单文件，3 万行（v2.33） | zlib | 整形器：默认、阿拉伯、韩文、希伯来、印度系、高棉、缅甸、藏文、USE；可变字体的 GSUB/GPOS 变体；**没有 AAT**；**自带分段**（双向、换行、脚本、词、字素，表内置） | 没有自己的测试集，注释里说对着 HarfBuzz 的用例调过 | 一个人，活跃（最近 2026-11-29） | 最好移：C → Zig 基本是直译；作者声明不保证安全（不要喂不可信的字体），我们只用系统字体 |
| swash（`refs/swash`） | Rust，2.5 万行（整形 4500 行） | MIT / Apache-2.0 | 基础整形 + 阿拉伯连写 + USE 处理复杂文字（没有单独的印度系等整形器）；还有字形缩放和光栅化 | 少 | 一般 | 不选：复杂文字不如上面几个全 |
| allsorts（`refs/allsorts`） | Rust，5.4 万行（含子集化、CFF） | Apache-2.0 | 多数文字的整形，Prince XML 在用 | 有，和 HarfBuzz 用例对照得少 | 2026-05 之后少了 | 不选 |

结论：真正可选的是 **harfrust**（最全、和 HarfBuzz 等价、有 7000 条对照用例、量大）和 **kb_text_shape**（量小一半、直译快、顺带解决双向和换行、没有 AAT、没有现成测试集）。
AAT 只在 macOS 的字体里常见，这台机器只用 Windows 系统字体，用不到。两种都拿 HarfBuzz 的 7260 条用例当验收（对 kb 的移植要自己接这套用例）。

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
