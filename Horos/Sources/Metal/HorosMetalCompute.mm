//
//  HorosMetalCompute.mm
//  Horos
//
//  Phase 3 Metal compute engine for CPR, orthogonal MPR, and gantry-tilt
//  resampling on Apple Silicon (macOS 12.0+).
//  Compiled under Manual Retain-Release (MRR, -fno-objc-arc).
//

#import "HorosMetalCompute.h"
#import "HorosMetalContext.h"

#include <cstring>
#include <mutex>

#if __has_feature(objc_arc)
#error "HorosMetalCompute.mm must be compiled with -fno-objc-arc (MRR)"
#endif

namespace {

static inline uint32_t floatBits(float v)
{
    uint32_t bits = 0;
    std::memcpy(&bits, &v, sizeof(bits));
    return bits;
}

static inline MTLSize computeThreadgroupSize2D(id<MTLComputePipelineState> pipeline)
{
    NSUInteger maxThreads = pipeline.maxTotalThreadsPerThreadgroup;
    NSUInteger tgW = 16;
    NSUInteger tgH = 16;
    while (tgW * tgH > maxThreads && tgH > 1) {
        tgH /= 2;
    }
    while (tgW * tgH > maxThreads && tgW > 1) {
        tgW /= 2;
    }
    return MTLSizeMake(tgW, tgH, 1);
}

struct HorosCachedVolumeBuffer {
    const float *firstSlicePtr = nullptr;
    const float *lastSlicePtr = nullptr;
    NSUInteger sliceCount = 0;
    NSUInteger byteLength = 0;
    BOOL isContiguous = NO;
    uint64_t sampleHash = 0;
    id<MTLBuffer> buffer = nil;
};

static uint64_t computeContiguousFingerprint(const float *volBytes, NSUInteger floatCount)
{
    uint64_t h = 14695981039346656037ULL;
    const NSUInteger samples = 64;
    for (NSUInteger i = 0; i < samples; ++i) {
        NSUInteger idx = (floatCount > 1) ? ((i * (floatCount - 1)) / (samples - 1)) : 0;
        h ^= (uint64_t)floatBits(volBytes[idx]);
        h *= 1099511628211ULL;
    }
    return h;
}

static uint64_t computeSliceArrayFingerprint(const float * const *slicePtrs,
                                             NSUInteger sliceFloats,
                                             NSUInteger d)
{
    uint64_t h = 14695981039346656037ULL;
    const NSUInteger samples = 64;
    for (NSUInteger i = 0; i < samples; ++i) {
        NSUInteger z = (d > 1) ? ((i * (d - 1)) / (samples - 1)) : 0;
        NSUInteger p = (sliceFloats > 1) ? (((i * 2654435761ULL) % sliceFloats)) : 0;
        h ^= (uint64_t)floatBits(slicePtrs[z][p]);
        h *= 1099511628211ULL;
    }
    return h;
}

static std::mutex gVolumeCacheMutex;
static HorosCachedVolumeBuffer gVolumeCache;

static id<MTLBuffer> newOrCachedContiguousVolumeBuffer(id<MTLDevice> device,
                                                       const float *volBytes,
                                                       NSUInteger byteLength)
{
    if (device == nil || volBytes == nullptr || byteLength == 0 ||
        byteLength > device.maxBufferLength) {
        return nil;
    }

    const NSUInteger floatCount = byteLength / sizeof(float);
    const uint64_t sHash = computeContiguousFingerprint(volBytes, floatCount);

    {
        std::lock_guard<std::mutex> lock(gVolumeCacheMutex);
        if (gVolumeCache.buffer != nil &&
            gVolumeCache.isContiguous &&
            gVolumeCache.firstSlicePtr == volBytes &&
            gVolumeCache.byteLength == byteLength &&
            gVolumeCache.sampleHash == sHash) {
            return [gVolumeCache.buffer retain];
        }
    }

    id<MTLBuffer> newBuf = [device newBufferWithBytes:volBytes
                                               length:byteLength
                                              options:MTLResourceStorageModeShared];
    if (newBuf == nil) {
        return nil;
    }

    {
        std::lock_guard<std::mutex> lock(gVolumeCacheMutex);
        [gVolumeCache.buffer release];
        gVolumeCache.buffer = [newBuf retain];
        gVolumeCache.firstSlicePtr = volBytes;
        gVolumeCache.lastSlicePtr = volBytes;
        gVolumeCache.sliceCount = 1;
        gVolumeCache.byteLength = byteLength;
        gVolumeCache.isContiguous = YES;
        gVolumeCache.sampleHash = sHash;
    }

    return newBuf;
}

static id<MTLBuffer> newOrCachedSliceArrayVolumeBuffer(id<MTLDevice> device,
                                                       const float * const *slicePtrs,
                                                       NSUInteger w,
                                                       NSUInteger h,
                                                       NSUInteger d)
{
    if (device == nil || slicePtrs == nullptr || w == 0 || h == 0 || d == 0) {
        return nil;
    }

    const NSUInteger sliceFloats = w * h;
    const NSUInteger sliceBytes = sliceFloats * sizeof(float);
    const NSUInteger totalBytes = sliceBytes * d;
    if (totalBytes == 0 || totalBytes > device.maxBufferLength) {
        return nil;
    }

    BOOL contiguous = YES;
    const float *basePtr = slicePtrs[0];
    if (basePtr == nullptr) {
        return nil;
    }
    for (NSUInteger z = 1; z < d; ++z) {
        if (slicePtrs[z] == nullptr) {
            return nil;
        }
        if (slicePtrs[z] != basePtr + z * sliceFloats) {
            contiguous = NO;
        }
    }

    if (contiguous) {
        return newOrCachedContiguousVolumeBuffer(device, basePtr, totalBytes);
    }

    const float *lastPtr = slicePtrs[d - 1];
    const uint64_t sHash = computeSliceArrayFingerprint(slicePtrs, sliceFloats, d);

    {
        std::lock_guard<std::mutex> lock(gVolumeCacheMutex);
        if (gVolumeCache.buffer != nil &&
            !gVolumeCache.isContiguous &&
            gVolumeCache.firstSlicePtr == basePtr &&
            gVolumeCache.lastSlicePtr == lastPtr &&
            gVolumeCache.sliceCount == d &&
            gVolumeCache.byteLength == totalBytes &&
            gVolumeCache.sampleHash == sHash) {
            return [gVolumeCache.buffer retain];
        }
    }

    id<MTLBuffer> newBuf = [device newBufferWithLength:totalBytes
                                               options:MTLResourceStorageModeShared];
    if (newBuf == nil) {
        return nil;
    }

    uint8_t *dst = static_cast<uint8_t *>([newBuf contents]);
    for (NSUInteger z = 0; z < d; ++z) {
        std::memcpy(dst + z * sliceBytes, slicePtrs[z], sliceBytes);
    }

    {
        std::lock_guard<std::mutex> lock(gVolumeCacheMutex);
        [gVolumeCache.buffer release];
        gVolumeCache.buffer = [newBuf retain];
        gVolumeCache.firstSlicePtr = basePtr;
        gVolumeCache.lastSlicePtr = lastPtr;
        gVolumeCache.sliceCount = d;
        gVolumeCache.byteLength = totalBytes;
        gVolumeCache.isContiguous = NO;
        gVolumeCache.sampleHash = sHash;
    }

    return newBuf;
}

} // anonymous namespace

