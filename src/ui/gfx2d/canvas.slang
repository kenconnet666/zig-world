// 二维画布：一个实例一个图元（圆角矩形、阴影、矢量路径），一次绘制画完，按实例顺序叠放。
// 所有坐标是物理像素，左上角为原点、y 向下；颜色是线性空间、预乘透明度。
//
// 矢量路径用 Slug 算法（Eric Lengyel，MIT / Apache-2.0，专利已捐给公有领域；参考实现见 C:\code\refs\Slug）。
// 和参考实现的不同：曲线和条带数据放在存储缓冲区里按设备地址读（不用贴图），控制点用 f32，
// 一条曲线的三个控制点连续存放；路径的 em 坐标由实例里的缩放和平移从像素坐标反算（界面里没有旋转，不需要动态外扩）。
//
// 移植自 world_engine `crates/render2d/shaders/canvas.slang`。和 Rust 版不同（自己定的）：位图是 bindless 表里的 sRGB 贴图，
// 硬件采样（解 sRGB + 双线性），不再按设备地址读像素、在着色器里手算；贴图里存的是“线性空间预乘后再编码成 sRGB”的值，
// 解码后正好是线性预乘色，插值时透明边缘不会混入不可见像素的颜色。

static const uint KIND_RECT = 0;
static const uint KIND_SHADOW = 1;
static const uint KIND_PATH = 2;
static const uint KIND_LINE = 3;
static const uint KIND_BAND = 4;
static const uint KIND_ARC = 5;
static const uint KIND_BITMAP = 6;
static const uint KIND_BLUR = 7;

// 和 src/gfx2d/canvas.zig 的 Prim 一一对应，每个字段 16 字节对齐
struct Prim
{
    float4 rect;    // 盒子：x0 y0 x1 y1
    float4 clip;    // 裁剪矩形：x0 y0 x1 y1
    float4 color;   // 填充色 / 阴影色 / 路径颜色
    float4 color2;  // 渐变终点色
    float4 radii;   // 矩形和阴影：四个圆角 tl tr br bl；路径：em → 像素的缩放 sx sy 和平移 tx ty
    float4 params;  // 矩形：边框宽、渐变角度（弧度）；阴影：模糊半径、扩展
    float4 extra;   // 矩形：边框颜色
    uint4 info;     // kind、路径记录的起点（words 里的下标）/ 贴图下标、是否渐变、保留
    float4 fadeX;   // 横向渐隐遮罩：左边 x 从 .x 到 .y 透明→不透明，右边从 .z 到 .w 不透明→透明（两端相等是没有）
};

// 和 src/gfx2d/render.zig 的 Push 一一对应
struct Push
{
    Prim* prims;
    float* curves;  // 每条曲线 6 个 float：p1 p2 p3
    uint* words;    // 路径记录：条带表和曲线下标
    float2 viewport;
    uint sampler;   // 位图用的采样器（bindless 表里的下标）
    uint backdrop;  // 背景模糊采样的目标拷贝（bindless 表里的下标）
};

[[vk::push_constant]] ConstantBuffer<Push> pc;
[[vk::binding(0, 0)]] Texture2D textures[];
[[vk::binding(1, 0)]] SamplerState samplers[];

struct VOut
{
    float4 pos : SV_Position;
    float2 px : PIXEL;
    float2 em : EM;
    nointerpolation uint id : PRIM;
};

