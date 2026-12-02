//! Avatar 头像页：章节、顺序、两列的分法和示例内容同 vue-tsx-pro 文档站 /components/avatar（`zw ui diff avatar`）。
const kit = @import("kit");
const site = @import("../panel.zig");

pub fn render(g: *kit.Gui) void {
    {
        const cols = site.columns(g);
        defer cols.end();
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "基础用法", "名字是读屏念的名称，也用来生成首字母；没有图片（还没加载好、加载失败）时显示后备内容。`radius = .md` 用于团队、组织；后备内容的 `variant` 与 `tone` 同 Badge。", @import("avatar/basic.zig"));
            site.example(g, "用户按钮", "`userButton` 是头像 + 名字 + 箭头，做账号菜单的触发器（把返回值传给 `g.menu`）。写了 `description` 时多一行说明、占满一行，适合侧栏底部；`compact` 只剩头像，名字成为按钮的名称。", @import("avatar/account.zig"));
        }
        {
            const col = site.column(g);
            defer col.end();
            site.example(g, "头像组", "`avatarGroup` 把头像叠放，超过 `max` 的折叠成“+N”，读屏念“还有 N 人”；列表只拿到一部分时用 `total` 算 N。组里头像的大小随组的 `size`。", @import("avatar/group.zig"));
            site.example(g, "角标", "`indicator` 包住要标记的元素：计数超过 `max` 显示“99+”，0 时不显示（`show_zero` 时显示 0）；`dot` 是小圆点。数字对读屏隐藏，另有一句完整的 `label`。", @import("avatar/indicators.zig"));
        }
    }
    site.apiHeading(g);
    site.propsTable(g, kit.avatar, "Avatar");
    site.propsTable(g, kit.avatar.group, "AvatarGroup");
    site.propsTable(g, kit.indicator, "Indicator");
    site.propsTable(g, kit.user_button, "UserButton");
}
