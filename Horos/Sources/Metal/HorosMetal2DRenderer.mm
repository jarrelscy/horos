//
//  HorosMetal2DRenderer.mm
//  Horos
//
//  Self-contained Metal 2D renderer for DCMView and ROI overlays
//  on Apple Silicon (macOS 12.0+, MRR / -fno-objc-arc).
//

#define GL_SILENCE_DEPRECATION 1

#import "HorosMetal2DRenderer.h"
#import "HorosMetalContext.h"

#import <CoreText/CoreText.h>
#import <CoreVideo/CVPixelBuffer.h>
#import <IOSurface/IOSurface.h>
#import <OpenGL/gl.h>
#import <OpenGL/CGLIOSurface.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <list>
#include <string>
#include <unordered_map>
#include <vector>

// ============================================================================
// Dedicated Pass-Through Layer-Hosting View
// ============================================================================

@interface HorosMetalHostView : NSView
@end

@implementation HorosMetalHostView

- (NSView *)hitTest:(NSPoint)point {
    (void)point;
    // Pass all mouse/drag/scroll events straight through to the parent DCMView.
    return nil;
}

- (BOOL)acceptsFirstResponder {
    return NO;
}

- (BOOL)mouseDownCanMoveWindow {
    return NO;
}

- (BOOL)isOpaque {
    return YES;
}

@end

// ============================================================================
// LRU Text Cache Entry
// ============================================================================

static const size_t kHorosTextCacheCapacity = 512;

struct HorosTextCacheEntry {
    std::string key;
    id<MTLTexture> texture; // Retained (MRR)
    NSSize logicalSize;     // Size in logical pixels (points before backingScale)
};

// ============================================================================
// HorosMetal2DRenderer Implementation
// ============================================================================

@implementation HorosMetal2DRenderer {
    NSView *_hostView; // Unretained (assign) to avoid retain cycle with DCMView
    HorosMetalHostView *_metalHostView;
    CAMetalLayer *_metalLayer;

    // Slice, CLUT, and Transfer Function textures
    id<MTLTexture> _primarySliceTexture;
    id<MTLTexture> _blendingSliceTexture;
    id<MTLTexture> _primaryCLUTTexture;
    id<MTLTexture> _blendingCLUTTexture;
    id<MTLTexture> _transferFuncTexture;
    id<MTLTexture> _defaultCLUTTexture;
    id<MTLTexture> _defaultTFTexture;

    // Offscreen render target (BGRA8Unorm to match pipeline pixelFormat)
    id<MTLTexture> _offscreenTexture;

    // Active frame state
    id<CAMetalDrawable> _currentDrawable;
    id<MTLCommandBuffer> _currentCommandBuffer;
    id<MTLRenderCommandEncoder> _currentEncoder;
    BOOL _frameActive;
    BOOL _isOffscreenFrame;

    // CPU-batched 2D overlay vertices
    std::vector<Horos2DOverlayVertex> _overlayVertices;

    // LRU text texture cache (capacity 512)
    std::list<HorosTextCacheEntry> _textCacheList;
    std::unordered_map<std::string, std::list<HorosTextCacheEntry>::iterator> _textCacheMap;

    // Lazy IOSurface-backed OpenGL plugin bridge (zero allocation unless invoked)
    CGLPixelFormatObj _cglPixelFormat;
    CGLContextObj _cglContext;
    IOSurfaceRef _bridgeIOSurface;
    id<MTLTexture> _bridgeMTLTexture;
    GLuint _bridgeGLTexture;
    GLuint _bridgeFBO;
    GLuint _bridgeDepthRB;
    NSUInteger _bridgeWidth;
    NSUInteger _bridgeHeight;
}

@synthesize metalLayer = _metalLayer;
@synthesize frameActive = _frameActive;
@synthesize currentEncoder = _currentEncoder;

// ============================================================================
// Lifecycle & Layer Hosting
// ============================================================================

- (instancetype)initWithView:(NSView *)hostView {
    self = [super init];
    if (!self) {
        return nil;
    }

    HorosMetalContext *ctx = [HorosMetalContext sharedContext];
    if (!ctx || !ctx.device || !ctx.commandQueue) {
        [self release];
        return nil;
    }

    _hostView = hostView;

    _metalLayer = [[CAMetalLayer layer] retain];
    _metalLayer.device = ctx.device;
    _metalLayer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    _metalLayer.framebufferOnly = NO;
    _metalLayer.opaque = YES;
    _metalLayer.displaySyncEnabled = YES;

    NSRect bounds = hostView ? hostView.bounds : NSZeroRect;
    _metalHostView = [[HorosMetalHostView alloc] initWithFrame:bounds];
    [_metalHostView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    // Layer-hosting view pattern: setLayer: before setWantsLayer:YES
    [_metalHostView setLayer:_metalLayer];
    [_metalHostView setWantsLayer:YES];

    if (hostView) {
        [hostView addSubview:_metalHostView];

        CGFloat scale = hostView.window ? hostView.window.backingScaleFactor : 0.0;
        if (scale <= 0.0) {
            NSScreen *mainScreen = [NSScreen mainScreen];
            scale = mainScreen ? mainScreen.backingScaleFactor : 1.0;
        }
        if (scale <= 0.0) {
            scale = 1.0;
        }
        _metalLayer.contentsScale = scale;

        if (bounds.size.width >= 1.0 && bounds.size.height >= 1.0) {
            _metalLayer.drawableSize = CGSizeMake(std::round(bounds.size.width * scale),
                                                  std::round(bounds.size.height * scale));
        }
    }

    _overlayVertices.reserve(1024);

    [self _createDefaultFallbackTextures];

    return self;
}

- (void)dealloc {
    if (_frameActive) {
        if (_currentEncoder) {
            [_currentEncoder endEncoding];
            [_currentEncoder release];
            _currentEncoder = nil;
        }
        [_currentCommandBuffer release];
        _currentCommandBuffer = nil;
        [_currentDrawable release];
        _currentDrawable = nil;
        _frameActive = NO;
    }

    [self _clearTextCache];
    [self _teardownGLBridge];

    if (_metalHostView) {
        [_metalHostView removeFromSuperview];
        [_metalHostView release];
        _metalHostView = nil;
    }
    [_metalLayer release];
    _metalLayer = nil;

    [_primarySliceTexture release];
    _primarySliceTexture = nil;
    [_blendingSliceTexture release];
    _blendingSliceTexture = nil;
    [_primaryCLUTTexture release];
    _primaryCLUTTexture = nil;
    [_blendingCLUTTexture release];
    _blendingCLUTTexture = nil;
    [_transferFuncTexture release];
    _transferFuncTexture = nil;
    [_defaultCLUTTexture release];
    _defaultCLUTTexture = nil;
    [_defaultTFTexture release];
    _defaultTFTexture = nil;
    [_offscreenTexture release];
    _offscreenTexture = nil;

    [super dealloc];
}

- (BOOL)hasPrimarySlice {
    return (_primarySliceTexture != nil);
}

- (BOOL)hasBlendingSlice {
    return (_blendingSliceTexture != nil);
}

- (void)setMetalVisible:(BOOL)visible {
    if (_metalHostView) {
        [_metalHostView setHidden:!visible];
    }
}

- (void)updateDrawableSize:(NSSize)backingSize contentsScale:(CGFloat)scale {
    if (!_metalLayer) {
        return;
    }

    if (_hostView && _metalHostView) {
        NSRect hostBounds = _hostView.bounds;
        if (!NSEqualRects(_metalHostView.frame, hostBounds)) {
            [_metalHostView setFrame:hostBounds];
        }
    }

    CGFloat validScale = (scale > 0.0) ? scale : 1.0;
    if (std::fabs(_metalLayer.contentsScale - validScale) > 1e-4) {
        _metalLayer.contentsScale = validScale;
    }

    if (backingSize.width >= 1.0 && backingSize.height >= 1.0) {
        CGSize newSize = CGSizeMake(std::round(backingSize.width),
                                    std::round(backingSize.height));
        CGSize curSize = _metalLayer.drawableSize;
        if (std::fabs(curSize.width - newSize.width) > 0.5 ||
            std::fabs(curSize.height - newSize.height) > 0.5) {
            _metalLayer.drawableSize = newSize;
        }
    }
}

// ============================================================================
// Internal Texture Helpers
// ============================================================================

- (MTLStorageMode)_preferredSharedStorageMode {
    id<MTLDevice> device = [HorosMetalContext sharedContext].device;
    if (device && device.hasUnifiedMemory) {
        return MTLStorageModeShared;
    }
    return MTLStorageModeManaged;
}

- (void)_createDefaultFallbackTextures {
    id<MTLDevice> device = [HorosMetalContext sharedContext].device;
    if (!device) {
        return;
    }

    MTLStorageMode storageMode = [self _preferredSharedStorageMode];

    // 256x1 identity grayscale RGBA8 CLUT
    MTLTextureDescriptor *clutDesc =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                           width:256
                                                          height:1
                                                       mipmapped:NO];
    clutDesc.usage = MTLTextureUsageShaderRead;
    clutDesc.storageMode = storageMode;
    _defaultCLUTTexture = [device newTextureWithDescriptor:clutDesc];
    if (_defaultCLUTTexture) {
        uint8_t identityCLUT[256 * 4];
        for (int i = 0; i < 256; ++i) {
            identityCLUT[i * 4 + 0] = (uint8_t)i;
            identityCLUT[i * 4 + 1] = (uint8_t)i;
            identityCLUT[i * 4 + 2] = (uint8_t)i;
            identityCLUT[i * 4 + 3] = 255;
        }
        [_defaultCLUTTexture replaceRegion:MTLRegionMake2D(0, 0, 256, 1)
                               mipmapLevel:0
                                 withBytes:identityCLUT
                               bytesPerRow:256 * 4];
    }

    // 4096x1 linear identity R32Float transfer function
    MTLTextureDescriptor *tfDesc =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float
                                                           width:4096
                                                          height:1
                                                       mipmapped:NO];
    tfDesc.usage = MTLTextureUsageShaderRead;
    tfDesc.storageMode = storageMode;
    _defaultTFTexture = [device newTextureWithDescriptor:tfDesc];
    if (_defaultTFTexture) {
        std::vector<float> identityTF(4096);
        for (int i = 0; i < 4096; ++i) {
            identityTF[i] = (float)i / 4095.0f;
        }
        [_defaultTFTexture replaceRegion:MTLRegionMake2D(0, 0, 4096, 1)
                             mipmapLevel:0
                               withBytes:identityTF.data()
                             bytesPerRow:4096 * sizeof(float)];
    }
}

