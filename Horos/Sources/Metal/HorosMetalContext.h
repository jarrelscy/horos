//
//  HorosMetalContext.h
//  Horos
//
//  Shared Metal device, command queue, shader library, pipeline states, and
//  sampler states for 2D DICOM viewing and 3D Volume Rendering (macOS 12.0+).
//  Compiled under Manual Retain-Release (MRR, -fno-objc-arc).
//

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include "HorosMetalShaderTypes.h"

NS_ASSUME_NONNULL_BEGIN

@interface HorosMetalContext : NSObject

+ (nullable instancetype)sharedContext;
+ (BOOL)isMetalAvailable;
+ (BOOL)useMetal2DRenderer;
+ (BOOL)useMetal3DRenderer;
+ (BOOL)useMetalComputeReslice;

@property (nonatomic, readonly, retain) id<MTLDevice> device;
@property (nonatomic, readonly, retain) id<MTLCommandQueue> commandQueue;
@property (nonatomic, readonly, retain) id<MTLLibrary> shaderLibrary;

// 2D Render Pipelines (MTLPixelFormatBGRA8Unorm)
@property (nonatomic, readonly, retain) id<MTLRenderPipelineState> slice2DPipeline;
@property (nonatomic, readonly, retain) id<MTLRenderPipelineState> slice2DBlendPipeline;
@property (nonatomic, readonly, retain) id<MTLRenderPipelineState> overlay2DPipeline;
@property (nonatomic, readonly, retain) id<MTLRenderPipelineState> textQuad2DPipeline;
@property (nonatomic, readonly, retain) id<MTLRenderPipelineState> texturedQuad2DPipeline;
@property (nonatomic, readonly, retain) id<MTLRenderPipelineState> invert2DPipeline;

// 3D Volume Rendering Pipelines
@property (nonatomic, readonly, retain) id<MTLRenderPipelineState> vrBlitPipeline;
@property (nonatomic, readonly, retain) id<MTLComputePipelineState> vrRaycastPipeline;

// Phase 3: MPR, CPR & Gantry-Tilt Compute Pipelines
@property (nonatomic, readonly, retain) id<MTLComputePipelineState> cprFillAndProjectPipeline;
@property (nonatomic, readonly, retain) id<MTLComputePipelineState> cprProjectSlabPipeline;
@property (nonatomic, readonly, retain) id<MTLComputePipelineState> mprOrthoReslicePipeline;
@property (nonatomic, readonly, retain) id<MTLComputePipelineState> gantryTiltResamplePipeline;

// Shared Sampler States
@property (nonatomic, readonly, retain) id<MTLSamplerState> nearestSampler;
@property (nonatomic, readonly, retain) id<MTLSamplerState> linearSampler;
@property (nonatomic, readonly, retain) id<MTLSamplerState> linear3DSampler;
@property (nonatomic, readonly, retain) id<MTLSamplerState> clutSampler;

@end

NS_ASSUME_NONNULL_END
