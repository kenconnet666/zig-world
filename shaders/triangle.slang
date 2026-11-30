// Z3 验收用的三角形：顶点在着色器里（没有顶点输入）；每个实例的位置、角度、大小、颜色每帧写进上传环，
// 推送常量给出它的设备地址（缓冲按地址读，不用描述符）。
struct Instance
{
    float2 offset;
    float angle;
    float scale;
    float4 color;
};

struct Push
{
    Instance* instances;
    float aspect;
    // bindless 表里的贴图和采样器下标
    uint texture;
    uint sampler;
};

[[vk::push_constant]] ConstantBuffer<Push> push;
[[vk::binding(0, 0)]] Texture2D textures[];
[[vk::binding(1, 0)]] SamplerState samplers[];

struct VsOut
{
    float4 position : SV_Position;
    float3 color : COLOR;
    float2 uv : TEXCOORD;
};

static const float2 corners[3] = { float2(0.0, -0.6), float2(0.52, 0.3), float2(-0.52, 0.3) };
static const float3 tints[3] = { float3(1.0, 0.25, 0.2), float3(0.2, 0.9, 0.35), float3(0.25, 0.45, 1.0) };
static const float2 uvs[3] = { float2(0.5, 0.0), float2(1.0, 1.0), float2(0.0, 1.0) };

[shader("vertex")]
VsOut vertexMain(uint id: SV_VertexID, uint instance: SV_InstanceID)
{
    Instance it = push.instances[instance];
    float s = sin(it.angle);
    float c = cos(it.angle);
    float2 p = corners[id] * it.scale;
    float2 r = float2(p.x * c - p.y * s, p.x * s + p.y * c) + it.offset;
    VsOut o;
    o.position = float4(r.x / push.aspect, r.y, 0.0, 1.0);
    o.color = tints[id] * it.color.rgb;
    o.uv = uvs[id];
    return o;
}

[shader("fragment")]
float4 fragmentMain(VsOut i) : SV_Target
{
    // 交换链是 sRGB 格式：这里输出线性颜色
    float3 tex = textures[push.texture].Sample(samplers[push.sampler], i.uv).rgb;
    return float4(i.color * tex, 1.0);
}
