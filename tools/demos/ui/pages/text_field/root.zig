//! TextField 文本框页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/text-field（`zw ui diff text_field`）。
//!
//! 和对面故意不同（记下）：值是调用方的 `std.ArrayList(u8)`，返回值的 changed / committed 代替 onUpdate / onSearch。
//! 暂时不同：“手机号…”一节的校验自己写（对面是 zod schema）；“统一定制”没有验证码框（OtpField 没做）；搜索结果用的 List。
const kit = @import("kit");
const site = @import("../../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "样式、尺寸与状态", "`variant` 有描边（surface）与浅底（soft），`size` 对应字号档位，`radius` 同按钮。不可用、只读、校验未通过的外观由 Field 统一给。", @import("appearance.zig"));
            site.example(g, "搜索框", "`searchField` 是带搜索图标、清空按钮的 TextField，名称与占位文字默认是“搜索”。文字每敲一个字都更新，本地过滤直接用它；返回值的 `committed` 只在该查的时候为真——停手 0.3 秒、按回车、清空，同一个词不重复，发请求用它。", @import("search.zig"));
            site.example(g, "手机号、身份证号、银行卡号", "`format` 让输入时自动分组显示（`phone_format`、`id_card_format`、`bank_card_format`，或自己写 `groups`）：缓冲里是去掉分隔的原文，不接受的字符输不进去、超出的截掉，光标跟在刚输的字后面。只分组，不校验内容：号段、校验位自己查。", @import("formats.zig"));
            site.example(g, "统一定制", "文本框、数字框、下拉共用输入框的外壳：在主题或 `g.provider` 里写 `variant` / `radius` / `size` 的默认值，`parts` 按部件追加样式（这里的前置图标用强调色）。框上显式写的仍然优先。", @import("customize.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "注册表单", "放进 Field：标签、说明、错误关联起来，并沿用 Field 的必填、不可用。`password` 带显示密码的按钮；`prefix` / `suffix` 是固定的文字（区号、域名），不进值里；`max_length` 加 `show_count` 显示字数。", @import("signup.zig"));
            site.example(g, "Textarea", "高度随内容在 `rows` 与 `max_rows` 之间增长（父级改值也会跟着变）；`fixed` 关掉自动增高、超出时滚动，`clearable` 在右上角放清空按钮。Enter 换行，↑↓ 在行间移动、Home / End 到本行两端；`show_count` 显示字数，超出 `max_length` 时变成危险色。", @import("comment.zig"));
            site.example(g, "图标、前后缀、清空与字数", "`icon` / `icon_end` 放在框的两头，`prefix` / `suffix` 是不算在值里的固定文字，`clearable` 有内容时显示清空按钮。Field 的 `err` 让框标红并显示错误。自己做的输入组件用 `characterCount` 显示字数，超出上限时变成危险色。", @import("adornments.zig"));
        }
    }
    site.keyboard(g, null, &.{
        .{ "Enter", "搜索框：立即触发 committed（不等停手）" },
    });
    site.apiHeading(g);
    site.propsTable(g, kit.text_field, "TextField / SearchField");
    site.propsTable(g, kit.textarea, "Textarea");
}
