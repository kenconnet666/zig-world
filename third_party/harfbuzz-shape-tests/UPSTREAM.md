# HarfBuzz 的整形用例

- 上游：HarfBuzz 15.2.0，`test/shape/data`（提交 35bd0fd6679f3c326ec507ecc4c0843f37a868e1，2026-11-30），本机克隆在 `C:\code\refs\harfbuzz`。
- 用途：文字整形（移植 harfrust 的能力）的验收，`zig build test-shape` 逐条跑（见 docs/design/text.md）。
- 内容：三组用例原样复制，目录结构不变——
  - `in-house/`：HarfBuzz 自己的用例（字体和用例许可同 HarfBuzz，见 `COPYING-harfbuzz`；个别字体带自己的许可声明）；
  - `aots/`：Adobe 的 OpenType 测试套件（Apache-2.0，见 `aots/COPYING`）；
  - `text-rendering-tests/`：Unicode 的 text-rendering-tests（Apache-2.0，见 `text-rendering-tests/COPYING`）；`DISABLED` 是上游自己跳过的文件。
- 每个 `.tests` 文件一行一条：`字体;hb-shape 选项;码点;期望的序列化输出`，`#` 开头是注释，`@` 开头是整份文件的指令（如 `@shaper=ot`）。
- 改动：无（只复制了 `fonts/`、`tests/` 和许可说明，没有带上游的 meson 与更新脚本）。
- 更新：从新版 HarfBuzz 的 `test/shape/data` 重新复制这三个目录，改上面的版本和提交号。
