# HarfBuzz 的数据表

- 上游：HarfBuzz 15.2.0（提交 35bd0fd6679f3c326ec507ecc4c0843f37a868e1，2026-11-30），本机克隆在 `C:\code\refs\harfbuzz`；许可见同目录的 `COPYING`（MIT 式）。
- `hb-ot-tag-table.hh`：BCP 47 语言标签 → OpenType 语言系统标签的对照表（HarfBuzz 用 `gen-tag-table.py` 从 OpenType 语言标签登记表和 IANA 语言子标签登记表生成，原样复制）。
  `zig build gen-langtags` 读它生成 `src/text/shape/lang_tags.zig`（两 / 三字母代码的表、一对多的表、屏蔽的代码、多个子标签的规则）。
- 改动：无。
- 更新：从新版 HarfBuzz 的 `src/` 复制这个文件，改上面的版本和提交号，再跑 `zig build gen-langtags`。
