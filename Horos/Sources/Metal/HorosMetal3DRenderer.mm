//
//  HorosMetal3DRenderer.mm
//  Horos
//
//  Self-contained Metal 3D Volume Ray-Casting Renderer for VRView
//  on Apple Silicon (macOS 12.0+, MRR Objective-C++).
//

#import "HorosMetal3DRenderer.h"
#import "HorosMetalContext.h"

#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <Accelerate/Accelerate.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

static const NSUInteger kHorosMetalMax3DTextureDim = 2048;

// ============================================================================
// Non-hit-testing CAMetalLayer host NSView
// ============================================================================

@interface HorosMetal3DHostView : NSView
@end

@implementation HorosMetal3DHostView

- (CALayer *)makeBackingLayer
{
    CAMetalLayer *layer = [CAMetalLayer layer];
    return layer;
}

- (NSView *)hitTest:(NSPoint)point
{
    (void)point;
    // Pass all mouse, scroll, and drag events straight through to VRView / VTK interactor.
    return nil;
}

- (BOOL)isOpaque
{
    return YES;
}

@end

// ============================================================================
// HorosMetal3DRenderer
// ============================================================================

@implementation HorosMetal3DRenderer
{
    NSView *_hostView; // assign (non-retaining to avoid retain cycle with VRView)
    HorosMetal3DHostView *_hostOverlayView;
    CAMetalLayer *_metalLayer;
    BOOL _metalVisible;

    id<MTLTexture> _primaryVolumeTexture;
    id<MTLTexture> _blendingVolumeTexture;
    id<MTLTexture> _primaryLUTTexture;
    id<MTLTexture> _blendingLUTTexture;

    id<MTLTexture> _dummyVolumeTexture;
    id<MTLTexture> _dummyLUTTexture;
    id<MTLTexture> _dummyFullDepthTexture;

    id<MTLTexture> _raycastColorTexture;
    uint32_t _raycastColorWidth;
    uint32_t _raycastColorHeight;

    BOOL _primaryVolumeIsRGB;
    simd_uint3 _primaryVolumeDims;
    simd_uint3 _blendingVolumeDims;
    float _primaryLutMin;
    float _primaryLutMax;
    float _blendingLutMin;
    float _blendingLutMax;
}

@synthesize metalVisible = _metalVisible;
@synthesize primaryVolumeIsRGB = _primaryVolumeIsRGB;
@synthesize primaryVolumeDims = _primaryVolumeDims;
@synthesize blendingVolumeDims = _blendingVolumeDims;
@synthesize primaryLutMin = _primaryLutMin;
@synthesize primaryLutMax = _primaryLutMax;
@synthesize blendingLutMin = _blendingLutMin;
@synthesize blendingLutMax = _blendingLutMax;

- (BOOL)hasPrimaryVolume
{
    return (_primaryVolumeTexture != nil);
}

- (BOOL)hasBlendingVolume
{
    return (_blendingVolumeTexture != nil);
}

#pragma mark - Lifecycle

- (nullable instancetype)initWithView:(NSView *)hostView
{
    if (!hostView || ![HorosMetalContext isMetalAvailable]) {
        [self release];
        return nil;
    }

    HorosMetalContext *ctx = [HorosMetalContext sharedContext];
    if (!ctx || !ctx.device || !ctx.commandQueue || !ctx.vrRaycastPipeline || !ctx.vrBlitPipeline) {
        [self release];
        return nil;
    }

    self = [super init];
    if (!self) {
        return nil;
    }

    _hostView = hostView;
    _metalVisible = NO;
    _primaryVolumeDims = simd_make_uint3(0, 0, 0);
    _blendingVolumeDims = simd_make_uint3(0, 0, 0);
    _primaryLutMin = 0.0f;
    _primaryLutMax = 1.0f;
    _blendingLutMin = 0.0f;
    _blendingLutMax = 1.0f;

    // Create child overlay NSView backed by CAMetalLayer
    NSRect bounds = hostView.bounds;
    _hostOverlayView = [[HorosMetal3DHostView alloc] initWithFrame:bounds];
    _hostOverlayView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _hostOverlayView.wantsLayer = YES;
    _hostOverlayView.hidden = YES;

    CALayer *backingLayer = _hostOverlayView.layer;
    if (![backingLayer isKindOfClass:[CAMetalLayer class]]) {
        CAMetalLayer *metalLayer = [CAMetalLayer layer];
        _hostOverlayView.layer = metalLayer;
        backingLayer = metalLayer;
    }

    _metalLayer = (CAMetalLayer *)[backingLayer retain];
    _metalLayer.device = ctx.device;
    _metalLayer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    _metalLayer.framebufferOnly = NO;
    _metalLayer.opaque = YES;

    CGFloat scale = hostView.window.backingScaleFactor;
    if (scale <= 0.0) {
        scale = [NSScreen mainScreen].backingScaleFactor;
    }
    if (scale <= 0.0) {
        scale = 1.0;
    }
    _metalLayer.contentsScale = scale;

    NSSize backingSize = NSMakeSize(fmax(1.0, bounds.size.width * scale),
                                    fmax(1.0, bounds.size.height * scale));
    _metalLayer.drawableSize = CGSizeMake(backingSize.width, backingSize.height);

    [hostView addSubview:_hostOverlayView];

    if (![self createDummyTexturesWithDevice:ctx.device]) {
        [self release];
        return nil;
    }

    return self;
}