@implementation HorosMetalCompute

+ (BOOL)isAvailable
{
    if (![HorosMetalContext useMetalComputeReslice]) {
        return NO;
    }
    HorosMetalContext *ctx = [HorosMetalContext sharedContext];
    return (ctx != nil &&
            ctx.cprFillAndProjectPipeline != nil &&
            ctx.cprProjectSlabPipeline != nil &&
            ctx.mprOrthoReslicePipeline != nil &&
            ctx.gantryTiltResamplePipeline != nil);
}

+ (BOOL)fillAndProjectCPRVolume:(const float *)volBytes
                       volWidth:(NSUInteger)volW
                      volHeight:(NSUInteger)volH
                       volDepth:(NSUInteger)volD
                    outOfBounds:(float)oob
                    baseVectors:(const float *)baseVecs3
                     rowNormals:(const float *)rowNorms3
                    slabNormals:(const float *)slabNorms3
                       outWidth:(NSUInteger)outW
                      outHeight:(NSUInteger)outH
                      slabDepth:(NSUInteger)slabD
                  yCenterOffset:(float)yOff
                  zCenterOffset:(float)zOff
                     interpMode:(uint32_t)interpMode
                    projectMode:(uint32_t)projectMode
                         output:(float *)outBytes
{
    if (![self isAvailable] ||
        volBytes == nullptr || baseVecs3 == nullptr ||
        rowNorms3 == nullptr || slabNorms3 == nullptr || outBytes == nullptr ||
        volW == 0 || volH == 0 || volD == 0 ||
        outW == 0 || outH == 0 || slabD == 0) {
        return NO;
    }

    HorosMetalContext *ctx = [HorosMetalContext sharedContext];
    id<MTLDevice> device = ctx.device;
    id<MTLComputePipelineState> pipeline = ctx.cprFillAndProjectPipeline;

    const NSUInteger volByteLen = volW * volH * volD * sizeof(float);
    const NSUInteger vecByteLen = outW * 3 * sizeof(float);
    const NSUInteger outSlices = (projectMode == HorosCPRProjectNone) ? slabD : 1;
    const NSUInteger outByteLen = outW * outH * outSlices * sizeof(float);

    if (volByteLen > device.maxBufferLength ||
        vecByteLen > device.maxBufferLength ||
        outByteLen > device.maxBufferLength) {
        return NO;
    }

    BOOL success = NO;
    @autoreleasepool {
        id<MTLBuffer> volBuf = newOrCachedContiguousVolumeBuffer(device, volBytes, volByteLen);
        id<MTLBuffer> baseBuf = [device newBufferWithBytes:baseVecs3
                                                    length:vecByteLen
                                                   options:MTLResourceStorageModeShared];
        id<MTLBuffer> rowBuf = [device newBufferWithBytes:rowNorms3
                                                   length:vecByteLen
                                                  options:MTLResourceStorageModeShared];
        id<MTLBuffer> slabBuf = [device newBufferWithBytes:slabNorms3
                                                    length:vecByteLen
                                                   options:MTLResourceStorageModeShared];
        id<MTLBuffer> outBuf = [device newBufferWithLength:outByteLen
                                                   options:MTLResourceStorageModeShared];

        if (volBuf != nil && baseBuf != nil && rowBuf != nil && slabBuf != nil && outBuf != nil) {
            HorosCPRComputeUniforms u = {};
            u.volWidth = static_cast<uint32_t>(volW);
            u.volHeight = static_cast<uint32_t>(volH);
            u.volDepth = static_cast<uint32_t>(volD);
            u.outWidth = static_cast<uint32_t>(outW);
            u.outHeight = static_cast<uint32_t>(outH);
            u.slabDepth = static_cast<uint32_t>(slabD);
            u.interpMode = interpMode;
            u.projectMode = projectMode;
            u.outOfBoundsValue = oob;
            u.yCenterOffset = yOff;
            u.zCenterOffset = zOff;
            u._pad = 0;

            id<MTLCommandBuffer> cmdBuf = [ctx.commandQueue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cmdBuf computeCommandEncoder];
            if (cmdBuf != nil && enc != nil) {
                [enc setComputePipelineState:pipeline];
                [enc setBuffer:volBuf offset:0 atIndex:0];
                [enc setBuffer:baseBuf offset:0 atIndex:1];
                [enc setBuffer:rowBuf offset:0 atIndex:2];
                [enc setBuffer:slabBuf offset:0 atIndex:3];
                [enc setBuffer:outBuf offset:0 atIndex:4];
                [enc setBytes:&u length:sizeof(u) atIndex:5];

                MTLSize tgSize = computeThreadgroupSize2D(pipeline);
                [enc dispatchThreads:MTLSizeMake(outW, outH, 1)
               threadsPerThreadgroup:tgSize];
                [enc endEncoding];

                [cmdBuf commit];
                [cmdBuf waitUntilCompleted];

                if (cmdBuf.status == MTLCommandBufferStatusCompleted && cmdBuf.error == nil) {
                    std::memcpy(outBytes, [outBuf contents], outByteLen);
                    success = YES;
                } else {
                    NSLog(@"[HorosMetalCompute] cpr_fill_and_project_kernel failed: %@", cmdBuf.error);
                }
            }
        }

        [outBuf release];
        [slabBuf release];
        [rowBuf release];
        [baseBuf release];
        [volBuf release];
    }

    return success;
}

