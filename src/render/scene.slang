// 三维场景（编辑器够用的一档）：网格体、线、地面网格。世界坐标 z 朝上（CAD 的习惯），反向深度（近 1 远 0）。
// 没有顶点输入：顶点、索引、每个物体的数据都按设备地址读（和 canvas.slang 一样）。矩阵按列给（float4 cols[4]），
// 自己做乘法，不依赖 Slang 的行 / 列主序约定。
// 输出两张图：颜色（线性，写进 sRGB 图）和拾取用的 (编号, 子编号)。

// 和 renderer.zig 的 FrameData 一一对应
struct FrameData
{
    float4 viewProj[4];
    float4 invViewProj[4];
    float4 eye;      // xyz：相机位置
    float4 light;    // xyz：指向主光源的方向
    float4 grid;     // x 格距，y 是不是画网格
};

// 和 renderer.zig 的 ItemData 一一对应
struct Item
{
    float4 model[4];
    float4 normal[3];   // 法线矩阵（模型矩阵 3×3 的逆转置）的列
    float4 color;       // 线性颜色
    float4 highlight;   // 高亮的面的颜色
    uint4 info;         // x 拾取编号，y 高亮的子编号（0xFFFFFFFF 没有），z 有没有子编号表
};

struct Push
{
    FrameData* frame;
    Item* item;
    float* vertices;   // 网格：每顶点 6 个 float（位置、法线）；线：每顶点 8 个（位置 w、颜色）
    uint* indices;     // 网格的三角形索引
    uint* tags;        // 网格每个三角形的子编号（拾取到哪个面）
};

[[vk::push_constant]] ConstantBuffer<Push> pc;

float4 mulCols(float4 c[4], float4 v)
{
    return c[0] * v.x + c[1] * v.y + c[2] * v.z + c[3] * v.w;
}

struct FOut
{
    float4 color : SV_Target0;
    uint2 id : SV_Target1;
};

// ─── 网格体 ───

struct MeshOut
{
    float4 pos : SV_Position;
    float3 world : WORLD;
    float3 normal : NORMAL;
    nointerpolation uint tri : TRI;
};

[shader("vertex")]
MeshOut meshVs(uint vid : SV_VertexID)
{
    uint idx = pc.indices[vid];
    float* v = pc.vertices + idx * 6;
    float3 p = float3(v[0], v[1], v[2]);
    float3 n = float3(v[3], v[4], v[5]);
    Item it = pc.item[0];
    float4 w = mulCols(it.model, float4(p, 1.0));
    MeshOut o;
    o.pos = mulCols(pc.frame[0].viewProj, w);
    o.world = w.xyz;
    o.normal = it.normal[0].xyz * n.x + it.normal[1].xyz * n.y + it.normal[2].xyz * n.z;
    o.tri = vid / 3;
    return o;
}

[shader("fragment")]
FOut meshFs(MeshOut i, bool front : SV_IsFrontFace)
{
    Item it = pc.item[0];
    FrameData fd = pc.frame[0];
    uint tag = it.info.z != 0 ? pc.tags[i.tri] : 0;
    float3 base = it.color.rgb;
    if (it.info.y != 0xFFFFFFFFu && tag == it.info.y)
        base = it.highlight.rgb;
    float3 n = normalize(i.normal);
    if (!front) n = -n;
    float3 view = normalize(fd.eye.xyz - i.world);
    // 主光 + 跟着相机的补光 + 半球环境光（上亮下暗），再加一点高光：机械零件看得清面的转折
    float3 l = normalize(fd.light.xyz);
    float key = max(dot(n, l), 0.0);
    float fill = max(dot(n, view), 0.0);
    float sky = 0.5 + 0.5 * n.z;
    float3 h = normalize(l + view);
    float spec = pow(max(dot(n, h), 0.0), 48.0) * 0.25;
    float3 c = base * (0.18 + 0.12 * sky + 0.55 * key + 0.25 * fill) + spec;
    FOut o;
    o.color = float4(c, 1.0);
    o.id = uint2(it.info.x, tag);
    return o;
}

// ─── 线 ───

struct LineOut
{
    float4 pos : SV_Position;
    float4 color : COLOR;
};

[shader("vertex")]
LineOut lineVs(uint vid : SV_VertexID)
{
    float* v = pc.vertices + vid * 8;
    LineOut o;
    o.pos = mulCols(pc.frame[0].viewProj, float4(v[0], v[1], v[2], 1.0));
    o.color = float4(v[4], v[5], v[6], v[7]);
    return o;
}

[shader("fragment")]
FOut lineFs(LineOut i)
{
    FOut o;
    o.color = float4(i.color.rgb * i.color.a, i.color.a);
    o.id = uint2(pc.item[0].info.x, 0);
    return o;
}

// ─── 地面网格（z = 0 平面，全屏三角形里求射线和平面的交点） ───

struct GridOut
{
    float4 pos : SV_Position;
    float2 ndc : NDC;
};

[shader("vertex")]
GridOut gridVs(uint vid : SV_VertexID)
{
    float2 p = float2((vid << 1) & 2, vid & 2) * 2.0 - 1.0;
    GridOut o;
    o.pos = float4(p, 0.0, 1.0);
    o.ndc = p;
    return o;
}

struct GridFOut
{
    float4 color : SV_Target0;
    uint2 id : SV_Target1;
    float depth : SV_Depth;
};

float gridLine(float2 p, float spacing)
{
    float2 c = p / spacing;
    float2 d = abs(frac(c - 0.5) - 0.5) / fwidth(c);
    return 1.0 - min(min(d.x, d.y), 1.0);
}

[shader("fragment")]
GridFOut gridFs(GridOut i)
{
    FrameData fd = pc.frame[0];
    // 反向深度：近平面 1、无穷远 0
    float4 a = mulCols(fd.invViewProj, float4(i.ndc, 1.0, 1.0));
    float4 b = mulCols(fd.invViewProj, float4(i.ndc, 1e-7, 1.0));
    float3 p0 = a.xyz / a.w;
    float3 p1 = b.xyz / b.w;
    float t = -p0.z / (p1.z - p0.z);
    if (fd.grid.y == 0.0 || t <= 0.0 || abs(p1.z - p0.z) < 1e-12)
        discard;
    float3 hit = p0 + (p1 - p0) * t;
    float4 clip = mulCols(fd.viewProj, float4(hit, 1.0));
    float s = fd.grid.x;
    float minor = gridLine(hit.xy, s);
    float major = gridLine(hit.xy, s * 10.0);
    // 远处淡出：按到相机的距离和格距的比
    float fade = saturate(1.0 - length(hit - fd.eye.xyz) / (s * 400.0));
    float alpha = max(minor * 0.25, major * 0.5) * fade;
    float3 col = float3(0.5, 0.5, 0.55);
    // 坐标轴：x 红、y 绿
    float2 axisW = fwidth(hit.xy) * 1.5;
    if (abs(hit.y) < axisW.y) { col = float3(0.8, 0.2, 0.2); alpha = 0.9 * fade; }
    if (abs(hit.x) < axisW.x) { col = float3(0.2, 0.7, 0.2); alpha = 0.9 * fade; }
    if (alpha <= 0.002)
        discard;
    GridFOut o;
    o.color = float4(col * alpha, alpha);
    o.id = uint2(0, 0);
    o.depth = clip.z / clip.w;
    return o;
}