- (void)dealloc
{
    if (_hostOverlayView) {
        [_hostOverlayView removeFromSuperview];
        [_hostOverlayView release];
        _hostOverlayView = nil;
    }
    [_metalLayer release];
    _metalLayer = nil;

    [_primaryVolumeTexture release];
    _primaryVolumeTexture = nil;
    [_blendingVolumeTexture release];
    _blendingVolumeTexture = nil;
    [_primaryLUTTexture release];
    _primaryLUTTexture = nil;
    [_blendingLUTTexture release];
    _blendingLUTTexture = nil;

    [_dummyVolumeTexture release];
    _dummyVolumeTexture = nil;
    [_dummyLUTTexture release];
    _dummyLUTTexture = nil;
    [_dummyFullDepthTexture release];
    _dummyFullDepthTexture = nil;

    [_raycastColorTexture release];
    _raycastColorTexture = nil;

    _hostView = nil;
    [super dealloc];
}

- (BOOL)createDummyTexturesWithDevice:(id<MTLDevice>)device
{
    // 1x1x1 dummy 3D volume texture (bound to slot 2 when blending is inactive)
    {
        MTLTextureDescriptor *desc = [[MTLTextureDescriptor alloc] init];
        desc.textureType = MTLTextureType3D;
        desc.pixelFormat = device.supports32BitFloatFiltering ? MTLPixelFormatR32Float : MTLPixelFormatR16Float;
        desc.width = 1;
        desc.height = 1;
        desc.depth = 1;
        desc.mipmapLevelCount = 1;
        desc.usage = MTLTextureUsageShaderRead;
        desc.storageMode = MTLStorageModeShared;

        _dummyVolumeTexture = [device newTextureWithDescriptor:desc];
        [desc release];
        if (!_dummyVolumeTexture) {
            return NO;
        }

        if (device.supports32BitFloatFiltering) {
            float zero = 0.0f;
            [_dummyVolumeTexture replaceRegion:MTLRegionMake3D(0, 0, 0, 1, 1, 1)
                                   mipmapLevel:0
                                         slice:0
                                     withBytes:&zero
                                   bytesPerRow:sizeof(float)
                                 bytesPerImage:sizeof(float)];
        } else {
            uint16_t zeroHalf = 0;
            [_dummyVolumeTexture replaceRegion:MTLRegionMake3D(0, 0, 0, 1, 1, 1)
                                   mipmapLevel:0
                                         slice:0
                                     withBytes:&zeroHalf
                                   bytesPerRow:sizeof(uint16_t)
                                 bytesPerImage:sizeof(uint16_t)];
        }
    }

    // 1-entry dummy 1D RGBA32Float LUT texture (bound to slot 3 when blending is inactive)
    {
        MTLTextureDescriptor *desc = [[MTLTextureDescriptor alloc] init];
        desc.textureType = MTLTextureType1D;
        desc.pixelFormat = MTLPixelFormatRGBA32Float;
        desc.width = 1;
        desc.height = 1;
        desc.depth = 1;
        desc.mipmapLevelCount = 1;
        desc.usage = MTLTextureUsageShaderRead;
        desc.storageMode = MTLStorageModeShared;

        _dummyLUTTexture = [device newTextureWithDescriptor:desc];
        [desc release];
        if (!_dummyLUTTexture) {
            return NO;
        }

        float zeroRGBA[4] = {0.0f, 0.0f, 0.0f, 0.0f};
        [_dummyLUTTexture replaceRegion:MTLRegionMake1D(0, 1)
                            mipmapLevel:0
                              withBytes:zeroRGBA
                            bytesPerRow:0];
    }

    // 1x1 dummy 2D R32Float texture (bound to slot 5 when writeFullDepth == 0)
    {
        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float
                                                                                        width:1
                                                                                       height:1
                                                                                    mipmapped:NO];
        desc.usage = MTLTextureUsageShaderWrite;
        desc.storageMode = MTLStorageModePrivate;

        _dummyFullDepthTexture = [device newTextureWithDescriptor:desc];
        if (!_dummyFullDepthTexture) {
            return NO;
        }
    }

    return YES;
}

#pragma mark - Layer Hosting

- (void)setMetalVisible:(BOOL)visible
{
    _metalVisible = visible;
    if (_hostOverlayView) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _hostOverlayView.hidden = !visible;
        [CATransaction commit];
    }
}

