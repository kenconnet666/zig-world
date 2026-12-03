# harfrust 的整形基准数据

- 上游：harfrust（https://github.com/harfbuzz/harfrust）的 `harfrust/benches/`，提交 88a044ee337c883a3d63e5870d063ddd3690a1d7（2026-11-30），
  本机克隆在 `C:\code\refs\harfrust`。
- 用途：`zig build bench-shape`（tools/bench/shape.zig）用和 harfrust 的 `benches/shaping.rs` 同样的字体和文本量整形速度，和 harfrust 对比。
- 内容：`fonts/` 原样复制（Roboto 是 Apache-2.0，见 `Roboto-LICENSE-APACHE.txt`；Amiri、Noto Sans Devanagari 是 OFL，见各自的
  LICENSE 文件；Noto Nastaliq Urdu、Source Serif Variable 也是 OFL，上游没有附许可文件）；`texts/` 只复制了基准用到的 6 个文本。
- 改动：无。