[shader("vertex")]
VOut vsMain(uint vid : SV_VertexID, uint iid : SV_InstanceID)
{
    Prim p = pc.prims[iid];
    // 外扩一个像素给抗锯齿；阴影按模糊范围外扩
    float margin = 1.0;
    if (p.info.x == KIND_SHADOW)
        margin = p.params.x * 1.5 + p.params.y + 1.0;
    float4 r = float4(p.rect.xy - margin, p.rect.zw + margin);
    // 四边形先裁到裁剪矩形里，少画被裁掉的像素
    r = float4(max(r.xy, p.clip.xy), min(r.zw, p.clip.zw));

    // 两个三角形：0 1 2 / 1 3 2，角的编号 bit0 是 x、bit1 是 y
    static const uint corners[6] = { 0, 1, 2, 1, 3, 2 };
    uint c = corners[vid];
    float2 px = float2(((c & 1u) != 0u) ? r.z : r.x, ((c & 2u) != 0u) ? r.w : r.y);

    VOut o;
    o.pos = float4(px / pc.viewport * 2.0 - 1.0, 0.0, 1.0);
    o.px = px;
    float2 samplePx = px;
    if (p.info.x == KIND_PATH && p.info.w != 0) {
        float2 d = px - p.extra.zw;
        samplePx = p.extra.zw + float2(dot(d, p.extra.xy), dot(d, float2(-p.extra.y, p.extra.x)));
    }
    o.em = p.info.x == KIND_PATH ? (samplePx - p.radii.zw) / p.radii.xy : float2(0.0);
    o.id = iid;
    return o;
}

// 圆角矩形的有向距离（iq 的写法）：p 相对中心，b 是半宽高，r 是四个圆角 tl tr br bl
float sdRoundBox(float2 p, float2 b, float4 r)
{
    float rr = (p.x > 0.0) ? ((p.y > 0.0) ? r.z : r.y) : ((p.y > 0.0) ? r.w : r.x);
    float2 q = abs(p) - b + rr;
    return min(max(q.x, q.y), 0.0) + length(max(q, float2(0.0))) - rr;
}

float srgbToLinear(float x) {
    return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4);
}

float linearToSrgb(float x) {
    x = saturate(x);
    return x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1.0 / 2.4) - 0.055;
}

// 浏览器（Skia、DirectWrite）在 sRGB 空间混合文字和矢量图形的边缘、半透明的颜色：同样的覆盖率，浅底上的深色字更“实”、深底上的浅色字更细。
// 这里在线性空间混合（sRGB 帧缓冲），把不透明度换算成 sRGB 空间混合的等效值。不知道底色：深色当它叠在白底上、浅色当它叠在黑底上，
// 按颜色的亮度（带上它自己的 sRGB 值 s）在 sRGB 里混合再反解：白底是 (1 - lin(a·s + 1 - a)) / (1 - L)，黑底是 lin(a·s) / L，
// 两者按 s 平滑过渡（同 Skia 按画笔亮度选伽马表的做法）。黑 / 白字时就是 1 - lin(1 - a) / lin(a)；正文色（#202020 一类的深灰）
// 叠在白底上也和浏览器一致。字重、字的深浅、不可用时变淡的程度才和网页对得上（同 Color.browserBlended）
float browserCoverage(float a, float4 color) {
    float lum = saturate(dot(color.rgb / max(color.a, 1.0 / 65536.0), float3(0.2126, 0.7152, 0.0722)));
    float s = linearToSrgb(lum);
    float dark = (1.0 - srgbToLinear(a * s + 1.0 - a)) / max(1.0 - lum, 1.0 / 4096.0);
    float light = srgbToLinear(a * s) / max(lum, 1.0 / 4096.0);
    // 深色（sRGB < 0.25）只用白底的、浅色（> 0.75）只用黑底的，中间平滑过渡
    return saturate(lerp(dark, light, smoothstep(0.25, 0.75, s)));
}

// sRGB 预乘色 → 线性预乘：半透明的换成在 sRGB 空间混合的等效不透明度（同 Color.browserBlended）。
// 渐变在 sRGB 空间插值完再换（同浏览器），叠在下层上的透明 → 黑（取色器的色板）才和网页一样深
float4 fromSrgbPremul(float4 c) {
    if (c.a <= 0.0) return float4(0.0);
    float3 u = c.rgb / c.a;
    float3 l = float3(srgbToLinear(u.r), srgbToLinear(u.g), srgbToLinear(u.b));
    float a = c.a >= 1.0 ? 1.0 : browserCoverage(c.a, float4(l, 1.0));
    return float4(l * a, a);
}