- (void)updateDrawableSize:(NSSize)backingSize contentsScale:(CGFloat)scale
{
    if (!_metalLayer) {
        return;
    }

    CGFloat clampedScale = (scale > 0.0) ? scale : 1.0;
    CGFloat w = fmax(1.0, floor(backingSize.width + 0.5));
    CGFloat h = fmax(1.0, floor(backingSize.height + 0.5));

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (_hostView && _hostOverlayView) {
        _hostOverlayView.frame = _hostView.bounds;
    }
    _metalLayer.contentsScale = clampedScale;
    _metalLayer.drawableSize = CGSizeMake(w, h);
    [CATransaction commit];
}

#pragma mark - 3D Volume Texture Upload Helpers

- (id<MTLTexture>)new3DFloatTextureFromFloatData:(const float *)data
                                           width:(NSUInteger)nx
                                          height:(NSUInteger)ny
                                           depth:(NSUInteger)nz_vtk
{
    if (!data || nx == 0 || ny == 0 || nz_vtk == 0) {
        return nil;
    }
    if (nx > kHorosMetalMax3DTextureDim || ny > kHorosMetalMax3DTextureDim || nz_vtk > kHorosMetalMax3DTextureDim) {
        NSLog(@"[HorosMetal3DRenderer] 3D volume dimensions (%lu x %lu x %lu) exceed Metal max (%lu); falling back to CPU.",
              (unsigned long)nx, (unsigned long)ny, (unsigned long)nz_vtk, (unsigned long)kHorosMetalMax3DTextureDim);
        return nil;
    }

    id<MTLDevice> device = [HorosMetalContext sharedContext].device;
    if (!device) {
        return nil;
    }

    BOOL useFloat32 = device.supports32BitFloatFiltering;

    MTLTextureDescriptor *desc = [[MTLTextureDescriptor alloc] init];
    desc.textureType = MTLTextureType3D;
    desc.pixelFormat = useFloat32 ? MTLPixelFormatR32Float : MTLPixelFormatR16Float;
    desc.width = nx;
    desc.height = ny;
    desc.depth = nz_vtk;
    desc.mipmapLevelCount = 1;
    desc.usage = MTLTextureUsageShaderRead;
    desc.storageMode = MTLStorageModeShared;

    id<MTLTexture> tex = [device newTextureWithDescriptor:desc];
    [desc release];
    if (!tex) {
        return nil;
    }

    if (useFloat32) {
        const NSUInteger bytesPerRow = nx * sizeof(float);
        const NSUInteger bytesPerImage = bytesPerRow * ny;
        [tex replaceRegion:MTLRegionMake3D(0, 0, 0, nx, ny, nz_vtk)
               mipmapLevel:0
                     slice:0
                 withBytes:data
               bytesPerRow:bytesPerRow
             bytesPerImage:bytesPerImage];
    } else {
        const NSUInteger slicePixels = nx * ny;
        const NSUInteger halfBytesPerRow = nx * sizeof(uint16_t);
        const NSUInteger halfBytesPerImage = halfBytesPerRow * ny;
        uint16_t *halfSlice = (uint16_t *)malloc(halfBytesPerImage);
        if (!halfSlice) {
            [tex release];
            return nil;
        }

        vImage_Buffer srcBuf;
        srcBuf.width = nx;
        srcBuf.height = ny;
        srcBuf.rowBytes = nx * sizeof(float);

        vImage_Buffer dstBuf;
        dstBuf.data = halfSlice;
        dstBuf.width = nx;
        dstBuf.height = ny;
        dstBuf.rowBytes = halfBytesPerRow;

        for (NSUInteger z = 0; z < nz_vtk; z++) {
            srcBuf.data = (void *)(data + z * slicePixels);
            vImageConvert_PlanarFtoPlanar16F(&srcBuf, &dstBuf, kvImageNoFlags);
            [tex replaceRegion:MTLRegionMake3D(0, 0, z, nx, ny, 1)
                   mipmapLevel:0
                         slice:0
                     withBytes:halfSlice
                   bytesPerRow:halfBytesPerRow
                 bytesPerImage:halfBytesPerImage];
        }

        free(halfSlice);
    }

    return tex;
}

