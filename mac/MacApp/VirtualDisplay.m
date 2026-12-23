#import "VirtualDisplay.h"

#if !__has_feature(objc_arc)
#error Needs automatic reference counting. Without it, the display is never removed.
#endif

// The parts of the private classes that are used here.
@interface CGVirtualDisplayDescriptor : NSObject
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, copy) NSString *name;
@property (nonatomic) uint32_t maxPixelsWide, maxPixelsHigh;
@property (nonatomic) CGSize sizeInMillimeters;
@property (nonatomic) uint32_t vendorID, productID, serialNum;
@end

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property (nonatomic, copy) NSArray<CGVirtualDisplayMode *> *modes;
@property (nonatomic) uint32_t hiDPI;
@end

@interface CGVirtualDisplay : NSObject
@property (nonatomic, readonly) uint32_t displayID;
- (nullable instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

@implementation VirtualDisplay {
    CGVirtualDisplay *_display;
}

- (nullable instancetype)initWithName:(NSString *)name width:(uint32_t)width height:(uint32_t)height {
    if (!(self = [super init])) return nil;
    // Looked up by name, so that the app still starts if a macOS version drops them.
    Class Descriptor = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class Mode = NSClassFromString(@"CGVirtualDisplayMode");
    Class Settings = NSClassFromString(@"CGVirtualDisplaySettings");
    Class Display = NSClassFromString(@"CGVirtualDisplay");
    if (!Descriptor || !Mode || !Settings || !Display) return nil;

    @try {
        CGVirtualDisplayDescriptor *descriptor = [[Descriptor alloc] init];
        descriptor.queue = dispatch_get_main_queue();
        descriptor.name = name;
        descriptor.maxPixelsWide = width * 2;
        descriptor.maxPixelsHigh = height * 2;
        // About the density of an iPad.
        descriptor.sizeInMillimeters = CGSizeMake(width * 2 * 25.4 / 264, height * 2 * 25.4 / 264);
        // Always the same, so that macOS remembers where the display was placed.
        descriptor.vendorID = 0x5353;
        descriptor.productID = 0x0001;
        descriptor.serialNum = 1;

        CGVirtualDisplaySettings *settings = [[Settings alloc] init];
        settings.hiDPI = 1;
        settings.modes = @[[[Mode alloc] initWithWidth:width height:height refreshRate:60]];

        _display = [[Display alloc] initWithDescriptor:descriptor];
        if (!_display || ![_display applySettings:settings]) return nil;
    } @catch (NSException *) {
        return nil;
    }
    return self;
}

- (CGDirectDisplayID)displayID { return _display.displayID; }

@end