// 从顶边中点顺时针沿描边中心线（离外边 bw / 2）量弧长，各角可用不同半径；perimeter 是整圈长
float perimeterAt(float2 q, float2 halfSize, float4 radii, float bw, out float perimeter)
{
    float2 halfLine = max(halfSize - bw * 0.5, float2(0.0));
    float4 radius = max(radii - bw * 0.5, float4(0.0));
    float4 sides = halfLine.x + halfLine.y - (2.0 - 1.5707963) * radius;
    perimeter = dot(sides, float4(1.0));
    float r = q.y <= 0 ? (q.x >= 0 ? radius.y : radius.x) : (q.x >= 0 ? radius.z : radius.w);
    float2 straight = halfLine - r;
    float2 corner = abs(q) - straight;
    float quarter = straight.x + 1.5707963 * r + straight.y;
    float at;
    if (all(corner > 0.0))
        at = straight.x + r * atan2(corner.x, corner.y);
    else if (corner.y >= corner.x)
        at = min(abs(q.x), straight.x);
    else
        at = quarter - min(abs(q.y), straight.y);
    if (q.y > 0.0)
        at = sides.y + sides.z + (q.x >= 0.0 ? -at : at);
    else if (q.x < 0.0)
        at = perimeter - at;
    return at;
}

// 矩形的填充色（线性预乘）：实色、扫光、线性渐变、色相彩虹、棋盘格、径向渐变、沿边框的光带（info.z）
float4 rectFill(Prim p, float2 px, float2 q, float2 halfSize)
{
    uint mode = p.info.z;
    if (mode == 5u)
    {
        // 径向：中心在 rect.xy + params.zw，到半径 params.y 处是 color2（sRGB 预乘插值，同 CSS）
        float t = saturate(length(px - p.rect.xy - p.params.zw) / max(p.params.y, 1e-4));
        return fromSrgbPremul(lerp(p.color, p.color2, t));
    }
    if (mode == 6u)
    {
        // 流光：头部在周长的 params.z，往后 params.y 长；头 color2 → 中段 color → 尾部透明（同 CSS 的三个色标）
        float perimeter;
        float at = perimeterAt(q, halfSize, p.radii, p.params.x, perimeter);
        float behind = frac(p.params.z - at / max(perimeter, 1e-4)) * perimeter;
        float s = behind / max(p.params.y, 1e-4);
        if (s >= 1.0)
            return float4(0.0);
        return fromSrgbPremul(s < 0.5 ? lerp(p.color2, p.color, s * 2.0) : lerp(p.color, float4(0.0), s * 2.0 - 1.0));
    }
    if (mode == 2u)
    {
        float x = q.x / max(halfSize.x * 2.0, 1e-4) + 0.5;
        return lerp(p.color, p.color2, saturate(1.0 - abs(x - p.params.y) / 0.35));
    }
    if (mode == 4u)
    {
        // 棋盘格：从左上角按 cell 排，横竖格号之和是奇数的用 color（同 repeating-conic-gradient 的右上、左下象限）
        float2 cell = floor((px - p.rect.xy) / max(p.params.y, 1.0));
        return abs(fmod(cell.x + cell.y, 2.0)) > 0.5 ? p.color : p.color2;
    }
    if (mode != 1u && mode != 3u)
        return p.color;
    // 渐变线的长度同 CSS：方向上两角的投影
    float2 dir = float2(cos(p.params.y), sin(p.params.y));
    float extent = abs(halfSize.x * dir.x) + abs(halfSize.y * dir.y);
    float t = saturate(dot(q, dir) / max(extent * 2.0, 1e-4) + 0.5);
    if (mode == 1u)
        return fromSrgbPremul(lerp(p.color, p.color2, t));
    // 色相 t × 360°：饱和度、明度拉满的 HSV → sRGB（逐段线性，同 CSS 七个色标之间的 sRGB 插值）
    float3 rgb = saturate(abs(fmod(t * 6.0 + float3(0.0, 4.0, 2.0), 6.0) - 3.0) - 1.0);
    return float4(srgbToLinear(rgb.r), srgbToLinear(rgb.g), srgbToLinear(rgb.b), 1.0);
}

// 虚线周期取整，使闭合轮廓首尾相接；一段实线约为两倍线宽，空隙约为一倍。
float dashCoverage(float at, float extent, float width)
{
    float period = extent / max(1.0, round(extent / max(3.0 * width, 0.001)));
    float distance = abs(frac(at / max(period, 0.001) + 0.5) - 0.5) * period;
    return saturate(period / 3.0 + 0.5 - distance);
}

