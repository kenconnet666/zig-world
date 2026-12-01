//! TextField 文本框页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/text-field（`zw ui diff text_field`）。
//!
//! 和对面故意不同（记下）：值是调用方的 `std.ArrayList(u8)`，返回值的 changed / committed 代替 onUpdate / onSearch。
//! 暂时不同（等组件做好再补）：“手机号、身份证号、银行卡号”（format）、“统一定制”、“Textarea”三节；
//! 注册表单里的密码框（显示 / 隐藏）和字数计数；图标一节里的 Textarea 和 CharacterCount；搜索结果用的 List；键盘说明表。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "样式、尺寸与状态", "`variant` 有描边（surface）与浅底（soft），`size` 对应字号档位，`radius` 同按钮。不可用、只读、校验未通过的外观由 Field 统一给。", @import("text_field/appearance.zig"));
            site.example(g, "搜索框", "`searchField` 是带搜索图标、清空按钮的 TextField，名称与占位文字默认是“搜索”。文字每敲一个字都更新，本地过滤直接用它；返回值的 `committed` 只在该查的时候为真——停手 0.3 秒、按回车、清空，同一个词不重复，发请求用它。", @import("text_field/search.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "注册表单", "放进 Field：标签、说明、错误关联起来，并沿用 Field 的必填、不可用。`prefix` / `suffix` 是固定的文字（区号、域名），不进值里。", @import("text_field/signup.zig"));
            site.example(g, "图标、前后缀与清空", "`icon` / `icon_end` 放在框的两头，`prefix` / `suffix` 是不算在值里的固定文字，`clearable` 有内容时显示清空按钮。Field 的 `err` 让框标红并显示错误。", @import("text_field/adornments.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.text_field, "TextField / SearchField");
}