- (void)_uploadSliceIntoTextureSlot:(id<MTLTexture> *)texSlot
                               data:(const void *)data
                              width:(NSUInteger)w
                             height:(NSUInteger)h
                        pixelFormat:(MTLPixelFormat)format
                     bytesPerPixel:(NSUInteger)bpp {
    if (!texSlot || !data || w == 0 || h == 0) {
        return;
    }

    id<MTLDevice> device = [HorosMetalContext sharedContext].device;
    if (!device) {
        return;
    }

    id<MTLTexture> tex = *texSlot;
    if (!tex || tex.width != w || tex.height != h || tex.pixelFormat != format) {
        [tex release];
        MTLTextureDescriptor *desc =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                                               width:w
                                                              height:h
                                                           mipmapped:NO];
        desc.usage = MTLTextureUsageShaderRead;
        desc.storageMode = [self _preferredSharedStorageMode];
        tex = [device newTextureWithDescriptor:desc];
        *texSlot = tex;
    }

    if (tex) {
        [tex replaceRegion:MTLRegionMake2D(0, 0, w, h)
               mipmapLevel:0
                 withBytes:data
               bytesPerRow:(w * bpp)];
    }
}

- (void)_uploadCLUTIntoTextureSlot:(id<MTLTexture> *)texSlot
                               red:(const unsigned char *)r
                             green:(const unsigned char *)g
                              blue:(const unsigned char *)b
                             alpha:(const unsigned char *)a {
    if (!texSlot) {
        return;
    }

    id<MTLDevice> device = [HorosMetalContext sharedContext].device;
    if (!device) {
        return;
    }

    id<MTLTexture> tex = *texSlot;
    if (!tex || tex.width != 256 || tex.height != 1 || tex.pixelFormat != MTLPixelFormatRGBA8Unorm) {
        [tex release];
        MTLTextureDescriptor *desc =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                               width:256
                                                              height:1
                                                           mipmapped:NO];
        desc.usage = MTLTextureUsageShaderRead;
        desc.storageMode = [self _preferredSharedStorageMode];
        tex = [device newTextureWithDescriptor:desc];
        *texSlot = tex;
    }

    if (!tex) {
        return;
    }

    uint8_t packed[256 * 4];
    for (int i = 0; i < 256; ++i) {
        packed[i * 4 + 0] = r ? r[i] : (uint8_t)i;
        packed[i * 4 + 1] = g ? g[i] : (uint8_t)i;
        packed[i * 4 + 2] = b ? b[i] : (uint8_t)i;
        packed[i * 4 + 3] = a ? a[i] : 255;
    }

    [tex replaceRegion:MTLRegionMake2D(0, 0, 256, 1)
           mipmapLevel:0
             withBytes:packed
           bytesPerRow:256 * 4];
}

// ============================================================================
// Native Slice & CLUT Texture Management
// ============================================================================

- (void)uploadPrimarySliceFloat:(const float *)data width:(NSUInteger)w height:(NSUInteger)h {
    [self _uploadSliceIntoTextureSlot:&_primarySliceTexture
                                 data:data
                                width:w
                               height:h
                          pixelFormat:MTLPixelFormatR32Float
                        bytesPerPixel:sizeof(float)];
}

- (void)uploadPrimarySliceARGB8:(const uint8_t *)data width:(NSUInteger)w height:(NSUInteger)h {
    [self _uploadSliceIntoTextureSlot:&_primarySliceTexture
                                 data:data
                                width:w
                               height:h
                          pixelFormat:MTLPixelFormatRGBA8Unorm
                        bytesPerPixel:4];
}

- (void)uploadPrimarySliceRGBA8:(const uint8_t *)data width:(NSUInteger)w height:(NSUInteger)h {
    [self _uploadSliceIntoTextureSlot:&_primarySliceTexture
                                 data:data
                                width:w
                               height:h
                          pixelFormat:MTLPixelFormatRGBA8Unorm
                        bytesPerPixel:4];
}

- (void)uploadBlendingSliceFloat:(const float *)data width:(NSUInteger)w height:(NSUInteger)h {
    [self _uploadSliceIntoTextureSlot:&_blendingSliceTexture
                                 data:data
                                width:w
                               height:h
                          pixelFormat:MTLPixelFormatR32Float
                        bytesPerPixel:sizeof(float)];
}

- (void)uploadBlendingSliceARGB8:(const uint8_t *)data width:(NSUInteger)w height:(NSUInteger)h {
    [self _uploadSliceIntoTextureSlot:&_blendingSliceTexture
                                 data:data
                                width:w
                               height:h
                          pixelFormat:MTLPixelFormatRGBA8Unorm
                        bytesPerPixel:4];
}

- (void)clearBlendingSlice {
    [_blendingSliceTexture release];
    _blendingSliceTexture = nil;
}

- (void)uploadPrimaryCLUTRed:(const unsigned char *)r
                       green:(const unsigned char *)g
                        blue:(const unsigned char *)b
                       alpha:(const unsigned char *)a {
    [self _uploadCLUTIntoTextureSlot:&_primaryCLUTTexture red:r green:g blue:b alpha:a];
}

- (void)uploadBlendingCLUTRed:(const unsigned char *)r
                        green:(const unsigned char *)g
                         blue:(const unsigned char *)b
                        alpha:(const unsigned char *)a {
    [self _uploadCLUTIntoTextureSlot:&_blendingCLUTTexture red:r green:g blue:b alpha:a];
}

- (void)uploadTransferFunction:(const float *)tf4096 {
    if (!tf4096) {
        [_transferFuncTexture release];
        _transferFuncTexture = nil;
        return;
    }

    id<MTLDevice> device = [HorosMetalContext sharedContext].device;
    if (!device) {
        return;
    }

    if (!_transferFuncTexture ||
        _transferFuncTexture.width != 4096 ||
        _transferFuncTexture.height != 1 ||
        _transferFuncTexture.pixelFormat != MTLPixelFormatR32Float) {
        [_transferFuncTexture release];
        MTLTextureDescriptor *desc =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float
                                                               width:4096
                                                              height:1
                                                           mipmapped:NO];
        desc.usage = MTLTextureUsageShaderRead;
        desc.storageMode = [self _preferredSharedStorageMode];
        _transferFuncTexture = [device newTextureWithDescriptor:desc];
    }

    if (_transferFuncTexture) {
        [_transferFuncTexture replaceRegion:MTLRegionMake2D(0, 0, 4096, 1)
                                mipmapLevel:0
                                  withBytes:tf4096
                                bytesPerRow:4096 * sizeof(float)];
    }
}

// ============================================================================
// Frame Lifecycle (Onscreen & Offscreen)
// ============================================================================

- (BOOL)beginFrameWithClearColor:(simd_float4)clearColor backingSize:(NSSize)backingSize {
    if (_frameActive) {
        return NO;
    }

    HorosMetalContext *ctx = [HorosMetalContext sharedContext];
    if (!_metalLayer || !ctx || !ctx.commandQueue) {
        return NO;
    }

    if (backingSize.width >= 1.0 && backingSize.height >= 1.0) {
        CGSize targetSize = CGSizeMake(std::round(backingSize.width),
                                       std::round(backingSize.height));
        CGSize curSize = _metalLayer.drawableSize;
        if (std::fabs(curSize.width - targetSize.width) > 0.5 ||
            std::fabs(curSize.height - targetSize.height) > 0.5) {
            _metalLayer.drawableSize = targetSize;
        }
    }

    if (_metalLayer.drawableSize.width < 1.0 || _metalLayer.drawableSize.height < 1.0) {
        return NO;
    }

    id<CAMetalDrawable> drawable = [_metalLayer nextDrawable];
    if (!drawable || !drawable.texture) {
        return NO;
    }

    id<MTLCommandBuffer> cmdBuf = [ctx.commandQueue commandBuffer];
    if (!cmdBuf) {
        return NO;
    }

    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    rpd.colorAttachments[0].texture = drawable.texture;
    rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
    rpd.colorAttachments[0].clearColor = MTLClearColorMake(clearColor.x,
                                                           clearColor.y,
                                                           clearColor.z,
                                                           clearColor.w);

    id<MTLRenderCommandEncoder> encoder = [cmdBuf renderCommandEncoderWithDescriptor:rpd];
    if (!encoder) {
        return NO;
    }

    MTLViewport vp = {
        0.0, 0.0,
        (double)drawable.texture.width,
        (double)drawable.texture.height,
        0.0, 1.0
    };
    [encoder setViewport:vp];

    _currentDrawable = [drawable retain];
    _currentCommandBuffer = [cmdBuf retain];
    _currentEncoder = [encoder retain];
    _frameActive = YES;
    _isOffscreenFrame = NO;
    _overlayVertices.clear();

    return YES;
}