+ (BOOL)projectSlab:(const float *)slabBytes
              width:(NSUInteger)w
             height:(NSUInteger)h
              depth:(NSUInteger)d
               mode:(uint32_t)projectMode
             output:(float *)outBytes
{
    if (![self isAvailable] ||
        slabBytes == nullptr || outBytes == nullptr ||
        w == 0 || h == 0 || d == 0 ||
        (projectMode != HorosCPRProjectMIP &&
         projectMode != HorosCPRProjectMinIP &&
         projectMode != HorosCPRProjectMean)) {
        return NO;
    }

    HorosMetalContext *ctx = [HorosMetalContext sharedContext];
    id<MTLDevice> device = ctx.device;
    id<MTLComputePipelineState> pipeline = ctx.cprProjectSlabPipeline;

    const NSUInteger slabByteLen = w * h * d * sizeof(float);
    const NSUInteger outByteLen = w * h * sizeof(float);

    if (slabByteLen > device.maxBufferLength || outByteLen > device.maxBufferLength) {
        return NO;
    }

    BOOL success = NO;
    @autoreleasepool {
        id<MTLBuffer> slabBuf = [device newBufferWithBytes:slabBytes
                                                    length:slabByteLen
                                                   options:MTLResourceStorageModeShared];
        id<MTLBuffer> outBuf = [device newBufferWithLength:outByteLen
                                                   options:MTLResourceStorageModeShared];

        if (slabBuf != nil && outBuf != nil) {
            HorosSlabProjectUniforms u = {};
            u.width = static_cast<uint32_t>(w);
            u.height = static_cast<uint32_t>(h);
            u.depth = static_cast<uint32_t>(d);
            u.projectMode = projectMode;

            id<MTLCommandBuffer> cmdBuf = [ctx.commandQueue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cmdBuf computeCommandEncoder];
            if (cmdBuf != nil && enc != nil) {
                [enc setComputePipelineState:pipeline];
                [enc setBuffer:slabBuf offset:0 atIndex:0];
                [enc setBuffer:outBuf offset:0 atIndex:1];
                [enc setBytes:&u length:sizeof(u) atIndex:2];

                MTLSize tgSize = computeThreadgroupSize2D(pipeline);
                [enc dispatchThreads:MTLSizeMake(w, h, 1)
               threadsPerThreadgroup:tgSize];
                [enc endEncoding];

                [cmdBuf commit];
                [cmdBuf waitUntilCompleted];

                if (cmdBuf.status == MTLCommandBufferStatusCompleted && cmdBuf.error == nil) {
                    std::memcpy(outBytes, [outBuf contents], outByteLen);
                    success = YES;
                } else {
                    NSLog(@"[HorosMetalCompute] cpr_project_slab_kernel failed: %@", cmdBuf.error);
                }
            }
        }

        [outBuf release];
        [slabBuf release];
    }

    return success;
}

