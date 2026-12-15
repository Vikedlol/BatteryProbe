#import "BatteryProbe.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>

static NSString *const kFrameworkPath =
    @"/System/Library/PrivateFrameworks/BatteryCenter.framework/BatteryCenter";

@implementation ProbeDevice
@end

@implementation BatteryProbe

#pragma mark - Loading

+ (NSString *)loadFramework {
    void *handle = dlopen(kFrameworkPath.fileSystemRepresentation, RTLD_NOW);
    if (!handle) {
        const char *err = dlerror();
        return [NSString stringWithFormat:@"dlopen FAILED: %s", err ? err : "unknown error"];
    }
    Class ctrl = NSClassFromString(@"BCBatteryDeviceController");
    Class dev = NSClassFromString(@"BCBatteryDevice");
    return [NSString stringWithFormat:@"dlopen OK · BCBatteryDeviceController: %@ · BCBatteryDevice: %@",
            ctrl ? @"found" : @"MISSING", dev ? @"found" : @"MISSING"];
}

+ (nullable id)controller {
    Class ctrl = NSClassFromString(@"BCBatteryDeviceController");
    if (!ctrl) return nil;
    SEL shared = NSSelectorFromString(@"sharedInstance");
    if (![ctrl respondsToSelector:shared]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(ctrl, shared);
}

#pragma mark - Reading

+ (NSArray *)rawDevices {
    id controller = [self controller];
    if (!controller) return @[];
    SEL sel = NSSelectorFromString(@"connectedDevices");
    if (![controller respondsToSelector:sel]) return @[];
    id result = ((id (*)(id, SEL))objc_msgSend)(controller, sel);
    return [result isKindOfClass:[NSArray class]] ? result : @[];
}

static NSString *Describe(id value) {
    if (value == nil || value == [NSNull null]) return @"nil";
    NSString *s = [value description];
    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    if (s.length > 160) s = [[s substringToIndex:160] stringByAppendingString:@"…"];
    return s;
}

static id SafeValue(id obj, NSString *key) {
    @try {
        return [obj valueForKey:key];
    } @catch (NSException *e) {
        return [NSString stringWithFormat:@"<exception: %@>", e.name];
    }
}

+ (NSArray<ProbeDevice *> *)devices {
    NSMutableArray<ProbeDevice *> *out = [NSMutableArray array];
    for (id device in [self rawDevices]) {
        ProbeDevice *pd = [ProbeDevice new];
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        NSMutableSet<NSString *> *seen = [NSMutableSet set];

        [lines addObject:[NSString stringWithFormat:@"class = %@", NSStringFromClass([device class])]];

        for (Class cls = [device class]; cls && cls != [NSObject class]; cls = class_getSuperclass(cls)) {
            unsigned int count = 0;
            objc_property_t *props = class_copyPropertyList(cls, &count);
            for (unsigned int i = 0; i < count; i++) {
                NSString *name = [NSString stringWithUTF8String:property_getName(props[i])];
                if ([seen containsObject:name]) continue;
                if ([@[@"hash", @"superclass", @"description", @"debugDescription"] containsObject:name]) continue;
                [seen addObject:name];
                [lines addObject:[NSString stringWithFormat:@"%@ = %@", name, Describe(SafeValue(device, name))]];
            }
            free(props);
        }
        [lines sortUsingSelector:@selector(compare:)];
        pd.lines = lines;

        id name = SafeValue(device, @"name");
        pd.title = [name isKindOfClass:[NSString class]] ? name : NSStringFromClass([device class]);

        id pct = SafeValue(device, @"percentCharge");
        pd.percent = [pct respondsToSelector:@selector(integerValue)] ? [pct integerValue] : -1;

        id chg = SafeValue(device, @"charging");
        pd.charging = [chg respondsToSelector:@selector(boolValue)] ? [chg boolValue] : NO;

        [out addObject:pd];
    }
    return out;
}

#pragma mark - Debug info

static void AppendMethods(NSMutableString *s, Class cls, BOOL meta) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(meta ? object_getClass(cls) : cls, &count);
    NSMutableArray *names = [NSMutableArray array];
    for (unsigned int i = 0; i < count; i++) {
        [names addObject:NSStringFromSelector(method_getName(methods[i]))];
    }
    free(methods);
    [names sortUsingSelector:@selector(compare:)];
    for (NSString *n in names) [s appendFormat:@"  %@%@\n", meta ? @"+" : @"-", n];
}

+ (NSString *)classInfo {
    NSMutableString *s = [NSMutableString string];
    for (NSString *className in @[@"BCBatteryDeviceController", @"BCBatteryDevice"]) {
        Class cls = NSClassFromString(className);
        if (!cls) { [s appendFormat:@"%@: MISSING\n\n", className]; continue; }
        [s appendFormat:@"%@ : %@\n", className, NSStringFromClass(class_getSuperclass(cls))];
        AppendMethods(s, cls, YES);
        AppendMethods(s, cls, NO);
        [s appendString:@"\n"];
    }
    return s;
}

#pragma mark - Observing

+ (NSString *)startObserving:(void (^)(void))handler {
    id controller = [self controller];
    if (!controller) return @"observer: no controller";

    // iOS 14+: -addDeviceChangeHandler:withIdentifier:
    SEL sel = NSSelectorFromString(@"addDeviceChangeHandler:withIdentifier:");
    if ([controller respondsToSelector:sel]) {
        void (^block)(id) = ^(id devices) {
            dispatch_async(dispatch_get_main_queue(), handler);
        };
        ((void (*)(id, SEL, id, id))objc_msgSend)(controller, sel, block, @"cc.andpast.batteryprobe");
        return @"observer: addDeviceChangeHandler registered";
    }
    return @"observer: addDeviceChangeHandler not available (polling only)";
}

@end