- (BOOL)beginOffscreenFrameWithSize:(NSSize)backingSize clearColor:(simd_float4)clearColor {
    if (_frameActive) {
        return NO;
    }

    NSUInteger w = (NSUInteger)std::ceil(backingSize.width);
    NSUInteger h = (NSUInteger)std::ceil(backingSize.height);
    if (w == 0 || h == 0) {
        return NO;
    }

    HorosMetalContext *ctx = [HorosMetalContext sharedContext];
    if (!ctx || !ctx.device || !ctx.commandQueue) {
        return NO;
    }

    // Use BGRA8Unorm to match the render pipelines' colorAttachment pixelFormat.
    // Swizzled to RGB24 / RGBA8 on CPU readback.
    if (!_offscreenTexture ||
        _offscreenTexture.width != w ||
        _offscreenTexture.height != h ||
        _offscreenTexture.pixelFormat != MTLPixelFormatBGRA8Unorm) {
        [_offscreenTexture release];
        MTLTextureDescriptor *desc =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                               width:w
                                                              height:h
                                                           mipmapped:NO];
        desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        desc.storageMode = [self _preferredSharedStorageMode];
        _offscreenTexture = [ctx.device newTextureWithDescriptor:desc];
    }

    if (!_offscreenTexture) {
        return NO;
    }

    id<MTLCommandBuffer> cmdBuf = [ctx.commandQueue commandBuffer];
    if (!cmdBuf) {
        return NO;
    }

    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    rpd.colorAttachments[0].texture = _offscreenTexture;
    rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
    rpd.colorAttachments[0].clearColor = MTLClearColorMake(clearColor.x,
                                                           clearColor.y,
                                                           clearColor.z,
                                                           clearColor.w);

    id<MTLRenderCommandEncoder> encoder = [cmdBuf renderCommandEncoderWithDescriptor:rpd];
    if (!encoder) {
        return NO;
    }

    MTLViewport vp = { 0.0, 0.0, (double)w, (double)h, 0.0, 1.0 };
    [encoder setViewport:vp];

    _currentDrawable = nil;
    _currentCommandBuffer = [cmdBuf retain];
    _currentEncoder = [encoder retain];
    _frameActive = YES;
    _isOffscreenFrame = YES;
    _overlayVertices.clear();

    return YES;
}

- (void)endFrameAndPresent {
    if (!_frameActive || _isOffscreenFrame) {
        return;
    }

    [self flushOverlayGeometry];

    [_currentEncoder endEncoding];
    [_currentCommandBuffer presentDrawable:_currentDrawable];
    [_currentCommandBuffer commit];

    [_currentEncoder release];
    _currentEncoder = nil;
    [_currentCommandBuffer release];
    _currentCommandBuffer = nil;
    [_currentDrawable release];
    _currentDrawable = nil;
    _frameActive = NO;
}

- (BOOL)_finishOffscreenFrameAndReadBGRA:(std::vector<uint8_t> &)outBGRA
                                   width:(NSUInteger *)outW
                                  height:(NSUInteger *)outH {
    if (!_frameActive || !_isOffscreenFrame || !_offscreenTexture) {
        return NO;
    }

    [self flushOverlayGeometry];
    [_currentEncoder endEncoding];

    if (_offscreenTexture.storageMode == MTLStorageModeManaged) {
        id<MTLBlitCommandEncoder> blit = [_currentCommandBuffer blitCommandEncoder];
        [blit synchronizeResource:_offscreenTexture];
        [blit endEncoding];
    }

    [_currentCommandBuffer commit];
    [_currentCommandBuffer waitUntilCompleted];

    [_currentEncoder release];
    _currentEncoder = nil;
    [_currentCommandBuffer release];
    _currentCommandBuffer = nil;
    _frameActive = NO;
    _isOffscreenFrame = NO;

    NSUInteger w = _offscreenTexture.width;
    NSUInteger h = _offscreenTexture.height;
    outBGRA.resize(w * h * 4);
    [_offscreenTexture getBytes:outBGRA.data()
                    bytesPerRow:(w * 4)
                     fromRegion:MTLRegionMake2D(0, 0, w, h)
                    mipmapLevel:0];

    if (outW) *outW = w;
    if (outH) *outH = h;
    return YES;
}

- (NSData *)endOffscreenFrameAndReadRGB24 {
    std::vector<uint8_t> bgra;
    NSUInteger w = 0, h = 0;
    if (![self _finishOffscreenFrameAndReadBGRA:bgra width:&w height:&h]) {
        return nil;
    }

    NSUInteger pixelCount = w * h;
    NSMutableData *rgbData = [NSMutableData dataWithLength:(pixelCount * 3)];
    uint8_t *dst = (uint8_t *)[rgbData mutableBytes];
    const uint8_t *src = bgra.data();

    for (NSUInteger i = 0; i < pixelCount; ++i) {
        dst[i * 3 + 0] = src[i * 4 + 2]; // R
        dst[i * 3 + 1] = src[i * 4 + 1]; // G
        dst[i * 3 + 2] = src[i * 4 + 0]; // B
    }

    return rgbData;
}

- (NSData *)endOffscreenFrameAndReadRGBA8 {
    std::vector<uint8_t> bgra;
    NSUInteger w = 0, h = 0;
    if (![self _finishOffscreenFrameAndReadBGRA:bgra width:&w height:&h]) {
        return nil;
    }

    NSUInteger pixelCount = w * h;
    NSMutableData *rgbaData = [NSMutableData dataWithLength:(pixelCount * 4)];
    uint8_t *dst = (uint8_t *)[rgbaData mutableBytes];
    const uint8_t *src = bgra.data();

    for (NSUInteger i = 0; i < pixelCount; ++i) {
        dst[i * 4 + 0] = src[i * 4 + 2]; // R
        dst[i * 4 + 1] = src[i * 4 + 1]; // G
        dst[i * 4 + 2] = src[i * 4 + 0]; // B
        dst[i * 4 + 3] = src[i * 4 + 3]; // A
    }

    return rgbaData;
}

// ============================================================================
// 2D Slice Transform & Drawing
// ============================================================================

+ (simd_float4x4)imageToNDCMatrixWithViewportWidth:(float)W
                                            height:(float)H
                                             scale:(float)scaleValue
                                            origin:(NSPoint)origin
                                       rotationDeg:(float)rotation
                                          xFlipped:(BOOL)xFlip
                                          yFlipped:(BOOL)yFlip
                                        pixelRatio:(float)pixelRatio
                                        imageWidth:(float)imgW
                                       imageHeight:(float)imgH {
    // Exact Horos DCMView transform:
    //   v_x = (p_x - imgW/2) * scale
    //   v_y = (p_y - imgH/2) * scale
    //   y1  = v_y * pixelRatio
    //   (x2, y2) = (v_x + origin.x, y1 - origin.y)
    //   rotate (x2, y2) by rotation deg CCW
    //   scale by (2/(xFlip ? -W : W), -2/(yFlip ? -H : H))

    double safeW = (std::fabs(W) > 1e-6) ? (double)W : 1.0;
    double safeH = (std::fabs(H) > 1e-6) ? (double)H : 1.0;

    double sx = 2.0 / (xFlip ? -safeW : safeW);
    double sy = -2.0 / (yFlip ? -safeH : safeH);

    double rad = (double)rotation * (M_PI / 180.0);
    double c = std::cos(rad);
    double s = std::sin(rad);

    double sc = (double)scaleValue;
    double pr = (double)pixelRatio;
    double ox = (double)origin.x;
    double oy = (double)origin.y;
    double halfW = (double)imgW * 0.5;
    double halfH = (double)imgH * 0.5;

    // Affine expansion:
    //   x2 = sc * p_x + (ox - halfW * sc)
    //   y2 = (sc * pr) * p_y + (-oy - halfH * sc * pr)
    //   x3 = c * x2 - s * y2
    //   y3 = s * x2 + c * y2
    //   ndc_x = sx * x3
    //   ndc_y = sy * y3
    double tx2 = ox - halfW * sc;
    double ty2 = -oy - halfH * sc * pr;

    double m00 = sx * (c * sc);
    double m01 = sx * (-s * sc * pr);
    double m03 = sx * (c * tx2 - s * ty2);

    double m10 = sy * (s * sc);
    double m11 = sy * (c * sc * pr);
    double m13 = sy * (s * tx2 + c * ty2);

    // simd_float4x4 is column-major
    simd_float4 col0 = simd_make_float4((float)m00, (float)m10, 0.0f, 0.0f);
    simd_float4 col1 = simd_make_float4((float)m01, (float)m11, 0.0f, 0.0f);
    simd_float4 col2 = simd_make_float4(0.0f,       0.0f,       1.0f, 0.0f);
    simd_float4 col3 = simd_make_float4((float)m03, (float)m13, 0.0f, 1.0f);

    return simd_matrix(col0, col1, col2, col3);
}