- (id<MTLTexture>)new3DFloatTextureFromUInt16Data:(const uint16_t *)data
                                            width:(NSUInteger)nx
                                           height:(NSUInteger)ny
                                            depth:(NSUInteger)nz_vtk
{
    if (!data || nx == 0 || ny == 0 || nz_vtk == 0) {
        return nil;
    }
    if (nx > kHorosMetalMax3DTextureDim || ny > kHorosMetalMax3DTextureDim || nz_vtk > kHorosMetalMax3DTextureDim) {
        NSLog(@"[HorosMetal3DRenderer] 3D uint16 volume dimensions (%lu x %lu x %lu) exceed Metal max (%lu); falling back to CPU.",
              (unsigned long)nx, (unsigned long)ny, (unsigned long)nz_vtk, (unsigned long)kHorosMetalMax3DTextureDim);
        return nil;
    }

    id<MTLDevice> device = [HorosMetalContext sharedContext].device;
    if (!device) {
        return nil;
    }

    BOOL useFloat32 = device.supports32BitFloatFiltering;

    MTLTextureDescriptor *desc = [[MTLTextureDescriptor alloc] init];
    desc.textureType = MTLTextureType3D;
    desc.pixelFormat = useFloat32 ? MTLPixelFormatR32Float : MTLPixelFormatR16Float;
    desc.width = nx;
    desc.height = ny;
    desc.depth = nz_vtk;
    desc.mipmapLevelCount = 1;
    desc.usage = MTLTextureUsageShaderRead;
    desc.storageMode = MTLStorageModeShared;

    id<MTLTexture> tex = [device newTextureWithDescriptor:desc];
    [desc release];
    if (!tex) {
        return nil;
    }

    const NSUInteger slicePixels = nx * ny;
    const NSUInteger floatBytesPerRow = nx * sizeof(float);
    const NSUInteger floatBytesPerImage = floatBytesPerRow * ny;
    float *floatSlice = (float *)malloc(floatBytesPerImage);
    if (!floatSlice) {
        [tex release];
        return nil;
    }

    uint16_t *halfSlice = NULL;
    if (!useFloat32) {
        halfSlice = (uint16_t *)malloc(slicePixels * sizeof(uint16_t));
        if (!halfSlice) {
            free(floatSlice);
            [tex release];
            return nil;
        }
    }

    for (NSUInteger z = 0; z < nz_vtk; z++) {
        const uint16_t *src = data + z * slicePixels;
        for (NSUInteger i = 0; i < slicePixels; i++) {
            floatSlice[i] = (float)src[i];
        }

        if (useFloat32) {
            [tex replaceRegion:MTLRegionMake3D(0, 0, z, nx, ny, 1)
                   mipmapLevel:0
                         slice:0
                     withBytes:floatSlice
                   bytesPerRow:floatBytesPerRow
                 bytesPerImage:floatBytesPerImage];
        } else {
            vImage_Buffer srcBuf = { floatSlice, ny, nx, floatBytesPerRow };
            vImage_Buffer dstBuf = { halfSlice, ny, nx, nx * sizeof(uint16_t) };
            vImageConvert_PlanarFtoPlanar16F(&srcBuf, &dstBuf, kvImageNoFlags);
            [tex replaceRegion:MTLRegionMake3D(0, 0, z, nx, ny, 1)
                   mipmapLevel:0
                         slice:0
                     withBytes:halfSlice
                   bytesPerRow:nx * sizeof(uint16_t)
                 bytesPerImage:slicePixels * sizeof(uint16_t)];
        }
    }

    free(halfSlice);
    free(floatSlice);
    return tex;
}

- (id<MTLTexture>)new3DRGBATextureFromARGB8Data:(const uint8_t *)data
                                          width:(NSUInteger)nx
                                         height:(NSUInteger)ny
                                          depth:(NSUInteger)nz_vtk
{
    if (!data || nx == 0 || ny == 0 || nz_vtk == 0) {
        return nil;
    }
    if (nx > kHorosMetalMax3DTextureDim || ny > kHorosMetalMax3DTextureDim || nz_vtk > kHorosMetalMax3DTextureDim) {
        NSLog(@"[HorosMetal3DRenderer] 3D ARGB8 volume dimensions (%lu x %lu x %lu) exceed Metal max (%lu); falling back to CPU.",
              (unsigned long)nx, (unsigned long)ny, (unsigned long)nz_vtk, (unsigned long)kHorosMetalMax3DTextureDim);
        return nil;
    }

    id<MTLDevice> device = [HorosMetalContext sharedContext].device;
    if (!device) {
        return nil;
    }

    MTLTextureDescriptor *desc = [[MTLTextureDescriptor alloc] init];
    desc.textureType = MTLTextureType3D;
    desc.pixelFormat = MTLPixelFormatRGBA8Unorm;
    desc.width = nx;
    desc.height = ny;
    desc.depth = nz_vtk;
    desc.mipmapLevelCount = 1;
    desc.usage = MTLTextureUsageShaderRead;
    desc.storageMode = MTLStorageModeShared;

    id<MTLTexture> tex = [device newTextureWithDescriptor:desc];
    [desc release];
    if (!tex) {
        return nil;
    }

    const NSUInteger slicePixels = nx * ny;
    const NSUInteger bytesPerRow = nx * 4;
    const NSUInteger bytesPerImage = bytesPerRow * ny;
    uint8_t *rgbaSlice = (uint8_t *)malloc(bytesPerImage);
    if (!rgbaSlice) {
        [tex release];
        return nil;
    }

    for (NSUInteger z = 0; z < nz_vtk; z++) {
        const uint8_t *src = data + z * bytesPerImage;
        uint8_t *dst = rgbaSlice;
        for (NSUInteger i = 0; i < slicePixels; i++) {
            // Horos ARGB8888 [A, R, G, B] -> Metal RGBA8Unorm [R, G, B, A]
            dst[0] = src[1];
            dst[1] = src[2];
            dst[2] = src[3];
            dst[3] = src[0];
            src += 4;
            dst += 4;
        }
        [tex replaceRegion:MTLRegionMake3D(0, 0, z, nx, ny, 1)
               mipmapLevel:0
                     slice:0
                 withBytes:rgbaSlice
               bytesPerRow:bytesPerRow
             bytesPerImage:bytesPerImage];
    }

    free(rgbaSlice);
    return tex;
}

