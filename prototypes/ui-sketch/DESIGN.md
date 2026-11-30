# Zig 组件库的写法（原型，Zig 0.17.1）

结合 vue-tsx-pro 的组件模型（配方、档位、组合档位、默认值层、上下文、部件）和 Zig 的特性（参数结构体、编译期反射、`@Struct` 造类型、`defer`、可空捕获），做成即时模式的界面库。
标 **已验证** 的在本目录的原型里编译、运行、测过；标 **设计** 的还没写代码。

```
src/ui/      内核：sx.zig（样式值）recipe.zig（配方）meta.zig（从类型生成主题、多语言、文档）tree.zig（节点树、状态、上下文、缓存）root.zig（对外入口）
src/kit/     组件：一个组件一个文件；root.zig 是登记表
src/main.zig 演示（四帧：空闲 → 点击 → 排序 + 打字 → 换语言和主题）
src/bench.zig 构建阶段基准
```

在仓库根目录：`zig build run-sketch`（演示）、`zig build test`、`zig build bench-sketch -Doptimize=fast`。

## 1. 用组件的人怎么写

```zig
fn build(u: *ui.Ui, app: *App) void {
    const c = u.card(.{ .title = "岩石材质" });
    defer c.end();

    if (u.textField("名称", &app.material.name, .{ .placeholder = "输入名称", .clearable = true }).committed)
        app.renamed += 1;

    if (u.collapsible("全部参数", .{ .default_open = true })) |s| {   // 收起时整段不执行
        defer s.end();
        _ = u.propertyGrid("参数", &app.material);                     // 按字段类型生成控件
    }

    {
        const g = u.buttonGroup(.{ .variant = .outline, .tone = .neutral });   // 组里按钮的默认外观
        defer g.end();
        if (u.button("保存", .{ .icon = .save, .variant = .solid, .tone = .accent }).clicked) app.saved += 1;
        _ = u.button("另存为", .{});                                    // outline + neutral，来自按钮组
        _ = u.button("导出", .{ .loading = true, .parts = .{ .spinner = .{ .base = .{ .foreground = .accent } } } });
    }

    _ = u.dataTable(Entity, "实体", app.entities, .{
        .columns = .{ .id = .{ .title = "编号", .sortable = true }, .name = .{ .title = "名称", .sortable = true }, .kind = .{ .title = "类型" } },
        .sort = &app.sort,
    });
}
```

| vue-tsx-pro | 这里 | 状态 |
|---|---|---|
| props 解构 + 默认值 | 参数结构体，字段带默认值，枚举写 `.danger` | 已验证 |
| `children` | `defer x.end()` 的作用域；可空作用域 `if (u.collapsible(..)) \|s\|` | 已验证 |
| `onClick` / `onXxx` | 返回值 `.clicked` / `.changed` / `.committed` | 已验证 |
| `_value` 双向绑定 | 传指针 `&app.name`；需要撤销时改副本、`committed` 时提交命令 | 已验证 |
| 受控 / 非受控 | `open: ?*bool = null`：传指针受控，不传时状态按元素 id 存在内核 | 已验证（collapsible、data_table 的排序） |
| `sx` / `propsIcon` | `.sx`（根）和 `.parts`（任意部件，按状态分 base / hover / pressed / focus / disabled） | 已验证 |
| 列定义 `{ key: 'name' }` | 列的类型就是"行类型每个字段一个 `?Column`"，字段名写错编译不过 | 已验证 |
| `useLang` 文案 | `u.t(.clear)`；每种语言一张表，漏一条编译不过 | 已验证 |

## 2. 写组件的人怎么写

以按钮为例（`src/kit/button.zig`，不算空行 112 行，含 10 条属性说明和 36 条组合档位的生成；整个原型约 1650 行）：

