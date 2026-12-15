#import "BatteryProbe.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>

static NSString *const kFrameworkPath =
    @"/System/Library/PrivateFrameworks/BatteryCenter.framework/BatteryCenter";
static NSString *const kBTManagerPath =
    @"/System/Library/PrivateFrameworks/BluetoothManager.framework/BluetoothManager";

@implementation ProbeDevice
@end

#pragma mark - Observer

/// Registered with -addBatteryDeviceObserver:queue:. Answers YES to any device/battery related
/// selector and logs every call, so we learn the real callback names on this iOS version.
@interface ProbeObserver : NSObject
@property (nonatomic, copy) void (^handler)(void);
@property (nonatomic, strong) NSMutableArray<NSString *> *calls;
@property (atomic, strong) NSArray *latestDevices;   // last array received in a callback
@end

static Protocol *ObserverProtocol(void) {
    return objc_getProtocol("BCBatteryDeviceObserving");
}

@implementation ProbeObserver

- (instancetype)init {
    if ((self = [super init])) _calls = [NSMutableArray array];
    return self;
}

static BOOL LooksRelevant(SEL sel) {
    NSString *n = NSStringFromSelector(sel).lowercaseString;
    return [n containsString:@"device"] || [n containsString:@"batter"] || [n containsString:@"power"];
}

- (BOOL)respondsToSelector:(SEL)sel {
    return [super respondsToSelector:sel] || LooksRelevant(sel);
}

- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel {
    NSMethodSignature *sig = [super methodSignatureForSelector:sel];
    if (sig) return sig;
    Protocol *proto = ObserverProtocol();
    if (proto) {
        for (int req = 0; req < 2; req++) {
            struct objc_method_description d = protocol_getMethodDescription(proto, sel, req == 0, YES);
            if (d.types) return [NSMethodSignature signatureWithObjCTypes:d.types];
        }
    }
    NSUInteger args = [[NSStringFromSelector(sel) componentsSeparatedByString:@":"] count] - 1;
    NSMutableString *types = [NSMutableString stringWithString:@"v@:"];
    for (NSUInteger i = 0; i < args; i++) [types appendString:@"@"];
    return [NSMethodSignature signatureWithObjCTypes:types.UTF8String];
}

- (void)forwardInvocation:(NSInvocation *)inv {
    NSString *argInfo = @"";
    NSMethodSignature *sig = inv.methodSignature;
    if (sig.numberOfArguments > 2 && [sig getArgumentTypeAtIndex:2][0] == '@') {
        __unsafe_unretained id arg = nil;
        [inv getArgument:&arg atIndex:2];
        if ([arg isKindOfClass:[NSArray class]]) {
            self.latestDevices = [(NSArray *)arg copy];
            argInfo = [NSString stringWithFormat:@" · NSArray count=%lu", (unsigned long)[(NSArray *)arg count]];
        } else {
            argInfo = [NSString stringWithFormat:@" · arg %@", arg ? NSStringFromClass([arg class]) : @"nil"];
        }
    }
    NSString *entry = [NSString stringWithFormat:@"%@ called %@%@",
                       [NSDateFormatter localizedStringFromDate:[NSDate date]
                                                      dateStyle:NSDateFormatterNoStyle
                                                      timeStyle:NSDateFormatterMediumStyle],
                       NSStringFromSelector(inv.selector), argInfo];
    @synchronized (self) {
        [self.calls addObject:entry];
        if (self.calls.count > 30) [self.calls removeObjectAtIndex:0];
    }
    void (^h)(void) = self.handler;
    if (h) dispatch_async(dispatch_get_main_queue(), h);
}

@end

static id gController;
static NSString *gControllerSource = @"none";
static ProbeObserver *gObserver;
static NSString *gDeviceSource = @"not read yet";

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
    void *bt = dlopen(kBTManagerPath.fileSystemRepresentation, RTLD_NOW);
    NSString *btInfo = bt ? [NSString stringWithFormat:@"BluetoothManager dlopen OK, class %@",
                             NSClassFromString(@"BluetoothManager") ? @"found" : @"MISSING"]
                          : @"BluetoothManager dlopen FAILED";
    return [NSString stringWithFormat:@"dlopen OK · BCBatteryDeviceController: %@ · BCBatteryDevice: %@ · %@",
            ctrl ? @"found" : @"MISSING", dev ? @"found" : @"MISSING", btInfo];
}

