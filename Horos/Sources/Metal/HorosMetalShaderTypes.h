//
//  HorosMetalShaderTypes.h
//  Horos
//
//  Shared C / Metal Shading Language types for 2D DICOM viewing and
//  3D Volume Rendering on Apple Silicon (macOS 12.0+).
//

#ifndef HOROS_METAL_SHADER_TYPES_H
#define HOROS_METAL_SHADER_TYPES_H

#include <simd/simd.h>

#ifdef __METAL_VERSION__
#define HOROS_ENUM(_type, _name) enum _name : _type
#else
#include <stdint.h>
#define HOROS_ENUM(_type, _name) typedef enum _name : _type _name; enum _name : _type
#endif

// ============================================================================
// 2D DICOM Viewer Uniforms & Vertices
// ============================================================================

HOROS_ENUM(uint32_t, Horos2DPixelMode) {
    Horos2DPixelModeGrayscaleFloat = 0, // R32Float grayscale with linear WL/WW + CLUT
    Horos2DPixelModeARGB8888       = 1, // RGBA8Unorm storing Horos ARGB8888 bytes [A,R,G,B]
    Horos2DPixelModeRGBA8888       = 2, // Standard RGBA8Unorm (e.g. pre-rendered thick-slab VR)
    Horos2DPixelModeGrayscale8     = 3, // R8Unorm grayscale
};

typedef struct {
    simd_float4x4 mvp;          // Image-pixel-space -> Metal NDC (matches DCMView MODELVIEW)
    float wl;                   // Window level
    float ww;                   // Window width (if <= 0, clamped in shader)
    float imageWidth;           // Slice width in pixels
    float imageHeight;          // Slice height in pixels
    uint32_t pixelMode;         // Horos2DPixelMode
    uint32_t useCLUT;           // 1 if 256-entry CLUT texture should be applied
    uint32_t useAlphaTable;     // 1 if blending alpha channel from CLUT texture should be used
    uint32_t useTransferFunc;   // 1 if 4096-entry non-linear transfer function texture is bound
    uint32_t invertOutput;      // 1 if gInvertColors (display polarity inversion)
    uint32_t isBlendingPass;    // 1 if drawing secondary fusion/blending slice
    float redFactor;            // RGB channel multiplier (default 1.0)
    float greenFactor;          // RGB channel multiplier (default 1.0)
    float blueFactor;           // RGB channel multiplier (default 1.0)
    float opacity;              // Global alpha multiplier (default 1.0)
    float _pad0;
    float _pad1;
} Horos2DSliceUniforms;

typedef struct {
    simd_float2 position;       // Image pixel coordinate (px, py)
    simd_float2 texCoord;       // Normalized UV [0, 1]
} Horos2DQuadVertex;

typedef struct {
    simd_float2 position;       // Clip-space NDC (-1..1) or transformed coordinate
    simd_float4 color;          // RGBA float [0..1]
} Horos2DOverlayVertex;

typedef struct {
    simd_float2 position;       // Clip-space NDC (-1..1)
    simd_float2 texCoord;       // Normalized UV [0..1]
    simd_float4 tintColor;      // Multiplicative tint RGBA
} Horos2DTexturedVertex;

// ============================================================================
// 3D Volume Rendering Uniforms (Compute Ray Caster)
// ============================================================================

HOROS_ENUM(uint32_t, Horos3DBlendMode) {
    Horos3DBlendModeComposite = 0, // Front-to-back VR with optional Phong shading
    Horos3DBlendModeMIP       = 1, // Maximum Intensity Projection
    Horos3DBlendModeMinIP     = 2, // Minimum Intensity Projection
    Horos3DBlendModeMeanIP    = 3, // Mean Intensity Projection
};

