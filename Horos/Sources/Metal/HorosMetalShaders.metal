//
//  HorosMetalShaders.metal
//  Horos
//
//  2D DICOM slice / overlay shaders and 3D Volume Ray-Casting compute kernel
//  for Apple Silicon (macOS 12.0+). Compiled with fastMathEnabled = NO.
//

#include <metal_stdlib>
#include "HorosMetalShaderTypes.h"

using namespace metal;

// ============================================================================
// 2D DICOM Slice Shaders
// ============================================================================

struct Horos2DQuadOut {
    float4 position [[position]];
    float2 texCoord;
};

vertex Horos2DQuadOut dcm2d_vertex(
    uint vid [[vertex_id]],
    const device Horos2DQuadVertex *vertices [[buffer(0)]],
    constant Horos2DSliceUniforms &u [[buffer(1)]])
{
    Horos2DQuadOut out;
    Horos2DQuadVertex v = vertices[vid];
    out.position = u.mvp * float4(v.position.x, v.position.y, 0.0f, 1.0f);
    out.texCoord = v.texCoord;
    return out;
}

fragment float4 dcm2d_fragment(
    Horos2DQuadOut in [[stage_in]],
    constant Horos2DSliceUniforms &u [[buffer(0)]],
    texture2d<float, access::sample> sliceTex [[texture(0)]],
    texture2d<float, access::sample> clutTex [[texture(1)]],
    texture2d<float, access::sample> transferFuncTex [[texture(2)]],
    sampler sliceSampler [[sampler(0)]],
    sampler clutSampler [[sampler(1)]])
{
    float minV = u.wl - u.ww * 0.5f;
    float maxV = u.wl + u.ww * 0.5f;
    float denom = max(maxV - minV, 1e-12f);

    float3 rgb = float3(0.0f);
    float alpha = 1.0f;

    if (u.pixelMode == Horos2DPixelModeGrayscaleFloat ||
        u.pixelMode == Horos2DPixelModeGrayscale8)
    {
        float f = sliceTex.sample(sliceSampler, in.texCoord).r;
        if (u.pixelMode == Horos2DPixelModeGrayscale8) {
            f *= 255.0f;
        }

        float t = clamp((f - minV) / denom, 0.0f, 1.0f);
        if (u.useTransferFunc != 0u) {
            float tfU = (t * 4095.0f + 0.5f) / 4096.0f;
            t = clamp(transferFuncTex.sample(clutSampler, float2(tfU, 0.5f)).r, 0.0f, 1.0f);
        }

        float idx = clamp(round(t * 255.0f), 0.0f, 255.0f);
        float gray = idx / 255.0f;
        rgb = float3(gray);
        alpha = 1.0f;

        if (u.useCLUT != 0u || u.useAlphaTable != 0u) {
            float clutU = (idx + 0.5f) / 256.0f;
            float4 clut = clutTex.sample(clutSampler, float2(clutU, 0.5f));
            if (u.useCLUT != 0u) {
                rgb = clut.rgb;
            }
            if (u.useAlphaTable != 0u) {
                alpha = clut.a;
            }
        }

        rgb *= float3(u.redFactor, u.greenFactor, u.blueFactor);
        alpha *= u.opacity;
    }
    else if (u.pixelMode == Horos2DPixelModeARGB8888)
    {
        // Horos ARGB8888 bytes in RGBA8Unorm layout: raw = [A, R, G, B]
        float4 raw = sliceTex.sample(sliceSampler, in.texCoord);
        float3 rgb255 = float3(raw.g, raw.b, raw.a) * 255.0f;
        float3 c = clamp(floor(((rgb255 - minV) * 255.0f) / denom), 0.0f, 255.0f) / 255.0f;
        rgb = c * float3(u.redFactor, u.greenFactor, u.blueFactor);

        if (u.useAlphaTable != 0u) {
            float lum = clamp(round(dot(c, float3(0.299f, 0.587f, 0.114f)) * 255.0f), 0.0f, 255.0f);
            float clutU = (lum + 0.5f) / 256.0f;
            alpha = clutTex.sample(clutSampler, float2(clutU, 0.5f)).a * u.opacity;
        } else {
            alpha = u.opacity;
        }
    }
    else // Horos2DPixelModeRGBA8888
    {
        float4 raw = sliceTex.sample(sliceSampler, in.texCoord);
        rgb = raw.rgb * float3(u.redFactor, u.greenFactor, u.blueFactor);
        alpha = raw.a * u.opacity;
    }

    if (u.invertOutput != 0u) {
        rgb = 1.0f - rgb;
    }

    return float4(clamp(rgb, 0.0f, 1.0f), clamp(alpha, 0.0f, 1.0f));
}

// ============================================================================
// 2D Overlay, Textured Quad, and Fullscreen Invert Shaders
// ============================================================================

struct Horos2DOverlayOut {
    float4 position [[position]];
    float4 color;
};

vertex Horos2DOverlayOut overlay2d_vertex(
    uint vid [[vertex_id]],
    const device Horos2DOverlayVertex *vertices [[buffer(0)]])
{
    Horos2DOverlayOut out;
    Horos2DOverlayVertex v = vertices[vid];
    out.position = float4(v.position.x, v.position.y, 0.0f, 1.0f);
    out.color = v.color;
    return out;
}