+ (nullable id)controller {
    if (gController) return gController;
    Class ctrl = NSClassFromString(@"BCBatteryDeviceController");
    if (!ctrl) return nil;
    SEL shared = NSSelectorFromString(@"sharedInstance");
    if ([ctrl respondsToSelector:shared]) {
        gController = ((id (*)(id, SEL))objc_msgSend)(ctrl, shared);
        gControllerSource = @"+sharedInstance";
    } else {
        gController = [[ctrl alloc] init];
        gControllerSource = @"-init";
    }
    return gController;
}

#pragma mark - Reading

+ (NSArray *)rawDevices {
    id controller = [self controller];
    if (!controller) return @[];
    SEL sel = NSSelectorFromString(@"connectedDevices");
    if (![controller respondsToSelector:sel]) return @[];
    id result = ((id (*)(id, SEL))objc_msgSend)(controller, sel);
    NSArray *fromController = [result isKindOfClass:[NSArray class]] ? result : @[];
    if (fromController.count > 0) { gDeviceSource = @"controller.connectedDevices"; return fromController; }
    NSArray *fromCallback = gObserver.latestDevices;
    if (fromCallback.count > 0) { gDeviceSource = @"connectedDevicesDidChange: argument"; return fromCallback; }
    gDeviceSource = @"none (both empty)";
    return @[];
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

/// Reads BluetoothManager.framework: connected/paired devices and every zero-argument
/// battery/case related getter on them.
static ProbeDevice *BluetoothManagerReport(void) {
    ProbeDevice *pd = [ProbeDevice new];
    pd.title = @"[BluetoothManager]";
    pd.percent = -1;
    NSMutableArray<NSString *> *l = [NSMutableArray array];
    Class bmCls = NSClassFromString(@"BluetoothManager");
    SEL shared = NSSelectorFromString(@"sharedInstance");
    if (!bmCls || ![bmCls respondsToSelector:shared]) {
        [l addObject:@"BluetoothManager class or +sharedInstance missing"];
        pd.lines = l;
        return pd;
    }
    // The manager attaches to bluetoothd asynchronously on its shared-instance queue.
    static BOOL queueSet = NO;
    SEL setQueue = NSSelectorFromString(@"setSharedInstanceQueue:");
    if (!queueSet && [bmCls respondsToSelector:setQueue]) {
        ((void (*)(id, SEL, id))objc_msgSend)(bmCls, setQueue, dispatch_get_main_queue());
        queueSet = YES;
    }
    [l addObject:[NSString stringWithFormat:@"sharedInstanceQueue set: %@", queueSet ? @"yes" : @"no (selector missing)"]];
    id bm = ((id (*)(id, SEL))objc_msgSend)(bmCls, shared);
    [l addObject:[NSString stringWithFormat:@"sharedInstance = %@", bm ? NSStringFromClass([bm class]) : @"nil"]];
    SEL lastErr = NSSelectorFromString(@"lastInitError");
    if ([bmCls respondsToSelector:lastErr]) {
        id err = ((id (*)(id, SEL))objc_msgSend)(bmCls, lastErr);
        [l addObject:[NSString stringWithFormat:@"lastInitError = %@", Describe(err)]];
    }
    if (!bm) { pd.lines = l; return pd; }

    for (NSString *k in @[@"available", @"enabled", @"powered", @"connected", @"bluetoothState", @"powerState"]) {
        if ([bm respondsToSelector:NSSelectorFromString(k)]) {
            [l addObject:[NSString stringWithFormat:@"%@ = %@", k, Describe(SafeValue(bm, k))]];
        }
    }

    NSMutableArray *all = [NSMutableArray array];
    for (NSString *k in @[@"connectedDevices", @"pairedDevices"]) {
        if (![bm respondsToSelector:NSSelectorFromString(k)]) {
            [l addObject:[k stringByAppendingString:@": no such method"]];
            continue;
        }
        id arr = SafeValue(bm, k);
        if ([arr isKindOfClass:[NSArray class]]) {
            [l addObject:[NSString stringWithFormat:@"%@ count=%lu", k, (unsigned long)[(NSArray *)arr count]]];
            for (id d in (NSArray *)arr) {
                if (![all containsObject:d]) [all addObject:d];
            }
        } else {
            [l addObject:[NSString stringWithFormat:@"%@ -> %@", k, Describe(arr)]];
        }
    }

    for (id d in all) {
        [l addObject:[NSString stringWithFormat:@"-- %@ (%@) %@", Describe(SafeValue(d, @"name")),
                      Describe(SafeValue(d, @"address")), NSStringFromClass([d class])]];
        unsigned int count = 0;
        Method *ms = class_copyMethodList([d class], &count);
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (unsigned int i = 0; i < count; i++) {
            NSString *n = NSStringFromSelector(method_getName(ms[i]));
            if ([n containsString:@":"]) continue;
            NSString *lc = n.lowercaseString;
            if (!([lc containsString:@"batter"] || [lc containsString:@"case"] || [lc isEqualToString:@"connected"]
                  || [lc isEqualToString:@"isgenuineairpods"] || [lc isEqualToString:@"productname"])) continue;
            char rt[64] = {0};
            method_getReturnType(ms[i], rt, sizeof rt);
            if (rt[0] == 0 || strchr("cCBiIsSlLqQfd@", rt[0]) == NULL) continue;
            [names addObject:n];
        }
        free(ms);
        [names sortUsingSelector:@selector(compare:)];
        for (NSString *n in names) {
            [l addObject:[NSString stringWithFormat:@"   %@ = %@", n, Describe(SafeValue(d, n))]];
        }
    }
    pd.lines = l;
    return pd;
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

    // Second entry point: +[BCBatteryDeviceController _sharedPowerSourceController].
    Class ctrlCls = NSClassFromString(@"BCBatteryDeviceController");
    SEL pscSel = NSSelectorFromString(@"_sharedPowerSourceController");
    if (ctrlCls && [ctrlCls respondsToSelector:pscSel]) {
        ProbeDevice *psc = [ProbeDevice new];
        psc.title = @"[_sharedPowerSourceController]";
        psc.percent = -1;
        NSMutableArray<NSString *> *l = [NSMutableArray array];
        id pc = ((id (*)(id, SEL))objc_msgSend)(ctrlCls, pscSel);
        [l addObject:[NSString stringWithFormat:@"returned %@%@", pc ? NSStringFromClass([pc class]) : @"nil",
                      pc == gController ? @" (same as -init controller)" : @""]];
        SEL cd = NSSelectorFromString(@"connectedDevices");
        if (pc && [pc respondsToSelector:cd]) {
            id arr = ((id (*)(id, SEL))objc_msgSend)(pc, cd);
            if ([arr isKindOfClass:[NSArray class]]) {
                [l addObject:[NSString stringWithFormat:@"connectedDevices count=%lu", (unsigned long)[(NSArray *)arr count]]];
                for (id d in (NSArray *)arr) {
                    [l addObject:[NSString stringWithFormat:@"%@ · %@%% · charging=%@ · %@",
                                  Describe(SafeValue(d, @"name")), Describe(SafeValue(d, @"percentCharge")),
                                  Describe(SafeValue(d, @"charging")), NSStringFromClass([d class])]];
                }
            } else {
                [l addObject:[NSString stringWithFormat:@"connectedDevices -> %@", Describe(arr)]];
            }
        } else {
            [l addObject:@"does not respond to connectedDevices"];
        }
        psc.lines = l;
        [out addObject:psc];
    }

    [out addObject:BluetoothManagerReport()];

    // Observer call log is shown as a pseudo-device so it lands in the UI and the report.
    if (gObserver) {
        ProbeDevice *log = [ProbeDevice new];
        log.title = @"[observer log]";
        log.percent = -1;
        @synchronized (gObserver) {
            NSMutableArray *l = [NSMutableArray arrayWithObject:[@"device source: " stringByAppendingString:gDeviceSource]];
            [l addObjectsFromArray:gObserver.calls.count ? gObserver.calls : @[@"no callbacks yet"]];
            log.lines = l;
        }
        [out addObject:log];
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
    for (NSString *className in @[@"BCBatteryDeviceController", @"BCBatteryDevice", @"BluetoothManager", @"BluetoothDevice"]) {
        Class cls = NSClassFromString(className);
        if (!cls) { [s appendFormat:@"%@: MISSING\n\n", className]; continue; }
        [s appendFormat:@"%@ : %@\n", className, NSStringFromClass(class_getSuperclass(cls))];
        AppendMethods(s, cls, YES);
        AppendMethods(s, cls, NO);
        [s appendString:@"\n"];
    }

    // Protocols from BatteryCenter (reveals the observer callback names).
    unsigned int pcount = 0;
    Protocol * __unsafe_unretained *protos = objc_copyProtocolList(&pcount);
    NSMutableArray<NSString *> *pnames = [NSMutableArray array];
    for (unsigned int i = 0; i < pcount; i++) {
        NSString *pn = NSStringFromProtocol(protos[i]);
        if ([pn hasPrefix:@"BC"]) [pnames addObject:pn];
    }
    [pnames sortUsingSelector:@selector(compare:)];
    for (NSString *pn in pnames) {
        Protocol *p = NSProtocolFromString(pn);
        [s appendFormat:@"@protocol %@\n", pn];
        for (int req = 0; req < 2; req++) {
            unsigned int mcount = 0;
            struct objc_method_description *ms = protocol_copyMethodDescriptionList(p, req == 0, YES, &mcount);
            for (unsigned int j = 0; j < mcount; j++) {
                [s appendFormat:@"  %@ %@ %s\n", req == 0 ? @"required" : @"optional",
                 NSStringFromSelector(ms[j].name), ms[j].types];
            }
            free(ms);
        }
    }
    free(protos);
    return s;
}

#pragma mark - Observing

+ (NSString *)startObserving:(void (^)(void))handler {
    id controller = [self controller];
    if (!controller) return @"observer: BCBatteryDeviceController class missing";

    Protocol *proto = ObserverProtocol();
    if (proto) class_addProtocol([ProbeObserver class], proto);
    gObserver = [ProbeObserver new];
    gObserver.handler = handler;

    NSString *protoInfo = proto ? @"protocol BCBatteryDeviceObserving found" : @"protocol BCBatteryDeviceObserving not found";
    SEL sel = NSSelectorFromString(@"addBatteryDeviceObserver:queue:");
    if ([controller respondsToSelector:sel]) {
        ((void (*)(id, SEL, id, id))objc_msgSend)(controller, sel, gObserver, dispatch_get_main_queue());

        // Also observe the power-source controller, if it is a different object.
        NSString *pscInfo = @"psc: n/a";
        SEL pscSel = NSSelectorFromString(@"_sharedPowerSourceController");
        Class ctrlCls = NSClassFromString(@"BCBatteryDeviceController");
        if ([ctrlCls respondsToSelector:pscSel]) {
            id pc = ((id (*)(id, SEL))objc_msgSend)(ctrlCls, pscSel);
            if (pc && pc != controller && [pc respondsToSelector:sel]) {
                ((void (*)(id, SEL, id, id))objc_msgSend)(pc, sel, gObserver, dispatch_get_main_queue());
                pscInfo = @"psc: observer registered";
            } else {
                pscInfo = pc ? @"psc: same object or no observer API" : @"psc: nil";
            }
        }
        return [NSString stringWithFormat:@"controller via %@ · addBatteryDeviceObserver:queue: registered · %@ · %@",
                gControllerSource, protoInfo, pscInfo];
    }
    return [NSString stringWithFormat:@"controller via %@ · addBatteryDeviceObserver:queue: missing · %@",
            gControllerSource, protoInfo];
}

@end
