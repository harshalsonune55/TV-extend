#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Creates an extra (virtual) monitor that macOS treats like a real display.
/// The display exists for as long as this object is alive.
@interface TVVirtualDisplay : NSObject

@property (nonatomic, readonly) CGDirectDisplayID displayID;

/// YES if this macOS version provides the private CGVirtualDisplay classes.
+ (BOOL)isSupported;

- (nullable instancetype)initWithName:(NSString *)name
                                width:(NSUInteger)width
                               height:(NSUInteger)height
                          refreshRate:(double)refreshRate;

- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