fragment float4 overlay2d_fragment(Horos2DOverlayOut in [[stage_in]])
{
    return in.color;
}

struct Horos2DTexturedOut {
    float4 position [[position]];
    float2 texCoord;
    float4 tintColor;
};

vertex Horos2DTexturedOut textured2d_vertex(
    uint vid [[vertex_id]],
    const device Horos2DTexturedVertex *vertices [[buffer(0)]])
{
    Horos2DTexturedOut out;
    Horos2DTexturedVertex v = vertices[vid];
    out.position = float4(v.position.x, v.position.y, 0.0f, 1.0f);
    out.texCoord = v.texCoord;
    out.tintColor = v.tintColor;
    return out;
}

fragment float4 textured2d_fragment(
    Horos2DTexturedOut in [[stage_in]],
    texture2d<float, access::sample> tex [[texture(0)]],
    sampler linearSampler [[sampler(0)]])
{
    return tex.sample(linearSampler, in.texCoord) * in.tintColor;
}

struct Horos2DInvertOut {
    float4 position [[position]];
};

vertex Horos2DInvertOut invert2d_vertex(uint vid [[vertex_id]])
{
    Horos2DInvertOut out;
    float2 pos = float2((vid == 1u) ? 3.0f : -1.0f,
                        (vid == 2u) ? 3.0f : -1.0f);
    out.position = float4(pos, 0.0f, 1.0f);
    return out;
}

fragment float4 invert2d_fragment()
{
    return float4(1.0f, 1.0f, 1.0f, 1.0f);
}

// ============================================================================
// 3D Volume Ray-Casting Compute Kernel & Blit Shaders
// ============================================================================

static inline bool intersectAABB(
    float3 origin,
    float3 dir,
    float3 boxMin,
    float3 boxMax,
    thread float &tEnter,
    thread float &tExit)
{
    for (int axis = 0; axis < 3; ++axis) {
        float d = dir[axis];
        float o = origin[axis];
        if (abs(d) < 1e-12f) {
            if (o < boxMin[axis] || o > boxMax[axis]) {
                return false;
            }
        } else {
            float invD = 1.0f / d;
            float t0 = (boxMin[axis] - o) * invD;
            float t1 = (boxMax[axis] - o) * invD;
            float tLo = min(t0, t1);
            float tHi = max(t0, t1);
            tEnter = max(tEnter, tLo);
            tExit = min(tExit, tHi);
            if (tEnter > tExit) {
                return false;
            }
        }
    }
    return tEnter <= tExit;
}

static inline float3 localPosToTexUV(
    float3 pLocal,
    float3 spacing,
    float zStartOffset,
    uint3 dims)
{
    float3 fDims = float3(max(dims.x, 1u), max(dims.y, 1u), max(dims.z, 1u));
    float3 safeSpacing = select(spacing, float3(1e-6f), abs(spacing) < 1e-6f);
    float3 uv;
    uv.x = (pLocal.x / safeSpacing.x + 0.5f) / fDims.x;
    uv.y = (pLocal.y / safeSpacing.y + 0.5f) / fDims.y;
    uv.z = ((pLocal.z - zStartOffset) / safeSpacing.z + 0.5f) / fDims.z;
    return uv;
}