// 从顶边中点顺时针沿描边中心线量弧长，各角可用不同半径。
float perimeterDash(float2 q, float2 halfSize, float4 radii, float bw)
{
    float perimeter;
    float at = perimeterAt(q, halfSize, radii, bw, perimeter);
    return dashCoverage(at, perimeter, bw);
}

float4 shadeRect(Prim p, float2 px)
{
    float2 center = (p.rect.xy + p.rect.zw) * 0.5;
    float2 halfSize = (p.rect.zw - p.rect.xy) * 0.5;
    float2 q = px - center;
    float outer = saturate(0.5 - sdRoundBox(q, halfSize, p.radii));
    if (p.info.w != 0u)
    {
        float circle = saturate(0.5 + p.params.z - length(px - p.rect.xy - p.params.xy));
        return p.color * (outer * circle);
    }
    float4 fill = rectFill(p, px, q, halfSize);
    float bw = p.params.x;
    if (p.info.y == 2u || p.info.y == 3u)
    {
        bool horizontal = p.info.y == 2u;
        float extent = 2.0 * (horizontal ? halfSize.x : halfSize.y);
        float width = 2.0 * (horizontal ? halfSize.y : halfSize.x);
        return fill * (outer * dashCoverage(horizontal ? px.x - p.rect.x : px.y - p.rect.y, extent, width));
    }
    if (bw <= 0.0)
        return fill * outer;
    float inner = saturate(0.5 - sdRoundBox(q, max(halfSize - bw, float2(0.0)), max(p.radii - bw, float4(0.0))));
    // 只画外边一圈（ring）：填充只在边框带里
    if (p.info.y == 4u)
        return fill * (outer - inner);
    if (p.info.y == 1u && outer > inner)
    {
        float border = (outer - inner) * perimeterDash(q, halfSize, p.radii, bw);
        return fill * (outer - border) + p.extra * border;
    }
    return fill * inner + p.extra * (outer - inner);
}

// ---- 阴影：Evan Wallace, "Fast Rounded Rectangle Shadows" ----

float gaussian(float x, float sigma)
{
    return exp(-(x * x) / (2.0 * sigma * sigma)) / (2.5066283 * sigma);
}

float2 erf2(float2 x)
{
    float2 s = sign(x);
    float2 a = abs(x);
    float2 y = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
    y *= y;
    return s - s / (y * y);
}

float shadowX(float x, float y, float sigma, float corner, float2 half)
{
    float delta = min(half.y - corner - abs(y), 0.0);
    float curved = half.x - corner + sqrt(max(0.0, corner * corner - delta * delta));
    float2 integral = 0.5 + 0.5 * erf2((x + float2(-curved, curved)) * (0.70710678 / sigma));
    return integral.y - integral.x;
}

float4 shadeShadow(Prim p, float2 px)
{
    float spread = p.params.y;
    float2 lo = p.rect.xy - spread;
    float2 hi = p.rect.zw + spread;
    float sigma = max(p.params.x * 0.5, 0.5);
    float corner = max(max(p.radii.x, p.radii.y), max(p.radii.z, p.radii.w)) + spread;
    float2 center = (lo + hi) * 0.5;
    float2 half = (hi - lo) * 0.5;
    corner = min(corner, min(half.x, half.y));
    float2 q = px - center;
    float low = q.y - half.y;
    float high = q.y + half.y;
    float start = clamp(-3.0 * sigma, low, high);
    float end = clamp(3.0 * sigma, low, high);
    float step = (end - start) / 4.0;
    float y = start + step * 0.5;
    float v = 0.0;
    for (int i = 0; i < 4; i++)
    {
        v += shadowX(q.x, q.y - y, sigma, corner, half) * gaussian(y, sigma) * step;
        y += step;
    }
    return p.color * v;
}

// ---- 矢量路径：Slug ----

uint rootCode(float y1, float y2, float y3)
{
    uint i1 = asuint(y1) >> 31u;
    uint i2 = asuint(y2) >> 30u;
    uint i3 = asuint(y3) >> 29u;
    uint shift = (i2 & 2u) | (i1 & ~2u);
    shift = (i3 & 4u) | (shift & ~4u);
    return (0x2E74u >> shift) & 0x0101u;
}

