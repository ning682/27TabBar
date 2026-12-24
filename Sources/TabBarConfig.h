#pragma once
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *const NG27TBConfigurationPath = @"/var/mobile/Library/Accessibility/com.ning.27tabbar.plist";
static NSString *const NG27TBDomain = @"com.ning.27tabbar";
static NSString *const NG27TBChanged = @"com.ning.27tabbar/changed";
static NSString *const NG27TBEnabledKey = @"TabBarEnabled";
static NSString *const NG27TBStandaloneSearchKey = @"TabBarStandaloneSearchEnabled";
static NSString *const NG27TBAdaptiveWidthKey = @"TabBarAdaptiveWidthEnabled";
static NSString *const NG27TBMaterialModeKey = @"TabBarMaterialMode";
static NSString *const NG27TBAppearanceModeKey = @"TabBarAppearanceMode";
static NSString *const NG27TBFingerGlowKey = @"TabBarFingerGlowEnabled";

typedef struct {
    BOOL enabled;
    BOOL standaloneSearch;
    BOOL adaptiveWidth;
    NSInteger materialMode;    // 0 = Regular, 1 = Clear
    NSInteger appearanceMode;  // 0 = Auto, 1 = Light, 2 = Dark
    BOOL fingerGlow;
} NG27TBConfig;

typedef NS_ENUM(NSInteger, NG27TBReadResult) {
    NG27TBReadOK = 0,
    NG27TBReadMissing = 1,
    NG27TBReadUnavailable = 2,
};

static inline NG27TBConfig NG27TBDefaultConfig(void) {
    NG27TBConfig config = {YES, NO, NO, 0, 0, YES};
    return config;
}

static inline BOOL NG27TBFail(NSError **error, NSInteger code, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"com.ning.27tabbar.config"
        code:code userInfo:@{NSLocalizedDescriptionKey: message}];
    return NO;
}

static inline BOOL NG27TBDecodeBoolean(id value, BOOL *outValue) {
    if (![value isKindOfClass:NSNumber.class]) return NO;
    double number = [value doubleValue];
    if (!isfinite(number) || (number != 0.0 && number != 1.0)) return NO;
    if (outValue) *outValue = (number == 1.0);
    return YES;
}

static inline BOOL NG27TBDecodeIntegerRange(id value, NSInteger minVal, NSInteger maxVal, NSInteger *outValue) {
    if (![value isKindOfClass:NSNumber.class]) return NO;
    double number = [value doubleValue];
    if (!isfinite(number)) return NO;
    NSInteger iv = (NSInteger)llround(number);
    if ((double)iv != number || iv < minVal || iv > maxVal) return NO;
    if (outValue) *outValue = iv;
    return YES;
}

static inline BOOL NG27TBTrustedOwner(uid_t owner) {
    return owner == 0 || owner == 501 || owner == geteuid();
}