```zig
pub const Part = enum { root, icon, label, icon_end, spinner, pub const component = "button"; };

/// 外观档位：字段的默认值就是组件自己的默认外观
pub const Look = struct { variant: Variant = .solid, tone: Tone = .accent, size: Size = .inherit, radius: ui.Radius = .md };

pub const Options = struct {
    variant: ?Variant = null,   // 外观字段可空：null = 没写，交给按钮组、主题、默认值
    tone: ?Tone = null,
    ...
    sx: ui.Sx = .{},
    parts: ui.PartStyles(Part) = .{},
    pub const docs = .{ .variant = "样式……", ... };   // 漏写一条编译不过
};

pub const recipe: ui.Recipe(Part, Look) = .{
    .base = .{ .root = .{ .base = .{ .direction = .row, .gap = .sm, ... }, .focus = .{ .ring = .accent } } },
    .variants = .{
        .variant = .{ .link = .{ .root = .{ .base = .{ .padding_x = .none } } } },
        .size = ui.axisTable(Part, .root, "text_size", Size),      // 取值同名映射，对应 variantOf(fontSizeStyles)
        .radius = ui.axisTable(Part, .root, "radius", ui.Radius),
    },
    .compound = &tone_compounds,   // 样式 × 色调 36 条，按 token 命名规律编译期生成
};

pub fn button(u: *ui.Ui, label: []const u8, o: Options) ui.Response {
    const group: ui.Partial(Look) = if (u.inject(Group)) |g| g.look else .{};
    const look = ui.resolveLook(Look, o, &.{ group, u.themeDefaults(@This()) });
    const el = u.open(Part, label, u.recipeParts(@TypeOf(recipe), &recipe, look), o.sx, o.parts);
    defer el.close();
    el.setDisabled(o.disabled or o.loading);
    if (o.icon) |i| el.leaf(.icon, @tagName(i));
    el.leafWith(.label, label, if (o.loading) &hidden_label else null);
    if (o.loading) el.leaf(.spinner, u.t(.loading));
    return el.response();
}
```

### 2.1 配方（已验证）

- `Recipe(Part, Look)` 是**编译期生成的类型**：`base` 是"每个部件一个 Style"，`variants` 是"Look 的每个档位一张取值 → 部件样式的表"，`compound` 的 `when` 是 `Partial(Look)`。档位名、取值名、部件名写错都是编译错误。
- 合并顺序和 vue-tsx-pro 一样：基础 < 各档位 < 组合档位 < 主题定制 < 调用方 `sx` / `parts`。
- **组合档位按命名规律生成**：vue-tsx-pro 里 6 种样式 × 6 种色调手写了 36 条；这里一个编译期循环拼 token 名（`tone ++ "_soft_hover"`），新加的色调少配一个 token 就编译不过（原型里真的撞上过：漏了 neutral 一组）。

### 2.2 外观的默认值层（已验证）

`resolveLook(Look, explicit, layers)`：显式写的 > 上下文（按钮组）> 主题的 `button.defaults` > `Look` 字段的默认值。逐字段编译期展开；参数里的外观字段没写成可空会编译报错。

### 2.3 主题按登记表生成（已验证）

`kit/root.zig` 的 `components` 登记表 → `meta.ThemeOf` 生成主题的结构：每个组件一个字段（名字是部件枚举声明的 `component`），里面是 `defaults: Partial(Look)` 和 `styles: PartStyles(Part)`：

```zig
const theme: ui.Theme = .{ .button = .{ .defaults = .{ .radius = .full }, .styles = .{ .icon = .{ .base = .{ .height = .lg } } } } };
```

组件名、部件名、档位取值写错都是编译错误；有配方的组件忘了登记也编译不过（内核按组件名取主题定制）。读 jsonc 时按这个类型逐字段严格解析（设计，和 Rust 版 `Theme::from_jsonc` 同样的严格规则）。

### 2.4 上下文（已验证）

`u.provide(T, value)` 挂在当前打开的元素上，元素关闭时自动撤掉；`u.inject(T)` 取最近一层。按类型区分（每个类型一个唯一地址当 id），值复制进帧 arena。按钮组用它把外观交给组里的按钮。