float2 solveHoriz(float4 p12, float2 p3)
{
    float2 a = p12.xy - p12.zw * 2.0 + p3;
    float2 b = p12.xy - p12.zw;
    float ra = 1.0 / a.y;
    float rb = 0.5 / b.y;
    float d = sqrt(max(b.y * b.y - a.y * p12.y, 0.0));
    float t1 = (b.y - d) * ra;
    float t2 = (b.y + d) * ra;
    if (abs(a.y) < 1.0 / 65536.0)
    {
        t1 = p12.y * rb;
        t2 = t1;
    }
    return float2((a.x * t1 - b.x * 2.0) * t1 + p12.x, (a.x * t2 - b.x * 2.0) * t2 + p12.x);
}

float2 solveVert(float4 p12, float2 p3)
{
    float2 a = p12.xy - p12.zw * 2.0 + p3;
    float2 b = p12.xy - p12.zw;
    float ra = 1.0 / a.x;
    float rb = 0.5 / b.x;
    float d = sqrt(max(b.x * b.x - a.x * p12.x, 0.0));
    float t1 = (b.x - d) * ra;
    float t2 = (b.x + d) * ra;
    if (abs(a.x) < 1.0 / 65536.0)
    {
        t1 = p12.x * rb;
        t2 = t1;
    }
    return float2((a.y * t1 - b.y * 2.0) * t1 + p12.y, (a.y * t2 - b.y * 2.0) * t2 + p12.y);
}

// 读第 c 条曲线，换成相对采样点的坐标
void loadCurve(uint c, float2 rc, out float4 p12, out float2 p3)
{
    uint o = c * 6u;
    p12 = float4(pc.curves[o], pc.curves[o + 1u], pc.curves[o + 2u], pc.curves[o + 3u]) - float4(rc, rc);
    p3 = float2(pc.curves[o + 4u], pc.curves[o + 5u]) - rc;
}

// 从一个 32 位字中取出路径内的曲线下标；三种宽度共用同一条着色路径。
uint curveIndex(uint list, uint k, uint packing, uint base)
{
    uint bits = 32u >> packing;
    uint lane = k & ((1u << packing) - 1u);
    uint word = pc.words[list + (k >> packing)];
    return base + ((word >> (lane * bits)) & (0xFFFFFFFFu >> (32u - bits)));
}