#pragma mark - 3D Volume Texture Upload Public API

- (BOOL)uploadPrimaryVolumeFloat:(const float *)data
                           width:(NSUInteger)nx
                          height:(NSUInteger)ny
                           depth:(NSUInteger)nz
{
    NSUInteger nz_vtk = (nz > 2) ? (nz - 2) : nz;
    id<MTLTexture> tex = [self new3DFloatTextureFromFloatData:data width:nx height:ny depth:nz_vtk];
    if (!tex) {
        return NO;
    }

    [_primaryVolumeTexture release];
    _primaryVolumeTexture = tex;
    _primaryVolumeIsRGB = NO;
    _primaryVolumeDims = simd_make_uint3((uint32_t)nx, (uint32_t)ny, (uint32_t)nz_vtk);
    return YES;
}

- (BOOL)uploadPrimaryVolumeUInt16:(const uint16_t *)data
                            width:(NSUInteger)nx
                           height:(NSUInteger)ny
                            depth:(NSUInteger)nz
{
    NSUInteger nz_vtk = (nz > 2) ? (nz - 2) : nz;
    id<MTLTexture> tex = [self new3DFloatTextureFromUInt16Data:data width:nx height:ny depth:nz_vtk];
    if (!tex) {
        return NO;
    }

    [_primaryVolumeTexture release];
    _primaryVolumeTexture = tex;
    _primaryVolumeIsRGB = NO;
    _primaryVolumeDims = simd_make_uint3((uint32_t)nx, (uint32_t)ny, (uint32_t)nz_vtk);
    return YES;
}

- (BOOL)uploadPrimaryVolumeARGB8:(const uint8_t *)data
                           width:(NSUInteger)nx
                          height:(NSUInteger)ny
                           depth:(NSUInteger)nz
{
    NSUInteger nz_vtk = (nz > 2) ? (nz - 2) : nz;
    id<MTLTexture> tex = [self new3DRGBATextureFromARGB8Data:data width:nx height:ny depth:nz_vtk];
    if (!tex) {
        return NO;
    }

    [_primaryVolumeTexture release];
    _primaryVolumeTexture = tex;
    _primaryVolumeIsRGB = YES;
    _primaryVolumeDims = simd_make_uint3((uint32_t)nx, (uint32_t)ny, (uint32_t)nz_vtk);
    return YES;
}

- (BOOL)uploadBlendingVolumeFloat:(const float *)data
                            width:(NSUInteger)nx
                           height:(NSUInteger)ny
                            depth:(NSUInteger)nz
{
    NSUInteger nz_vtk = (nz > 2) ? (nz - 2) : nz;
    id<MTLTexture> tex = [self new3DFloatTextureFromFloatData:data width:nx height:ny depth:nz_vtk];
    if (!tex) {
        return NO;
    }

    [_blendingVolumeTexture release];
    _blendingVolumeTexture = tex;
    _blendingVolumeDims = simd_make_uint3((uint32_t)nx, (uint32_t)ny, (uint32_t)nz_vtk);
    return YES;
}

- (BOOL)uploadBlendingVolumeARGB8:(const uint8_t *)data
                            width:(NSUInteger)nx
                           height:(NSUInteger)ny
                            depth:(NSUInteger)nz
{
    NSUInteger nz_vtk = (nz > 2) ? (nz - 2) : nz;
    id<MTLTexture> tex = [self new3DRGBATextureFromARGB8Data:data width:nx height:ny depth:nz_vtk];
    if (!tex) {
        return NO;
    }

    [_blendingVolumeTexture release];
    _blendingVolumeTexture = tex;
    _blendingVolumeDims = simd_make_uint3((uint32_t)nx, (uint32_t)ny, (uint32_t)nz_vtk);
    return YES;
}

- (void)clearBlendingVolume
{
    [_blendingVolumeTexture release];
    _blendingVolumeTexture = nil;
    _blendingVolumeDims = simd_make_uint3(0, 0, 0);
}

#pragma mark - 1D Transfer Function LUT Upload