+ (BOOL)resliceOrthogonalSlices:(const float * const *)slicePtrs
                          width:(NSUInteger)w
                         height:(NSUInteger)h
                          depth:(NSUInteger)d
                            axe:(short)axe
                           minI:(NSUInteger)minI
                     stackCount:(NSUInteger)stackCount
                          flipZ:(BOOL)flipZ
                        outputs:(float * const *)outSlicePtrs
{
    if (![self isAvailable] ||
        slicePtrs == nullptr || outSlicePtrs == nullptr ||
        w == 0 || h == 0 || d == 0 || stackCount == 0 ||
        (axe != 0 && axe != 1)) {
        return NO;
    }

    const NSUInteger axisLimit = (axe == 0) ? h : w;
    if (minI > axisLimit || stackCount > axisLimit - minI) {
        return NO;
    }

    for (NSUInteger s = 0; s < stackCount; ++s) {
        if (outSlicePtrs[s] == nullptr) {
            return NO;
        }
    }

    HorosMetalContext *ctx = [HorosMetalContext sharedContext];
    id<MTLDevice> device = ctx.device;
    id<MTLComputePipelineState> pipeline = ctx.mprOrthoReslicePipeline;

    const NSUInteger outW = (axe == 0) ? w : h;
    const NSUInteger outH = d;
    const NSUInteger outSliceBytes = outW * outH * sizeof(float);
    const NSUInteger outTotalBytes = outSliceBytes * stackCount;

    if (outTotalBytes > device.maxBufferLength) {
        return NO;
    }

    BOOL success = NO;
    @autoreleasepool {
        id<MTLBuffer> volBuf = newOrCachedSliceArrayVolumeBuffer(device, slicePtrs, w, h, d);
        id<MTLBuffer> outBuf = [device newBufferWithLength:outTotalBytes
                                                   options:MTLResourceStorageModeShared];

        if (volBuf != nil && outBuf != nil) {
            HorosOrthoResliceUniforms u = {};
            u.volWidth = static_cast<uint32_t>(w);
            u.volHeight = static_cast<uint32_t>(h);
            u.volDepth = static_cast<uint32_t>(d);
            u.axe = static_cast<uint32_t>(axe);
            u.minI = static_cast<uint32_t>(minI);
            u.stackCount = static_cast<uint32_t>(stackCount);
            u.flipZ = flipZ ? 1 : 0;
            u._pad = 0;

            id<MTLCommandBuffer> cmdBuf = [ctx.commandQueue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cmdBuf computeCommandEncoder];
            if (cmdBuf != nil && enc != nil) {
                [enc setComputePipelineState:pipeline];
                [enc setBuffer:volBuf offset:0 atIndex:0];
                [enc setBuffer:outBuf offset:0 atIndex:1];
                [enc setBytes:&u length:sizeof(u) atIndex:2];

                MTLSize tgSize = computeThreadgroupSize2D(pipeline);
                [enc dispatchThreads:MTLSizeMake(outW, outH, stackCount)
               threadsPerThreadgroup:tgSize];
                [enc endEncoding];

                [cmdBuf commit];
                [cmdBuf waitUntilCompleted];

                if (cmdBuf.status == MTLCommandBufferStatusCompleted && cmdBuf.error == nil) {
                    const uint8_t *src = static_cast<const uint8_t *>([outBuf contents]);
                    for (NSUInteger s = 0; s < stackCount; ++s) {
                        std::memcpy(outSlicePtrs[s], src + s * outSliceBytes, outSliceBytes);
                    }
                    success = YES;
                } else {
                    NSLog(@"[HorosMetalCompute] mpr_ortho_reslice_kernel failed: %@", cmdBuf.error);
                }
            }
        }

        [outBuf release];
        [volBuf release];
    }

    return success;
}