typedef struct {
    // Camera basis in world space
    simd_float3 cameraPos;
    float nearClip;
    simd_float3 cameraForward;
    float farClip;
    simd_float3 cameraRight;
    float halfWidth;            // Parallel half-width or tan(fovY/2)*aspect
    simd_float3 cameraUp;
    float halfHeight;           // Parallel half-height or tan(fovY/2)

    // Volume world -> local (voxel physical coords) transform
    simd_float4x4 worldToVolume;

    // Volume dimensions and spacing (in VTK physical coordinates)
    simd_uint3 volumeDims;      // (nx, ny, nz_vtk)
    uint32_t isRGB;             // 1 if RGBA8 volume, 0 if scalar
    simd_float3 volumeSpacing;  // (sx, sy, sz) in VTK physical units
    float zStartOffset;         // VTK extent Z start (1.0 * sz for SetWholeExtent(1, nz-2))

    // Scalar normalization into [0, 1] LUT domain
    // s_vtk = (raw + scalarOffset) * valueFactor; u_lut = (s_vtk - lutMin) / (lutMax - lutMin)
    float scalarOffset;         // OFFSET16
    float valueFactor;          // valueFactor
    float lutMin;               // Minimum scalar covered by 1D TF texture
    float lutMax;               // Maximum scalar covered by 1D TF texture

    // Rendering parameters
    uint32_t blendMode;         // Horos3DBlendMode
    uint32_t enableShading;     // 1 = Blinn-Phong headlight shading
    float stepSize;             // Ray march step size in world/VTK units
    float opacityUnitDistance;  // VTK ScalarOpacityUnitDistance (default 1.0)

    float ambient;
    float diffuse;
    float specular;
    float specularPower;

    simd_float4 backgroundColor;

    // Output dimensions
    uint32_t outputWidth;
    uint32_t outputHeight;
    uint32_t numClipPlanes;     // 0..6 world-space clipping planes from croppingBox
    uint32_t hasBlendingVolume; // 1 if secondary fusion volume is active

    // Cropping planes in world space: dot(P, plane.xyz) + plane.w >= 0 is INSIDE
    simd_float4 clipPlanes[6];

    // Secondary blending/fusion volume
    simd_float4x4 worldToBlendVolume;
    simd_uint3 blendDims;
    uint32_t blendIsRGB;
    simd_float3 blendSpacing;
    float blendZStartOffset;
    float blendScalarOffset;
    float blendValueFactor;
    float blendLutMin;
    float blendLutMax;
    float blendFactor;          // Normalized [0..1]
    uint32_t blendModeSecondary;// 0 = composite, 1 = MIP
    uint32_t writeFullDepth;    // 1 = also write winning raw float scalar to fullDepthTex
    uint32_t parallelProjection;// 1 = orthographic/parallel, 0 = perspective
} Horos3DRaycastUniforms;

// ============================================================================
// Phase 3: MPR, CPR & Gantry-Tilt Compute Uniforms
// ============================================================================

HOROS_ENUM(uint32_t, HorosCPRInterpMode) {
    HorosCPRInterpLinear  = 0,
    HorosCPRInterpNearest = 1,
    HorosCPRInterpCubic   = 2,
};

HOROS_ENUM(uint32_t, HorosCPRProjectMode) {
    HorosCPRProjectNone  = 0,
    HorosCPRProjectMIP   = 1,
    HorosCPRProjectMinIP = 2,
    HorosCPRProjectMean  = 3,
};

typedef struct {
    uint32_t volWidth;
    uint32_t volHeight;
    uint32_t volDepth;
    uint32_t outWidth;
    uint32_t outHeight;
    uint32_t slabDepth;         // pixelsDeep (>= 1)
    uint32_t interpMode;        // HorosCPRInterpMode
    uint32_t projectMode;       // HorosCPRProjectMode (used by fused kernel)
    float outOfBoundsValue;
    float yCenterOffset;        // -(pixelsHigh - 1) / 2.0 for straightened/stretched, 0.0 for oblique
    float zCenterOffset;        // -(pixelsDeep - 1) / 2.0
    uint32_t _pad;
} HorosCPRComputeUniforms;

typedef struct {
    uint32_t width;
    uint32_t height;
    uint32_t depth;
    uint32_t projectMode;       // HorosCPRProjectMode (1=MIP, 2=MinIP, 3=Mean)
} HorosSlabProjectUniforms;

typedef struct {
    uint32_t volWidth;          // W
    uint32_t volHeight;         // H
    uint32_t volDepth;          // NZ
    uint32_t axe;               // 0 = X-reslice (coronal: out W x NZ), 1 = Y-reslice (sagittal: out H x NZ)
    uint32_t minI;              // Starting slab index along reslice axis
    uint32_t stackCount;        // maxI - minI
    int32_t  flipZ;             // 1 if sign > 0 (NZ - 1 - z), 0 if sign <= 0
    uint32_t _pad;
} HorosOrthoResliceUniforms;

typedef struct {
    // Row-major 3x3 affine matrix A and translation T (in double->float or split)
    // P_out = outOrigConv + (x * outSpacing.x, y * outSpacing.y, 0)
    // P_in  = A * P_out + T
    // idx   = (P_in - inOrigConv) / inSpacing
    simd_float4 matRow0;        // (A00, A01, A02, T0)
    simd_float4 matRow1;        // (A10, A11, A12, T1)
    simd_float4 matRow2;        // (A20, A21, A22, T2)
    simd_float3 outOrigConv;
    float _pad0;
    simd_float3 outSpacing;
    float _pad1;
    simd_float3 inOrigConv;
    float _pad2;
    simd_float3 inSpacing;      // (inSx, inSy, 1000.0)
    float fillValue;            // minValueOfSeries
    uint32_t inWidth;
    uint32_t inHeight;
    uint32_t outWidth;
    uint32_t outHeight;
} HorosGantryTiltUniforms;

#endif /* HOROS_METAL_SHADER_TYPES_H */
