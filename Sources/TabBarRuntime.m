#import "TabBarRuntime.h"
#import "Host.h"
#import "TabBarConfig.h"
#import <CoreFoundation/CoreFoundation.h>
#import <dispatch/dispatch.h>
#import <stdatomic.h>
#import <stdbool.h>

@interface NGSystemTabsBridge : NSObject
+ (void)update:(UITabBar *)bar;
+ (void)detachAll;
+ (void)refreshVisible;
@end

static atomic_bool NG27TBEligible = ATOMIC_VAR_INIT(false);
static atomic_bool NG27TBHasResolvedConfig = ATOMIC_VAR_INIT(false);
static atomic_bool NG27TBEnabled = ATOMIC_VAR_INIT(true);
static atomic_bool NG27TBStandaloneSearch = ATOMIC_VAR_INIT(false);
static atomic_bool NG27TBAdaptiveWidth = ATOMIC_VAR_INIT(false);
static atomic_int NG27TBMaterial = ATOMIC_VAR_INIT(0);
static atomic_int NG27TBAppearance = ATOMIC_VAR_INIT(0);
static atomic_bool NG27TBFingerGlow = ATOMIC_VAR_INIT(true);
static BOOL NG27TBNeedsCaptureReconcile;

static void NG27TBRestoreOwnedUI(void);
static NG27TBReadResult NG27TBLoadConfig(NG27TBConfig *outConfig);
static BOOL NG27TBAllowsMainApplication(void);
static void NG27TBPreferencesChanged(CFNotificationCenterRef center, void *observer,
                                     CFStringRef name, const void *object, CFDictionaryRef userInfo);
static void NG27TBInitialize(void);

static void NG27TBRestoreOwnedUI(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ NG27TBRestoreOwnedUI(); });
        return;
    }
    if (NGSystemTabIsCapturing()) {
        NG27TBNeedsCaptureReconcile = YES;
        return;
    }
    [NGSystemTabsBridge detachAll];
}

BOOL NG27TBIsEnabled(void) {
    return atomic_load_explicit(&NG27TBEnabled, memory_order_relaxed) &&
           atomic_load_explicit(&NG27TBEligible, memory_order_relaxed);
}

BOOL NG27TBStandaloneSearchEnabled(void) {
    return NG27TBIsEnabled() &&
           atomic_load_explicit(&NG27TBStandaloneSearch, memory_order_relaxed);
}

BOOL NG27TBAdaptiveWidthEnabled(void) {
    return NG27TBIsEnabled() &&
           atomic_load_explicit(&NG27TBAdaptiveWidth, memory_order_relaxed);
}

NSInteger NG27TBMaterialMode(void) {
    return (NSInteger)atomic_load_explicit(&NG27TBMaterial, memory_order_relaxed);
}

NSInteger NG27TBAppearanceMode(void) {
    return (NSInteger)atomic_load_explicit(&NG27TBAppearance, memory_order_relaxed);
}

BOOL NG27TBFingerGlowEnabled(void) {
    return atomic_load_explicit(&NG27TBFingerGlow, memory_order_relaxed);
}

static NG27TBReadResult NG27TBLoadConfig(NG27TBConfig *outConfig) {
    NG27TBConfig config = NG27TBDefaultConfig();
    (void)NG27TBAcquireReadAccess();
    NG27TBReadResult result = NG27TBReadSnapshotConfig(&config);
    if (outConfig) *outConfig = config;
    return result;
}

static BOOL NG27TBAllowsMainApplication(void) {
    if (@available(iOS 16.0, *)) {
        NSBundle *bundle = NSBundle.mainBundle;
        NSString *identifier = bundle.bundleIdentifier;
        NSString *path = bundle.bundlePath.lowercaseString;
        if (!identifier.length || ![path.pathExtension isEqualToString:@"app"] ||
            [path containsString:@".appex/"] ||
            [bundle.infoDictionary[@"NSExtension"] isKindOfClass:NSDictionary.class] ||
            [identifier isEqualToString:@"com.apple.springboard"] ||
            [NSProcessInfo.processInfo.processName isEqualToString:@"SpringBoard"]) return NO;
        NSString *executable = bundle.executableURL.lastPathComponent;
        if (!executable.length || ![executable isEqualToString:NSProcessInfo.processInfo.processName]) return NO;
        for (NSString *keyboard in @[@"com.tencent.wetype", @"com.sogou.sogouinput",
                @"com.baidu.inputMethod", @"com.baidu.inputMethodiPhone",
                @"com.iflytek.inputime", @"com.touchtype.swiftkey",
                @"com.google.ios.inputmethod", @"com.apple.Keyboard",
                @"com.apple.keyboard", @"com.apple.UIKit.KeyboardManagement"]) {
            if ([identifier isEqualToString:keyboard] ||
                [identifier hasPrefix:[keyboard stringByAppendingString:@"."]]) return NO;
        }
        return YES;
    }
    return NO;
}