- (void)drawSliceWithUniforms:(Horos2DSliceUniforms)uniforms
                   isBlending:(BOOL)isBlending
                nearestFilter:(BOOL)nearest {
    if (!_frameActive || !_currentEncoder) {
        return;
    }

    [self flushOverlayGeometry];

    id<MTLTexture> sliceTex = isBlending ? _blendingSliceTexture : _primarySliceTexture;
    if (!sliceTex) {
        return;
    }

    HorosMetalContext *ctx = [HorosMetalContext sharedContext];
    id<MTLRenderPipelineState> pipeline = isBlending ? ctx.slice2DBlendPipeline : ctx.slice2DPipeline;
    if (!pipeline) {
        return;
    }

    id<MTLTexture> clutTex = isBlending ? _blendingCLUTTexture : _primaryCLUTTexture;
    if (!clutTex) {
        clutTex = _defaultCLUTTexture;
    }

    id<MTLTexture> tfTex = _transferFuncTexture ? _transferFuncTexture : _defaultTFTexture;

    float imgW = (uniforms.imageWidth > 0.0f) ? uniforms.imageWidth : (float)sliceTex.width;
    float imgH = (uniforms.imageHeight > 0.0f) ? uniforms.imageHeight : (float)sliceTex.height;

    const Horos2DQuadVertex quad[4] = {
        { simd_make_float2(0.0f, 0.0f), simd_make_float2(0.0f, 0.0f) },
        { simd_make_float2(imgW, 0.0f), simd_make_float2(1.0f, 0.0f) },
        { simd_make_float2(0.0f, imgH), simd_make_float2(0.0f, 1.0f) },
        { simd_make_float2(imgW, imgH), simd_make_float2(1.0f, 1.0f) },
    };

    [_currentEncoder setRenderPipelineState:pipeline];
    [_currentEncoder setVertexBytes:quad length:sizeof(quad) atIndex:0];
    [_currentEncoder setVertexBytes:&uniforms length:sizeof(uniforms) atIndex:1];
    [_currentEncoder setFragmentBytes:&uniforms length:sizeof(uniforms) atIndex:0];
    [_currentEncoder setFragmentTexture:sliceTex atIndex:0];
    [_currentEncoder setFragmentTexture:clutTex atIndex:1];
    [_currentEncoder setFragmentTexture:tfTex atIndex:2];
    [_currentEncoder setFragmentSamplerState:(nearest ? ctx.nearestSampler : ctx.linearSampler) atIndex:0];
    [_currentEncoder setFragmentSamplerState:ctx.clutSampler atIndex:1];

    [_currentEncoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
}

// ============================================================================
// 2D Vector Overlay Batching
// ============================================================================

- (void)addLineFromNDC:(simd_float2)a
                 toNDC:(simd_float2)b
                 color:(simd_float4)color
           lineWidthPx:(float)widthPx
          viewportSize:(NSSize)vp {
    float vpW = std::max(1.0f, (float)vp.width);
    float vpH = std::max(1.0f, (float)vp.height);
    float halfW = std::max(0.5f, widthPx * 0.5f);

    float dxPx = (b.x - a.x) * 0.5f * vpW;
    float dyPx = (b.y - a.y) * 0.5f * vpH;
    float lenPx = std::hypot(dxPx, dyPx);

    if (lenPx < 1e-6f) {
        [self addPointNDC:a sizePx:(halfW * 2.0f) color:color viewportSize:vp];
        return;
    }

    // Unit perpendicular in pixel space -> convert offset back to NDC
    float nxPx = -dyPx / lenPx;
    float nyPx =  dxPx / lenPx;

    simd_float2 off = simd_make_float2((nxPx * halfW) * (2.0f / vpW),
                                       (nyPx * halfW) * (2.0f / vpH));

    Horos2DOverlayVertex v0 = { a + off, color };
    Horos2DOverlayVertex v1 = { a - off, color };
    Horos2DOverlayVertex v2 = { b + off, color };
    Horos2DOverlayVertex v3 = { b - off, color };

    _overlayVertices.push_back(v0);
    _overlayVertices.push_back(v1);
    _overlayVertices.push_back(v2);

    _overlayVertices.push_back(v2);
    _overlayVertices.push_back(v1);
    _overlayVertices.push_back(v3);
}

- (void)addPolylineNDC:(const simd_float2 *)pts
                 count:(NSUInteger)count
                closed:(BOOL)closed
                 color:(simd_float4)color
           lineWidthPx:(float)widthPx
          viewportSize:(NSSize)vp {
    if (!pts || count < 2) {
        return;
    }

    for (NSUInteger i = 0; i + 1 < count; ++i) {
        [self addLineFromNDC:pts[i]
                       toNDC:pts[i + 1]
                       color:color
                 lineWidthPx:widthPx
                viewportSize:vp];
    }

    if (closed && count >= 3) {
        [self addLineFromNDC:pts[count - 1]
                       toNDC:pts[0]
                       color:color
                 lineWidthPx:widthPx
                viewportSize:vp];
    }
}

- (void)addFilledRectNDC:(simd_float2)minPt
                  maxNDC:(simd_float2)maxPt
                   color:(simd_float4)color {
    Horos2DOverlayVertex bl = { simd_make_float2(minPt.x, minPt.y), color };
    Horos2DOverlayVertex br = { simd_make_float2(maxPt.x, minPt.y), color };
    Horos2DOverlayVertex tl = { simd_make_float2(minPt.x, maxPt.y), color };
    Horos2DOverlayVertex tr = { simd_make_float2(maxPt.x, maxPt.y), color };

    _overlayVertices.push_back(bl);
    _overlayVertices.push_back(br);
    _overlayVertices.push_back(tl);

    _overlayVertices.push_back(tl);
    _overlayVertices.push_back(br);
    _overlayVertices.push_back(tr);
}

- (void)addFilledPolygonNDC:(const simd_float2 *)pts
                      count:(NSUInteger)count
                      color:(simd_float4)color {
    if (!pts || count < 3) {
        return;
    }

    Horos2DOverlayVertex origin = { pts[0], color };
    for (NSUInteger i = 1; i + 1 < count; ++i) {
        Horos2DOverlayVertex v1 = { pts[i], color };
        Horos2DOverlayVertex v2 = { pts[i + 1], color };
        _overlayVertices.push_back(origin);
        _overlayVertices.push_back(v1);
        _overlayVertices.push_back(v2);
    }
}

- (void)addPointNDC:(simd_float2)pt
             sizePx:(float)sizePx
              color:(simd_float4)color
       viewportSize:(NSSize)vp {
    float vpW = std::max(1.0f, (float)vp.width);
    float vpH = std::max(1.0f, (float)vp.height);
    float halfPx = std::max(0.5f, sizePx * 0.5f);

    float halfW = halfPx * (2.0f / vpW);
    float halfH = halfPx * (2.0f / vpH);

    [self addFilledRectNDC:simd_make_float2(pt.x - halfW, pt.y - halfH)
                    maxNDC:simd_make_float2(pt.x + halfW, pt.y + halfH)
                     color:color];
}

- (void)flushOverlayGeometry {
    if (_overlayVertices.empty()) {
        return;
    }
    if (!_frameActive || !_currentEncoder) {
        _overlayVertices.clear();
        return;
    }

    HorosMetalContext *ctx = [HorosMetalContext sharedContext];
    if (!ctx || !ctx.overlay2DPipeline) {
        _overlayVertices.clear();
        return;
    }

    const size_t byteLength = _overlayVertices.size() * sizeof(Horos2DOverlayVertex);
    [_currentEncoder setRenderPipelineState:ctx.overlay2DPipeline];

    if (byteLength <= 4096) {
        [_currentEncoder setVertexBytes:_overlayVertices.data() length:byteLength atIndex:0];
    } else {
        id<MTLBuffer> tmpBuf = [ctx.device newBufferWithBytes:_overlayVertices.data()
                                                       length:byteLength
                                                      options:MTLResourceStorageModeShared];
        if (!tmpBuf) {
            _overlayVertices.clear();
            return;
        }
        [_currentEncoder setVertexBuffer:tmpBuf offset:0 atIndex:0];
        [tmpBuf release]; // Retained by the active command buffer
    }

    [_currentEncoder drawPrimitives:MTLPrimitiveTypeTriangle
                        vertexStart:0
                        vertexCount:_overlayVertices.size()];

    _overlayVertices.clear();
}

// ============================================================================
// Core Text / Cached String Texture Rendering (LRU capacity 512)
// ============================================================================

- (void)_clearTextCache {
    for (auto &entry : _textCacheList) {
        [entry.texture release];
        entry.texture = nil;
    }
    _textCacheMap.clear();
    _textCacheList.clear();
}

- (std::string)_cacheKeyForAttributedString:(NSAttributedString *)attrStr
                               backingScale:(CGFloat)scale {
    std::string key;
    NSString *raw = [attrStr string];
    const char *utf8 = raw ? [raw UTF8String] : "";
    key.reserve(strlen(utf8) + 64);

    char scaleBuf[32];
    snprintf(scaleBuf, sizeof(scaleBuf), "s%.2f|", (double)scale);
    key.append(scaleBuf);
    key.append(utf8);
    key.push_back('|');

    NSUInteger len = [attrStr length];
    NSRange effectiveRange = NSMakeRange(0, 0);
    NSUInteger loc = 0;

    while (loc < len) {
        NSDictionary *attrs = [attrStr attributesAtIndex:loc effectiveRange:&effectiveRange];
        NSFont *font = [attrs objectForKey:NSFontAttributeName];
        NSColor *fgColor = [attrs objectForKey:NSForegroundColorAttributeName];

        const char *fontName = (font && font.fontName) ? [font.fontName UTF8String] : "sys";
        double fontSize = font ? (double)font.pointSize : 12.0;

        CGFloat r = 1.0, g = 1.0, b = 1.0, a = 1.0;
        if (fgColor) {
            NSColor *srgb = [fgColor colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
            if (srgb) {
                [srgb getRed:&r green:&g blue:&b alpha:&a];
            }
        }

        char runBuf[128];
        snprintf(runBuf, sizeof(runBuf), "%lu:%lu:%s@%.1f#%.2f,%.2f,%.2f,%.2f;",
                 (unsigned long)effectiveRange.location,
                 (unsigned long)effectiveRange.length,
                 fontName, fontSize,
                 (double)r, (double)g, (double)b, (double)a);
        key.append(runBuf);

        loc = NSMaxRange(effectiveRange);
    }

    return key;
}

- (HorosTextCacheEntry *)_cachedEntryForAttributedString:(NSAttributedString *)attrStr
                                            backingScale:(CGFloat)scale {
    if (!attrStr || attrStr.length == 0) {
        return nullptr;
    }

    CGFloat validScale = (scale > 0.0) ? scale : 1.0;
    std::string key = [self _cacheKeyForAttributedString:attrStr backingScale:validScale];

    auto it = _textCacheMap.find(key);
    if (it != _textCacheMap.end()) {
        // Promote to MRU front
        _textCacheList.splice(_textCacheList.begin(), _textCacheList, it->second);
        return &(*it->second);
    }

    // Rasterize attributed string via CoreGraphics / AppKit (premultiplied RGBA8)
    NSRect bounds = [attrStr boundingRectWithSize:NSMakeSize(4096.0, 4096.0)
                                          options:(NSStringDrawingUsesLineFragmentOrigin |
                                                   NSStringDrawingUsesFontLeading)];

    const CGFloat padPt = 2.0;
    CGFloat logicalW = std::ceil(bounds.size.width) + padPt * 2.0;
    CGFloat logicalH = std::ceil(bounds.size.height) + padPt * 2.0;
    if (logicalW < 1.0 || logicalH < 1.0) {
        return nullptr;
    }

    NSUInteger texW = (NSUInteger)std::ceil(logicalW * validScale);
    NSUInteger texH = (NSUInteger)std::ceil(logicalH * validScale);
    if (texW == 0 || texH == 0) {
        return nullptr;
    }

    std::vector<uint8_t> pixels(texW * texH * 4, 0);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!cs) {
        return nullptr;
    }

    CGContextRef cgCtx = CGBitmapContextCreate(
        pixels.data(),
        texW,
        texH,
        8,
        texW * 4,
        cs,
        (CGBitmapInfo)(kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big));
    CGColorSpaceRelease(cs);

    if (!cgCtx) {
        return nullptr;
    }

    CGContextSetAllowsAntialiasing(cgCtx, true);
    CGContextSetShouldAntialias(cgCtx, true);
    CGContextSetAllowsFontSmoothing(cgCtx, true);
    CGContextSetShouldSmoothFonts(cgCtx, true);
    CGContextScaleCTM(cgCtx, validScale, validScale);

    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext *nsCtx = [NSGraphicsContext graphicsContextWithCGContext:cgCtx flipped:NO];
    [NSGraphicsContext setCurrentContext:nsCtx];

    NSRect drawRect = NSMakeRect(padPt - bounds.origin.x,
                                 padPt - bounds.origin.y,
                                 std::ceil(bounds.size.width) + 2.0,
                                 std::ceil(bounds.size.height) + 2.0);
    [attrStr drawWithRect:drawRect
                  options:(NSStringDrawingUsesLineFragmentOrigin |
                           NSStringDrawingUsesFontLeading)];

    [NSGraphicsContext restoreGraphicsState];
    CGContextRelease(cgCtx);

    id<MTLDevice> device = [HorosMetalContext sharedContext].device;
    if (!device) {
        return nullptr;
    }

    MTLTextureDescriptor *desc =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                           width:texW
                                                          height:texH
                                                       mipmapped:NO];
    desc.usage = MTLTextureUsageShaderRead;
    desc.storageMode = [self _preferredSharedStorageMode];

    id<MTLTexture> tex = [device newTextureWithDescriptor:desc];
    if (!tex) {
        return nullptr;
    }

    [tex replaceRegion:MTLRegionMake2D(0, 0, texW, texH)
           mipmapLevel:0
             withBytes:pixels.data()
           bytesPerRow:(texW * 4)];

    // Evict LRU if at capacity
    if (_textCacheList.size() >= kHorosTextCacheCapacity) {
        HorosTextCacheEntry &oldest = _textCacheList.back();
        _textCacheMap.erase(oldest.key);
        [oldest.texture release];
        _textCacheList.pop_back();
    }

    HorosTextCacheEntry entry;
    entry.key = std::move(key);
    entry.texture = tex; // Already retained (+1 from newTextureWithDescriptor:)
    entry.logicalSize = NSMakeSize((CGFloat)texW / validScale, (CGFloat)texH / validScale);

    _textCacheList.push_front(std::move(entry));
    _textCacheMap[_textCacheList.front().key] = _textCacheList.begin();

    return &_textCacheList.front();
}