+ (BOOL)resampleGantryTiltSlice:(const float *)inBytes
                        inWidth:(NSUInteger)inW
                       inHeight:(NSUInteger)inH
                       outWidth:(NSUInteger)outW
                      outHeight:(NSUInteger)outH
                       matrix12:(const double[12])matrix12
                    outOrigConv:(const double[3])outOrig
                     outSpacing:(const double[3])outSp
                     inOrigConv:(const double[3])inOrig
                      inSpacing:(const double[3])inSp
                      fillValue:(float)fillValue
                         output:(float *)outBytes
{
    if (![self isAvailable] ||
        inBytes == nullptr || outBytes == nullptr ||
        matrix12 == nullptr || outOrig == nullptr || outSp == nullptr ||
        inOrig == nullptr || inSp == nullptr ||
        inW == 0 || inH == 0 || outW == 0 || outH == 0 ||
        inSp[0] == 0.0 || inSp[1] == 0.0 || inSp[2] == 0.0) {
        return NO;
    }

    HorosMetalContext *ctx = [HorosMetalContext sharedContext];
    id<MTLDevice> device = ctx.device;
    id<MTLComputePipelineState> pipeline = ctx.gantryTiltResamplePipeline;

    const NSUInteger inByteLen = inW * inH * sizeof(float);
    const NSUInteger outByteLen = outW * outH * sizeof(float);

    if (inByteLen > device.maxBufferLength || outByteLen > device.maxBufferLength) {
        return NO;
    }

    BOOL success = NO;
    @autoreleasepool {
        id<MTLBuffer> inBuf = [device newBufferWithBytes:inBytes
                                                  length:inByteLen
                                                 options:MTLResourceStorageModeShared];
        id<MTLBuffer> outBuf = [device newBufferWithLength:outByteLen
                                                   options:MTLResourceStorageModeShared];

        if (inBuf != nil && outBuf != nil) {
            HorosGantryTiltUniforms u = {};
            u.matRow0 = simd_make_float4(static_cast<float>(matrix12[0]),
                                         static_cast<float>(matrix12[1]),
                                         static_cast<float>(matrix12[2]),
                                         static_cast<float>(matrix12[3]));
            u.matRow1 = simd_make_float4(static_cast<float>(matrix12[4]),
                                         static_cast<float>(matrix12[5]),
                                         static_cast<float>(matrix12[6]),
                                         static_cast<float>(matrix12[7]));
            u.matRow2 = simd_make_float4(static_cast<float>(matrix12[8]),
                                         static_cast<float>(matrix12[9]),
                                         static_cast<float>(matrix12[10]),
                                         static_cast<float>(matrix12[11]));
            u.outOrigConv = simd_make_float3(static_cast<float>(outOrig[0]),
                                             static_cast<float>(outOrig[1]),
                                             static_cast<float>(outOrig[2]));
            u._pad0 = 0.0f;
            u.outSpacing = simd_make_float3(static_cast<float>(outSp[0]),
                                            static_cast<float>(outSp[1]),
                                            static_cast<float>(outSp[2]));
            u._pad1 = 0.0f;
            u.inOrigConv = simd_make_float3(static_cast<float>(inOrig[0]),
                                            static_cast<float>(inOrig[1]),
                                            static_cast<float>(inOrig[2]));
            u._pad2 = 0.0f;
            u.inSpacing = simd_make_float3(static_cast<float>(inSp[0]),
                                           static_cast<float>(inSp[1]),
                                           static_cast<float>(inSp[2]));
            u.fillValue = fillValue;
            u.inWidth = static_cast<uint32_t>(inW);
            u.inHeight = static_cast<uint32_t>(inH);
            u.outWidth = static_cast<uint32_t>(outW);
            u.outHeight = static_cast<uint32_t>(outH);

            id<MTLCommandBuffer> cmdBuf = [ctx.commandQueue commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cmdBuf computeCommandEncoder];
            if (cmdBuf != nil && enc != nil) {
                [enc setComputePipelineState:pipeline];
                [enc setBuffer:inBuf offset:0 atIndex:0];
                [enc setBuffer:outBuf offset:0 atIndex:1];
                [enc setBytes:&u length:sizeof(u) atIndex:2];

                MTLSize tgSize = computeThreadgroupSize2D(pipeline);
                [enc dispatchThreads:MTLSizeMake(outW, outH, 1)
               threadsPerThreadgroup:tgSize];
                [enc endEncoding];

                [cmdBuf commit];
                [cmdBuf waitUntilCompleted];

                if (cmdBuf.status == MTLCommandBufferStatusCompleted && cmdBuf.error == nil) {
                    std::memcpy(outBytes, [outBuf contents], outByteLen);
                    success = YES;
                } else {
                    NSLog(@"[HorosMetalCompute] gantry_tilt_resample_kernel failed: %@", cmdBuf.error);
                }
            }
        }

        [outBuf release];
        [inBuf release];
    }

    return success;
}

@end
