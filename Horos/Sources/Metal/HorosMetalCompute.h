//
//  HorosMetalCompute.h
//  Horos
//
//  Phase 3 Metal compute acceleration for CPR resampling/projection,
//  orthogonal MPR reslicing, and gantry-tilt affine resampling.
//  Pure Objective-C header (no Metal/simd imports) so -ffast-math callers
//  can import it safely.
//

#import <Foundation/Foundation.h>
#include <stdint.h>

@interface HorosMetalCompute : NSObject

+ (BOOL)isAvailable;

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
                         output:(float *)outBytes;

+ (BOOL)projectSlab:(const float *)slabBytes
              width:(NSUInteger)w
             height:(NSUInteger)h
              depth:(NSUInteger)d
               mode:(uint32_t)projectMode
             output:(float *)outBytes;

+ (BOOL)resliceOrthogonalSlices:(const float * const *)slicePtrs
                          width:(NSUInteger)w
                         height:(NSUInteger)h
                          depth:(NSUInteger)d
                            axe:(short)axe
                           minI:(NSUInteger)minI
                     stackCount:(NSUInteger)stackCount
                          flipZ:(BOOL)flipZ
                        outputs:(float * const *)outSlicePtrs;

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
                         output:(float *)outBytes;

@end
