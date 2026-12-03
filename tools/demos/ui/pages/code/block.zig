// 代码块：标题栏（文件名）、行号、强调的行
const kit = @import("kit");
pub const source = @embedFile("block.zig");

const code =
    \\import { createApp } from 'vue';
    \\import { createUi, forestTheme } from '@zerodep-dev/vue-tsx-pro-ui';
    \\import App from './App';
    \\
    \\createApp(App)
    \\  .use(createUi({ theme: forestTheme }))
    \\  .mount('#app');
;

pub fn demo(g: *kit.Gui) void {
    g.codeBlock(code, .{ .lang = .typescript, .title = "main.ts", .line_numbers = true, .highlight_lines = "2,6" });
}