// 路径记录（words 里从 s 开始）：
//   [s+0] 低 8 位是每轴条带数，高位是下标打包档位  [s+1] 路径的第一条曲线  [s+2..s+3] 条带缩放  [s+4..s+5] 条带偏移
//   [s+6 ...] 条带表：先横条带、再竖条带，每个两个字：曲线数、曲线下标表在 words 里的起点
// 横条带里的曲线按最大 x 从大到小排，竖条带里的按最大 y 从大到小排
float pathCoverage(uint s, float2 rc, float2 emsPerPixel)
{
    float2 ppe = 1.0 / emsPerPixel;
    uint header = pc.words[s];
    uint bands = header & 255u;
    uint packing = header >> 8u;
    uint base = pc.words[s + 1u];
    float2 scale = float2(asfloat(pc.words[s + 2u]), asfloat(pc.words[s + 3u]));
    float2 offset = float2(asfloat(pc.words[s + 4u]), asfloat(pc.words[s + 5u]));
    int2 band = clamp(int2(rc * scale + offset), int2(0, 0), int2(int(bands) - 1, int(bands) - 1));

    float xcov = 0.0;
    float xwgt = 0.0;
    uint h = s + 6u + uint(band.y) * 2u;
    uint hcount = pc.words[h];
    uint hlist = pc.words[h + 1u];
    for (uint k = 0u; k < hcount; k++)
    {
        float4 p12;
        float2 p3;
        loadCurve(curveIndex(hlist, k, packing, base), rc, p12, p3);
        if (max(max(p12.x, p12.z), p3.x) * ppe.x < -0.5)
            break;
        uint code = rootCode(p12.y, p12.w, p3.y);
        if (code != 0u)
        {
            float2 r = solveHoriz(p12, p3) * ppe.x;
            if ((code & 1u) != 0u)
            {
                xcov += saturate(r.x + 0.5);
                xwgt = max(xwgt, saturate(1.0 - abs(r.x) * 2.0));
            }
            if (code > 1u)
            {
                xcov -= saturate(r.y + 0.5);
                xwgt = max(xwgt, saturate(1.0 - abs(r.y) * 2.0));
            }
        }
    }

    float ycov = 0.0;
    float ywgt = 0.0;
    uint v = s + 6u + (bands + uint(band.x)) * 2u;
    uint vcount = pc.words[v];
    uint vlist = pc.words[v + 1u];
    for (uint k = 0u; k < vcount; k++)
    {
        float4 p12;
        float2 p3;
        loadCurve(curveIndex(vlist, k, packing, base), rc, p12, p3);
        if (max(max(p12.y, p12.w), p3.y) * ppe.y < -0.5)
            break;
        uint code = rootCode(p12.x, p12.z, p3.x);
        if (code != 0u)
        {
            float2 r = solveVert(p12, p3) * ppe.y;
            if ((code & 1u) != 0u)
            {
                ycov -= saturate(r.x + 0.5);
                ywgt = max(ywgt, saturate(1.0 - abs(r.x) * 2.0));
            }
            if (code > 1u)
            {
                ycov += saturate(r.y + 0.5);
                ywgt = max(ywgt, saturate(1.0 - abs(r.y) * 2.0));
            }
        }
    }
    // 非零环绕规则；abs 让两种环绕方向都能用
    float coverage = max(abs(xcov * xwgt + ycov * ywgt) / max(xwgt + ywgt, 1.0 / 65536.0), min(abs(xcov), abs(ycov)));
    return saturate(coverage);
}

// 位图：params 是整张图摆放的矩形，extra 是框（圆角裁剪用），color.x 顺时针转几个直角、color.a 不透明度
float4 shadeBitmap(Prim p, float2 px) {
    float2 uv = (px - p.params.xy) / (p.params.zw - p.params.xy);
    if (any(uv < 0.0) || any(uv >= 1.0)) return float4(0.0);
    switch (uint(p.color.x)) {
        case 1u: uv = float2(uv.y, 1.0 - uv.x); break;
        case 2u: uv = 1.0 - uv; break;
        case 3u: uv = float2(1.0 - uv.y, uv.x); break;
    }
    // 下标按实例变，同一个 wave 里可能不一致
    float4 sampled = textures[NonUniformResourceIndex(p.info.y)].SampleLevel(samplers[pc.sampler], uv, 0.0);
    float2 halfSize = (p.extra.zw - p.extra.xy) * 0.5;
    float distance = sdRoundBox(px - p.extra.xy - halfSize, halfSize, p.radii);
    return sampled * (p.color.a * saturate(0.5 - distance));
}

// 横向渐隐遮罩的系数（同 CSS mask-image: linear-gradient，透明度线性变化）
float fadeFactor(float4 f, float x)
{
    float k = 1.0;
    if (f.y > f.x) k *= saturate((x - f.x) / (f.y - f.x));
    if (f.w > f.z) k *= saturate((f.w - x) / (f.w - f.z));
    return k;
}

// 一个图元在这个片元的颜色（线性预乘，还没乘渐隐遮罩）
// 背景模糊：从渲染器拷下的目标（pc.backdrop）按高斯采样（σ 就是半径，同 CSS 的 blur()；取到 3σ，双线性取样隔一个像素取一次），
// 按圆角矩形裁成不透明的一块
float4 shadeBlur(Prim p, float2 px)
{
    float sigma = max(p.params.x, 0.5);
    float2 texel = 1.0 / pc.viewport;
    int n = min(int(ceil(sigma * 3.0)), 24);
    float4 sum = float4(0.0);
    float weights = 0.0;
    for (int y = -n; y <= n; y += 2)
        for (int x = -n; x <= n; x += 2)
        {
            float2 o = float2(x, y) + 0.5;
            float w = exp(-dot(o, o) / (2.0 * sigma * sigma));
            sum += w * textures[NonUniformResourceIndex(pc.backdrop)].SampleLevel(samplers[pc.sampler], (px + o) * texel, 0.0);
            weights += w;
        }
    float4 blurred = sum / max(weights, 1e-6);
    float2 lo = p.rect.xy;
    float2 halfSize = (p.rect.zw - p.rect.xy) * 0.5;
    float distance = sdRoundBox(px - lo - halfSize, halfSize, p.radii);
    return float4(blurred.rgb, 1.0) * saturate(0.5 - distance);
}