static inline BOOL NG27TBDecodeSnapshotConfig(NSData *data, NG27TBConfig *outConfig) {
    if (!data.length || data.length > 4096) return NO;
    id envelope = [NSPropertyListSerialization propertyListWithData:data
        options:NSPropertyListImmutable format:NULL error:NULL];
    if (![envelope isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *dict = (NSDictionary *)envelope;
    NSUInteger count = dict.count;
    if (count < 2 || count > 7) return NO;
    for (id key in dict) {
        if (![key isKindOfClass:NSString.class]) return NO;
        NSString *name = (NSString *)key;
        if (![name isEqualToString:@"Schema"] &&
            ![name isEqualToString:NG27TBEnabledKey] &&
            ![name isEqualToString:NG27TBStandaloneSearchKey] &&
            ![name isEqualToString:NG27TBAdaptiveWidthKey] &&
            ![name isEqualToString:NG27TBMaterialModeKey] &&
            ![name isEqualToString:NG27TBAppearanceModeKey] &&
            ![name isEqualToString:NG27TBFingerGlowKey]) {
            return NO;
        }
    }
    id schema = dict[@"Schema"];
    if (![schema isKindOfClass:NSNumber.class] ||
        CFGetTypeID((__bridge CFTypeRef)schema) == CFBooleanGetTypeID() ||
        [schema doubleValue] != 1.0) return NO;
    NG27TBConfig parsed = NG27TBDefaultConfig();
    if (!NG27TBDecodeBoolean(dict[NG27TBEnabledKey], &parsed.enabled)) return NO;
    id standalone = dict[NG27TBStandaloneSearchKey];
    if (standalone && !NG27TBDecodeBoolean(standalone, &parsed.standaloneSearch)) return NO;
    id adaptive = dict[NG27TBAdaptiveWidthKey];
    if (adaptive && !NG27TBDecodeBoolean(adaptive, &parsed.adaptiveWidth)) return NO;
    id material = dict[NG27TBMaterialModeKey];
    if (material && !NG27TBDecodeIntegerRange(material, 0, 1, &parsed.materialMode)) return NO;
    id appearance = dict[NG27TBAppearanceModeKey];
    if (appearance && !NG27TBDecodeIntegerRange(appearance, 0, 2, &parsed.appearanceMode)) return NO;
    id glow = dict[NG27TBFingerGlowKey];
    if (glow && !NG27TBDecodeBoolean(glow, &parsed.fingerGlow)) return NO;
    if (outConfig) *outConfig = parsed;
    return YES;
}

static inline NG27TBReadResult NG27TBReadSnapshotConfig(NG27TBConfig *outConfig) {
    if (outConfig) *outConfig = NG27TBDefaultConfig();
    int fd = open(NG27TBConfigurationPath.fileSystemRepresentation,
                  O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return errno == ENOENT ? NG27TBReadMissing : NG27TBReadUnavailable;
    struct stat status;
    BOOL safe = fstat(fd, &status) == 0 && S_ISREG(status.st_mode) &&
        status.st_nlink <= 1 && NG27TBTrustedOwner(status.st_uid) &&
        !(status.st_mode & 0022) && status.st_size > 0 && status.st_size <= 4096;
    unsigned char bytes[4097];
    size_t length = 0;
    while (safe && length < sizeof(bytes)) {
        ssize_t count = read(fd, bytes + length, sizeof(bytes) - length);
        if (count < 0 && errno == EINTR) continue;
        if (count < 0) { safe = NO; break; }
        if (count == 0) break;
        length += (size_t)count;
    }
    close(fd);
    if (!safe || !length || length > 4096) return NG27TBReadUnavailable;
    NG27TBConfig parsed = NG27TBDefaultConfig();
    if (!NG27TBDecodeSnapshotConfig([NSData dataWithBytes:bytes length:length], &parsed)) {
        return NG27TBReadUnavailable;
    }
    if (outConfig) *outConfig = parsed;
    return NG27TBReadOK;
}

static inline NSString *NG27TBImageRoot(const void *anchor) {
    Dl_info image = {0};
    if (!dladdr(anchor, &image) || !image.dli_fname) return nil;
    char resolved[PATH_MAX] = {0};
    NSString *path = [NSString stringWithUTF8String:
        realpath(image.dli_fname, resolved) ?: image.dli_fname];
    for (NSString *marker in @[@"/Library/MobileSubstrate/DynamicLibraries/",
            @"/usr/lib/TweakInject/", @"/Library/PreferenceBundles/"]) {
        NSRange range = [path rangeOfString:marker options:NSBackwardsSearch];
        if (range.location != NSNotFound) return [path substringToIndex:range.location];
    }
    return nil;
}

static inline int NG27TBAcquireReadAccess(void) {
    typedef int (*ApplyProfile)(const char *);
    static ApplyProfile apply;
    static void *handle;
    @synchronized (NSBundle.class) {
        if (!apply) apply = (ApplyProfile)dlsym(RTLD_DEFAULT, "libSandy_applyProfile");
        if (!apply) {
            NSString *root = NG27TBImageRoot((const void *)&NG27TBAcquireReadAccess);
            if (!handle && root) {
                NSString *library = [root stringByAppendingString:@"/usr/lib/libsandy.dylib"];
                handle = dlopen(library.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
            }
            if (!handle) handle = dlopen("/usr/lib/libsandy.dylib", RTLD_NOW | RTLD_LOCAL);
            if (handle) apply = (ApplyProfile)dlsym(handle, "libSandy_applyProfile");
        }
        return apply ? apply("27TabBar_ReadConfig") : -1;
    }
}

static inline BOOL NG27TBWriteSnapshotConfig(NG27TBConfig config, NSError **error) {
    NSString *parent = NG27TBConfigurationPath.stringByDeletingLastPathComponent;
    NSString *leaf = NG27TBConfigurationPath.lastPathComponent;
    if (mkdir(parent.fileSystemRepresentation, 0755) != 0 && errno != EEXIST)
        return NG27TBFail(error, errno, @"cannot-create-snapshot-directory");
    int directory = open(parent.fileSystemRepresentation,
                         O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    if (directory < 0) return NG27TBFail(error, errno, @"unsafe-or-unavailable-snapshot-directory");
    struct stat status;
    if (fstat(directory, &status) != 0 || !S_ISDIR(status.st_mode) ||
        !NG27TBTrustedOwner(status.st_uid) || (status.st_mode & 0022)) {
        close(directory);
        return NG27TBFail(error, 1, @"unsafe-snapshot-directory");
    }
    int existing = fstatat(directory, leaf.fileSystemRepresentation, &status, AT_SYMLINK_NOFOLLOW);
    if ((existing != 0 && errno != ENOENT) ||
        (existing == 0 && (!S_ISREG(status.st_mode) || status.st_nlink != 1 ||
                          !NG27TBTrustedOwner(status.st_uid)))) {
        close(directory);
        return NG27TBFail(error, 2, @"unsafe-snapshot-target");
    }
    NSDictionary *payload = @{
        @"Schema": @1,
        NG27TBEnabledKey: @(config.enabled),
        NG27TBStandaloneSearchKey: @(config.standaloneSearch),
        NG27TBAdaptiveWidthKey: @(config.adaptiveWidth),
        NG27TBMaterialModeKey: @(config.materialMode),
        NG27TBAppearanceModeKey: @(config.appearanceMode),
        NG27TBFingerGlowKey: @(config.fingerGlow),
    };
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:payload
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    if (!data) { close(directory); return NO; }
    NSString *temporary = [NSString stringWithFormat:@".%@.%@.tmp", leaf, NSUUID.UUID.UUIDString];
    int fd = openat(directory, temporary.fileSystemRepresentation,
                    O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) {
        int failure = errno;
        close(directory);
        return NG27TBFail(error, failure, @"cannot-create-snapshot-temporary");
    }
    int failure = 0;
    const unsigned char *bytes = data.bytes;
    size_t offset = 0;
    while (offset < data.length) {
        ssize_t count = write(fd, bytes + offset, data.length - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) { failure = count < 0 ? errno : EIO; break; }
        offset += (size_t)count;
    }
    if (!failure && fchmod(fd, 0644) != 0) failure = errno;
    if (!failure && fsync(fd) != 0) failure = errno;
    if (close(fd) != 0 && !failure) failure = errno;
    if (!failure && renameat(directory, temporary.fileSystemRepresentation,
                             directory, leaf.fileSystemRepresentation) != 0) failure = errno;
    if (failure) {
        unlinkat(directory, temporary.fileSystemRepresentation, 0);
        close(directory);
        return NG27TBFail(error, failure, @"cannot-commit-snapshot");
    }
    (void)fsync(directory);
    close(directory);
    return YES;
}
