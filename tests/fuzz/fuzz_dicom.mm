#import <Cocoa/Cocoa.h>
#import "DCM.h"
#import "DCMObject.h"
#import "DCMPixelDataAttribute.h"
#import "DCMAttributeTag.h"
#import "DCMTransferSyntax.h"
#include <cstdint>
#include <cstddef>

static bool g_dcm_init = false;

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *Data, size_t Size) {
  if (!g_dcm_init) {
    [DCMPixelDataAttribute setUse_kdu_IfAvailable:0];
    g_dcm_init = true;
  }
  if (Size < 8 || Size > 131072) return 0;

  @autoreleasepool {
    NSData *data = [NSData dataWithBytes:Data length:Size];
    @try {
      DCMObject *obj = [DCMObject objectWithData:data decodingPixelData:YES];
      if (obj) {
        DCMAttributeTag *pixelTag = [DCMAttributeTag tagWithName:@"PixelData"];
        DCMAttribute *attr = [obj attributeForTag:pixelTag];
        if ([attr isKindOfClass:[DCMPixelDataAttribute class]]) {
          DCMPixelDataAttribute *px = (DCMPixelDataAttribute *)attr;
          [px decodeData];
          [px decodeFrameAtIndex:0];
          [px convertToRGBColorspace];
        }
      }
    } @catch (NSException *e) {
      // Expected on malformed DICOM inputs
    }
  }
  return 0;
}