float4 shade(VOut i, float2 emsPerPixel)
{
    Prim p = pc.prims[i.id];
    if (p.info.x == KIND_BITMAP) return shadeBitmap(p,i.px);
    if (p.info.x == KIND_BLUR) return shadeBlur(p, i.px);
    if (p.info.x == KIND_RECT)
        return shadeRect(p, i.px);
    if (p.info.x == KIND_SHADOW)
        return shadeShadow(p, i.px);
    if (p.info.x == KIND_LINE) {
        float2 segment = p.params.zw - p.params.xy;
        float t = saturate(dot(i.px - p.params.xy, segment) / max(dot(segment, segment), 1e-12));
        return p.color * saturate(0.5 + p.extra.x - length(i.px - (p.params.xy + segment * t)));
    }
    if (p.info.x == KIND_ARC) {
        float2 v = i.px - p.params.xy;
        float extent = p.info.y != 0u ? p.params.z + p.params.w - length(v) : p.params.w - abs(length(v) - p.params.z);
        if (p.info.w == 0u) {
            float startSide = p.extra.x * v.y - p.extra.y * v.x;
            float endSide = v.x * p.extra.w - v.y * p.extra.z;
            float side = p.info.z != 0u ? max(startSide, endSide) : min(startSide, endSide);
            float corner = p.radii.x;
            float2 edge = corner - float2(extent, side);
            extent = corner - length(max(edge, 0.0)) - min(max(edge.x, edge.y), 0.0);
        }
        float coverage = saturate(0.5 + extent);
        float interior = saturate(0.5 + extent - p.radii.y);
        return p.color * interior + p.color2 * (coverage - interior);
    }
    if (p.info.x == KIND_BAND) {
        bool vertical = p.info.y != 0;
        // 相邻实例的插值坐标可能落在同一边界两侧；片元中心由光栅器统一给出。
        float2 point = vertical ? i.pos.yx : i.pos.xy;
        float2 span = vertical ? p.rect.yw : p.rect.xz;
        if (point.x < span.x || point.x >= span.y) return float4(0.0);
        float width = span.y - span.x;
        float t = (point.x - span.x) / width;
        float2 edges = lerp(p.params.xz, p.params.yw, t);
        float2 slope = (p.params.yw - p.params.xz) / width;
        float2 distance = float2(point.y - edges.x, edges.y - point.y) * rsqrt(1.0 + slope * slope);
        return p.color * saturate(0.5 + min(distance.x, distance.y));
    }
    // 半透明的字和图标（不可用时的 opacity 0.5）：浏览器把覆盖率乘上颜色的不透明度后一起在 sRGB 空间混合，
    // 所以两者的乘积一起换算（只换算覆盖率时，50% 的正文色叠在白底上是 189，浏览器 143）
    // 半透明的图形填充：预乘色已经按底色换算好（Canvas.shapePath、Color.premultipliedOver），只乘覆盖率
    if (p.info.z == 1u) return p.color * pathCoverage(p.info.y, i.em, emsPerPixel);
    float alpha = p.color.a;
    if (alpha <= 0.0) return float4(0.0);
    float4 straight = float4(p.color.rgb / alpha, 1.0);
    return straight * browserCoverage(pathCoverage(p.info.y, i.em, emsPerPixel) * alpha, p.color);
}

[shader("fragment")]
float4 fsMain(VOut i) : SV_Target
{
    // 导数要在分支外算（分支内的导数没有定义）
    float2 emsPerPixel = fwidth(i.em);
    return shade(i, emsPerPixel) * fadeFactor(pc.prims[i.id].fadeX, i.px.x);
}
