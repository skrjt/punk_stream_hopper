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

@implementation PunkVirtualDisplay {
  CGVirtualDisplay *_display;
}

- (nullable instancetype)initWithPixelWidth:(uint32_t)pixelWidth
                                pixelHeight:(uint32_t)pixelHeight
                                      hiDPI:(BOOL)hiDPI
                                      error:(NSError **)error {
  if (!((pixelWidth == 1920 && pixelHeight == 1080) ||
        (pixelWidth == 2560 && pixelHeight == 1440) ||
        (pixelWidth == 3840 && pixelHeight == 2160))) {
    return fail(error, 1, @"Виртуальный дисплей поддерживает 1080p, 1440p и 4K.");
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
  descriptor.productID = 0x6000 + pixelHeight + (hiDPI ? 1 : 0);
  uint32_t serialNumber = arc4random_uniform(UINT32_MAX - 1) + 1;
  descriptor.serialNum = serialNumber;
  if ([descriptor respondsToSelector:@selector(setSerialNumber:)]) {
    descriptor.serialNumber = serialNumber;
  }
  descriptor.maxPixelsWide = pixelWidth;
  descriptor.maxPixelsHigh = pixelHeight;
  double dpi = hiDPI ? 220.0 : 96.0;
  descriptor.sizeInMillimeters = CGSizeMake(pixelWidth * 25.4 / dpi, pixelHeight * 25.4 / dpi);
  descriptor.redPrimary = CGPointMake(0.640, 0.330);
  descriptor.greenPrimary = CGPointMake(0.300, 0.600);
  descriptor.bluePrimary = CGPointMake(0.150, 0.060);
  descriptor.whitePoint = CGPointMake(0.3127, 0.3290);

  CGVirtualDisplayMode *mode = [[modeType alloc]
      initWithWidth:pixelWidth height:pixelHeight refreshRate:60.0];
  CGVirtualDisplaySettings *settings = [[settingsType alloc] init];
  if (!mode || !settings) {
    return fail(error, 3, @"macOS не создала настройки виртуального дисплея.");
  }
  NSMutableArray<CGVirtualDisplayMode *> *modes = [NSMutableArray arrayWithObject:mode];
  const uint32_t lowerModes[][2] = {{2560, 1440}, {1920, 1080}, {1600, 900}, {1280, 720}};
  for (size_t i = 0; i < sizeof(lowerModes) / sizeof(*lowerModes); ++i) {
    if (lowerModes[i][0] >= pixelWidth) continue;
    CGVirtualDisplayMode *lowerMode = [[modeType alloc]
        initWithWidth:lowerModes[i][0] height:lowerModes[i][1] refreshRate:60.0];
    if (lowerMode) [modes addObject:lowerMode];
  }
  settings.modes = modes;
  settings.hiDPI = hiDPI ? 1 : 0;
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