### 2.5 从类型生成的东西（已验证）

- 属性表：`ui.propsDoc(button.Options)` 编译期遍历字段，生成"名字 / 类型 / 默认值 / 说明"。
- 属性面板：`u.propertyGrid("参数", &material)` 按字段类型选控件；结构体里写 `pub const labels = .{ .roughness = "粗糙度" }` 就用中文名。
- 数据表的列、排序比较、单元格格式化：都按行类型的字段编译期展开。
- 多语言表：`Lang(Msg).init(.{ ... })`，参数类型没有默认值，漏一条编译不过。

## 3. 性能

### 3.1 实测（`zig build bench-sketch -Doptimize=fast`，本机，200 帧中位数，只量构建阶段）

| 场景 | 节点 | 构建 ms | 每帧分配 | 每节点 ns | Rust 版构建 ms（overhaul-plan §1，每帧分配） |
|---|---|---|---|---|---|
| 1000 个按钮 | 2001 | **0.090** | 0 | 45 | 1.83（3038） |
| 1000 个按钮，36 种外观混排 | 2335 | 0.135 | 0 | 58 | — |
| 1 万行文字（不虚拟化） | 10001 | **0.475** | 0 | 48 | 8.97（10036） |
| 1 万行文字（虚拟列表） | 100 | 0.009 | 0 | 91 | — |
| 1 万行数据表（虚拟滚动，按名称排序） | 110 | 0.008 | 0 | 68 | 0.25（503） |
| 100 行表单 | 177 | 0.010 | 0 | 58 | 0.60（2309） |

样式叠加 `Sx.then`：SWAR 整字运算 **4.9 ns**，逐字段写法 28.5 ns。

**不是同口径对比**：Rust 版的"构建"里节点更重（完整的 Style、String 标签、排版树的节点、文字对象），而原型的节点只到"部件 + 样式指针 + 标记"。差距的大头来自下面这些**设计**，不是语言——这些做法在 Rust 里一样能用（和 ECS 实测的结论一致：分配方式比语言重要）。

### 3.2 让它快的设计

1. **节点只存样式指针（8 字节）**：多数节点直接指向配方缓存里的 `Style`，不复制；调用方有覆盖时才在帧 arena 里合成一份（`tree.zig` 的 `compose`）。
2. **配方按选择缓存**：`recipeParts` 以"配方地址 + 档位选择打包成的整数"为键，第一次算出各部件样式（含主题定制）存进跨帧 arena；之后一次哈希查表。换主题清缓存。对应 vue-tsx-pro 的 `layerCache`。
3. **`Sx` 是 128 位紧凑值**：16 个 4 位档位 + 8 个 8 位颜色，0 = 没写；叠加用 SWAR：把每条通道的位或到最低位、乘以通道全 1 得到掩码，`(a & ~m) | (b & m)`，没有分支。`Style` 按五种状态各一个 `Sx`，共 80 字节。悬停、按下只在绘制时 `resolve`，不触发重建（和 Rust 版重画捷径同一个思路）。
4. **每帧零分配**：节点数组、栈、帧 arena 都保留容量；字符串优先引用静态字符串和调用方数据（数据表的字符串列直接引用行数据），格式化的进帧 arena。
5. **虚拟化靠迭代器**：`while (list.next()) |row|` 只交出看得见的行，看不见的行根本不执行界面代码。
6. **排序结果跨帧缓存**：行数据（指针 + 长度）和排序条件没变就复用排好的下标。

### 3.3 还没做的性能设计（设计）

- **记忆化子树**：`if (u.memo(key, .{ app.log_version })) |m| { defer m.end(); ... }`，依赖没变时把上一帧这段节点整块复制过来、返回 null 跳过。前提是节点里的文字不指向帧 arena：改成 `TextId`（跨帧的文字缓存，顺带缓存排版结果），按"多少帧没用到"淘汰。
- **节点按列存**（`std.MultiArrayList`）：排版只碰 rect 和样式，命中测试只碰 id 和 rect。
- **排版**：自己写 flex 排版（参考 Clay、Taffy），按节点 id 缓存上一帧的测量结果；文字排版用 C 库（HarfBuzz / kb_text_shape），结果按 `TextId` 缓存。

