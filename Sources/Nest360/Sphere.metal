// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later

#include <metal_stdlib>
using namespace metal;

struct Rig {
    float3x3 camera, a, b;
    float4 lensA, lensB;
    float4 projection; // half-width, half-height, radial correction, chroma matrix flag
    float3x3 rear;
    uint mode;
};
struct Projected { float2 uv; float margin; };

vertex float4 triangle(uint id [[vertex_id]]) {
    return float4(id == 1 ? 3.0f : -1.0f, id == 2 ? 3.0f : -1.0f, 0, 1);
}

Projected fisheye(float3 ray, float4 lens, float correction) {
    float theta = acos(clamp(ray.z,-1.0f,1.0f));
    float t = theta / (100.0f*M_PI_F/180.0f);
    // Smooth odd radial curve constrained by the observed 90° overlap and 100° radius.
    float radius = lens.z*t*(1.0f+correction*(1.0f-t*t));
    float2 xy = lens.xy + ray.xy * (radius / max(length(ray.xy),0.00001f));
    float2 edge = min(xy,2880.0f-xy);
    float margin = min(min(edge.x,edge.y), lens.z-radius);
    return {xy/2880.0f, ray.z < -0.2f ? -1000.0f : margin};
}

float4 sampleLens(texture2d<float> y, texture2d<float> c, float2 uv, bool rec709) {
    constexpr sampler linearFilter(coord::normalized, address::clamp_to_edge, filter::linear);
    float luma = y.sample(linearFilter,uv).r;
    float2 cbcr = c.sample(linearFilter,uv).rg - 128.0f/255.0f;
    float3 cr = rec709 ? float3(1.5748f,-0.468124f,0) : float3(1.402f,-0.714136f,0);
    float3 cb = rec709 ? float3(0,-0.187324f,1.8556f) : float3(0,-0.344136f,1.772f);
    return float4(luma + cbcr.x*cb + cbcr.y*cr, luma);
}

// Probe along the sensor radius, where parallax separates nearby edges.
// Work in the calibrated lens coordinates so zoom, export resolution and
// proxy size never change the sample positions.
float contrast(texture2d<float> y, float2 uv, float2 center, float value) {
    constexpr sampler linearFilter(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 offset = (uv - center / 2880.0f) * (7.0f / 1340.0f);
    float lo = y.sample(linearFilter, uv - offset).r;
    float hi = y.sample(linearFilter, uv + offset).r;
    return max(abs(value - lo), abs(value - hi));
}

float seamWeight(float distance, float width, float disagreement, float detail) {
    // Smooth exposure differences over a wider area. Reduce the amount
    // of double exposure only where the lenses disagree on an edge.
    // Keep a small luma offset in the wide blend. Above that threshold
    // the edge contribution grows linearly, avoiding a brightness reversal
    // when a moving edge crosses the threshold.
    float excess = 1.0f - 0.06f / max(disagreement, 0.06f);
    float edge = excess * smoothstep(0.04f, 0.18f, detail);
    float tight = min(10.0f, width);
    return mix(smoothstep(-width, width, distance), smoothstep(-tight, tight, distance), edge);
}

fragment float4 sphere(float4 coord [[position]], constant Rig &rig [[buffer(0)]],
    texture2d<float> y0 [[texture(0)]], texture2d<float> c0 [[texture(1)]],
    texture2d<float> y1 [[texture(2)]], texture2d<float> c1 [[texture(3)]],
    constant float2 &size [[buffer(1)]]) {
    float3 ray;
    if (rig.mode == 3) {
        // Stereographic view from the zenith, horizon at unit radius.
        float2 p = (coord.xy - 0.5f * size) * (3.2f * rig.projection.x / min(size.x, size.y));
        float r2 = dot(p, p);
        ray = rig.camera * (float3(2.0f * p.x, 1.0f - r2, -2.0f * p.y) / (1.0f + r2));
    } else if (rig.mode == 2) {
        // Fit the complete sphere to a 2:1 rectangle, centered on the current yaw.
        float width = min(size.x, 2.0f * size.y);
        float2 offset = (coord.xy - 0.5f * size) / width;
        if (abs(offset.x) > 0.5f || abs(offset.y) > 0.25f) return float4(0,0,0,1);
        float2 angle = (2.0f * M_PI_F) * offset;
        float2 cs;
        float2 sn = sincos(angle, cs);
        ray = rig.camera * float3(sn.x * cs.y, sn.y, cs.x * cs.y);
    } else {
        // Size is one viewport. Both perspective panels follow the single-view path.
        bool rear = rig.mode == 1 && coord.x >= size.x;
        float2 pixel = coord.xy - float2(rear ? size.x : 0.0f, 0.0f);
        float2 p = (2.0f * pixel / size - 1.0f) * rig.projection.xy;
        float3 local = normalize(float3(p,1));
        ray = rear ? rig.rear * local : rig.camera * local;
    }
    Projected a = fisheye(rig.a*ray,rig.lensA,rig.projection.z);
    Projected b = fisheye(rig.b*ray,rig.lensB,rig.projection.z);
    float width = clamp(min(a.margin,b.margin), 2.0f, 48.0f);
    float distance = a.margin - b.margin;
    bool hd = rig.projection.w > 0.5f;
    if (distance >= width) return float4(sampleLens(y0,c0,a.uv,hd).rgb,1);
    if (distance <= -width) return float4(sampleLens(y1,c1,b.uv,hd).rgb,1);

    float4 left = sampleLens(y0,c0,a.uv,hd);
    float4 right = sampleLens(y1,c1,b.uv,hd);
    float disagreement = abs(left.w-right.w);
    float detail = 0;
    if (disagreement > 0.06f && width > 10.0f) {
        detail = max(contrast(y0, a.uv, rig.lensA.xy, left.w),
                     contrast(y1, b.uv, rig.lensB.xy, right.w));
    }
    float weight = seamWeight(distance, width, disagreement, detail);
    return float4(mix(right.rgb, left.rgb, weight),1);
}
