#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One device as reported by the private BatteryCenter framework.
@interface ProbeDevice : NSObject
@property (nonatomic, copy) NSString *title;          // best-effort human name
@property (nonatomic, assign) NSInteger percent;      // -1 when unknown
@property (nonatomic, assign) BOOL charging;
@property (nonatomic, copy) NSArray<NSString *> *lines; // "key = value" for every property
@end

@interface BatteryProbe : NSObject

/// dlopen()s BatteryCenter.framework. Returns a human readable status line.
+ (NSString *)loadFramework;

/// Reads -[BCBatteryDeviceController connectedDevices] and dumps every property of every device.
+ (NSArray<ProbeDevice *> *)devices;

/// Lists methods/properties of the controller and device classes (for debugging on new iOS versions).
+ (NSString *)classInfo;

/// Optionally registers a change handler on the controller, if the selector exists.
/// Returns a status line. `handler` is called on the main queue.
+ (NSString *)startObserving:(void (^)(void))handler;

@end

NS_ASSUME_NONNULL_END
