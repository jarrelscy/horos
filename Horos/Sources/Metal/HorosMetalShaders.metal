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
    float3 safeSpacing = max(spacing, float3(1e-6f));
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
    float fullDepthVal = 0.0f;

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

                for (float t = tEnter; t <= tExit; t += stepSize) {
                    float3 pLocal = localOrigin + localDir * t;
                    float3 uv = localPosToTexUV(pLocal, u.volumeSpacing, u.zStartOffset, u.volumeDims);
                    float4 raw = primaryVol.sample(volSampler, uv);
                    float rawVal = raw.r;
                    float sVtk = (rawVal + u.scalarOffset) * u.valueFactor;

                    if (!hasSample || sVtk > maxS) {
                        maxS = sVtk;
                        maxRaw = rawVal;
                        hasSample = true;
                    }
                }

                if (hasSample) {
                    float lutU = clamp((maxS - u.lutMin) / lutDenom, 0.0f, 1.0f);
                    float4 tf = primaryLUT.sample(lutSampler, lutU);
                    accumA = clamp(tf.a, 0.0f, 1.0f);
                    accumRGB = tf.rgb * accumA;
                    fullDepthVal = maxRaw;
                }
            }
            else if (u.blendMode == Horos3DBlendModeMinIP) {
                bool hasSample = false;
                float minRaw = FLT_MAX;
                float minS = FLT_MAX;

                for (float t = tEnter; t <= tExit; t += stepSize) {
                    float3 pLocal = localOrigin + localDir * t;
                    float3 uv = localPosToTexUV(pLocal, u.volumeSpacing, u.zStartOffset, u.volumeDims);
                    float4 raw = primaryVol.sample(volSampler, uv);
                    float rawVal = raw.r;
                    float sVtk = (rawVal + u.scalarOffset) * u.valueFactor;

                    if (!hasSample || sVtk < minS) {
                        minS = sVtk;
                        minRaw = rawVal;
                        hasSample = true;
                    }
                }

                if (hasSample) {
                    float lutU = clamp((minS - u.lutMin) / lutDenom, 0.0f, 1.0f);
                    float4 tf = primaryLUT.sample(lutSampler, lutU);
                    accumA = clamp(tf.a, 0.0f, 1.0f);
                    accumRGB = tf.rgb * accumA;
                    fullDepthVal = minRaw;
                }
            }
            else // Horos3DBlendModeMeanIP
            {
                float sumRaw = 0.0f;
                float count = 0.0f;

                for (float t = tEnter; t <= tExit; t += stepSize) {
                    float3 pLocal = localOrigin + localDir * t;
                    float3 uv = localPosToTexUV(pLocal, u.volumeSpacing, u.zStartOffset, u.volumeDims);
                    float4 raw = primaryVol.sample(volSampler, uv);
                    sumRaw += raw.r;
                    count += 1.0f;
                }

                if (count > 0.0f) {
                    float meanRaw = sumRaw / count;
                    float meanS = (meanRaw + u.scalarOffset) * u.valueFactor;
                    float lutU = clamp((meanS - u.lutMin) / lutDenom, 0.0f, 1.0f);
                    float4 tf = primaryLUT.sample(lutSampler, lutU);
                    accumRGB = tf.rgb;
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

        float3 bBoxMin = float3(0.0f, 0.0f, u.blendZStartOffset);
        float3 bBoxMax = float3(
            float(max(u.blendDims.x, 1u) - 1u) * u.blendSpacing.x,
            float(max(u.blendDims.y, 1u) - 1u) * u.blendSpacing.y,
            u.blendZStartOffset + float(max(u.blendDims.z, 1u) - 1u) * u.blendSpacing.z);

        float btEnter = tClipMin;
        float btExit = tClipMax;

        if (intersectAABB(bOrigin, bDir, bBoxMin, bBoxMax, btEnter, btExit)) {
            float bLutDenom = max(u.blendLutMax - u.blendLutMin, 1e-6f);
            float3 blendRGB = float3(0.0f);
            float blendA = 0.0f;

            if (u.blendModeSecondary == 0u) {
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
            } else {
                bool hasSample = false;
                float maxS = -FLT_MAX;
                for (float t = btEnter; t <= btExit; t += stepSize) {
                    float3 pLocal = bOrigin + bDir * t;
                    float3 uv = localPosToTexUV(pLocal, u.blendSpacing, u.blendZStartOffset, u.blendDims);
                    float4 raw = blendVol.sample(volSampler, uv);
                    float sVtk = (raw.r + u.blendScalarOffset) * u.blendValueFactor;
                    if (!hasSample || sVtk > maxS) {
                        maxS = sVtk;
                        hasSample = true;
                    }
                }
                if (hasSample) {
                    float lutU = clamp((maxS - u.blendLutMin) / bLutDenom, 0.0f, 1.0f);
                    float4 tf = blendLUT.sample(lutSampler, lutU);
                    blendRGB = tf.rgb;
                    blendA = clamp(tf.a, 0.0f, 1.0f);
                }
            }

            float bf = clamp(u.blendFactor, 0.0f, 1.0f);
            float bAlpha = blendA * bf;
            accumRGB = blendRGB * bf + (1.0f - bAlpha) * accumRGB;
            accumA = clamp(bAlpha + (1.0f - bAlpha) * accumA, 0.0f, 1.0f);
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
