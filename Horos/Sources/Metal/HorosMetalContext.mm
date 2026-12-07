//
//  HorosMetalContext.mm
//  Horos
//
//  Shared Metal device, command queue, shader library, pipeline states, and
//  sampler states for 2D DICOM viewing and 3D Volume Rendering (macOS 12.0+).
//  Compiled under Manual Retain-Release (MRR, -fno-objc-arc).
//

#import "HorosMetalContext.h"

#if __has_feature(objc_arc)
#error "HorosMetalContext.mm must be compiled with -fno-objc-arc (MRR)"
#endif

@implementation HorosMetalContext {
    id<MTLDevice> _device;
    id<MTLCommandQueue> _commandQueue;
    id<MTLLibrary> _shaderLibrary;

    id<MTLRenderPipelineState> _slice2DPipeline;
    id<MTLRenderPipelineState> _slice2DBlendPipeline;
    id<MTLRenderPipelineState> _overlay2DPipeline;
    id<MTLRenderPipelineState> _textQuad2DPipeline;
    id<MTLRenderPipelineState> _texturedQuad2DPipeline;
    id<MTLRenderPipelineState> _invert2DPipeline;

    id<MTLRenderPipelineState> _vrBlitPipeline;
    id<MTLComputePipelineState> _vrRaycastPipeline;

    id<MTLComputePipelineState> _cprFillAndProjectPipeline;
    id<MTLComputePipelineState> _cprProjectSlabPipeline;
    id<MTLComputePipelineState> _mprOrthoReslicePipeline;
    id<MTLComputePipelineState> _gantryTiltResamplePipeline;

    id<MTLSamplerState> _nearestSampler;
    id<MTLSamplerState> _linearSampler;
    id<MTLSamplerState> _linear3DSampler;
    id<MTLSamplerState> _clutSampler;
}

@synthesize device = _device;
@synthesize commandQueue = _commandQueue;
@synthesize shaderLibrary = _shaderLibrary;
@synthesize slice2DPipeline = _slice2DPipeline;
@synthesize slice2DBlendPipeline = _slice2DBlendPipeline;
@synthesize overlay2DPipeline = _overlay2DPipeline;
@synthesize textQuad2DPipeline = _textQuad2DPipeline;
@synthesize texturedQuad2DPipeline = _texturedQuad2DPipeline;
@synthesize invert2DPipeline = _invert2DPipeline;
@synthesize vrBlitPipeline = _vrBlitPipeline;
@synthesize vrRaycastPipeline = _vrRaycastPipeline;
@synthesize cprFillAndProjectPipeline = _cprFillAndProjectPipeline;
@synthesize cprProjectSlabPipeline = _cprProjectSlabPipeline;
@synthesize mprOrthoReslicePipeline = _mprOrthoReslicePipeline;
@synthesize gantryTiltResamplePipeline = _gantryTiltResamplePipeline;
@synthesize nearestSampler = _nearestSampler;
@synthesize linearSampler = _linearSampler;
@synthesize linear3DSampler = _linear3DSampler;
@synthesize clutSampler = _clutSampler;

+ (nullable instancetype)sharedContext
{
    static HorosMetalContext *sShared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sShared = [[HorosMetalContext alloc] init];
    });
    return sShared;
}

+ (BOOL)isMetalAvailable
{
    return ([self sharedContext] != nil);
}

