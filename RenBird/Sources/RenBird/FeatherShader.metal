#include <metal_stdlib>
#include <RealityKit/RealityKit.h>
using namespace metal;

// x = puff, y = wind, z = 0 undercoat / 1 down / 2 vanes, w = breath
[[visible]] void renGroom(realitykit::geometry_parameters p) {
    auto g = p.geometry();
    float4 c = p.uniforms().custom_parameter();
    float3 x = g.model_position();
    float time = p.uniforms().time();
    // Only body and down use normal offsets. Wing layers move together via the rig.
    float tract = 1.f - smoothstep(.054f, .069f, x.y);
    float gust = sin(154*x.x + 129*x.z + time*8) + .38f*sin(381*x.y + time*17);
    float amount = tract*(c.w*.00045f + clamp(c.x, -.1f, 1.6f)*.0013f);
    if (c.z > .5f) amount += tract*c.y*gust*.00012f;
    g.set_model_position_offset(g.normal()*amount);
}

[[visible]] void renVanes(realitykit::surface_parameters p) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    auto g = p.geometry();
    float2 uv = g.uv0();
    uv.y = 1.f-uv.y;
    half3 color = p.textures().base_color().sample(s,uv).rgb;
    float3 n = normalize(g.normal());
    float3 v = normalize(g.view_direction());
    float3 key = normalize(float3(-.52,.78,.35));
    float3 h = normalize(key+v);
    float3 t = g.tangent();
    t *= rsqrt(max(dot(t,t),.00001f));
    float nv = saturate(abs(dot(n,v)));
    float fiber = pow(saturate(1.f-dot(t,h)*dot(t,h)),18.f)*saturate(dot(n,key));
    float rim = pow(1.f-nv,3.f)*(.2f+.8f*saturate(-dot(n,key)));
    auto surface = p.surface();
    surface.set_base_color(color);
    surface.set_normal(normalize(float3(p.textures().normal().sample(s,uv).xyz)*2.f-1.f));
    surface.set_roughness(.59h);
    surface.set_emissive_color(half3(color * (.085h*half(fiber)+half3(.41,.18,.08)*half(rim))));
}
