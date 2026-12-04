//! 主题包的目录（自己写的，不是上游文件；见 UPSTREAM.md）：把界面主题和编辑器配色方案编进程序。
//! 转换成组件库的主题在 src/ide/jetbrains_theme.zig。

/// 界面主题（*.theme.json：name、dark、editorScheme、colors、ui）
pub const themes = [_][]const u8{
    @embedFile("themes/ReSharperDark.theme.json"),
    @embedFile("themes/ReSharperDay.theme.json"),
    @embedFile("themes/ReSharperLight.theme.json"),
    @embedFile("themes/ReSharperNight.theme.json"),
    @embedFile("themes/RiderDark.theme.json"),
    @embedFile("themes/RiderDay.theme.json"),
    @embedFile("themes/RiderLight.theme.json"),
    @embedFile("themes/RiderMelonDark.theme.json"),
    @embedFile("themes/RiderMelonDay.theme.json"),
    @embedFile("themes/RiderMelonLight.theme.json"),
    @embedFile("themes/RiderMelonNight.theme.json"),
    @embedFile("themes/RiderNight.theme.json"),
    @embedFile("themes/VisualAssistDark.theme.json"),
    @embedFile("themes/VisualAssistDay.theme.json"),
    @embedFile("themes/VisualAssistLight.theme.json"),
    @embedFile("themes/VisualAssistNight.theme.json"),
    @embedFile("themes/VisualStudioDark.theme.json"),
    @embedFile("themes/VisualStudioDay.theme.json"),
    @embedFile("themes/VisualStudioLight.theme.json"),
    @embedFile("themes/VisualStudioNight.theme.json"),
};

/// 编辑器配色方案（IDEA 的 XML：<scheme name parent_scheme> 里的 colors 和 attributes）
pub const schemes = [_][]const u8{
    @embedFile("colorSchemes/ReSharperDark.xml"),
    @embedFile("colorSchemes/ReSharperLight.xml"),
    @embedFile("colorSchemes/RiderDark.xml"),
    @embedFile("colorSchemes/RiderIslandsDark.xml"),
    @embedFile("colorSchemes/RiderLight.xml"),
    @embedFile("colorSchemes/RiderMelonDark.xml"),
    @embedFile("colorSchemes/RiderMelonLight.xml"),
    @embedFile("colorSchemes/VisualAssistDark.xml"),
    @embedFile("colorSchemes/VisualAssistLight.xml"),
    @embedFile("colorSchemes/VisualStudioDark.xml"),
    @embedFile("colorSchemes/VisualStudioLight.xml"),
};