+ (BOOL)useMetal2DRenderer
{
    if (![self isMetalAvailable]) {
        return NO;
    }
    NSDictionary<NSString *, NSString *> *env = [[NSProcessInfo processInfo] environment];
    if ([[env objectForKey:@"HOROS_DISABLE_METAL"] isEqualToString:@"1"] ||
        [[env objectForKey:@"HOROS_DISABLE_METAL_2D"] isEqualToString:@"1"]) {
        return NO;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    id pref = [defaults objectForKey:@"UseMetal2DRenderer"];
    if (pref == nil) {
        pref = [defaults objectForKey:@"HorosUseMetal2DRenderer"];
    }
    if (pref != nil) {
        return [pref boolValue];
    }
    return YES;
}

+ (BOOL)useMetal3DRenderer
{
    if (![self isMetalAvailable]) {
        return NO;
    }
    NSDictionary<NSString *, NSString *> *env = [[NSProcessInfo processInfo] environment];
    if ([[env objectForKey:@"HOROS_DISABLE_METAL"] isEqualToString:@"1"] ||
        [[env objectForKey:@"HOROS_DISABLE_METAL_3D"] isEqualToString:@"1"]) {
        return NO;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    id pref = [defaults objectForKey:@"UseMetal3DRenderer"];
    if (pref == nil) {
        pref = [defaults objectForKey:@"HorosUseMetal3DRenderer"];
    }
    if (pref != nil) {
        return [pref boolValue];
    }
    return YES;
}

+ (BOOL)useMetalComputeReslice
{
    if (![self isMetalAvailable]) {
        return NO;
    }
    NSDictionary<NSString *, NSString *> *env = [[NSProcessInfo processInfo] environment];
    if ([[env objectForKey:@"HOROS_DISABLE_METAL"] isEqualToString:@"1"] ||
        [[env objectForKey:@"HOROS_DISABLE_METAL_COMPUTE"] isEqualToString:@"1"]) {
        return NO;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    id pref = [defaults objectForKey:@"UseMetalComputeReslice"];
    if (pref == nil) {
        pref = [defaults objectForKey:@"HorosUseMetalComputeReslice"];
    }
    if (pref != nil) {
        return [pref boolValue];
    }
    return YES;
}

- (nullable instancetype)init
{
    self = [super init];
    if (self == nil) {
        return nil;
    }

    _device = MTLCreateSystemDefaultDevice();
    if (_device == nil) {
        NSLog(@"[HorosMetalContext] No Metal device available.");
        [self release];
        return nil;
    }

    _commandQueue = [_device newCommandQueue];
    if (_commandQueue == nil) {
        NSLog(@"[HorosMetalContext] Failed to create MTLCommandQueue.");
        [self release];
        return nil;
    }

    _shaderLibrary = [self newLoadedShaderLibrary];
    if (_shaderLibrary == nil) {
        NSLog(@"[HorosMetalContext] Failed to load or compile Metal shader library.");
        [self release];
        return nil;
    }

    if (![self buildPipelines] || ![self buildSamplers]) {
        NSLog(@"[HorosMetalContext] Failed to initialize Metal pipelines or samplers.");
        [self release];
        return nil;
    }

    return self;
}

- (void)dealloc
{
    [_clutSampler release];
    [_linear3DSampler release];
    [_linearSampler release];
    [_nearestSampler release];

    [_gantryTiltResamplePipeline release];
    [_mprOrthoReslicePipeline release];
    [_cprProjectSlabPipeline release];
    [_cprFillAndProjectPipeline release];

    [_vrRaycastPipeline release];
    [_vrBlitPipeline release];

    [_invert2DPipeline release];
    [_texturedQuad2DPipeline release];
    [_textQuad2DPipeline release];
    [_overlay2DPipeline release];
    [_slice2DBlendPipeline release];
    [_slice2DPipeline release];

    [_shaderLibrary release];
    [_commandQueue release];
    [_device release];

    [super dealloc];
}

#pragma mark - Shader Library Loading

- (nullable NSString *)findShaderFileNamed:(NSString *)fileName
{
    NSString *baseName = [fileName stringByDeletingPathExtension];
    NSString *ext = [fileName pathExtension];

    NSString *path = [[NSBundle mainBundle] pathForResource:baseName ofType:ext];
    if (path != nil && [[NSFileManager defaultManager] fileExistsAtPath:path]) {
        return path;
    }

    NSBundle *classBundle = [NSBundle bundleForClass:[self class]];
    if (classBundle != nil) {
        path = [classBundle pathForResource:baseName ofType:ext];
        if (path != nil && [[NSFileManager defaultManager] fileExistsAtPath:path]) {
            return path;
        }
    }

    // Fallback for CLI test harnesses / development builds: alongside this source file.
    NSString *sourceDir = [[NSString stringWithUTF8String:__FILE__] stringByDeletingLastPathComponent];
    NSString *candidate = [sourceDir stringByAppendingPathComponent:fileName];
    if ([[NSFileManager defaultManager] fileExistsAtPath:candidate]) {
        return candidate;
    }

    return nil;
}

- (nullable id<MTLLibrary>)newLoadedShaderLibrary
{
    NSError *error = nil;

    // 1. Try precompiled default.metallib in the main bundle first.
    NSURL *metallibURL = [[NSBundle mainBundle] URLForResource:@"default" withExtension:@"metallib"];
    if (metallibURL != nil) {
        id<MTLLibrary> lib = [_device newLibraryWithURL:metallibURL error:&error];
        if (lib != nil) {
            return lib;
        }
        NSLog(@"[HorosMetalContext] Warning: failed to load default.metallib (%@), falling back to runtime compilation.", error);
        error = nil;
    }

    // 2. Try device's default library (covers frameworks/bundles with embedded metallib).
    id<MTLLibrary> defaultLib = [_device newDefaultLibrary];
    if (defaultLib != nil) {
        id<MTLFunction> probe = [defaultLib newFunctionWithName:@"dcm2d_vertex"];
        if (probe != nil) {
            [probe release];
            return defaultLib;
        }
        [defaultLib release];
    }

    // 3. Fallback: compile HorosMetalShaders.metal at runtime with fastMathEnabled = NO.
    NSString *metalPath = [self findShaderFileNamed:@"HorosMetalShaders.metal"];
    if (metalPath == nil) {
        NSLog(@"[HorosMetalContext] Could not locate HorosMetalShaders.metal.");
        return nil;
    }

    NSString *shaderSource = [NSString stringWithContentsOfFile:metalPath
                                                       encoding:NSUTF8StringEncoding
                                                          error:&error];
    if (shaderSource == nil) {
        NSLog(@"[HorosMetalContext] Failed to read %@: %@", metalPath, error);
        return nil;
    }

    // Inline HorosMetalShaderTypes.h so runtime compilation needs no include search paths.
    NSString *headerPath = [self findShaderFileNamed:@"HorosMetalShaderTypes.h"];
    if (headerPath == nil) {
        headerPath = [[metalPath stringByDeletingLastPathComponent]
                      stringByAppendingPathComponent:@"HorosMetalShaderTypes.h"];
    }
    NSString *headerSource = [NSString stringWithContentsOfFile:headerPath
                                                       encoding:NSUTF8StringEncoding
                                                          error:&error];
    if (headerSource == nil) {
        NSLog(@"[HorosMetalContext] Failed to read %@: %@", headerPath, error);
        return nil;
    }

    NSString *combinedSource = [shaderSource stringByReplacingOccurrencesOfString:@"#include \"HorosMetalShaderTypes.h\""
                                                                     withString:headerSource];

    MTLCompileOptions *options = [[MTLCompileOptions alloc] init];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    options.fastMathEnabled = NO;
#pragma clang diagnostic pop

    id<MTLLibrary> compiledLib = [_device newLibraryWithSource:combinedSource
                                                       options:options
                                                         error:&error];
    [options release];

    if (compiledLib == nil) {
        NSLog(@"[HorosMetalContext] Runtime Metal shader compilation failed: %@", error);
        return nil;
    }

    return compiledLib;
}

#pragma mark - Pipeline & Sampler Creation

- (nullable id<MTLRenderPipelineState>)newRenderPipelineWithVertex:(NSString *)vertexName
                                                          fragment:(NSString *)fragmentName
                                                    blendingConfig:(void (^ _Nullable)(MTLRenderPipelineColorAttachmentDescriptor *att))blendingConfig
{
    id<MTLFunction> vertexFn = [_shaderLibrary newFunctionWithName:vertexName];
    id<MTLFunction> fragmentFn = [_shaderLibrary newFunctionWithName:fragmentName];
    if (vertexFn == nil || fragmentFn == nil) {
        NSLog(@"[HorosMetalContext] Missing shader function(s): %@ / %@", vertexName, fragmentName);
        [vertexFn release];
        [fragmentFn release];
        return nil;
    }

    MTLRenderPipelineDescriptor *desc = [[MTLRenderPipelineDescriptor alloc] init];
    desc.vertexFunction = vertexFn;
    desc.fragmentFunction = fragmentFn;
    desc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;

    if (blendingConfig != nil) {
        blendingConfig(desc.colorAttachments[0]);
    }

    NSError *error = nil;
    id<MTLRenderPipelineState> pipeline = [_device newRenderPipelineStateWithDescriptor:desc error:&error];
    if (pipeline == nil) {
        NSLog(@"[HorosMetalContext] Failed to build pipeline (%@ / %@): %@", vertexName, fragmentName, error);
    }

    [desc release];
    [vertexFn release];
    [fragmentFn release];
    return pipeline;
}

- (nullable id<MTLComputePipelineState>)newComputePipelineWithFunctionName:(NSString *)functionName
{
    id<MTLFunction> fn = [_shaderLibrary newFunctionWithName:functionName];
    if (fn == nil) {
        NSLog(@"[HorosMetalContext] Missing compute kernel function %@.", functionName);
        return nil;
    }
    NSError *error = nil;
    id<MTLComputePipelineState> pipeline = [_device newComputePipelineStateWithFunction:fn error:&error];
    if (pipeline == nil) {
        NSLog(@"[HorosMetalContext] Failed to build %@ compute pipeline: %@", functionName, error);
    }
    [fn release];
    return pipeline;
}

- (BOOL)buildPipelines
{
    void (^standardAlphaBlend)(MTLRenderPipelineColorAttachmentDescriptor *) =
        ^(MTLRenderPipelineColorAttachmentDescriptor *att) {
            att.blendingEnabled = YES;
            att.rgbBlendOperation = MTLBlendOperationAdd;
            att.alphaBlendOperation = MTLBlendOperationAdd;
            att.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
            att.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
            att.sourceAlphaBlendFactor = MTLBlendFactorOne;
            att.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        };

    void (^premultipliedAlphaBlend)(MTLRenderPipelineColorAttachmentDescriptor *) =
        ^(MTLRenderPipelineColorAttachmentDescriptor *att) {
            att.blendingEnabled = YES;
            att.rgbBlendOperation = MTLBlendOperationAdd;
            att.alphaBlendOperation = MTLBlendOperationAdd;
            att.sourceRGBBlendFactor = MTLBlendFactorOne;
            att.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
            att.sourceAlphaBlendFactor = MTLBlendFactorOne;
            att.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        };

    void (^invertBlend)(MTLRenderPipelineColorAttachmentDescriptor *) =
        ^(MTLRenderPipelineColorAttachmentDescriptor *att) {
            att.blendingEnabled = YES;
            att.rgbBlendOperation = MTLBlendOperationAdd;
            att.alphaBlendOperation = MTLBlendOperationAdd;
            att.sourceRGBBlendFactor = MTLBlendFactorOneMinusDestinationColor;
            att.destinationRGBBlendFactor = MTLBlendFactorZero;
            att.sourceAlphaBlendFactor = MTLBlendFactorZero;
            att.destinationAlphaBlendFactor = MTLBlendFactorOne;
        };

    _slice2DPipeline = [self newRenderPipelineWithVertex:@"dcm2d_vertex"
                                                fragment:@"dcm2d_fragment"
                                          blendingConfig:nil];

    _slice2DBlendPipeline = [self newRenderPipelineWithVertex:@"dcm2d_vertex"
                                                     fragment:@"dcm2d_fragment"
                                               blendingConfig:standardAlphaBlend];

    _overlay2DPipeline = [self newRenderPipelineWithVertex:@"overlay2d_vertex"
                                                  fragment:@"overlay2d_fragment"
                                            blendingConfig:standardAlphaBlend];

    _textQuad2DPipeline = [self newRenderPipelineWithVertex:@"textured2d_vertex"
                                                   fragment:@"textured2d_fragment"
                                             blendingConfig:premultipliedAlphaBlend];

    _texturedQuad2DPipeline = [self newRenderPipelineWithVertex:@"textured2d_vertex"
                                                       fragment:@"textured2d_fragment"
                                                 blendingConfig:standardAlphaBlend];

    _invert2DPipeline = [self newRenderPipelineWithVertex:@"invert2d_vertex"
                                                 fragment:@"invert2d_fragment"
                                           blendingConfig:invertBlend];

    _vrBlitPipeline = [self newRenderPipelineWithVertex:@"vr_blit_vertex"
                                               fragment:@"vr_blit_fragment"
                                         blendingConfig:nil];

    _vrRaycastPipeline = [self newComputePipelineWithFunctionName:@"vr_raycast_kernel"];
    _cprFillAndProjectPipeline = [self newComputePipelineWithFunctionName:@"cpr_fill_and_project_kernel"];
    _cprProjectSlabPipeline = [self newComputePipelineWithFunctionName:@"cpr_project_slab_kernel"];
    _mprOrthoReslicePipeline = [self newComputePipelineWithFunctionName:@"mpr_ortho_reslice_kernel"];
    _gantryTiltResamplePipeline = [self newComputePipelineWithFunctionName:@"gantry_tilt_resample_kernel"];

    return (_slice2DPipeline != nil &&
            _slice2DBlendPipeline != nil &&
            _overlay2DPipeline != nil &&
            _textQuad2DPipeline != nil &&
            _texturedQuad2DPipeline != nil &&
            _invert2DPipeline != nil &&
            _vrBlitPipeline != nil &&
            _vrRaycastPipeline != nil &&
            _cprFillAndProjectPipeline != nil &&
            _cprProjectSlabPipeline != nil &&
            _mprOrthoReslicePipeline != nil &&
            _gantryTiltResamplePipeline != nil);
}

- (nullable id<MTLSamplerState>)newSamplerWithFilter:(MTLSamplerMinMagFilter)filter
{
    MTLSamplerDescriptor *desc = [[MTLSamplerDescriptor alloc] init];
    desc.minFilter = filter;
    desc.magFilter = filter;
    desc.mipFilter = MTLSamplerMipFilterNotMipmapped;
    desc.sAddressMode = MTLSamplerAddressModeClampToEdge;
    desc.tAddressMode = MTLSamplerAddressModeClampToEdge;
    desc.rAddressMode = MTLSamplerAddressModeClampToEdge;
    desc.normalizedCoordinates = YES;

    id<MTLSamplerState> sampler = [_device newSamplerStateWithDescriptor:desc];
    [desc release];
    return sampler;
}

- (BOOL)buildSamplers
{
    _nearestSampler = [self newSamplerWithFilter:MTLSamplerMinMagFilterNearest];
    _linearSampler = [self newSamplerWithFilter:MTLSamplerMinMagFilterLinear];
    _linear3DSampler = [self newSamplerWithFilter:MTLSamplerMinMagFilterLinear];
    _clutSampler = [self newSamplerWithFilter:MTLSamplerMinMagFilterLinear];

    return (_nearestSampler != nil &&
            _linearSampler != nil &&
            _linear3DSampler != nil &&
            _clutSampler != nil);
}

@end
