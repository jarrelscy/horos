//
//  HorosMetal3DRenderer.h
//  Horos
//
//  Self-contained Metal 3D Volume Ray-Casting Renderer for VRView
//  on Apple Silicon (macOS 12.0+, MRR Objective-C++).
//
//  Pure Objective-C header (no VTK C++ headers) so both .m and .mm files
//  and Horos.framework/Headers/ can import it cleanly.
//

#ifndef HOROS_METAL_3D_RENDERER_H
#define HOROS_METAL_3D_RENDERER_H

#import <Cocoa/Cocoa.h>
#import <simd/simd.h>
#import "HorosMetalShaderTypes.h"

NS_ASSUME_NONNULL_BEGIN

@interface HorosMetal3DRenderer : NSObject

@property (nonatomic, readonly) BOOL metalVisible;
@property (nonatomic, readonly) BOOL hasPrimaryVolume;
@property (nonatomic, readonly) BOOL hasBlendingVolume;
@property (nonatomic, readonly) BOOL primaryVolumeIsRGB;
@property (nonatomic, readonly) simd_uint3 primaryVolumeDims;
@property (nonatomic, readonly) simd_uint3 blendingVolumeDims;
@property (nonatomic, readonly) float primaryLutMin;
@property (nonatomic, readonly) float primaryLutMax;
@property (nonatomic, readonly) float blendingLutMin;
@property (nonatomic, readonly) float blendingLutMax;

#pragma mark - Layer Hosting

/// Initializes the renderer and attaches a non-hit-testing CAMetalLayer host
/// subview to hostView so all VTK mouse/wheel/keyboard events pass through.
- (nullable instancetype)initWithView:(NSView *)hostView;

/// Toggles visibility of the Metal layer for instant fallback to CPU VTK rendering.
- (void)setMetalVisible:(BOOL)visible;

/// Updates the CAMetalLayer backing drawable size and contentsScale.
- (void)updateDrawableSize:(NSSize)backingSize contentsScale:(CGFloat)scale;

#pragma mark - 3D Volume Texture Upload

/// Uploads a 32-bit float primary volume (applying VTK's nz_vtk = nz > 2 ? nz - 2 : nz extent).
- (BOOL)uploadPrimaryVolumeFloat:(const float *)data
                           width:(NSUInteger)nx
                          height:(NSUInteger)ny
                           depth:(NSUInteger)nz;

/// Uploads a 16-bit unsigned integer primary volume (converted to filterable float/half 3D texture).
- (BOOL)uploadPrimaryVolumeUInt16:(const uint16_t *)data
                            width:(NSUInteger)nx
                           height:(NSUInteger)ny
                            depth:(NSUInteger)nz;

/// Uploads an 8-bit ARGB8888 color primary volume (swizzled to RGBA8Unorm 3D texture).
- (BOOL)uploadPrimaryVolumeARGB8:(const uint8_t *)data
                           width:(NSUInteger)nx
                          height:(NSUInteger)ny
                           depth:(NSUInteger)nz;

/// Uploads a 32-bit float secondary blending/fusion volume.
- (BOOL)uploadBlendingVolumeFloat:(const float *)data
                            width:(NSUInteger)nx
                           height:(NSUInteger)ny
                            depth:(NSUInteger)nz;

/// Uploads an 8-bit ARGB8888 color secondary blending/fusion volume.
- (BOOL)uploadBlendingVolumeARGB8:(const uint8_t *)data
                            width:(NSUInteger)nx
                           height:(NSUInteger)ny
                            depth:(NSUInteger)nz;

/// Releases the secondary blending volume texture.
- (void)clearBlendingVolume;

#pragma mark - 1D Transfer Function LUT Upload

/// Uploads a 1D RGBA32Float transfer function lookup table for the primary volume (typically 4096 entries).
- (void)uploadPrimaryTransferFunctionRGBA:(const float *)rgba4096
                                    count:(NSUInteger)count
                                   lutMin:(float)lutMin
                                   lutMax:(float)lutMax;

/// Uploads a 1D RGBA32Float transfer function lookup table for the blending volume (typically 4096 entries).
- (void)uploadBlendingTransferFunctionRGBA:(const float *)rgba4096
                                     count:(NSUInteger)count
                                    lutMin:(float)lutMin
                                    lutMax:(float)lutMax;

#pragma mark - Matrix Helpers & Render Dispatch

/// Converts a VTK row-major 4x4 double matrix (vtkMatrix4x4::Element) to a column-major simd_float4x4.
+ (simd_float4x4)simdMatrixFromVTKRowMajor:(const double[_Nonnull 16])vtkMat;

/// Converts a VTK row-major 4x4 double matrix to its inverse column-major simd_float4x4 (e.g. worldToVolume).
+ (simd_float4x4)simdInverseMatrixFromVTKRowMajor:(const double[_Nonnull 16])vtkMat;

/// Renders the volume via compute ray-casting at (drawableSize * renderScale) and blits to the CAMetalLayer drawable.
- (BOOL)renderToDrawableWithUniforms:(Horos3DRaycastUniforms)uniforms
                         renderScale:(float)renderScale;

/// Synchronously renders offscreen and reads back top-down RGBA8 and/or full-depth float pixels.
- (BOOL)renderOffscreenWithUniforms:(Horos3DRaycastUniforms)uniforms
                           outRGBA8:(NSMutableData * _Nullable * _Nullable)outRGBA8
                  outFullDepthFloat:(NSMutableData * _Nullable * _Nullable)outFullDepth;

/// Synchronously renders offscreen and returns a malloc'd top-down RGB24 buffer with width aligned
/// to a multiple of 4 (matching VRView -getRawPixels:). Caller owns the returned buffer and must free() it.
- (nullable unsigned char *)copyRenderedRGB24WithWidth:(int * _Nullable)outW
                                                height:(int * _Nullable)outH
                                              uniforms:(Horos3DRaycastUniforms)uniforms;

@end

NS_ASSUME_NONNULL_END

#endif /* HOROS_METAL_3D_RENDERER_H */
