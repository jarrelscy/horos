//
//  HorosMetal2DRenderer.h
//  Horos
//
//  Self-contained Metal 2D renderer for DCMView and ROI overlays
//  on Apple Silicon (macOS 12.0+, MRR / -fno-objc-arc).
//

#ifndef HOROS_METAL_2D_RENDERER_H
#define HOROS_METAL_2D_RENDERER_H

#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <OpenGL/OpenGL.h>
#import <simd/simd.h>
#import "HorosMetalShaderTypes.h"

@interface HorosMetal2DRenderer : NSObject

@property (nonatomic, readonly) CAMetalLayer *metalLayer;
@property (nonatomic, readonly, getter=isFrameActive) BOOL frameActive;
@property (nonatomic, readonly) BOOL hasPrimarySlice;
@property (nonatomic, readonly) BOOL hasBlendingSlice;
@property (nonatomic, readonly) id<MTLRenderCommandEncoder> currentEncoder;

// ============================================================================
// Layer Hosting
// ============================================================================

- (instancetype)initWithView:(NSView *)hostView;
- (void)setMetalVisible:(BOOL)visible;
- (void)updateDrawableSize:(NSSize)backingSize contentsScale:(CGFloat)scale;

// ============================================================================
// Native Slice & CLUT Texture Management
// ============================================================================

- (void)uploadPrimarySliceFloat:(const float *)data width:(NSUInteger)w height:(NSUInteger)h;
- (void)uploadPrimarySliceARGB8:(const uint8_t *)data width:(NSUInteger)w height:(NSUInteger)h;
- (void)uploadPrimarySliceRGBA8:(const uint8_t *)data width:(NSUInteger)w height:(NSUInteger)h;

- (void)uploadBlendingSliceFloat:(const float *)data width:(NSUInteger)w height:(NSUInteger)h;
- (void)uploadBlendingSliceARGB8:(const uint8_t *)data width:(NSUInteger)w height:(NSUInteger)h;
- (void)clearBlendingSlice;

- (void)uploadPrimaryCLUTRed:(const unsigned char *)r
                       green:(const unsigned char *)g
                        blue:(const unsigned char *)b
                       alpha:(const unsigned char *)a;
- (void)uploadBlendingCLUTRed:(const unsigned char *)r
                        green:(const unsigned char *)g
                         blue:(const unsigned char *)b
                        alpha:(const unsigned char *)a;
- (void)uploadTransferFunction:(const float *)tf4096;

// ============================================================================
// Frame Lifecycle (Onscreen & Offscreen)
// ============================================================================

- (BOOL)beginFrameWithClearColor:(simd_float4)clearColor backingSize:(NSSize)backingSize;
- (BOOL)beginOffscreenFrameWithSize:(NSSize)backingSize clearColor:(simd_float4)clearColor;
- (void)endFrameAndPresent;
- (NSData *)endOffscreenFrameAndReadRGB24;
- (NSData *)endOffscreenFrameAndReadRGBA8;

// ============================================================================
// 2D Slice & Vector Overlay Drawing API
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
                                       imageHeight:(float)imgH;

- (void)drawSliceWithUniforms:(Horos2DSliceUniforms)uniforms
                   isBlending:(BOOL)isBlending
                nearestFilter:(BOOL)nearest;

- (void)addLineFromNDC:(simd_float2)a
                 toNDC:(simd_float2)b
                 color:(simd_float4)color
           lineWidthPx:(float)widthPx
          viewportSize:(NSSize)vp;

- (void)addPolylineNDC:(const simd_float2 *)pts
                 count:(NSUInteger)count
                closed:(BOOL)closed
                 color:(simd_float4)color
           lineWidthPx:(float)widthPx
          viewportSize:(NSSize)vp;

- (void)addFilledRectNDC:(simd_float2)minPt
                  maxNDC:(simd_float2)maxPt
                   color:(simd_float4)color;

- (void)addFilledPolygonNDC:(const simd_float2 *)pts
                      count:(NSUInteger)count
                      color:(simd_float4)color;

- (void)addPointNDC:(simd_float2)pt
             sizePx:(float)sizePx
              color:(simd_float4)color
       viewportSize:(NSSize)vp;

- (void)flushOverlayGeometry;

// ============================================================================
// Core Text / Cached String Texture Rendering
// ============================================================================

- (void)drawAttributedString:(NSAttributedString *)attrStr
                 atTopLeftPx:(NSPoint)px
                viewportSize:(NSSize)vp
                backingScale:(CGFloat)scale
                  withShadow:(BOOL)shadow;

/// align: 0 = left, 1 = center, 2 = right
- (void)drawString:(NSString *)str
              font:(NSFont *)font
             color:(NSColor *)color
       atTopLeftPx:(NSPoint)px
             align:(int)align
      viewportSize:(NSSize)vp
      backingScale:(CGFloat)scale
        withShadow:(BOOL)shadow;

// ============================================================================
// Arbitrary Textured Quad & Fullscreen Invert Pass
// ============================================================================

/// quadNDC and uvs are in triangle-strip order: [TL, TR, BL, BR].
- (void)drawTexture:(id<MTLTexture>)tex
          inQuadNDC:(const simd_float2[4])quadNDC
                uvs:(const simd_float2[4])uvs
               tint:(simd_float4)tint
      premultiplied:(BOOL)premul;

- (void)drawInvertOutputPass;

// ============================================================================
// Lazy IOSurface-Backed Offscreen CGLContextObj Plugin Bridge
// ============================================================================

- (void)compositeOpenGLOverlayWithBackingSize:(NSSize)backingSize
                                    drawBlock:(void (^)(CGLContextObj cgl_ctx, CGLPixelFormatObj cgl_pf))drawBlock;

@end

#endif /* HOROS_METAL_2D_RENDERER_H */