- (void)uploadLUTRGBA:(const float *)rgba
                count:(NSUInteger)count
          intoTexture:(id<MTLTexture> *)targetTexture
{
    if (!rgba || count == 0 || !targetTexture) {
        return;
    }

    id<MTLDevice> device = [HorosMetalContext sharedContext].device;
    if (!device) {
        return;
    }

    id<MTLTexture> tex = *targetTexture;
    if (!tex || tex.width != count) {
        MTLTextureDescriptor *desc = [[MTLTextureDescriptor alloc] init];
        desc.textureType = MTLTextureType1D;
        desc.pixelFormat = MTLPixelFormatRGBA32Float;
        desc.width = count;
        desc.height = 1;
        desc.depth = 1;
        desc.mipmapLevelCount = 1;
        desc.usage = MTLTextureUsageShaderRead;
        desc.storageMode = MTLStorageModeShared;

        id<MTLTexture> newTex = [device newTextureWithDescriptor:desc];
        [desc release];
        if (!newTex) {
            return;
        }
        [*targetTexture release];
        *targetTexture = newTex;
        tex = newTex;
    }

    // For MTLTextureType1D, bytesPerRow must be 0.
    [tex replaceRegion:MTLRegionMake1D(0, count)
           mipmapLevel:0
             withBytes:rgba
           bytesPerRow:0];
}

- (void)uploadPrimaryTransferFunctionRGBA:(const float *)rgba4096
                                    count:(NSUInteger)count
                                   lutMin:(float)lutMin
                                   lutMax:(float)lutMax
{
    [self uploadLUTRGBA:rgba4096 count:count intoTexture:&_primaryLUTTexture];
    _primaryLutMin = lutMin;
    _primaryLutMax = lutMax;
}

- (void)uploadBlendingTransferFunctionRGBA:(const float *)rgba4096
                                     count:(NSUInteger)count
                                    lutMin:(float)lutMin
                                    lutMax:(float)lutMax
{
    [self uploadLUTRGBA:rgba4096 count:count intoTexture:&_blendingLUTTexture];
    _blendingLutMin = lutMin;
    _blendingLutMax = lutMax;
}

#pragma mark - Matrix Helpers

+ (simd_float4x4)simdMatrixFromVTKRowMajor:(const double[16])vtkMat
{
    if (!vtkMat) {
        return matrix_identity_float4x4;
    }
    // VTK stores row-major: vtkMat[row * 4 + col].
    // simd_float4x4 is column-major: columns[col] = (row0, row1, row2, row3).
    simd_float4 c0 = simd_make_float4((float)vtkMat[0], (float)vtkMat[4], (float)vtkMat[8],  (float)vtkMat[12]);
    simd_float4 c1 = simd_make_float4((float)vtkMat[1], (float)vtkMat[5], (float)vtkMat[9],  (float)vtkMat[13]);
    simd_float4 c2 = simd_make_float4((float)vtkMat[2], (float)vtkMat[6], (float)vtkMat[10], (float)vtkMat[14]);
    simd_float4 c3 = simd_make_float4((float)vtkMat[3], (float)vtkMat[7], (float)vtkMat[11], (float)vtkMat[15]);
    return simd_matrix(c0, c1, c2, c3);
}

+ (simd_float4x4)simdInverseMatrixFromVTKRowMajor:(const double[16])vtkMat
{
    simd_float4x4 m = [self simdMatrixFromVTKRowMajor:vtkMat];
    float det = simd_determinant(m);
    if (fabsf(det) < 1e-12f || isnan(det) || isinf(det)) {
        return matrix_identity_float4x4;
    }
    return simd_inverse(m);
}

#pragma mark - Render Dispatch

- (BOOL)ensureRaycastColorTextureWidth:(uint32_t)width height:(uint32_t)height
{
    if (width == 0 || height == 0) {
        return NO;
    }
    if (_raycastColorTexture && _raycastColorWidth == width && _raycastColorHeight == height) {
        return YES;
    }

    id<MTLDevice> device = [HorosMetalContext sharedContext].device;
    if (!device) {
        return NO;
    }

    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                    width:width
                                                                                   height:height
                                                                                mipmapped:NO];
    desc.usage = MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead;
    desc.storageMode = MTLStorageModePrivate;

    id<MTLTexture> tex = [device newTextureWithDescriptor:desc];
    if (!tex) {
        return NO;
    }

    [_raycastColorTexture release];
    _raycastColorTexture = tex;
    _raycastColorWidth = width;
    _raycastColorHeight = height;
    return YES;
}

- (void)encodeRaycastOnCommandBuffer:(id<MTLCommandBuffer>)cmdBuf
                            uniforms:(const Horos3DRaycastUniforms *)uniforms
                     outColorTexture:(id<MTLTexture>)outColor
                 outFullDepthTexture:(id<MTLTexture>)outDepth
{
    HorosMetalContext *ctx = [HorosMetalContext sharedContext];
    id<MTLComputeCommandEncoder> compute = [cmdBuf computeCommandEncoder];
    if (!compute) {
        return;
    }

    [compute setComputePipelineState:ctx.vrRaycastPipeline];
    [compute setTexture:_primaryVolumeTexture atIndex:0];
    [compute setTexture:(_primaryLUTTexture ?: _dummyLUTTexture) atIndex:1];
    [compute setTexture:(_blendingVolumeTexture ?: _dummyVolumeTexture) atIndex:2];
    [compute setTexture:(_blendingLUTTexture ?: _dummyLUTTexture) atIndex:3];
    [compute setTexture:outColor atIndex:4];
    [compute setTexture:(outDepth ?: _dummyFullDepthTexture) atIndex:5];

    [compute setBytes:uniforms length:sizeof(Horos3DRaycastUniforms) atIndex:0];
    [compute setSamplerState:ctx.linear3DSampler atIndex:0];
    [compute setSamplerState:ctx.clutSampler atIndex:1];

    const NSUInteger tgW = 16;
    const NSUInteger tgH = 16;
    MTLSize threadsPerGroup = MTLSizeMake(tgW, tgH, 1);
    MTLSize threadgroups = MTLSizeMake((uniforms->outputWidth + tgW - 1) / tgW,
                                       (uniforms->outputHeight + tgH - 1) / tgH,
                                       1);
    [compute dispatchThreadgroups:threadgroups threadsPerThreadgroup:threadsPerGroup];
    [compute endEncoding];
}