- (void)_drawTextCacheEntry:(const HorosTextCacheEntry *)entry
                atTopLeftPx:(NSPoint)px
               viewportSize:(NSSize)vp
                 withShadow:(BOOL)shadow {
    if (!entry || !entry->texture || !_frameActive || !_currentEncoder) {
        return;
    }

    float vpW = std::max(1.0f, (float)vp.width);
    float vpH = std::max(1.0f, (float)vp.height);
    float w = (float)entry->logicalSize.width;
    float h = (float)entry->logicalSize.height;

    const simd_float2 uvs[4] = {
        simd_make_float2(0.0f, 0.0f),
        simd_make_float2(1.0f, 0.0f),
        simd_make_float2(0.0f, 1.0f),
        simd_make_float2(1.0f, 1.0f),
    };

    auto makeQuad = [&](float xPx, float yPx, simd_float2 outQuad[4]) {
        float x0 = (xPx / vpW) * 2.0f - 1.0f;
        float x1 = ((xPx + w) / vpW) * 2.0f - 1.0f;
        float y0 = 1.0f - (yPx / vpH) * 2.0f;
        float y1 = 1.0f - ((yPx + h) / vpH) * 2.0f;
        outQuad[0] = simd_make_float2(x0, y0); // TL
        outQuad[1] = simd_make_float2(x1, y0); // TR
        outQuad[2] = simd_make_float2(x0, y1); // BL
        outQuad[3] = simd_make_float2(x1, y1); // BR
    };

    if (shadow) {
        simd_float2 shadowQuad[4];
        makeQuad((float)px.x + 1.0f, (float)px.y + 1.0f, shadowQuad);
        [self drawTexture:entry->texture
                inQuadNDC:shadowQuad
                      uvs:uvs
                     tint:simd_make_float4(0.0f, 0.0f, 0.0f, 0.85f)
            premultiplied:YES];
    }

    simd_float2 mainQuad[4];
    makeQuad((float)px.x, (float)px.y, mainQuad);
    [self drawTexture:entry->texture
            inQuadNDC:mainQuad
                  uvs:uvs
                 tint:simd_make_float4(1.0f, 1.0f, 1.0f, 1.0f)
        premultiplied:YES];
}

- (void)drawAttributedString:(NSAttributedString *)attrStr
                 atTopLeftPx:(NSPoint)px
                viewportSize:(NSSize)vp
                backingScale:(CGFloat)scale
                  withShadow:(BOOL)shadow {
    if (!attrStr || attrStr.length == 0 || !_frameActive || !_currentEncoder) {
        return;
    }

    [self flushOverlayGeometry];

    HorosTextCacheEntry *entry = [self _cachedEntryForAttributedString:attrStr
                                                          backingScale:scale];
    if (entry) {
        [self _drawTextCacheEntry:entry atTopLeftPx:px viewportSize:vp withShadow:shadow];
    }
}

- (void)drawString:(NSString *)str
              font:(NSFont *)font
             color:(NSColor *)color
       atTopLeftPx:(NSPoint)px
             align:(int)align
      viewportSize:(NSSize)vp
      backingScale:(CGFloat)scale
        withShadow:(BOOL)shadow {
    if (!str || str.length == 0 || !_frameActive || !_currentEncoder) {
        return;
    }

    [self flushOverlayGeometry];

    NSFont *useFont = font ? font : [NSFont systemFontOfSize:12.0];
    NSColor *useColor = color ? color : [NSColor whiteColor];

    NSDictionary *attrs = @{
        NSFontAttributeName : useFont,
        NSForegroundColorAttributeName : useColor,
    };

    NSAttributedString *attrStr =
        [[[NSAttributedString alloc] initWithString:str attributes:attrs] autorelease];

    HorosTextCacheEntry *entry = [self _cachedEntryForAttributedString:attrStr
                                                          backingScale:scale];
    if (!entry) {
        return;
    }

    NSPoint drawPos = px;
    if (align == 1) {
        drawPos.x -= entry->logicalSize.width * 0.5;
    } else if (align == 2) {
        drawPos.x -= entry->logicalSize.width;
    }

    [self _drawTextCacheEntry:entry atTopLeftPx:drawPos viewportSize:vp withShadow:shadow];
}

// ============================================================================
// Arbitrary Textured Quad & Fullscreen Invert Pass
// ============================================================================