## 4. 更多细节（设计）

- **表单**：结构体 + 规则声明，代替 zod：
  ```zig
  const Signup = struct {
      email: Text = .{}, age: u8 = 0,
      pub const rules = .{ .email = .{ .required = true, .format = .email }, .age = .{ .min = 18 } };
      pub const labels = .{ .email = "邮箱", .age = "年龄" };
  };
  if (u.form(Signup, &form_state, .{})) |f| { defer f.end(); f.field(.email, .{}); f.field(.age, .{}); if (f.submit("注册")) |values| api.signup(values); }
  ```
  校验、必填标记、输入框的最大长度、数字框的范围都从 `rules` 编译期推出；错误按 `std.meta.FieldEnum(Signup)` 存成数组；"失焦后才显示错误、提交过一次后实时显示"的规则和 vue-tsx-pro 的 useForm 一样。
- **浮层**（Dialog / Popover / Tooltip）：`if (u.dialog(&open, .{ .title = "编辑" })) |d| { defer d.end(); ... }`；浮层节点进单独的层，主树建完后排版、绘制在上面。命令式的 `useDialog` 对应"应用里列一个对话框枚举 + 状态"，内容用函数指针加上下文指针（Zig 没有闭包）。
- **按钮组相连的圆角**：上下文里带方向和子项序号，配方加一个 `position` 档位（first / middle / last）。
- **延迟显示加载**（vue-tsx-pro 的 useDelayedLoading）：按元素 id 存开始时间，超过阈值才换成转圈。
- **无障碍**：部件枚举旁声明角色 `pub const roles = .{ .root = .button }`，读屏树从节点树生成（Windows UIA）。
- **测试**：按 `component` / `part` 查节点（对应 vue-tsx-pro 的 `data-scope` / `data-part`），无头跑几帧断言。
- **局部主题**（Provider）：主题补丁栈，配方缓存的键带上补丁栈的版本号。
- **中文排序**：数据表的字符串比较现在按字节，要换成平台的排序规则（Rust 版已有 Collator 接口）。
- **热重载**：界面代码编成 DLL，`export fn update(state: *State, ui: *Ui) callconv(.c) void`；换库时状态按字段名搬迁（和属性面板同一套反射）；开发时开增量、不走安装步骤，改一个函数约 0.2 秒编完。

## 5. 代价和约定

- **没有闭包**：渲染回调（renderDetail、footer）要么写成作用域 / 迭代器（首选），要么函数指针 + 上下文指针。
- **反射读不到文档注释**：属性说明单独写 `docs` 声明（漏写编译报错，算半个好处）。
- **组件挂到 `Ui` 上要在 `tree.zig` 登记一行**（没有 `usingnamespace`），主题能定制的组件还要在 `kit/root.zig` 登记。
- **`Sx` 只有 128 位**：16 个档位 + 8 个颜色。加字段要加一个字；任意数值（像素、百分比）不进 `Sx`，作为组件参数单独传（对应 vue-tsx-pro 动态值走 CSS 变量）。
- **参数结构体偏大**：`parts` 是"部件数 × 80 字节"（按钮 400 字节）。实测每个按钮节点 45 ns，目前不成问题；部件多的组件可以改成 `?*const PartStyles`。
- **叶子的 id 按在元素里的序号**：可选的叶子（有没有图标）出现时，后面叶子的 id 会变。需要稳定身份的子项（表格行、列表项）用 `u.key(..)`。
- **编译错误信息长**：生成的类型名会整个打出来。
- **内存安全靠约定**：节点、帧 arena 里的东西只活一帧；跨帧的放 `u.state`。调试构建的安全检查查得到越界和非法枚举值，查不到悬垂指针。
