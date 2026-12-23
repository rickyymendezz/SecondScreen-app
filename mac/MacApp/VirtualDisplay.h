#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// A display without hardware. It exists for as long as this object, or until the app ends.
///
/// macOS has no public way to make one, so this uses private classes of CoreGraphics
/// and returns nil if they are missing or refuse.
@interface VirtualDisplay : NSObject

@property (nonatomic, readonly) CGDirectDisplayID displayID;

/// The size is in points. The display is sharp, with two pixels per point each way.
- (nullable instancetype)initWithName:(NSString *)name width:(uint32_t)width height:(uint32_t)height;
- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