- (void)drawTexture:(id<MTLTexture>)tex
          inQuadNDC:(const simd_float2[4])quadNDC
                uvs:(const simd_float2[4])uvs
               tint:(simd_float4)tint
      premultiplied:(BOOL)premul {
    if (!tex || !quadNDC || !uvs || !_frameActive || !_currentEncoder) {
        return;
    }

    [self flushOverlayGeometry];

    HorosMetalContext *ctx = [HorosMetalContext sharedContext];
    id<MTLRenderPipelineState> pipeline = premul ? ctx.textQuad2DPipeline : ctx.texturedQuad2DPipeline;
    if (!pipeline) {
        return;
    }

    Horos2DTexturedVertex verts[4];
    for (int i = 0; i < 4; ++i) {
        verts[i].position = quadNDC[i];
        verts[i].texCoord = uvs[i];
        verts[i].tintColor = tint;
    }

    [_currentEncoder setRenderPipelineState:pipeline];
    [_currentEncoder setVertexBytes:verts length:sizeof(verts) atIndex:0];
    [_currentEncoder setFragmentTexture:tex atIndex:0];
    [_currentEncoder setFragmentSamplerState:ctx.linearSampler atIndex:0];
    [_currentEncoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
}

- (void)drawInvertOutputPass {
    if (!_frameActive || !_currentEncoder) {
        return;
    }

    [self flushOverlayGeometry];

    HorosMetalContext *ctx = [HorosMetalContext sharedContext];
    if (!ctx || !ctx.invert2DPipeline) {
        return;
    }

    // invert2d_vertex generates a fullscreen triangle from vertex_id (0, 1, 2)
    [_currentEncoder setRenderPipelineState:ctx.invert2DPipeline];
    [_currentEncoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
}

// ============================================================================
// Lazy IOSurface-Backed Offscreen CGLContextObj Plugin Bridge
// ============================================================================

- (void)_teardownGLBridgeSurface {
    if (_cglContext) {
        CGLContextObj prevCtx = CGLGetCurrentContext();
        CGLSetCurrentContext(_cglContext);

        if (_bridgeFBO) {
            glDeleteFramebuffers(1, &_bridgeFBO);
            _bridgeFBO = 0;
        }
        if (_bridgeDepthRB) {
            glDeleteRenderbuffers(1, &_bridgeDepthRB);
            _bridgeDepthRB = 0;
        }
        if (_bridgeGLTexture) {
            glDeleteTextures(1, &_bridgeGLTexture);
            _bridgeGLTexture = 0;
        }

        CGLSetCurrentContext(prevCtx);
    }

    [_bridgeMTLTexture release];
    _bridgeMTLTexture = nil;

    if (_bridgeIOSurface) {
        CFRelease(_bridgeIOSurface);
        _bridgeIOSurface = NULL;
    }

    _bridgeWidth = 0;
    _bridgeHeight = 0;
}

- (void)_teardownGLBridge {
    [self _teardownGLBridgeSurface];

    if (_cglContext) {
        if (CGLGetCurrentContext() == _cglContext) {
            CGLSetCurrentContext(NULL);
        }
        CGLDestroyContext(_cglContext);
        _cglContext = NULL;
    }

    if (_cglPixelFormat) {
        CGLDestroyPixelFormat(_cglPixelFormat);
        _cglPixelFormat = NULL;
    }
}

- (BOOL)_ensureGLBridgeWithWidth:(NSUInteger)w height:(NSUInteger)h {
    if (w == 0 || h == 0) {
        return NO;
    }

    if (!_cglContext) {
        CGLPixelFormatAttribute attrs[] = {
            kCGLPFAAccelerated,
            kCGLPFAColorSize, (CGLPixelFormatAttribute)32,
            kCGLPFAAlphaSize, (CGLPixelFormatAttribute)8,
            kCGLPFADepthSize, (CGLPixelFormatAttribute)24,
            kCGLPFAAllowOfflineRenderers,
            (CGLPixelFormatAttribute)0
        };
        GLint npix = 0;
        CGLError err = CGLChoosePixelFormat(attrs, &_cglPixelFormat, &npix);
        if (err != kCGLNoError || !_cglPixelFormat) {
            return NO;
        }

        err = CGLCreateContext(_cglPixelFormat, NULL, &_cglContext);
        if (err != kCGLNoError || !_cglContext) {
            CGLDestroyPixelFormat(_cglPixelFormat);
            _cglPixelFormat = NULL;
            return NO;
        }
    }

    if (_bridgeIOSurface && _bridgeMTLTexture && _bridgeFBO &&
        _bridgeWidth == w && _bridgeHeight == h) {
        return YES;
    }

    [self _teardownGLBridgeSurface];

    NSUInteger bytesPerRow = (w * 4 + 15) & ~(NSUInteger)15;
    NSDictionary *surfaceProps = @{
        (NSString *)kIOSurfaceWidth : @(w),
        (NSString *)kIOSurfaceHeight : @(h),
        (NSString *)kIOSurfaceBytesPerElement : @(4),
        (NSString *)kIOSurfaceBytesPerRow : @(bytesPerRow),
        (NSString *)kIOSurfacePixelFormat : @(kCVPixelFormatType_32BGRA),
    };

    _bridgeIOSurface = IOSurfaceCreate((CFDictionaryRef)surfaceProps);
    if (!_bridgeIOSurface) {
        return NO;
    }

    id<MTLDevice> device = [HorosMetalContext sharedContext].device;
    MTLTextureDescriptor *desc =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                           width:w
                                                          height:h
                                                       mipmapped:NO];
    desc.usage = MTLTextureUsageShaderRead;
    desc.storageMode = [self _preferredSharedStorageMode];

    _bridgeMTLTexture = [device newTextureWithDescriptor:desc
                                               iosurface:_bridgeIOSurface
                                                   plane:0];
    if (!_bridgeMTLTexture) {
        [self _teardownGLBridgeSurface];
        return NO;
    }

    CGLContextObj prevCtx = CGLGetCurrentContext();
    CGLSetCurrentContext(_cglContext);

    glGenTextures(1, &_bridgeGLTexture);
    glBindTexture(GL_TEXTURE_RECTANGLE_ARB, _bridgeGLTexture);
    CGLError texErr = CGLTexImageIOSurface2D(_cglContext,
                                             GL_TEXTURE_RECTANGLE_ARB,
                                             GL_RGBA,
                                             (GLsizei)w,
                                             (GLsizei)h,
                                             GL_BGRA,
                                             GL_UNSIGNED_INT_8_8_8_8_REV,
                                             _bridgeIOSurface,
                                             0);
    glBindTexture(GL_TEXTURE_RECTANGLE_ARB, 0);

    if (texErr != kCGLNoError) {
        CGLSetCurrentContext(prevCtx);
        [self _teardownGLBridgeSurface];
        return NO;
    }

    glGenFramebuffers(1, &_bridgeFBO);
    glBindFramebuffer(GL_FRAMEBUFFER, _bridgeFBO);
    glFramebufferTexture2D(GL_FRAMEBUFFER,
                           GL_COLOR_ATTACHMENT0,
                           GL_TEXTURE_RECTANGLE_ARB,
                           _bridgeGLTexture,
                           0);

    glGenRenderbuffers(1, &_bridgeDepthRB);
    glBindRenderbuffer(GL_RENDERBUFFER, _bridgeDepthRB);
    glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT24, (GLsizei)w, (GLsizei)h);
    glFramebufferRenderbuffer(GL_FRAMEBUFFER,
                              GL_DEPTH_ATTACHMENT,
                              GL_RENDERBUFFER,
                              _bridgeDepthRB);

    GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    CGLSetCurrentContext(prevCtx);

    if (status != GL_FRAMEBUFFER_COMPLETE) {
        [self _teardownGLBridgeSurface];
        return NO;
    }

    _bridgeWidth = w;
    _bridgeHeight = h;
    return YES;
}

- (void)compositeOpenGLOverlayWithBackingSize:(NSSize)backingSize
                                    drawBlock:(void (^)(CGLContextObj cgl_ctx, CGLPixelFormatObj cgl_pf))drawBlock {
    if (!drawBlock || !_frameActive || !_currentEncoder) {
        return;
    }

    NSUInteger w = (NSUInteger)std::ceil(backingSize.width);
    NSUInteger h = (NSUInteger)std::ceil(backingSize.height);
    if (w == 0 || h == 0) {
        return;
    }

    if (![self _ensureGLBridgeWithWidth:w height:h]) {
        return;
    }

    CGLContextObj prevCtx = CGLGetCurrentContext();
    CGLSetCurrentContext(_cglContext);

    glBindFramebuffer(GL_FRAMEBUFFER, _bridgeFBO);
    glViewport(0, 0, (GLsizei)w, (GLsizei)h);
    glClearColor(0.0f, 0.0f, 0.0f, 0.0f);
    glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);

    drawBlock(_cglContext, _cglPixelFormat);

    // Ensure GL commands complete into the shared IOSurface before Metal samples it
    glFlush();
    glFinish();

    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    CGLSetCurrentContext(prevCtx);

    // OpenGL FBO origin is bottom-left, so flip V when compositing in Metal
    const simd_float2 fullQuad[4] = {
        simd_make_float2(-1.0f,  1.0f), // TL
        simd_make_float2( 1.0f,  1.0f), // TR
        simd_make_float2(-1.0f, -1.0f), // BL
        simd_make_float2( 1.0f, -1.0f), // BR
    };
    const simd_float2 glFlippedUVs[4] = {
        simd_make_float2(0.0f, 1.0f),
        simd_make_float2(1.0f, 1.0f),
        simd_make_float2(0.0f, 0.0f),
        simd_make_float2(1.0f, 0.0f),
    };

    [self drawTexture:_bridgeMTLTexture
            inQuadNDC:fullQuad
                  uvs:glFlippedUVs
                 tint:simd_make_float4(1.0f, 1.0f, 1.0f, 1.0f)
        premultiplied:NO];
}

@end

// ============================================================================
// ROI (HorosMetal) -- Metal 2D ROI rendering kept out of ROI.m to avoid
// importing <simd/simd.h> into ROI.m (which is compiled with -ffast-math).
// ============================================================================

#import "../ROI.h"
#import "../DCMView.h"
#import "../DCMPix.h"
#import "../MyPoint.h"

@interface ROI (HorosMetalPrivate)
- (BOOL)isTextualDataDisplayed;
- (void)prepareTextualData:(NSPoint)pt;
@end

@implementation ROI (HorosMetal)