void NG27TBReloadPreferences(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ NG27TBReloadPreferences(); });
        return;
    }
    if (!atomic_load(&NG27TBEligible)) return;
    NG27TBConfig config = NG27TBDefaultConfig();
    NG27TBReadResult result = NG27TBLoadConfig(&config);
    if (result == NG27TBReadUnavailable) return;
    BOOL wasResolved = atomic_exchange(&NG27TBHasResolvedConfig, true);
    BOOL previousEnabled = atomic_exchange(&NG27TBEnabled, config.enabled);
    BOOL previousSearch = atomic_exchange(&NG27TBStandaloneSearch, config.standaloneSearch);
    BOOL previousAdaptive = atomic_exchange(&NG27TBAdaptiveWidth, config.adaptiveWidth);
    int previousMaterial = atomic_exchange(&NG27TBMaterial, (int)config.materialMode);
    int previousAppearance = atomic_exchange(&NG27TBAppearance, (int)config.appearanceMode);
    BOOL previousGlow = atomic_exchange(&NG27TBFingerGlow, config.fingerGlow);
    if (NGSystemTabIsCapturing()) { NG27TBDeferUntilCaptureEnds(); return; }
    NG27TBNeedsCaptureReconcile = NO;
    if (wasResolved && previousEnabled == config.enabled &&
        previousSearch == config.standaloneSearch &&
        previousAdaptive == config.adaptiveWidth &&
        previousMaterial == (int)config.materialMode &&
        previousAppearance == (int)config.appearanceMode &&
        previousGlow == config.fingerGlow) return;
    if (!config.enabled) { NG27TBRestoreOwnedUI(); return; }
    NG27TBInstallHostHooks();
    [NGSystemTabsBridge refreshVisible];
}

void NG27TBDeferUntilCaptureEnds(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ NG27TBDeferUntilCaptureEnds(); });
        return;
    }
    NG27TBNeedsCaptureReconcile = YES;
    if (!NGSystemTabIsCapturing()) NG27TBReconcileAfterCapture();
}

void NG27TBReconcileAfterCapture(void) {
    if (!NSThread.isMainThread || NGSystemTabIsCapturing() || !NG27TBNeedsCaptureReconcile) return;
    NG27TBNeedsCaptureReconcile = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!NG27TBIsEnabled()) NG27TBRestoreOwnedUI();
        else [NGSystemTabsBridge refreshVisible];
    });
}

static void NG27TBPreferencesChanged(__unused CFNotificationCenterRef center, __unused void *observer,
                                     __unused CFStringRef name, __unused const void *object,
                                     __unused CFDictionaryRef userInfo) {
    NG27TBReloadPreferences();
}

__attribute__((constructor)) static void NG27TBInitialize(void) {
    @autoreleasepool {
        if (!NG27TBAllowsMainApplication()) return;
        atomic_store(&NG27TBEligible, true);
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
            NG27TBPreferencesChanged, (__bridge CFStringRef)NG27TBChanged, NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        NG27TBConfig config = NG27TBDefaultConfig();
        NG27TBReadResult result = NG27TBLoadConfig(&config);
        if (result == NG27TBReadOK || result == NG27TBReadMissing) {
            atomic_store(&NG27TBHasResolvedConfig, true);
            atomic_store(&NG27TBEnabled, config.enabled);
            atomic_store(&NG27TBStandaloneSearch, config.standaloneSearch);
            atomic_store(&NG27TBAdaptiveWidth, config.adaptiveWidth);
            atomic_store(&NG27TBMaterial, (int)config.materialMode);
            atomic_store(&NG27TBAppearance, (int)config.appearanceMode);
            atomic_store(&NG27TBFingerGlow, config.fingerGlow);
        }
        if (NSThread.isMainThread) NG27TBInstallHostHooks();
        else dispatch_async(dispatch_get_main_queue(), ^{ NG27TBInstallHostHooks(); });
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!atomic_load(&NG27TBHasResolvedConfig)) {
                NG27TBReloadPreferences();
                for (NSNumber *delay in @[@0.5, @2.0, @5.0]) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                        if (!atomic_load(&NG27TBHasResolvedConfig)) NG27TBReloadPreferences();
                    });
                }
            } else if (NG27TBIsEnabled()) {
                [NGSystemTabsBridge refreshVisible];
            }
        });
    }
}
