#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT BOOL PunkVirtualDisplaySupportsGeometry(uint32_t pixelWidth, uint32_t pixelHeight);

// Дисплей существует, пока экземпляр удерживается владельцем.
@interface PunkVirtualDisplay : NSObject

- (nullable instancetype)initWithPixelWidth:(uint32_t)pixelWidth
                                pixelHeight:(uint32_t)pixelHeight
                                refreshRate:(uint32_t)refreshRate
                                      error:(NSError *_Nullable *_Nullable)error NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@property(nonatomic, readonly) CGDirectDisplayID displayID;

@end

NS_ASSUME_NONNULL_END