- (BOOL)renderToDrawableWithUniforms:(Horos3DRaycastUniforms)uniforms
                         renderScale:(float)renderScale
{
    if (!_metalLayer || !_primaryVolumeTexture) {
        return NO;
    }

    HorosMetalContext *ctx = [HorosMetalContext sharedContext];
    if (!ctx || !ctx.commandQueue || !ctx.vrRaycastPipeline || !ctx.vrBlitPipeline) {
        return NO;
    }

    float scale = renderScale;
    if (scale <= 0.0f || isnan(scale)) {
        scale = 1.0f;
    } else if (scale < 0.1f) {
        scale = 0.1f;
    } else if (scale > 1.0f) {
        scale = 1.0f;
    }

    CGSize drawableSize = _metalLayer.drawableSize;
    uint32_t outW = (uint32_t)fmax(1.0, floor(drawableSize.width * (double)scale + 0.5));
    uint32_t outH = (uint32_t)fmax(1.0, floor(drawableSize.height * (double)scale + 0.5));

    if (![self ensureRaycastColorTextureWidth:outW height:outH]) {
        return NO;
    }

    uniforms.outputWidth = outW;
    uniforms.outputHeight = outH;
    uniforms.writeFullDepth = 0;
    if (!_blendingVolumeTexture) {
        uniforms.hasBlendingVolume = 0;
    }

    @autoreleasepool {
        id<CAMetalDrawable> drawable = [_metalLayer nextDrawable];
        if (!drawable) {
            return NO;
        }

        id<MTLCommandBuffer> cmdBuf = [ctx.commandQueue commandBuffer];
        if (!cmdBuf) {
            return NO;
        }

        // Pass 1: Compute 3D ray-cast into _raycastColorTexture
        [self encodeRaycastOnCommandBuffer:cmdBuf
                                  uniforms:&uniforms
                           outColorTexture:_raycastColorTexture
                       outFullDepthTexture:_dummyFullDepthTexture];

        // Pass 2: Full-screen blit _raycastColorTexture onto CAMetalLayer drawable
        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = drawable.texture;
        rpd.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;

        id<MTLRenderCommandEncoder> render = [cmdBuf renderCommandEncoderWithDescriptor:rpd];
        if (!render) {
            return NO;
        }
        [render setRenderPipelineState:ctx.vrBlitPipeline];
        [render setFragmentTexture:_raycastColorTexture atIndex:0];
        [render setFragmentSamplerState:ctx.clutSampler atIndex:0];
        [render drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [render endEncoding];

        [cmdBuf presentDrawable:drawable];
        [cmdBuf commit];
    }

    return YES;
}

- (BOOL)renderOffscreenWithUniforms:(Horos3DRaycastUniforms)uniforms
                           outRGBA8:(NSMutableData * _Nullable * _Nullable)outRGBA8
                  outFullDepthFloat:(NSMutableData * _Nullable * _Nullable)outFullDepth
{
    if (!_primaryVolumeTexture) {
        return NO;
    }

    HorosMetalContext *ctx = [HorosMetalContext sharedContext];
    if (!ctx || !ctx.device || !ctx.commandQueue || !ctx.vrRaycastPipeline) {
        return NO;
    }

    uint32_t outW = uniforms.outputWidth;
    uint32_t outH = uniforms.outputHeight;
    if ((outW == 0 || outH == 0) && _metalLayer) {
        CGSize drawableSize = _metalLayer.drawableSize;
        if (outW == 0) outW = (uint32_t)fmax(0.0, floor(drawableSize.width + 0.5));
        if (outH == 0) outH = (uint32_t)fmax(0.0, floor(drawableSize.height + 0.5));
    }
    if (outW == 0 || outH == 0) {
        return NO;
    }

    uniforms.outputWidth = outW;
    uniforms.outputHeight = outH;
    uniforms.writeFullDepth = (outFullDepth != NULL) ? 1 : 0;
    if (!_blendingVolumeTexture) {
        uniforms.hasBlendingVolume = 0;
    }

    MTLTextureDescriptor *colorDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                         width:outW
                                                                                        height:outH
                                                                                     mipmapped:NO];
    colorDesc.usage = MTLTextureUsageShaderWrite;
    colorDesc.storageMode = MTLStorageModeShared;

    id<MTLTexture> offscreenColor = [ctx.device newTextureWithDescriptor:colorDesc];
    if (!offscreenColor) {
        return NO;
    }

    id<MTLTexture> offscreenDepth = nil;
    if (outFullDepth != NULL) {
        MTLTextureDescriptor *depthDesc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float
                                                                                             width:outW
                                                                                            height:outH
                                                                                         mipmapped:NO];
        depthDesc.usage = MTLTextureUsageShaderWrite;
        depthDesc.storageMode = MTLStorageModeShared;
        offscreenDepth = [ctx.device newTextureWithDescriptor:depthDesc];
        if (!offscreenDepth) {
            [offscreenColor release];
            return NO;
        }
    }

    BOOL success = NO;
    NSMutableData *rgbaData = nil;
    NSMutableData *depthData = nil;

    @autoreleasepool {
        id<MTLCommandBuffer> cmdBuf = [ctx.commandQueue commandBuffer];
        if (cmdBuf) {
            [self encodeRaycastOnCommandBuffer:cmdBuf
                                      uniforms:&uniforms
                               outColorTexture:offscreenColor
                           outFullDepthTexture:(offscreenDepth ?: _dummyFullDepthTexture)];
            [cmdBuf commit];
            [cmdBuf waitUntilCompleted];

            if (cmdBuf.status == MTLCommandBufferStatusCompleted) {
                if (outRGBA8 != NULL) {
                    NSUInteger bytesPerRow = (NSUInteger)outW * 4;
                    rgbaData = [[NSMutableData alloc] initWithLength:bytesPerRow * (NSUInteger)outH];
                    if (rgbaData) {
                        [offscreenColor getBytes:rgbaData.mutableBytes
                                     bytesPerRow:bytesPerRow
                                      fromRegion:MTLRegionMake2D(0, 0, outW, outH)
                                     mipmapLevel:0];
                    }
                }
                if (outFullDepth != NULL && offscreenDepth) {
                    NSUInteger bytesPerRow = (NSUInteger)outW * sizeof(float);
                    depthData = [[NSMutableData alloc] initWithLength:bytesPerRow * (NSUInteger)outH];
                    if (depthData) {
                        [offscreenDepth getBytes:depthData.mutableBytes
                                     bytesPerRow:bytesPerRow
                                      fromRegion:MTLRegionMake2D(0, 0, outW, outH)
                                     mipmapLevel:0];
                    }
                }
                success = YES;
            } else {
                NSLog(@"[HorosMetal3DRenderer] Offscreen raycast command buffer failed: %@", cmdBuf.error);
            }
        }
    }

    [offscreenColor release];
    [offscreenDepth release];

    if (success) {
        if (outRGBA8 != NULL) {
            *outRGBA8 = [rgbaData autorelease];
        } else {
            [rgbaData release];
        }
        if (outFullDepth != NULL) {
            *outFullDepth = [depthData autorelease];
        } else {
            [depthData release];
        }
    } else {
        [rgbaData release];
        [depthData release];
    }

    return success;
}

