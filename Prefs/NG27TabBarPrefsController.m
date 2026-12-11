#import "NG27TabBarPrefsHeaders.h"
#import "../Sources/TabBarConfig.h"
#import <CoreFoundation/CoreFoundation.h>

@interface NG27TabBarPrefsController : PSListController
@end

static BOOL NG27TBPrefsReadBool(NSString *key, BOOL fallback);
static NG27TBConfig NG27TBPrefsCurrentConfig(void);
static void NG27TBPrefsPublish(NG27TBConfig config);

static BOOL NG27TBPrefsReadBool(NSString *key, BOOL fallback) {
    if (!key.length) return fallback;
    CFPropertyListRef value = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)NG27TBDomain);
    if (value) {
        id obj = CFBridgingRelease(value);
        BOOL decoded = fallback;
        if (NG27TBDecodeBoolean(obj, &decoded)) return decoded;
    }
    return fallback;
}

static NG27TBConfig NG27TBPrefsCurrentConfig(void) {
    NG27TBConfig base = NG27TBDefaultConfig();
    NG27TBConfig snapshot = NG27TBDefaultConfig();
    if (NG27TBReadSnapshotConfig(&snapshot) == NG27TBReadOK) {
        base = snapshot;
    }
    NG27TBConfig current;
    current.enabled = NG27TBPrefsReadBool(NG27TBEnabledKey, base.enabled);
    current.standaloneSearch = NG27TBPrefsReadBool(NG27TBStandaloneSearchKey, base.standaloneSearch);
    current.adaptiveWidth = NG27TBPrefsReadBool(NG27TBAdaptiveWidthKey, base.adaptiveWidth);
    return current;
}

static void NG27TBPrefsPublish(NG27TBConfig config) {
    NSError *error = nil;
    if (NG27TBWriteSnapshotConfig(config, &error)) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            (__bridge CFStringRef)NG27TBChanged,
            NULL,
            NULL,
            true
        );
    }
}

@implementation NG27TabBarPrefsController

- (NSArray *)specifiers {
    NSMutableArray *specifiers = [self valueForKey:@"_specifiers"];
    if (!specifiers) {
        specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
        [self setValue:specifiers forKey:@"_specifiers"];
    }
    return specifiers;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    NG27TBPrefsPublish(NG27TBPrefsCurrentConfig());
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key.length) return [specifier propertyForKey:@"default"] ?: @NO;
    NG27TBConfig current = NG27TBPrefsCurrentConfig();
    if ([key isEqualToString:NG27TBEnabledKey]) return @(current.enabled);
    if ([key isEqualToString:NG27TBStandaloneSearchKey]) return @(current.standaloneSearch);
    if ([key isEqualToString:NG27TBAdaptiveWidthKey]) return @(current.adaptiveWidth);
    return [specifier propertyForKey:@"default"] ?: @NO;
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key.length || !value) return;
    BOOL boolValue = NO;
    if (!NG27TBDecodeBoolean(value, &boolValue)) return;

    CFStringRef domain = (__bridge CFStringRef)NG27TBDomain;
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)@(boolValue), domain);
    CFPreferencesAppSynchronize(domain);

    NG27TBConfig current = NG27TBPrefsCurrentConfig();
    if ([key isEqualToString:NG27TBEnabledKey]) current.enabled = boolValue;
    else if ([key isEqualToString:NG27TBStandaloneSearchKey]) current.standaloneSearch = boolValue;
    else if ([key isEqualToString:NG27TBAdaptiveWidthKey]) current.adaptiveWidth = boolValue;
    NG27TBPrefsPublish(current);
}

@end
