# Vulkan 注册表（vk.xml）

- 上游：https://github.com/KhronosGroup/Vulkan-Headers（`registry/vk.xml`）
- 版本：`VK_HEADER_VERSION 363`（Vulkan 1.4.363），拷自本机 Vulkan SDK `C:\VulkanSDK\1.4.363.1\share\vulkan\registry\vk.xml`（SHA-256 前 16 位 `644C562D10AD2073`）
- 许可：Apache-2.0 OR MIT（文件头的 SPDX 声明，原样保留）
- 用法：数据进仓库，`tools/gen/vk` 生成 `src/gpu/vulkan/vk.zig`（`zig build gen-vk`）。没有改任何内容。

## 同步上游

装新的 Vulkan SDK（或从 Vulkan-Headers 取 `registry/vk.xml`）后整个替换本文件夹里的 `vk.xml`，更新上面的版本和哈希，
跑 `zig build gen-vk`，再 `zig build test`。
