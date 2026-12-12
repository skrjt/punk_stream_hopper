#import "PunkVirtualDisplay.h"

// Непубличные классы CoreGraphics загружаются через Objective-C runtime.
@interface CGVirtualDisplayDescriptor : NSObject
@property(nonatomic) unsigned int vendorID;
@property(nonatomic) unsigned int productID;
@property(nonatomic) unsigned int serialNum;
@property(nonatomic) unsigned int serialNumber;
@property(nonatomic, strong) NSString *name;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) unsigned int maxPixelsWide;
@property(nonatomic) unsigned int maxPixelsHigh;
@property(nonatomic) CGPoint redPrimary;
@property(nonatomic) CGPoint greenPrimary;
@property(nonatomic) CGPoint bluePrimary;
@property(nonatomic) CGPoint whitePoint;
@property(nonatomic, strong) dispatch_queue_t queue;
@end

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width
                       height:(unsigned int)height
                  refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property(nonatomic, strong) NSArray<CGVirtualDisplayMode *> *modes;
@property(nonatomic) unsigned int hiDPI;
@property(nonatomic) unsigned int rotation;
@end

@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property(nonatomic, readonly) CGDirectDisplayID displayID;
@end

static BOOL supportsSelectors(Class type, const SEL *selectors) {
  if (!type) return NO;
  for (; *selectors; ++selectors) {
    if (![type instancesRespondToSelector:*selectors]) return NO;
  }
  return YES;
}

static id fail(NSError **error, NSInteger code, NSString *message) {
  if (error) {
    *error = [NSError errorWithDomain:@"dev.punk.virtualDisplay"
                                 code:code
                             userInfo:@{NSLocalizedDescriptionKey: message}];
  }
  return nil;
}

BOOL PunkVirtualDisplaySupportsGeometry(uint32_t pixelWidth, uint32_t pixelHeight) {
  return pixelWidth >= 320 && pixelWidth <= 7680 &&
         pixelHeight >= 240 && pixelHeight <= 7680 &&
         pixelWidth % 2 == 0 && pixelHeight % 2 == 0 &&
         pixelWidth * pixelHeight <= 3840 * 2160;
}

@implementation PunkVirtualDisplay {
  CGVirtualDisplay *_display;
}

- (nullable instancetype)initWithPixelWidth:(uint32_t)pixelWidth
                                pixelHeight:(uint32_t)pixelHeight
                                refreshRate:(uint32_t)refreshRate
                                      error:(NSError **)error {
  if (!PunkVirtualDisplaySupportsGeometry(pixelWidth, pixelHeight) ||
      (refreshRate != 60 && refreshRate != 90 && refreshRate != 120)) {
    return fail(error, 1, @"Неподдерживаемое разрешение виртуального дисплея.");
  }

  Class descriptorType = NSClassFromString(@"CGVirtualDisplayDescriptor");
  Class modeType = NSClassFromString(@"CGVirtualDisplayMode");
  Class settingsType = NSClassFromString(@"CGVirtualDisplaySettings");
  Class displayType = NSClassFromString(@"CGVirtualDisplay");
  if (!supportsSelectors(descriptorType, (SEL[]){
          @selector(init), @selector(setQueue:), @selector(setName:),
          @selector(setVendorID:), @selector(setProductID:), @selector(setSerialNum:),
          @selector(setSizeInMillimeters:), @selector(setMaxPixelsWide:), @selector(setMaxPixelsHigh:),
          @selector(setRedPrimary:), @selector(setGreenPrimary:),
          @selector(setBluePrimary:), @selector(setWhitePoint:), NULL
        }) ||
      !supportsSelectors(modeType, (SEL[]){@selector(initWithWidth:height:refreshRate:), NULL}) ||
      !supportsSelectors(settingsType, (SEL[]){@selector(init), @selector(setModes:), @selector(setHiDPI:), NULL}) ||
      !supportsSelectors(displayType, (SEL[]){@selector(initWithDescriptor:), @selector(applySettings:), @selector(displayID), NULL})) {
    return fail(error, 2, @"В этой версии macOS недоступно создание виртуального дисплея.");
  }

  self = [super init];
  if (!self) return nil;

  CGVirtualDisplayDescriptor *descriptor = [[descriptorType alloc] init];
  if (!descriptor) {
    return fail(error, 3, @"macOS не создала описание виртуального дисплея.");
  }
  descriptor.queue = dispatch_queue_create("dev.punk.virtualDisplay", DISPATCH_QUEUE_SERIAL);
  descriptor.name = @"Punk Stream Hopper";
  descriptor.vendorID = 0x5053;
  // A host has one virtual display. Reuse its identity so macOS can reuse the
  // display's ColorSync profile when the client reconnects or changes mode.
  descriptor.productID = 0x6000;
  const uint32_t serialNumber = 1;
  descriptor.serialNum = serialNumber;
  if ([descriptor respondsToSelector:@selector(setSerialNumber:)]) {
    descriptor.serialNumber = serialNumber;
  }
  descriptor.maxPixelsWide = pixelWidth;
  descriptor.maxPixelsHigh = pixelHeight;
  const double dpi = 96.0;
  descriptor.sizeInMillimeters = CGSizeMake(pixelWidth * 25.4 / dpi, pixelHeight * 25.4 / dpi);
  descriptor.redPrimary = CGPointMake(0.640, 0.330);
  descriptor.greenPrimary = CGPointMake(0.300, 0.600);
  descriptor.bluePrimary = CGPointMake(0.150, 0.060);
  descriptor.whitePoint = CGPointMake(0.3127, 0.3290);

  CGVirtualDisplayMode *mode = [[modeType alloc]
      initWithWidth:pixelWidth height:pixelHeight refreshRate:refreshRate];
  CGVirtualDisplaySettings *settings = [[settingsType alloc] init];
  if (!mode || !settings) {
    return fail(error, 3, @"macOS не создала настройки виртуального дисплея.");
  }
  NSMutableArray<CGVirtualDisplayMode *> *modes = [NSMutableArray arrayWithObject:mode];
  // On macOS 26, WindowServer can compose at 60 Hz with a 120 Hz mode active
  // when the same virtual display also advertises 60 Hz modes.
  if (refreshRate == 60) {
    for (uint32_t scale = 3; scale > 1; --scale) {
      uint32_t width = (pixelWidth * scale / 4) & ~1u;
      const uint32_t height = (pixelHeight * scale / 4) & ~1u;
      // Keep an optional mode from causing WindowServer to reject the display.
      if (width == 3840) width = 3838;
      if (!PunkVirtualDisplaySupportsGeometry(width, height)) continue;
      CGVirtualDisplayMode *lowerMode = [[modeType alloc]
          initWithWidth:width height:height refreshRate:60.0];
      if (lowerMode) [modes addObject:lowerMode];
    }
  }
  settings.modes = modes;
  // An ultrawide remote desktop needs its full workspace in points.
  settings.hiDPI = 0;
  if ([settings respondsToSelector:@selector(setRotation:)]) settings.rotation = 0;
  CGVirtualDisplay *display = [[displayType alloc] initWithDescriptor:descriptor];
  if (![display applySettings:settings] || display.displayID == kCGNullDirectDisplay) {
    return fail(error, 4, @"macOS отклонила режим виртуального дисплея.");
  }

  _display = display;
  return self;
}

- (CGDirectDisplayID)displayID {
  return _display.displayID;
}

@end