- (BOOL)_horosMetalDrawTextualDataWithFontHeight:(float)fontHeightParam moved:(BOOL)moved
{
	if (curView && [curView isMetal2DActive] && curView.metalRenderer.isFrameActive)
	{
		HorosMetal2DRenderer *renderer = curView.metalRenderer;
		NSRect dfr = [curView drawingFrameRect];
		float W = (float)dfr.size.width;
		float H = (float)dfr.size.height;
		if (W < 1.0f || H < 1.0f)
			return YES;
		CGFloat sf = (curView.window && curView.window.backingScaleFactor > 0.0) ? curView.window.backingScaleFactor : 1.0;
		NSSize vpBacking = dfr.size;
		NSSize vpLogical = NSMakeSize(W / sf, H / sf);

		if (moved && ![curView suppressLabels] && self.isTextualDataDisplayed)
		{
			NSPoint anchor = originAnchor;
			if (type == tPlain)
				anchor = [curView ConvertFromGL2View:NSMakePoint(textureDownRightCornerX - textureWidth / 2, textureDownRightCornerY - textureHeight / 2)];
			simd_float2 p0 = simd_make_float2((float)NSMinX(drawRect) * (2.0f / W), -(float)NSMidY(drawRect) * (2.0f / H));
			simd_float2 p1 = simd_make_float2((float)anchor.x * (2.0f / W), -(float)anchor.y * (2.0f / H));
			[renderer addLineFromNDC:p0 toNDC:p1 color:simd_make_float4(1.0f, 1.0f, 1.0f, 0.55f) lineWidthPx:(float)sf viewportSize:vpBacking];
		}

		if (self.isTextualDataDisplayed)
		{
			if (type != tText)
			{
				if (mode != ROI_sleep)
				{
					simd_float2 rMin = simd_make_float2((float)drawRect.origin.x * (2.0f / W), -(float)(drawRect.origin.y + drawRect.size.height) * (2.0f / H));
					simd_float2 rMax = simd_make_float2((float)(drawRect.origin.x + drawRect.size.width) * (2.0f / W), -(float)drawRect.origin.y * (2.0f / H));
					[renderer addFilledRectNDC:rMin maxNDC:rMax color:simd_make_float4(0.25f, 0.0f, 0.0f, 0.45f)];
				}

				NSFont *lblFont = curView.fontGL ? curView.fontGL : [NSFont systemFontOfSize:12.0];
				NSColor *lblColor = [NSColor colorWithCalibratedRed:(float)color.red / 65535.0f
															  green:(float)color.green / 65535.0f
															   blue:(float)color.blue / 65535.0f
															  alpha:1.0f];
				CGFloat baseX = (drawRect.origin.x + W * 0.5) / sf + 4.0;
				CGFloat baseY = (drawRect.origin.y + H * 0.5) / sf + 2.0;
				CGFloat lineStep = (fontHeightParam > 0.0f) ? (CGFloat)fontHeightParam : (lblFont.pointSize + 3.0);

				NSString *lines[6] = { textualBoxLine1, textualBoxLine2, textualBoxLine3, textualBoxLine4, textualBoxLine5, textualBoxLine6 };
				long lineIdx = 0;
				for (int li = 0; li < 6; ++li)
				{
					if (lines[li].length > 0)
					{
						[renderer drawString:lines[li]
										font:lblFont
									   color:lblColor
								 atTopLeftPx:NSMakePoint(baseX, baseY + lineIdx * lineStep)
									   align:0
								viewportSize:vpLogical
								backingScale:sf
								  withShadow:YES];
						lineIdx++;
					}
				}
			}
		}
		else
		{
			drawRect = NSMakeRect(0, 0, 0, 0);
		}
		return YES;
	}


    return NO;
}

