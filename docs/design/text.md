# 文字（Z4）方案

用户定：
- Unicode 数据用 UCD（2026-11-30）：完整的 UCD 18.0.0 在 `C:\code\refs\unicode-ucd\ucd`（含 LineBreakTest、BidiTest、BidiCharacterTest、NormalizationTest），用到的文件复制进 `third_party/unicode`、由 `zig build gen-unicode` 生成 Zig 表。
- 整形移植 harfrust（2026-11-30，候选对比见下文「为什么是 harfrust」）。
  2026-12-02 定：组件库这轮修正整理之后就做（先于剩下的组件），**一次做完整个 harfrust 的能力**（全部整形器、AAT、可变字体）并做双向（UAX #9）和换行（UAX #14），
  HarfBuzz 的整形用例整个移过来当验收，做完换掉了原来的简单文字后端（2026-12-02，现在是 `ui/text/shaped_text.zig`）。
  同日定：**不机械照搬**，按能力筛选、选合适的方式自己做出同样的功能（结果和 HarfBuzz 用例一致即可，结构和数据布局按我们自己的 `src/text` 与 Zig 的长处来）。

## 已接入的字素分段

`zig build gen-unicode` 从仓库内 Unicode 18.0.0 的 Grapheme_Cluster_Break、Indic_Conjunct_Break 与 Extended_Pictographic 属性生成两级查询表。111 个不同的页加页索引共 32768 字节。`text.Graphemes` 顺序返回借用的 UTF-8 切片，执行扩展字素簇规则，包括 CRLF、组合音标、区域指示符、表情 ZWJ 序列和 Unicode 18 修订的 GB9c。`Graphemes.floor` 和 `ceil` 将任意 UTF-8 字节偏移吸附到两侧的字素边界，单行与多行编辑共用。`zig build test-text` 遍历官方 GraphemeBreakTest 的 853 条用例，同时核对每个字素内各字节的正向与反向定位。[Unicode 文本分段规范](https://www.unicode.org/reports/tr29/#Grapheme_Cluster_Boundary_Rules)

界面文字叶子的 `text.truncate = .on` 按单行量尺寸，绘制时在字素簇边界保留放得下的最长前缀，再绘制省略号并按内容盒裁剪。读屏快照保留原文，可编辑文字保留光标定位。完整整形、双向排版和多行截断仍待实现。

## 整形：做法和取舍

### 验收

HarfBuzz 的整形用例（`C:\code\refs\harfbuzz\test\shape\data`：in-house、aots、text-rendering-tests 三组，321 个文件、7126 条，字体约 7 MB）
连同字体复制进 `third_party/harfbuzz-shape-tests`（记上游版本）。每条是「字体;选项;码点;期望」，期望是 hb-shape 的序列化输出
（`[字形名=簇@x偏移,y偏移+前进|…]`，选项决定显示哪些字段）。`zig build test-shape` 逐条跑、按组报通过数，没过的列出原因；
每个阶段提交时记下通过数，目标是全部通过（harfrust 自己的已知差异见它的 HARFBUZZ.md，遇到时逐条核对 HarfBuzz 的行为）。

### 能力取舍（自己定的）

做：OpenType 布局（GDEF、GSUB、GPOS 全部查找类型、上下文与链式上下文、扩展查找、特性变体、ItemVariationStore 的设备表）、
特性规划（脚本 / 语言标签映射、默认特性、用户特性与范围、掩码）、Unicode 归一化（分解、组合、按 CCC 重排）、
全部整形器（默认、阿拉伯含回退与 PUA、希伯来、韩文、泰文、印度系、高棉、缅甸、USE、元音约束）、回退的标记定位、
AAT（morx / mort、kerx、OpenType 和苹果的 kern 表、ankr、trak）、可变字体、簇级别与缓冲区标志、hb-shape 的输出格式（测试用）。
回退字距（`apply_fallback_kern`）在 HarfBuzz 里靠字体函数给字距对，它自己的 OpenType 字体函数不给，等于什么都不做，这里不做。

不做：WASM 整形器、Graphite（harfrust 本来也没有）、C 接口、跟踪输出（tracing）、可替换的字体函数（字形前进、名字直接取我们自己的
`src/text` 解析）。自己定的也不做：合成粗体 / 斜体（HarfBuzz 的做法是移植 FreeType 的轮廓加粗、再按绘制结果算墨水范围，
要用时在渲染侧做）、苹果资源分支封装的 .dfont（只有旧 macOS 字体），各 1–2 条用例不跑。
布局表的结构检查（`layout/sanitize.zig`）同 HarfBuzz：加载时走遍 GSUB / GPOS / GDEF 所有能到的偏移，有一处越界就整张表不要
（不再把坏偏移当空、其余照用——数据重叠时那样会“造出”字体里没有的规则，见 harfbust）。

缓冲区的项（自己定的）：HarfBuzz 用两个 u32 按阶段分配别名存各种属性，这里拆成有名字的字段（字形属性、连字号、音节、Unicode 属性、整形器类别），
仍是 20 字节（不增加内存带宽），只有归一化阶段借字形属性那 4 字节存字形号；编译器能查字段类型，不用运行时的“变量分配”检查。
替换阶段的输出区同 HarfBuzz（不变长时就地写），变长时用一个同容量的独立数组（HarfBuzz 借位置数组）；分配失败返回错误，
长度和工作量超限同 HarfBuzz 只标记失败。

结构按我们自己的来（自己定的，按职责分组）：`src/text/font/`（字体表的读取：sfnt、cmap、度量、name、字形名、glyf、彩色、可变字体）、
`src/text/unicode/`（Unicode 属性和扩展字素簇，含生成的表）、`src/text/shape/`（缓冲区、计划、归一化、整形流程、整形用的字体、标签）、
`src/text/shapers/`（`root.zig` 按脚本挑整形器、放整形器在计划里的数据，一个整形器一个文件）、`src/text/aat/`（苹果的 morx / mort、kerx / kern、trak，
共用的查找表、状态表和状态机驱动在 `common.zig`；kerx 和两种 kern 表的子表格式相同，按表头种类在编译期生成三份）和 `src/text/layout/`（OpenType Layout：（GDEF / GSUB / GPOS 的表和它们的应用，按需读、不预先展开；
自己定的：表结构只给整形用，和应用放在一起，一个子表怎么读、怎么应用在一个文件里讲完）；
表直接在字体映射的字节上读（同现有 `src/text` 的 cmap、glyf），不建对象树。
音节状态机（`shapers/syllables.zig`，自己定的）：各整形器把 HarfBuzz .rl 里的正则原样写在自己的文件里，编译期用 Glushkov 位置自动机加子集构造编成 DFA，
运行时按 Ragel 扫描器的语义（最长匹配、同长取靠前的规则）切音节；不引入 Ragel，也不搬它生成的 C 表。USE 的机器编译耗时可以忽略（增量编译几秒内）。
Unicode 属性（一般类别、组合类、脚本、连写类型、印度系与 USE 类别、镜像、分解与组合）由 `gen-unicode` 生成，和字素表同一套两级表。
阿拉伯文的回退整形同 HarfBuzz：字体没有 init / medi / fina / isol / rlig 时，建计划时把 cmap 里有的 Unicode 呈现形式序列化成 GSUB 查找的字节，
和字体里的查找走同一套应用代码。HarfBuzz 还有给 Windows-1256 编码字体手写的一套 GSUB，没有用例覆盖，暂不做。

### 阶段

进度（`zig build test-shape`，限定用 ot 整形器的用例；要 macOS 系统字体的本机没有，不计）：
本机能跑的用例全部通过；没跑的是要 macOS 系统字体的、其他整形器（coretext 等）的、合成粗体 / 斜体和 .dfont（见上面的不做）。

| 时间 | 通过 | 失败 | 没跑（还没做的能力） |
|---|---:|---:|---:|
| 2026-12-02 T1 骨架（只有 cmap 和 hmtx） | 172 | 5426 | 843 |
| 2026-12-02 T2 缓冲区和流程前半段（字符属性、组簇、方向、镜像、归一化、可忽略字符），cmap 补格式 0 / 6 / 10 / 13 和按平台挑子表 | 4107 | 1491 | 843 |
| 2026-12-02 T2 特性规划、GDEF / GSUB / GPOS 全部查找、特性字符串；test-shape 同 run-tests.py 加上不可拼接 / tatweel 标志、`*` 只要跑通、有 gidN 时按字形号比 | 4617 | 1477 | 312 |
| 2026-12-02 T2 回退的空格和标记定位、竖排度量、墨水范围、语言标签对照表、CID 字体没有字形名 | 4701 | 1398 | 307 |
| 2026-12-02 T2 可变字体（归一化同 HarfBuzz、avar 1 / 2、HVAR / gvar 前进、条件格式 2、查找变体），舍入同 HarfBuzz 的 floor(x + 0.5) | 4962 | 1401 | 43 |
| 2026-12-02 T3 阿拉伯整形器（连写状态机、特性顺序和停顿、用 Unicode 呈现形式合成的回退查找、stch 铺满、修饰组合标记重排），cmap 符号子表优先、旧阿拉伯字体的私用区映射、MacRoman | 5112 | 1251 | 184 |
| 2026-12-02 T3 希伯来、泰文 / 老挝文、韩文整形器，连字集 / 规则集快速路径取下一个字形同 HarfBuzz（总是匹配） | 5184 | 1179 | 184 |
| 2026-12-02 T3 USE 整形器（类别表由 gen-unicode 按 gen-use-table.py 生成、和 HarfBuzz 逐码点一致；编译期音节状态机；阿拉伯式连写；元音约束） | 5636 | 727 | 184 |
| 2026-12-02 T3 印度系整形器（类别 / 位置表由 gen-unicode 按 gen-indic-table.py 生成、和 HarfBuzz 逐码点一致；GSUB would-apply） | 5854 | 509 | 184 |
| 2026-12-02 T3 高棉、缅甸（含 Zawgyi）整形器；复杂整形器的用例全过 | 5987 | 376 | 184 |
| 2026-12-02 嵌套查找保存 / 恢复外层的匹配位置；规则集 / 连字集快速路径用上下文迭代器（同 HarfBuzz） | 5991 | 372 | 184 |
| 2026-12-02 T4 morx / mort（五种子表、链的标志和处理顺序、OpenType 特性 → AAT 特性、feat / ltag） | 6117 | 246 | 184 |
| 2026-12-02 T4 kerx / kern（子表格式 0 / 1 / 2 / 3 / 4 / 6、配对字距机、交叉方向链、ankr 锚点）、trak，计划按 HarfBuzz 决定 GPOS / kerx / kern；test-shape 支持 --font-ptem / --font-ppem | 6376 | 17 | 154 |
| 2026-12-02 墨水范围补 sbix / CBDT（选 strike 同 HarfBuzz）、可变字体按套了 gvar 的轮廓点算；MVAR 调整上下空；glyf 展开成点再画，支持按点对齐的复合字形和缩放的偏移 | 6392 | 1 | 154 |
| 2026-12-02 布局表加载时的结构检查（同 HarfBuzz 的 sanitize），T4 完成 | 6393 | 0 | 154 |

T5（2026-12-02）：`zig build test-segment` 跑 Unicode 18.0 的对照用例，BidiTest 770241 条、BidiCharacterTest 91707 条、LineBreakTest 19346 条全部通过。
双向（`unicode/bidi.zig`）和换行（`unicode/line_break.zig`，UAX #14 第 57 版）自己按规范写（自己定的：参考库里没有跟上
新版 UAX #14 的实现，ICU4X 是编译规则表的做法不好对照）；换行在 UTF-8 上流式迭代、不分配内存。分段（`itemize.zig`）按双向层级、脚本
（Common / Inherited 跟随、括号配对，同 ICU 的 UScriptRun）、字体（回退链里第一个有这个字的，同 Chrome）、显示样式（UTS #51）切段，按逻辑顺序给出；
按行的 L1 / L2 重排留到换行之后（T6 的段落排版）。

T6（2026-12-02 进行中）：界面的文字后端换成整形的 `ui/text/shaped_text.zig`（分段 → 按段整形 → UAX #14 贪心换行 → 每行按双向层级重排、
COLR v0 彩色表情；整形结果按文字 + 字重档缓存、存 em 倍数，计划按字体 + 脚本 + 方向缓存），`TextBackend` 接口没变。文档站 51 页和 vue-tsx-pro
逐像素对照：31 页差异变小、2 页大 0.01%、其余持平（总和 297.69% → 296.74%，整页差异主要是内容整体错位，不在文字）。
行内排版还是逐字素量宽（不含跨字素的字距和双向），改法记在 plan.md 的待定里。
整形速度（`zig build bench-shape -Doptimize=ReleaseFast`，harfrust 的基准数据，逐行整形、缓存计划，20 遍取最快），对照是同机
`-O2` 编的 HarfBuzz 原版和 harfrust 自己的 `cargo bench`（criterion 中位数）。字形数和 HarfBuzz 逐项一致。
优化记录：加查找的覆盖摘要（`layout/accel.zig`，同 HarfBuzz 的 hb_set_digest）和展开的子表后快 1.5～6 倍；覆盖表 / 类定义二分时不逐次查边界、
规则集快速路径先算好后面两个字形的类又快 3～15%；按缓冲区摘要整个跳过没有交集的查找（同 HarfBuzz 的
`accel->digest.may_intersect (c.digest)`，替换出的新字形加进摘要、整形器停顿后重算）、缓冲区里的 cmap 缓存和热子表查询缓存
（`shape/buffer.zig` 的 `Caches`：256 项直接映射，按字体的全局编号失效；查询缓存现在用在成对调整的覆盖和类上）又快 10～30%。
缓存放在上下文里每次清空会让短行变慢，所以放在按行复用的缓冲区里。剖析：
`vtune -collect hotspots -knob sampling-mode=sw -- bench-shape.exe Roboto`（参数是字体 / 文本名里的一段）。还慢在：连字集和上下文规则的逐条尝试、
跳过字形的迭代器、带边界检查的读数。

| 字体 / 文本 | 我们（ms） | HarfBuzz -O2（ms） | harfrust（ms） |
|---|---:|---:|---:|
| Roboto / en-thelittleprince | 27.1 | 8.2 | |
| Roboto / en-words | 35.4 | 14.8 | |
| Noto Nastaliq Urdu / fa-thelittleprince | 245.5 | 129.9 | 159.8 |
| Noto Nastaliq Urdu / fa-words | 267.9 | 164.0 | 201.1 |
| Noto Sans Devanagari / hi-words | 80.1 | 50.2 | 51.9 |
| Amiri / fa-thelittleprince | 117.1 | 71.0 | 71.5 |
| Source Serif Variable / react-dom | 263.4 | 128.6 | 127.9 |

调试和 HarfBuzz 不一致的用例：`zig build test-shape -- --filter <用例里的一段> --trace` 在每个查找后打印缓冲区（`Buffer.trace` 回调）；
本机没有 hb-shape，对照时把 `C:\code\refs\harfbuzz\src\harfbuzz.cc` 和一个几十行的 C 驱动（`hb_buffer_set_message_func` 打印每个查找前后的缓冲区）
用 `zig c++ -O2 -DHB_NO_MT` 编成临时工具（约 25 秒；加 `-DHB_DEBUG_APPLY=8` 还能看到每层嵌套查找），不进仓库。

| 阶段 | 内容 | 验收 |
|---|---|---|
| T1 | 用例和字体进仓库、`test-shape` 跑起来；hb-shape 输出格式；字形名（post 表、CFF 的 charset）、hmtx / vmtx 前进 | 每条用例都能跑出结果（不支持的报原因） |
| T2 | 缓冲区、Unicode 属性表、归一化、GDEF / GSUB / GPOS 全部查找、特性规划、默认整形器、可变字体、回退标记定位与 kern | 默认整形器的用例全过 |
| T3 | 复杂整形器（阿拉伯、希伯来、韩文、泰文、印度系、高棉、缅甸、USE、元音约束） | 对应用例全过 |
| T4 | AAT（morx、kerx、kern、trak） | 全部 7126 条用例通过 |
| T5 | 双向（UAX #9）、换行（UAX #14）、按脚本 / 方向 / 回退字体切分文字 | BidiTest、BidiCharacterTest、LineBreakTest 全过 |
| T6 | 接进界面换掉 simple_text；量性能（和 harfrust 的 hr-shape 比同一批文本）和文档站像素对照 | 文档站对照不比现在差、整形速度有数字 |

## 为什么是 harfrust

2026-11-30 克隆到 `C:\code\refs` 对比过 HarfBuzz（C++ 19 万行，当对照不移）、harfrust（Rust 4.6 万行，对齐 HarfBuzz 15.2.0，移了 7022 个 HarfBuzz 用例）、
rustybuzz（已被 harfrust 取代）、kb_text_shape（C 单文件，没有 AAT、没有现成测试集）、swash、allsorts（复杂文字不全或少维护）。
harfrust 能力最全、和 HarfBuzz 等价、有现成的对照用例，用户选了它。