- (nullable unsigned char *)copyRenderedRGB24WithWidth:(int * _Nullable)outW
                                                height:(int * _Nullable)outH
                                              uniforms:(Horos3DRaycastUniforms)uniforms
{
    uint32_t w = uniforms.outputWidth;
    uint32_t h = uniforms.outputHeight;
    if ((w == 0 || h == 0) && _metalLayer) {
        CGSize drawableSize = _metalLayer.drawableSize;
        if (w == 0) w = (uint32_t)fmax(0.0, floor(drawableSize.width + 0.5));
        if (h == 0) h = (uint32_t)fmax(0.0, floor(drawableSize.height + 0.5));
    }

    // Align width to a multiple of 4 (matching VRView -getRawPixels:).
    w = (w / 4) * 4;
    if (w == 0 || h == 0) {
        return NULL;
    }

    uniforms.outputWidth = w;
    uniforms.outputHeight = h;

    NSMutableData *rgbaData = nil;
    if (![self renderOffscreenWithUniforms:uniforms outRGBA8:&rgbaData outFullDepthFloat:NULL] || !rgbaData) {
        return NULL;
    }

    const size_t pixelCount = (size_t)w * (size_t)h;
    unsigned char *rgb24 = (unsigned char *)malloc(pixelCount * 3);
    if (!rgb24) {
        return NULL;
    }

    const uint8_t *src = (const uint8_t *)rgbaData.bytes;
    unsigned char *dst = rgb24;
    for (size_t i = 0; i < pixelCount; i++) {
        dst[0] = src[0];
        dst[1] = src[1];
        dst[2] = src[2];
        src += 4;
        dst += 3;
    }

    if (outW) *outW = (int)w;
    if (outH) *outH = (int)h;
    return rgb24;
}

@end