- (BOOL)_horosMetalDrawROIWithScaleValue:(float)scaleValue
                                 offsetX:(float)offsetx
                                 offsetY:(float)offsety
                           pixelSpacingX:(float)spacingX
                           pixelSpacingY:(float)spacingY
                     highlightIfSelected:(BOOL)highlightIfSelected
                               thickness:(float)thick
                      prepareTextualData:(BOOL)prepareTextualData
                      backingScaleFactor:(float)backingScaleFactor
{
		if (curView && [curView isMetal2DActive] && curView.metalRenderer.isFrameActive)
		{
			HorosMetal2DRenderer *renderer = curView.metalRenderer;
			NSRect dfr = [curView drawingFrameRect];
			float W = (float)dfr.size.width;
			float H = (float)dfr.size.height;
			if (W >= 1.0f && H >= 1.0f && curView.curDCM != nil)
			{
				float sf = (backingScaleFactor > 0.0f) ? backingScaleFactor : 1.0f;
				NSSize vpBacking = dfr.size;
				NSSize vpLogical = NSMakeSize(W / sf, H / sf);
				float pRatio = (curView.curDCM.pixelRatio != 0.0f) ? curView.curDCM.pixelRatio : 1.0f;

				simd_float4x4 imgToNDC = [HorosMetal2DRenderer imageToNDCMatrixWithViewportWidth:W
																						  height:H
																						   scale:scaleValue
																						  origin:curView.origin
																					 rotationDeg:curView.rotation
																						xFlipped:curView.xFlipped
																						yFlipped:curView.yFlipped
																					  pixelRatio:pRatio
																					  imageWidth:(float)curView.curDCM.pwidth
																					 imageHeight:(float)curView.curDCM.pheight];

				simd_float2 (^toNDC)(float, float) = ^simd_float2(float px, float py) {
					simd_float4 p = simd_mul(imgToNDC, simd_make_float4(px, py, 0.0f, 1.0f));
					return simd_make_float2(p.x, p.y);
				};

				float rCol = (float)color.red / 65535.0f;
				float gCol = (float)color.green / 65535.0f;
				float bCol = (float)color.blue / 65535.0f;
				float aCol = (opacity > 0.0f) ? opacity : 1.0f;
				if (highlightIfSelected && mode != ROI_sleep)
				{
					rCol = 1.0f; gCol = 0.0f; bCol = 0.0f; aCol = 1.0f;
				}
				simd_float4 strokeColor = simd_make_float4(rCol, gCol, bCol, aCol);
				simd_float4 handleColor = simd_make_float4(1.0f, 1.0f, 0.0f, 1.0f);
				float lw = MAX(1.0f, thick) * sf;
				float handleSz = 5.0f * sf;
				BOOL showHandles = (mode == ROI_selected || mode == ROI_selectedModify || mode == ROI_drawing);

				NSPoint anchorPt = NSZeroPoint;
				BOOL hasAnchor = NO;

				switch (type)
				{
					case tMesure:
					case tArrow:
					{
						if ([points count] >= 2)
						{
							NSPoint p0 = [[points objectAtIndex:0] point];
							NSPoint p1 = [[points objectAtIndex:1] point];
							simd_float2 n0 = toNDC((float)p0.x, (float)p0.y);
							simd_float2 n1 = toNDC((float)p1.x, (float)p1.y);
							[renderer addLineFromNDC:n0 toNDC:n1 color:strokeColor lineWidthPx:lw viewportSize:vpBacking];

							if (type == tArrow)
							{
								float dx = (float)(p0.x - p1.x);
								float dy = (float)(p0.y - p1.y);
								float len = hypotf(dx, dy);
								if (len > 1e-4f)
								{
									float ux = dx / len, uy = dy / len;
									float headLen = MAX(8.0f / MAX(scaleValue, 0.1f), 6.0f);
									float headW = headLen * 0.45f;
									float bx = (float)p0.x - ux * headLen;
									float by = (float)p0.y - uy * headLen;
									simd_float2 tri[3] = {
										n0,
										toNDC(bx - uy * headW, by + ux * headW),
										toNDC(bx + uy * headW, by - ux * headW)
									};
									[renderer addFilledPolygonNDC:tri count:3 color:strokeColor];
								}
							}

							if (showHandles)
							{
								[renderer addPointNDC:n0 sizePx:handleSz color:handleColor viewportSize:vpBacking];
								[renderer addPointNDC:n1 sizePx:handleSz color:handleColor viewportSize:vpBacking];
							}
							anchorPt = p1;
							hasAnchor = YES;
							if (prepareTextualData)
							{
								if (type == tMesure)
								{
									double dxMm = (p1.x - p0.x) * (spacingX > 0 ? spacingX : 1.0);
									double dyMm = (p1.y - p0.y) * (spacingY > 0 ? spacingY : 1.0);
									double distMm = hypot(dxMm, dyMm);
									if (spacingX > 0 && spacingY > 0)
										self.textualBoxLine1 = (distMm >= 10.0) ? [NSString stringWithFormat:@"Length: %.2f cm", distMm / 10.0] : [NSString stringWithFormat:@"Length: %.2f mm", distMm];
									else
										self.textualBoxLine1 = [NSString stringWithFormat:@"Length: %.1f px", distMm];
								}
								else if (name.length > 0 && ![name isEqualToString:@"Unnamed"])
								{
									self.textualBoxLine1 = name;
								}
							}
						}
						break;
					}

					case tROI:
					{
						NSPoint c0 = NSMakePoint(rect.origin.x, rect.origin.y);
						NSPoint c1 = NSMakePoint(rect.origin.x + rect.size.width, rect.origin.y);
						NSPoint c2 = NSMakePoint(rect.origin.x + rect.size.width, rect.origin.y + rect.size.height);
						NSPoint c3 = NSMakePoint(rect.origin.x, rect.origin.y + rect.size.height);
						simd_float2 quad[4] = {
							toNDC((float)c0.x, (float)c0.y),
							toNDC((float)c1.x, (float)c1.y),
							toNDC((float)c2.x, (float)c2.y),
							toNDC((float)c3.x, (float)c3.y)
						};
						[renderer addPolylineNDC:quad count:4 closed:YES color:strokeColor lineWidthPx:lw viewportSize:vpBacking];
						if (showHandles)
						{
							for (int k = 0; k < 4; ++k)
								[renderer addPointNDC:quad[k] sizePx:handleSz color:handleColor viewportSize:vpBacking];
						}
						anchorPt = c2;
						hasAnchor = YES;
						if (prepareTextualData && pix)
						{
							float mean = 0, total = 0, dev = 0, rmin = 0, rmax = 0;
							[pix computeROI:self :&mean :&total :&dev :&rmin :&rmax];
							self.textualBoxLine1 = [NSString stringWithFormat:@"Mean: %.1f  SDev: %.1f", mean, dev];
							self.textualBoxLine2 = [NSString stringWithFormat:@"Area: %.2f cm2", [self roiArea]];
						}
						break;
					}

					case tOval:
					{
						const int N = 64;
						simd_float2 ovalPts[N];
						float cx = (float)rect.origin.x;
						float cy = (float)rect.origin.y;
						float rx = (float)rect.size.width;
						float ry = (float)rect.size.height;
						for (int k = 0; k < N; ++k)
						{
							float a = (float)k * (2.0f * (float)M_PI / (float)N);
							ovalPts[k] = toNDC(cx + rx * cosf(a), cy + ry * sinf(a));
						}
						[renderer addPolylineNDC:ovalPts count:N closed:YES color:strokeColor lineWidthPx:lw viewportSize:vpBacking];
						if (showHandles)
						{
							[renderer addPointNDC:toNDC(cx - rx, cy) sizePx:handleSz color:handleColor viewportSize:vpBacking];
							[renderer addPointNDC:toNDC(cx + rx, cy) sizePx:handleSz color:handleColor viewportSize:vpBacking];
							[renderer addPointNDC:toNDC(cx, cy - ry) sizePx:handleSz color:handleColor viewportSize:vpBacking];
							[renderer addPointNDC:toNDC(cx, cy + ry) sizePx:handleSz color:handleColor viewportSize:vpBacking];
						}
						anchorPt = NSMakePoint(cx + rx * 0.25f, cy + ry);
						hasAnchor = YES;
						if (prepareTextualData && pix)
						{
							float mean = 0, total = 0, dev = 0, rmin = 0, rmax = 0;
							[pix computeROI:self :&mean :&total :&dev :&rmin :&rmax];
							self.textualBoxLine1 = [NSString stringWithFormat:@"Mean: %.1f  SDev: %.1f", mean, dev];
							self.textualBoxLine2 = [NSString stringWithFormat:@"Area: %.2f cm2", [self roiArea]];
						}
						break;
					}

					case tCPolygon:
					case tOPolygon:
					case tPencil:
					case tAngle:
					case tAxis:
					case tDynAngle:
					case tTAGT:
					{
						NSUInteger cnt = [points count];
						if (cnt >= 2)
						{
							simd_float2 *ndcPts = (simd_float2 *)malloc(cnt * sizeof(simd_float2));
							if (ndcPts)
							{
								for (NSUInteger k = 0; k < cnt; ++k)
								{
									NSPoint p = [[points objectAtIndex:k] point];
									ndcPts[k] = toNDC((float)p.x, (float)p.y);
								}
								BOOL closed = (type == tCPolygon || type == tPencil);
								[renderer addPolylineNDC:ndcPts count:cnt closed:closed color:strokeColor lineWidthPx:lw viewportSize:vpBacking];
								if (showHandles)
								{
									for (NSUInteger k = 0; k < cnt; ++k)
										[renderer addPointNDC:ndcPts[k] sizePx:handleSz color:handleColor viewportSize:vpBacking];
								}
								free(ndcPts);
							}
							anchorPt = [[points lastObject] point];
							hasAnchor = YES;
							if (prepareTextualData)
							{
								if ((type == tAngle || type == tDynAngle) && cnt >= 3)
								{
									float ang = [self Angle:[[points objectAtIndex:0] point] :[[points objectAtIndex:1] point] :[[points objectAtIndex:2] point]];
									self.textualBoxLine1 = [NSString stringWithFormat:@"Angle: %.1f deg", ang];
								}
								else if ((type == tCPolygon || type == tPencil) && pix)
								{
									float mean = 0, total = 0, dev = 0, rmin = 0, rmax = 0;
									[pix computeROI:self :&mean :&total :&dev :&rmin :&rmax];
									self.textualBoxLine1 = [NSString stringWithFormat:@"Mean: %.1f  SDev: %.1f", mean, dev];
									self.textualBoxLine2 = [NSString stringWithFormat:@"Area: %.2f cm2", [self roiArea]];
								}
								else if (name.length > 0 && ![name isEqualToString:@"Unnamed"])
								{
									self.textualBoxLine1 = name;
								}
							}
						}
						break;
					}

					case t2DPoint:
					{
						float cx = (float)rect.origin.x;
						float cy = (float)rect.origin.y;
						float rPx = 6.0f / MAX(scaleValue, 0.1f);
						[renderer addLineFromNDC:toNDC(cx - rPx, cy) toNDC:toNDC(cx + rPx, cy) color:strokeColor lineWidthPx:lw viewportSize:vpBacking];
						[renderer addLineFromNDC:toNDC(cx, cy - rPx) toNDC:toNDC(cx, cy + rPx) color:strokeColor lineWidthPx:lw viewportSize:vpBacking];
						const int N = 24;
						simd_float2 cPts[N];
						for (int k = 0; k < N; ++k)
						{
							float a = (float)k * (2.0f * (float)M_PI / (float)N);
							cPts[k] = toNDC(cx + rPx * cosf(a), cy + rPx * sinf(a));
						}
						[renderer addPolylineNDC:cPts count:N closed:YES color:strokeColor lineWidthPx:lw viewportSize:vpBacking];
						[renderer addPointNDC:toNDC(cx, cy) sizePx:handleSz color:handleColor viewportSize:vpBacking];
						anchorPt = rect.origin;
						hasAnchor = YES;
						if (prepareTextualData && name.length > 0)
							self.textualBoxLine1 = name;
						break;
					}

					case tText:
					{
						simd_float2 nPt = toNDC((float)rect.origin.x, (float)rect.origin.y);
						if (showHandles)
							[renderer addPointNDC:nPt sizePx:handleSz color:handleColor viewportSize:vpBacking];
						if (name.length > 0)
						{
							CGFloat lx = ((nPt.x + 1.0f) * 0.5f) * vpLogical.width;
							CGFloat ly = ((1.0f - nPt.y) * 0.5f) * vpLogical.height;
							NSFont *txtFont = curView.fontGL ? curView.fontGL : [NSFont systemFontOfSize:13.0];
							NSColor *txtColor = [NSColor colorWithCalibratedRed:rCol green:gCol blue:bCol alpha:aCol];
							[renderer drawString:name font:txtFont color:txtColor atTopLeftPx:NSMakePoint(lx, ly) align:1 viewportSize:vpLogical backingScale:sf withShadow:YES];
						}
						break;
					}

					case tPlain:
					{
						if (textureBuffer && textureWidth > 0 && textureHeight > 0)
						{
							id<MTLDevice> dev = [HorosMetalContext sharedContext].device;
							if (dev)
							{
								MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
																												  width:(NSUInteger)textureWidth
																												 height:(NSUInteger)textureHeight
																											  mipmapped:NO];
								desc.usage = MTLTextureUsageShaderRead;
								id<MTLTexture> maskTex = [dev newTextureWithDescriptor:desc];
								if (maskTex)
								{
									NSUInteger count = (NSUInteger)textureWidth * (NSUInteger)textureHeight;
									uint8_t *rgba = (uint8_t *)malloc(count * 4);
									if (rgba)
									{
										for (NSUInteger idx = 0; idx < count; ++idx)
										{
											uint8_t v = textureBuffer[idx] ? 255 : 0;
											rgba[idx * 4 + 0] = 255;
											rgba[idx * 4 + 1] = 255;
											rgba[idx * 4 + 2] = 255;
											rgba[idx * 4 + 3] = v;
										}
										[maskTex replaceRegion:MTLRegionMake2D(0, 0, (NSUInteger)textureWidth, (NSUInteger)textureHeight)
												   mipmapLevel:0
													 withBytes:rgba
												   bytesPerRow:(NSUInteger)textureWidth * 4];
										free(rgba);

										float x0 = (float)textureUpLeftCornerX;
										float y0 = (float)textureUpLeftCornerY;
										float x1 = (float)(textureDownRightCornerX + 1);
										float y1 = (float)(textureDownRightCornerY + 1);
										simd_float2 quadNDC[4] = {
											toNDC(x0, y0), // TL
											toNDC(x1, y0), // TR
											toNDC(x0, y1), // BL
											toNDC(x1, y1)  // BR
										};
										const simd_float2 uvs[4] = {
											simd_make_float2(0.0f, 0.0f),
											simd_make_float2(1.0f, 0.0f),
											simd_make_float2(0.0f, 1.0f),
											simd_make_float2(1.0f, 1.0f)
										};
										[renderer drawTexture:maskTex inQuadNDC:quadNDC uvs:uvs tint:strokeColor premultiplied:NO];
									}
									[maskTex release];
								}
							}
							anchorPt = NSMakePoint(textureDownRightCornerX - textureWidth * 0.5, textureDownRightCornerY - textureHeight * 0.5);
							hasAnchor = YES;
							if (prepareTextualData && pix)
							{
								float mean = 0, total = 0, dev = 0, rmin = 0, rmax = 0;
								[pix computeROI:self :&mean :&total :&dev :&rmin :&rmax];
								self.textualBoxLine1 = [NSString stringWithFormat:@"Mean: %.1f  SDev: %.1f", mean, dev];
								self.textualBoxLine2 = [NSString stringWithFormat:@"Area: %.2f cm2", [self roiArea]];
							}
						}
						break;
					}

					default:
						break;
				}

				if (prepareTextualData && hasAnchor)
					[self prepareTextualData:anchorPt];
			}

			return YES;
		}


    return NO;
}

@end
