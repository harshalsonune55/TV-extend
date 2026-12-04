#import "VirtualDisplayBridge.h"

// ---------------------------------------------------------------------------
// Private CoreGraphics API (macOS 11+). Same declarations used by DeskPad and
// BetterDisplay. These are NOT public, so:
//   * the app cannot go on the Mac App Store
//   * a future macOS update may change them
// We look the classes up at runtime with NSClassFromString, so the app still
// links and starts even if Apple removes them (isSupported then returns NO).
// ---------------------------------------------------------------------------

@interface CGVirtualDisplayMode : NSObject
@property (readonly, nonatomic) CGFloat refreshRate;
@property (readonly, nonatomic) NSUInteger width;
@property (readonly, nonatomic) NSUInteger height;
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(CGFloat)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property (retain, nonatomic) NSArray<CGVirtualDisplayMode *> *modes;
@property (nonatomic) unsigned int hiDPI;
- (instancetype)init;
@end

@class CGVirtualDisplay;

@interface CGVirtualDisplayDescriptor : NSObject
@property (retain, nonatomic) NSString *name;
@property (nonatomic) unsigned int maxPixelsHigh;
@property (nonatomic) unsigned int maxPixelsWide;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) unsigned int serialNum;
@property (nonatomic) unsigned int productID;
@property (nonatomic) unsigned int vendorID;
@property (copy, nonatomic) void (^terminationHandler)(id, CGVirtualDisplay *);
- (instancetype)init;
- (void)setDispatchQueue:(dispatch_queue_t)queue;
@end

@interface CGVirtualDisplay : NSObject
@property (readonly, nonatomic) CGDirectDisplayID displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

// ---------------------------------------------------------------------------

@implementation TVVirtualDisplay {
    CGVirtualDisplay *_display; // strong: keeps the monitor alive
}

+ (BOOL)isSupported {
    return NSClassFromString(@"CGVirtualDisplay") != nil &&
           NSClassFromString(@"CGVirtualDisplayDescriptor") != nil &&
           NSClassFromString(@"CGVirtualDisplaySettings") != nil &&
           NSClassFromString(@"CGVirtualDisplayMode") != nil;
}

- (nullable instancetype)initWithName:(NSString *)name
                                width:(NSUInteger)width
                               height:(NSUInteger)height
                          refreshRate:(double)refreshRate {
    if (![TVVirtualDisplay isSupported]) { return nil; }
    self = [super init];
    if (!self) { return nil; }

    CGVirtualDisplayDescriptor *descriptor =
        [[NSClassFromString(@"CGVirtualDisplayDescriptor") alloc] init];
    [descriptor setDispatchQueue:dispatch_get_main_queue()];
    descriptor.name = name;
    descriptor.maxPixelsWide = (unsigned int)width;
    descriptor.maxPixelsHigh = (unsigned int)height;
    // Roughly a 55" TV, so macOS picks sensible text sizes.
    descriptor.sizeInMillimeters = CGSizeMake(1210, 680);
    descriptor.vendorID = 0x7445;   // arbitrary
    descriptor.productID = 0x5856;  // arbitrary
    descriptor.serialNum = 0x0001;
    descriptor.terminationHandler = ^(id unused, CGVirtualDisplay *display) {
        NSLog(@"[TVExtend] virtual display terminated by the system");
    };

    _display = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:descriptor];
    if (_display == nil) { return nil; }

    CGVirtualDisplayMode *mode =
        [[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:width
                                                                   height:height
                                                              refreshRate:refreshRate];
    CGVirtualDisplaySettings *settings = [[NSClassFromString(@"CGVirtualDisplaySettings") alloc] init];
    settings.hiDPI = 0; // plain 1:1 pixels — exactly what the TV receives
    settings.modes = @[ mode ];

    if (![_display applySettings:settings]) {
        NSLog(@"[TVExtend] applySettings failed");
        _display = nil;
        return nil;
    }
    return self;
}

- (CGDirectDisplayID)displayID {
    return _display.displayID;
}

- (void)dealloc {
    // Releasing _display removes the monitor from macOS.
    _display = nil;
}

@end