kernel void vr_raycast_kernel(
    texture3d<float, access::sample> primaryVol [[texture(0)]],
    texture1d<float, access::sample> primaryLUT [[texture(1)]],
    texture3d<float, access::sample> blendVol [[texture(2)]],
    texture1d<float, access::sample> blendLUT [[texture(3)]],
    texture2d<float, access::write> outColor [[texture(4)]],
    texture2d<float, access::write> outFullDepth [[texture(5)]],
    constant Horos3DRaycastUniforms &u [[buffer(0)]],
    sampler volSampler [[sampler(0)]],
    sampler lutSampler [[sampler(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.outputWidth || gid.y >= u.outputHeight) {
        return;
    }

    // 1. Generate world-space ray matching VTK vtkCamera
    float ndcX = 2.0f * (float(gid.x) + 0.5f) / float(u.outputWidth) - 1.0f;
    float ndcY = 1.0f - 2.0f * (float(gid.y) + 0.5f) / float(u.outputHeight);

    float3 rayOrigin;
    float3 rayDir;
    if (u.parallelProjection != 0u) {
        rayOrigin = u.cameraPos
                  + u.cameraRight * (ndcX * u.halfWidth)
                  + u.cameraUp * (ndcY * u.halfHeight);
        rayDir = normalize(u.cameraForward);
    } else {
        rayOrigin = u.cameraPos;
        rayDir = normalize(u.cameraForward
                         + u.cameraRight * (ndcX * u.halfWidth)
                         + u.cameraUp * (ndcY * u.halfHeight));
    }

    // 2. Apply near/far clip range and up to 6 world-space clipping planes
    float tClipMin = u.nearClip;
    float tClipMax = u.farClip;
    uint clipCount = min(u.numClipPlanes, 6u);
    bool clippedOut = false;

    for (uint i = 0u; i < clipCount; ++i) {
        float4 plane = u.clipPlanes[i];
        float dist = dot(rayOrigin, plane.xyz) + plane.w;
        float denom = dot(rayDir, plane.xyz);
        if (abs(denom) < 1e-8f) {
            if (dist < 0.0f) {
                clippedOut = true;
                break;
            }
        } else {
            float tPlane = -dist / denom;
            if (denom > 0.0f) {
                tClipMin = max(tClipMin, tPlane);
            } else {
                tClipMax = min(tClipMax, tPlane);
            }
            if (tClipMin > tClipMax) {
                clippedOut = true;
                break;
            }
        }
    }

    float3 accumRGB = float3(0.0f);
    float accumA = 0.0f;
    float fullDepthVal = -u.scalarOffset;

    float stepSize = max(u.stepSize, 1e-4f);
    float opacityDist = max(u.opacityUnitDistance, 1e-4f);
    float lutDenom = max(u.lutMax - u.lutMin, 1e-6f);

    // 3. Primary volume ray march
    if (!clippedOut) {
        float3 localOrigin = (u.worldToVolume * float4(rayOrigin, 1.0f)).xyz;
        float3 localDir = (u.worldToVolume * float4(rayDir, 0.0f)).xyz;

        float3 boxMin = float3(0.0f, 0.0f, u.zStartOffset);
        float3 boxMax = float3(
            float(max(u.volumeDims.x, 1u) - 1u) * u.volumeSpacing.x,
            float(max(u.volumeDims.y, 1u) - 1u) * u.volumeSpacing.y,
            u.zStartOffset + float(max(u.volumeDims.z, 1u) - 1u) * u.volumeSpacing.z);

        float tEnter = tClipMin;
        float tExit = tClipMax;

        if (intersectAABB(localOrigin, localDir, boxMin, boxMax, tEnter, tExit)) {
            float localDirLen = length(localDir);
            float3 localViewDir = (localDirLen > 1e-12f) ? (-localDir / localDirLen) : float3(0.0f, 0.0f, 1.0f);
            float3 texelStep = 1.0f / float3(max(u.volumeDims.x, 1u),
                                             max(u.volumeDims.y, 1u),
                                             max(u.volumeDims.z, 1u));
            float3 invTwoSpacing = 1.0f / max(2.0f * u.volumeSpacing, float3(1e-6f));

            if (u.blendMode == Horos3DBlendModeComposite) {
                for (float t = tEnter; t <= tExit; t += stepSize) {
                    float3 pLocal = localOrigin + localDir * t;
                    float3 uv = localPosToTexUV(pLocal, u.volumeSpacing, u.zStartOffset, u.volumeDims);
                    float4 raw = primaryVol.sample(volSampler, uv);

                    float scalarRaw = (u.isRGB != 0u)
                        ? (dot(raw.rgb, float3(0.299f, 0.587f, 0.114f)) * 255.0f)
                        : raw.r;
                    float sVtk = (scalarRaw + u.scalarOffset) * u.valueFactor;
                    float lutU = clamp((sVtk - u.lutMin) / lutDenom, 0.0f, 1.0f);

                    float4 tf = primaryLUT.sample(lutSampler, lutU);
                    float baseA = clamp(tf.a, 0.0f, 1.0f);
                    float a = 1.0f - pow(max(1.0f - baseA, 0.0f), stepSize / opacityDist);

                    if (a > 0.0f) {
                        float3 rgb = (u.isRGB != 0u) ? raw.rgb : tf.rgb;

                        if (u.enableShading != 0u && a > 0.001f) {
                            float gx = (primaryVol.sample(volSampler, uv + float3(texelStep.x, 0.0f, 0.0f)).r
                                      - primaryVol.sample(volSampler, uv - float3(texelStep.x, 0.0f, 0.0f)).r)
                                      * invTwoSpacing.x;
                            float gy = (primaryVol.sample(volSampler, uv + float3(0.0f, texelStep.y, 0.0f)).r
                                      - primaryVol.sample(volSampler, uv - float3(0.0f, texelStep.y, 0.0f)).r)
                                      * invTwoSpacing.y;
                            float gz = (primaryVol.sample(volSampler, uv + float3(0.0f, 0.0f, texelStep.z)).r
                                      - primaryVol.sample(volSampler, uv - float3(0.0f, 0.0f, texelStep.z)).r)
                                      * invTwoSpacing.z;

                            float3 grad = float3(gx, gy, gz);
                            float gradLen = length(grad);
                            if (gradLen > 1e-4f) {
                                float3 N = grad / gradLen;
                                float ndotl = abs(dot(N, localViewDir));
                                float spec = u.specular * pow(ndotl, max(u.specularPower, 1.0f));
                                rgb = clamp(rgb * (u.ambient + u.diffuse * ndotl) + float3(spec), 0.0f, 1.0f);
                            } else {
                                rgb = clamp(rgb * u.ambient, 0.0f, 1.0f);
                            }
                        }

                        accumRGB += (1.0f - accumA) * rgb * a;
                        accumA += (1.0f - accumA) * a;
                        if (accumA >= 0.995f) {
                            break;
                        }
                    }
                }
            }
            else if (u.blendMode == Horos3DBlendModeMIP) {
                bool hasSample = false;
                float maxRaw = -FLT_MAX;
                float maxS = -FLT_MAX;
                float3 maxRGB = float3(0.0f);

                for (float t = tEnter; t <= tExit; t += stepSize) {
                    float3 pLocal = localOrigin + localDir * t;
                    float3 uv = localPosToTexUV(pLocal, u.volumeSpacing, u.zStartOffset, u.volumeDims);
                    float4 raw = primaryVol.sample(volSampler, uv);
                    float rawVal = (u.isRGB != 0u) ? (dot(raw.rgb, float3(0.299f, 0.587f, 0.114f)) * 255.0f) : raw.r;
                    float sVtk = (rawVal + u.scalarOffset) * u.valueFactor;

                    if (!hasSample || sVtk > maxS) {
                        maxS = sVtk;
                        maxRaw = rawVal;
                        maxRGB = raw.rgb;
                        hasSample = true;
                    }
                }

                if (hasSample) {
                    if (u.isRGB != 0u) {
                        accumRGB = maxRGB;
                        accumA = 1.0f;
                    } else {
                        float lutU = clamp((maxS - u.lutMin) / lutDenom, 0.0f, 1.0f);
                        float4 tf = primaryLUT.sample(lutSampler, lutU);
                        accumA = clamp(tf.a, 0.0f, 1.0f);
                        accumRGB = tf.rgb * accumA;
                    }
                    fullDepthVal = maxRaw;
                }
            }
            else if (u.blendMode == Horos3DBlendModeMinIP) {
                bool hasSample = false;
                float minRaw = FLT_MAX;
                float minS = FLT_MAX;
                float3 minRGB = float3(0.0f);

                for (float t = tEnter; t <= tExit; t += stepSize) {
                    float3 pLocal = localOrigin + localDir * t;
                    float3 uv = localPosToTexUV(pLocal, u.volumeSpacing, u.zStartOffset, u.volumeDims);
                    float4 raw = primaryVol.sample(volSampler, uv);
                    float rawVal = (u.isRGB != 0u) ? (dot(raw.rgb, float3(0.299f, 0.587f, 0.114f)) * 255.0f) : raw.r;
                    float sVtk = (rawVal + u.scalarOffset) * u.valueFactor;

                    if (!hasSample || sVtk < minS) {
                        minS = sVtk;
                        minRaw = rawVal;
                        minRGB = raw.rgb;
                        hasSample = true;
                    }
                }

                if (hasSample) {
                    if (u.isRGB != 0u) {
                        accumRGB = minRGB;
                        accumA = 1.0f;
                    } else {
                        float lutU = clamp((minS - u.lutMin) / lutDenom, 0.0f, 1.0f);
                        float4 tf = primaryLUT.sample(lutSampler, lutU);
                        accumA = clamp(tf.a, 0.0f, 1.0f);
                        accumRGB = tf.rgb * accumA;
                    }
                    fullDepthVal = minRaw;
                }
            }
            else // Horos3DBlendModeMeanIP
            {
                float sumRaw = 0.0f;
                float3 sumRGB = float3(0.0f);
                float count = 0.0f;

                for (float t = tEnter; t <= tExit; t += stepSize) {
                    float3 pLocal = localOrigin + localDir * t;
                    float3 uv = localPosToTexUV(pLocal, u.volumeSpacing, u.zStartOffset, u.volumeDims);
                    float4 raw = primaryVol.sample(volSampler, uv);
                    if (u.isRGB != 0u) {
                        sumRGB += raw.rgb;
                        sumRaw += dot(raw.rgb, float3(0.299f, 0.587f, 0.114f)) * 255.0f;
                    } else {
                        sumRaw += raw.r;
                    }
                    count += 1.0f;
                }

                if (count > 0.0f) {
                    float meanRaw = sumRaw / count;
                    if (u.isRGB != 0u) {
                        accumRGB = sumRGB / count;
                    } else {
                        float meanS = (meanRaw + u.scalarOffset) * u.valueFactor;
                        float lutU = clamp((meanS - u.lutMin) / lutDenom, 0.0f, 1.0f);
                        float4 tf = primaryLUT.sample(lutSampler, lutU);
                        accumRGB = tf.rgb;
                    }
                    accumA = 1.0f;
                    fullDepthVal = meanRaw;
                }
            }
        }
    }

    // 4. Optional secondary blending/fusion volume
    if (!clippedOut && u.hasBlendingVolume != 0u && u.blendFactor > 0.0f) {
        float3 bOrigin = (u.worldToBlendVolume * float4(rayOrigin, 1.0f)).xyz;
        float3 bDir = (u.worldToBlendVolume * float4(rayDir, 0.0f)).xyz;

        float3 bP0 = float3(0.0f, 0.0f, u.blendZStartOffset);
        float3 bP1 = float3(
            float(max(u.blendDims.x, 1u) - 1u) * u.blendSpacing.x,
            float(max(u.blendDims.y, 1u) - 1u) * u.blendSpacing.y,
            u.blendZStartOffset + float(max(u.blendDims.z, 1u) - 1u) * u.blendSpacing.z);
        float3 bBoxMin = min(bP0, bP1);
        float3 bBoxMax = max(bP0, bP1);

        float btEnter = tClipMin;
        float btExit = tClipMax;

        if (intersectAABB(bOrigin, bDir, bBoxMin, bBoxMax, btEnter, btExit)) {
            float bLutDenom = max(u.blendLutMax - u.blendLutMin, 1e-6f);
            float3 blendRGB = float3(0.0f);
            float blendA = 0.0f;

            if (u.blendModeSecondary == Horos3DBlendModeComposite) {
                for (float t = btEnter; t <= btExit; t += stepSize) {
                    float3 pLocal = bOrigin + bDir * t;
                    float3 uv = localPosToTexUV(pLocal, u.blendSpacing, u.blendZStartOffset, u.blendDims);
                    float4 raw = blendVol.sample(volSampler, uv);
                    float scalarRaw = (u.blendIsRGB != 0u)
                        ? (dot(raw.rgb, float3(0.299f, 0.587f, 0.114f)) * 255.0f)
                        : raw.r;
                    float sVtk = (scalarRaw + u.blendScalarOffset) * u.blendValueFactor;
                    float lutU = clamp((sVtk - u.blendLutMin) / bLutDenom, 0.0f, 1.0f);
                    float4 tf = blendLUT.sample(lutSampler, lutU);
                    float baseA = clamp(tf.a, 0.0f, 1.0f);
                    float a = 1.0f - pow(max(1.0f - baseA, 0.0f), stepSize / opacityDist);

                    if (a > 0.0f) {
                        float3 rgb = (u.blendIsRGB != 0u) ? raw.rgb : tf.rgb;
                        blendRGB += (1.0f - blendA) * rgb * a;
                        blendA += (1.0f - blendA) * a;
                        if (blendA >= 0.995f) {
                            break;
                        }
                    }
                }
            } else if (u.blendModeSecondary == Horos3DBlendModeMIP) {
                bool hasSample = false;
                float maxS = -FLT_MAX;
                float3 maxRGB = float3(0.0f);
                for (float t = btEnter; t <= btExit; t += stepSize) {
                    float3 pLocal = bOrigin + bDir * t;
                    float3 uv = localPosToTexUV(pLocal, u.blendSpacing, u.blendZStartOffset, u.blendDims);
                    float4 raw = blendVol.sample(volSampler, uv);
                    float scalarRaw = (u.blendIsRGB != 0u)
                        ? (dot(raw.rgb, float3(0.299f, 0.587f, 0.114f)) * 255.0f)
                        : raw.r;
                    float sVtk = (scalarRaw + u.blendScalarOffset) * u.blendValueFactor;
                    if (!hasSample || sVtk > maxS) {
                        maxS = sVtk;
                        maxRGB = raw.rgb;
                        hasSample = true;
                    }
                }
                if (hasSample) {
                    float lutU = clamp((maxS - u.blendLutMin) / bLutDenom, 0.0f, 1.0f);
                    float4 tf = blendLUT.sample(lutSampler, lutU);
                    blendA = clamp(tf.a, 0.0f, 1.0f);
                    blendRGB = ((u.blendIsRGB != 0u) ? maxRGB : tf.rgb) * blendA;
                }
            } else if (u.blendModeSecondary == Horos3DBlendModeMinIP) {
                bool hasSample = false;
                float minS = FLT_MAX;
                float3 minRGB = float3(0.0f);
                for (float t = btEnter; t <= btExit; t += stepSize) {
                    float3 pLocal = bOrigin + bDir * t;
                    float3 uv = localPosToTexUV(pLocal, u.blendSpacing, u.blendZStartOffset, u.blendDims);
                    float4 raw = blendVol.sample(volSampler, uv);
                    float scalarRaw = (u.blendIsRGB != 0u)
                        ? (dot(raw.rgb, float3(0.299f, 0.587f, 0.114f)) * 255.0f)
                        : raw.r;
                    float sVtk = (scalarRaw + u.blendScalarOffset) * u.blendValueFactor;
                    if (!hasSample || sVtk < minS) {
                        minS = sVtk;
                        minRGB = raw.rgb;
                        hasSample = true;
                    }
                }
                if (hasSample) {
                    float lutU = clamp((minS - u.blendLutMin) / bLutDenom, 0.0f, 1.0f);
                    float4 tf = blendLUT.sample(lutSampler, lutU);
                    blendA = clamp(tf.a, 0.0f, 1.0f);
                    blendRGB = ((u.blendIsRGB != 0u) ? minRGB : tf.rgb) * blendA;
                }
            } else { // Horos3DBlendModeMeanIP
                float sumS = 0.0f;
                float3 sumRGB = float3(0.0f);
                float count = 0.0f;
                for (float t = btEnter; t <= btExit; t += stepSize) {
                    float3 pLocal = bOrigin + bDir * t;
                    float3 uv = localPosToTexUV(pLocal, u.blendSpacing, u.blendZStartOffset, u.blendDims);
                    float4 raw = blendVol.sample(volSampler, uv);
                    float scalarRaw = (u.blendIsRGB != 0u)
                        ? (dot(raw.rgb, float3(0.299f, 0.587f, 0.114f)) * 255.0f)
                        : raw.r;
                    sumS += (scalarRaw + u.blendScalarOffset) * u.blendValueFactor;
                    sumRGB += raw.rgb;
                    count += 1.0f;
                }
                if (count > 0.0f) {
                    float lutU = clamp((sumS / count - u.blendLutMin) / bLutDenom, 0.0f, 1.0f);
                    float4 tf = blendLUT.sample(lutSampler, lutU);
                    blendA = clamp(tf.a, 0.0f, 1.0f);
                    blendRGB = ((u.blendIsRGB != 0u) ? (sumRGB / count) : tf.rgb) * blendA;
                }
            }

            // blendingOpacityTransferFunction already scales alpha by blendingFactor;
            // blendRGB is premultiplied by blendA.
            accumRGB = blendRGB + (1.0f - blendA) * accumRGB;
            accumA = clamp(blendA + (1.0f - blendA) * accumA, 0.0f, 1.0f);
        }
    }

    // 5. Composite over background color and write outputs
    float3 finalRGB = accumRGB + (1.0f - accumA) * u.backgroundColor.rgb;
    outColor.write(float4(clamp(finalRGB, 0.0f, 1.0f), 1.0f), gid);

    if (u.writeFullDepth != 0u) {
        outFullDepth.write(float4(fullDepthVal, 0.0f, 0.0f, 1.0f), gid);
    }
}

// ============================================================================
// 3D Volume Blit Shaders (Fullscreen Triangle -> CAMetalLayer Drawable)
// ============================================================================

struct HorosVRBlitOut {
    float4 position [[position]];
    float2 texCoord;
};

vertex HorosVRBlitOut vr_blit_vertex(uint vid [[vertex_id]])
{
    HorosVRBlitOut out;
    float2 pos = float2((vid == 1u) ? 3.0f : -1.0f,
                        (vid == 2u) ? 3.0f : -1.0f);
    float2 uv  = float2((vid == 1u) ? 2.0f : 0.0f,
                        (vid == 2u) ? -1.0f : 1.0f);
    out.position = float4(pos, 0.0f, 1.0f);
    out.texCoord = uv;
    return out;
}

fragment float4 vr_blit_fragment(
    HorosVRBlitOut in [[stage_in]],
    texture2d<float, access::sample> colorTex [[texture(0)]],
    sampler linearSampler [[sampler(0)]])
{
    return colorTex.sample(linearSampler, in.texCoord);
}

// ============================================================================
// Phase 3: MPR, CPR & Gantry-Tilt Compute Kernels
// ============================================================================

static inline float sampleCPRVolume(
    device const float *vol,
    float3 p,
    uint W,
    uint H,
    uint D,
    float oob,
    uint interpMode)
{
    if (interpMode == HorosCPRInterpNearest) {
        int rx = int(p.x + 0.5f);
        int ry = int(p.y + 0.5f);
        int rz = int(p.z + 0.5f);
        if (rx < 0 || ry < 0 || rz < 0 ||
            rx >= int(W) || ry >= int(H) || rz >= int(D)) {
            return oob;
        }
        ulong idx = ulong(rz) * ulong(W) * ulong(H) + ulong(ry) * ulong(W) + ulong(rx);
        return vol[idx];
    }

    if (interpMode == HorosCPRInterpCubic) {
        int fx = int(floor(p.x));
        int fy = int(floor(p.y));
        int fz = int(floor(p.z));

        float tx = p.x - float(fx);
        float ty = p.y - float(fy);
        float tz = p.z - float(fz);

        float tx2 = tx * tx;
        float tx3 = tx2 * tx;
        float ty2 = ty * ty;
        float ty3 = ty2 * ty;
        float tz2 = tz * tz;
        float tz3 = tz2 * tz;

        float wx[4] = {
            0.5f * (-tx + 2.0f * tx2 - tx3),
            0.5f * (2.0f - 5.0f * tx2 + 3.0f * tx3),
            0.5f * (tx + 4.0f * tx2 - 3.0f * tx3),
            0.5f * (-tx2 + tx3)
        };
        float wy[4] = {
            0.5f * (-ty + 2.0f * ty2 - ty3),
            0.5f * (2.0f - 5.0f * ty2 + 3.0f * ty3),
            0.5f * (ty + 4.0f * ty2 - 3.0f * ty3),
            0.5f * (-ty2 + ty3)
        };
        float wz[4] = {
            0.5f * (-tz + 2.0f * tz2 - tz3),
            0.5f * (2.0f - 5.0f * tz2 + 3.0f * tz3),
            0.5f * (tz + 4.0f * tz2 - 3.0f * tz3),
            0.5f * (-tz2 + tz3)
        };

        ulong strideY = ulong(W);
        ulong strideZ = ulong(W) * ulong(H);

        float accZ = 0.0f;
        for (int k = 0; k < 4; ++k) {
            int sz = fz + k - 1;
            bool zValid = (sz >= 0 && sz < int(D));
            float accY = 0.0f;
            for (int j = 0; j < 4; ++j) {
                int sy = fy + j - 1;
                bool yzValid = zValid && (sy >= 0 && sy < int(H));
                ulong rowBase = yzValid ? (ulong(sz) * strideZ + ulong(sy) * strideY) : 0ul;
                float accX = 0.0f;
                for (int i = 0; i < 4; ++i) {
                    int sx = fx + i - 1;
                    float tap = (yzValid && sx >= 0 && sx < int(W)) ? vol[rowBase + ulong(sx)] : oob;
                    accX += wx[i] * tap;
                }
                accY += wy[j] * accX;
            }
            accZ += wz[k] * accY;
        }
        return accZ;
    }

    // Default: HorosCPRInterpLinear (0)
    // Matches CPRVolumeDataLinearInterpolatedFloatAtVolumeCoordinate (truncation toward zero)
    int fx = int(p.x);
    int fy = int(p.y);
    int fz = int(p.z);
    if (fx < 0 || fy < 0 || fz < 0 ||
        fx + 1 >= int(W) || fy + 1 >= int(H) || fz + 1 >= int(D)) {
        return oob;
    }

    float xd = p.x - float(fx);
    float yd = p.y - float(fy);
    float zd = p.z - float(fz);

    ulong strideY = ulong(W);
    ulong strideZ = ulong(W) * ulong(H);
    ulong idx000 = ulong(fz) * strideZ + ulong(fy) * strideY + ulong(fx);

    float c000 = vol[idx000];
    float c100 = vol[idx000 + 1ul];
    float c010 = vol[idx000 + strideY];
    float c110 = vol[idx000 + strideY + 1ul];
    float c001 = vol[idx000 + strideZ];
    float c101 = vol[idx000 + strideZ + 1ul];
    float c011 = vol[idx000 + strideZ + strideY];
    float c111 = vol[idx000 + strideZ + strideY + 1ul];

    float c00 = c000 * (1.0f - xd) + c100 * xd;
    float c10 = c010 * (1.0f - xd) + c110 * xd;
    float c01 = c001 * (1.0f - xd) + c101 * xd;
    float c11 = c011 * (1.0f - xd) + c111 * xd;

    float c0 = c00 * (1.0f - yd) + c10 * yd;
    float c1 = c01 * (1.0f - yd) + c11 * yd;

    return c0 * (1.0f - zd) + c1 * zd;
}

kernel void cpr_fill_and_project_kernel(
    device const float *vol [[buffer(0)]],
    device const float *baseVecs [[buffer(1)]],
    device const float *rowNorms [[buffer(2)]],
    device const float *slabNorms [[buffer(3)]],
    device float *outBuf [[buffer(4)]],
    constant HorosCPRComputeUniforms &u [[buffer(5)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.outWidth || gid.y >= u.outHeight) {
        return;
    }

    uint x = gid.x;
    uint y = gid.y;
    ulong vecIdx = ulong(x) * 3ul;

    float3 base = float3(baseVecs[vecIdx], baseVecs[vecIdx + 1ul], baseVecs[vecIdx + 2ul]);
    float3 rNorm = float3(rowNorms[vecIdx], rowNorms[vecIdx + 1ul], rowNorms[vecIdx + 2ul]);
    float3 sNorm = float3(slabNorms[vecIdx], slabNorms[vecIdx + 1ul], slabNorms[vecIdx + 2ul]);

    float3 rowPos = base + rNorm * (float(y) + u.yCenterOffset);
    uint slabDepth = max(u.slabDepth, 1u);
    ulong sliceStride = ulong(u.outWidth) * ulong(u.outHeight);
    ulong pixelOffset = ulong(y) * ulong(u.outWidth) + ulong(x);

    if (u.projectMode == HorosCPRProjectNone) {
        for (uint z = 0u; z < slabDepth; ++z) {
            float3 p = rowPos + sNorm * (float(z) + u.zCenterOffset);
            float val = sampleCPRVolume(vol, p, u.volWidth, u.volHeight, u.volDepth,
                                        u.outOfBoundsValue, u.interpMode);
            outBuf[ulong(z) * sliceStride + pixelOffset] = val;
        }
    } else if (u.projectMode == HorosCPRProjectMIP) {
        float acc = 0.0f;
        for (uint z = 0u; z < slabDepth; ++z) {
            float3 p = rowPos + sNorm * (float(z) + u.zCenterOffset);
            float val = sampleCPRVolume(vol, p, u.volWidth, u.volHeight, u.volDepth,
                                        u.outOfBoundsValue, u.interpMode);
            acc = (z == 0u) ? val : max(acc, val);
        }
        outBuf[pixelOffset] = acc;
    } else if (u.projectMode == HorosCPRProjectMinIP) {
        float acc = 0.0f;
        for (uint z = 0u; z < slabDepth; ++z) {
            float3 p = rowPos + sNorm * (float(z) + u.zCenterOffset);
            float val = sampleCPRVolume(vol, p, u.volWidth, u.volHeight, u.volDepth,
                                        u.outOfBoundsValue, u.interpMode);
            acc = (z == 0u) ? val : min(acc, val);
        }
        outBuf[pixelOffset] = acc;
    } else { // HorosCPRProjectMean
        float sum = 0.0f;
        for (uint z = 0u; z < slabDepth; ++z) {
            float3 p = rowPos + sNorm * (float(z) + u.zCenterOffset);
            sum += sampleCPRVolume(vol, p, u.volWidth, u.volHeight, u.volDepth,
                                   u.outOfBoundsValue, u.interpMode);
        }
        outBuf[pixelOffset] = sum / float(slabDepth);
    }
}

kernel void cpr_project_slab_kernel(
    device const float *slab [[buffer(0)]],
    device float *outBuf [[buffer(1)]],
    constant HorosSlabProjectUniforms &u [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.width || gid.y >= u.height) {
        return;
    }

    uint depth = max(u.depth, 1u);
    ulong sliceStride = ulong(u.width) * ulong(u.height);
    ulong pixelOffset = ulong(gid.y) * ulong(u.width) + ulong(gid.x);

    if (u.projectMode == HorosCPRProjectMIP) {
        float acc = slab[pixelOffset];
        for (uint z = 1u; z < depth; ++z) {
            acc = max(acc, slab[ulong(z) * sliceStride + pixelOffset]);
        }
        outBuf[pixelOffset] = acc;
    } else if (u.projectMode == HorosCPRProjectMinIP) {
        float acc = slab[pixelOffset];
        for (uint z = 1u; z < depth; ++z) {
            acc = min(acc, slab[ulong(z) * sliceStride + pixelOffset]);
        }
        outBuf[pixelOffset] = acc;
    } else { // HorosCPRProjectMean
        float sum = 0.0f;
        for (uint z = 0u; z < depth; ++z) {
            sum += slab[ulong(z) * sliceStride + pixelOffset];
        }
        outBuf[pixelOffset] = sum / float(depth);
    }
}

kernel void mpr_ortho_reslice_kernel(
    device const float *vol [[buffer(0)]],
    device float *outSlices [[buffer(1)]],
    constant HorosOrthoResliceUniforms &u [[buffer(2)]],
    uint3 gid [[thread_position_in_grid]])
{
    uint outW = (u.axe == 0u) ? u.volWidth : u.volHeight;
    uint outH = u.volDepth;
    if (gid.x >= outW || gid.y >= outH || gid.z >= u.stackCount) {
        return;
    }

    uint i = u.minI + gid.z;
    uint srcZ = (u.flipZ != 0) ? (u.volDepth - 1u - gid.y) : gid.y;

    ulong volStrideY = ulong(u.volWidth);
    ulong volStrideZ = ulong(u.volWidth) * ulong(u.volHeight);

    float val;
    if (u.axe == 0u) {
        // Coronal: outW = volWidth, outH = volDepth
        val = vol[ulong(srcZ) * volStrideZ + ulong(i) * volStrideY + ulong(gid.x)];
    } else {
        // Sagittal: outW = volHeight, outH = volDepth
        val = vol[ulong(srcZ) * volStrideZ + ulong(gid.x) * volStrideY + ulong(i)];
    }

    ulong outSliceStride = ulong(outW) * ulong(outH);
    outSlices[ulong(gid.z) * outSliceStride + ulong(gid.y) * ulong(outW) + ulong(gid.x)] = val;
}

kernel void gantry_tilt_resample_kernel(
    device const float *inSlice [[buffer(0)]],
    device float *outSlice [[buffer(1)]],
    constant HorosGantryTiltUniforms &u [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.outWidth || gid.y >= u.outHeight) {
        return;
    }

    ulong outIdx = ulong(gid.y) * ulong(u.outWidth) + ulong(gid.x);
    if (u.inWidth == 0u || u.inHeight == 0u) {
        outSlice[outIdx] = u.fillValue;
        return;
    }

    float3 pOut = u.outOrigConv + float3(float(gid.x) * u.outSpacing.x,
                                         float(gid.y) * u.outSpacing.y,
                                         0.0f);
    float3 pIn = float3(
        dot(u.matRow0.xyz, pOut) + u.matRow0.w,
        dot(u.matRow1.xyz, pOut) + u.matRow1.w,
        dot(u.matRow2.xyz, pOut) + u.matRow2.w);
    float3 idx = (pIn - u.inOrigConv) / u.inSpacing;

    // Match ITK 5.x LinearInterpolateImageFunction centered-pixel bounds [-0.5, size - 0.5]
    if (idx.x < -0.5f || idx.y < -0.5f || idx.z < -0.5f ||
        idx.x >= float(u.inWidth) - 0.5f || idx.y >= float(u.inHeight) - 0.5f || idx.z >= 1.5f) {
        outSlice[outIdx] = u.fillValue;
        return;
    }

    float cx = clamp(idx.x, 0.0f, float(u.inWidth - 1u));
    float cy = clamp(idx.y, 0.0f, float(u.inHeight - 1u));
    uint ix0 = uint(floor(cx));
    uint iy0 = uint(floor(cy));
    uint ix1 = min(ix0 + 1u, u.inWidth - 1u);
    uint iy1 = min(iy0 + 1u, u.inHeight - 1u);

    float fx = cx - float(ix0);
    float fy = cy - float(iy0);

    ulong row0 = ulong(iy0) * ulong(u.inWidth);
    ulong row1 = ulong(iy1) * ulong(u.inWidth);
    float v00 = inSlice[row0 + ulong(ix0)];
    float v10 = inSlice[row0 + ulong(ix1)];
    float v01 = inSlice[row1 + ulong(ix0)];
    float v11 = inSlice[row1 + ulong(ix1)];

    float v0 = v00 * (1.0f - fx) + v10 * fx;
    float v1 = v01 * (1.0f - fx) + v11 * fx;
    outSlice[outIdx] = v0 * (1.0f - fy) + v1 * fy;
}
