#import "Host.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
#import <string.h>
#import <unistd.h>

@interface NGWeChatTabsBridge : NSObject
+ (void)update:(UIView *)bar;
+ (void)detach:(UIView *)bar;
@end

@implementation NGWeChatTabEntry
@end
@implementation NGWeChatTabSnapshot
@end

BOOL NGIsWeChatProcess(void) {
    NSString *bid = NSBundle.mainBundle.bundleIdentifier;
    if ([bid hasPrefix:@"com.tencent.xin"]) return YES;
    NSString *name = NSProcessInfo.processInfo.processName.lowercaseString;
    if ([name containsString:@"wechat"]) return YES;
    NSString *exe = NSBundle.mainBundle.executablePath;
    return [exe containsString:@"/WeChat.app/"];
}

static BOOL NGWCIsClass(id obj, const char *name) {
    for (Class cls = obj ? object_getClass(obj) : Nil; cls; cls = class_getSuperclass(cls))
        if (!strcmp(class_getName(cls), name)) return YES;
    return NO;
}

static Method NGWCMethod(id obj, const char *selector, unsigned argc, char result) {
    if (!obj) return NULL;
    Method m = class_getInstanceMethod(object_getClass(obj), sel_registerName(selector));
    if (!m || method_getNumberOfArguments(m) != argc) return NULL;
    char type[128] = {0}; method_getReturnType(m, type, sizeof(type));
    return type[0] == result ? m : NULL;
}

static id NGWCObject(id obj, const char *selector) {
    SEL sel = sel_registerName(selector);
    if (!NGWCMethod(obj, selector, 2, '@')) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

static NSArray *NGWCArray(id obj, const char *selector) {
    id value = NGWCObject(obj, selector);
    return [value isKindOfClass:NSArray.class] ? value : nil;
}

static BOOL NGWCBool(id obj, const char *selector, BOOL fallback) {
    SEL sel = sel_registerName(selector);
    if (NGWCMethod(obj, selector, 2, 'B') || NGWCMethod(obj, selector, 2, 'c'))
        return ((BOOL (*)(id, SEL))objc_msgSend)(obj, sel);
    return fallback;
}

static NSInteger NGWCIndex(id obj, const char *selector, NSInteger fallback) {
    SEL sel = sel_registerName(selector);
    if (NGWCMethod(obj, selector, 2, 'Q')) return (NSInteger)((NSUInteger (*)(id, SEL))objc_msgSend)(obj, sel);
    if (NGWCMethod(obj, selector, 2, 'q')) return ((NSInteger (*)(id, SEL))objc_msgSend)(obj, sel);
    return fallback;
}

static id NGWCAtIndex(id obj, const char *selector, NSInteger index) {
    SEL sel = sel_registerName(selector);
    Method m = NGWCMethod(obj, selector, 3, '@');
    if (!m || index < 0) return nil;
    char arg[32] = {0}; method_getArgumentType(m, 2, arg, sizeof(arg));
    if (arg[0] == 'Q') return ((id (*)(id, SEL, NSUInteger))objc_msgSend)(obj, sel, (NSUInteger)index);
    if (arg[0] == 'q') return ((id (*)(id, SEL, NSInteger))objc_msgSend)(obj, sel, index);
    return nil;
}

static id NGWCOwner(UIView *bar) {
    if (!NGWCIsClass(bar, "WCTabBarView")) return nil;
    for (UIResponder *r = bar.nextResponder; r; r = r.nextResponder) {
        if (NGWCIsClass(r, "NewMainTabBarViewController") && NGWCIsClass(r, "WCTabBarController") &&
            NGWCObject(r, "tabBarView") == bar && NGWCArray(r, "viewControllers").count == 4) return r;
        if ([r isKindOfClass:UIWindow.class]) break;
    }
    return nil;
}

static BOOL NGWCSelectionABI(id owner) {
    Method action = NGWCMethod(owner, "handleUserSelectionAtIndex:", 3, 'v');
    if (!action || !NGWCMethod(owner, "selectedIndex", 2, 'Q')) return NO;
    char arg[32] = {0}; method_getArgumentType(action, 2, arg, sizeof(arg));
    return arg[0] == 'Q' && NGWCArray(owner, "viewControllers").count == 4;
}

static void NGWCReject(const char *reason) {
    NGWeChatNote([NSString stringWithFormat:@"snapshot-skip %s", reason]);
}

NGWeChatTabSnapshot *NGWeChatCopyTabs(UIView *bar) {
    if (!NSThread.isMainThread || !NGIsWeChatProcess() || !bar.window || !NGWCIsClass(bar, "WCTabBarView")) { NGWCReject("window"); return nil; }
    id owner = NGWCOwner(bar);
    if (!owner || !NGWCSelectionABI(owner)) { NGWCReject("owner-abi"); return nil; }
    NSArray *models = NGWCArray(bar, "tabItems");
    if (models.count != 4) { NGWCReject("tab-items"); return nil; }
    NSInteger selected = NGWCIndex(owner, "selectedIndex", -1);
    if (selected < 0 || selected >= 4) { NGWCReject("selected"); return nil; }
    NGWeChatTabSnapshot *snapshot = [NGWeChatTabSnapshot new];
    snapshot.selectedIndex = selected;
    NSMutableArray *entries = [NSMutableArray arrayWithCapacity:4];
    for (NSInteger i = 0; i < 4; i++) {
        id model = models[(NSUInteger)i];
        UIView *itemView = NGWCAtIndex(bar, "itemViewAtIndex:", i);
        if (![itemView isKindOfClass:UIControl.class] || ![itemView isKindOfClass:NSClassFromString(@"WCTabBarItemView")]) { NGWCReject("item-view"); return nil; }
        NGWeChatTabEntry *entry = [NGWeChatTabEntry new];
        entry.identity = model;
        entry.title = NGWCObject(model, "title");
        entry.image = NGWCObject(model, "image");
        entry.selectedImage = NGWCObject(model, "selectedImage");
        if (![entry.image isKindOfClass:UIImage.class]) {
            UIImageView *imageView = NGWCObject(itemView, "imageView");
            if ([imageView isKindOfClass:UIImageView.class] && [imageView image]) entry.image = imageView.image;
        }
        if (![entry.selectedImage isKindOfClass:UIImage.class]) entry.selectedImage = entry.image;
        if (![entry.title isKindOfClass:NSString.class] || ![entry.title length]) {
            UILabel *label = NGWCObject(itemView, "titleLabel");
            if ([label isKindOfClass:UILabel.class]) entry.title = label.text;
        }
        entry.accessibilityLabel = NGWCObject(model, "accessibilityLabel") ?: itemView.accessibilityLabel;
        entry.badge = NGWCObject(model, "badgeValue");
        entry.titleColor = NGWCObject(model, "titleColor");
        entry.selectedTitleColor = NGWCObject(model, "selectedTitleColor");
        entry.enabled = NGWCBool(model, "isEnabled", YES);
        id badgeView = NGWCObject(itemView, "badgeView");
        entry.redDot = NGWCBool(model, "showsRedDot", NO) ||
            ([badgeView isKindOfClass:UIView.class] && ![badgeView isHidden] && !entry.badge.length);
        if (![entry.title isKindOfClass:NSString.class] || ![entry.title length] ||
            (![entry.image isKindOfClass:UIImage.class] && ![entry.selectedImage isKindOfClass:UIImage.class])) { NGWCReject("content"); return nil; }
        [entries addObject:entry];
    }
    snapshot.entries = entries;
    return snapshot;
}

NSInteger NGWeChatActivateTab(UIView *bar, NSInteger index) {
    if (!NSThread.isMainThread || !bar.window || index < 0 || index >= 4) return -1;
    id owner = NGWCOwner(bar);
    NSArray *models = NGWCArray(bar, "tabItems");
    if (!owner || !NGWCSelectionABI(owner) || models.count != 4 || !NGWCBool(models[(NSUInteger)index], "isEnabled", YES)) return -1;
    SEL action = sel_registerName("handleUserSelectionAtIndex:");
    ((void (*)(id, SEL, NSUInteger))objc_msgSend)(owner, action, (NSUInteger)index);
    return NGWCIndex(owner, "selectedIndex", -1);
}

NSString *NGWeChatInputState(UIView *bar) {
    if (!NSThread.isMainThread || !bar.window) return @"unavailable";
    NSArray *models = NGWCArray(bar, "tabItems");
    if (models.count != 4) return @"item-count-mismatch";
    NSMutableString *business = [NSMutableString string], *controls = [NSMutableString string];
    for (NSUInteger i = 0; i < 4; i++) {
        [business appendString:NGWCBool(models[i], "isEnabled", YES) ? @"1" : @"0"];
        UIView *view = NGWCAtIndex(bar, "itemViewAtIndex:", (NSInteger)i);
        [controls appendString:NGWCBool(view, "isEnabled", YES) ? @"1" : @"0"];
    }
    return [NSString stringWithFormat:@"route=%@ models=%@ native-controls=%@", NGWCSelectionABI(NGWCOwner(bar)) ? @"controller" : @"unavailable", business, controls];
}

typedef struct { const char *name; Class cls; IMP layout; IMP window; IMP selected; IMP userSelection; } NGWCSlot;
static NGWCSlot NGWCSlots[] = {{.name="WCTabBarView"}, {.name="WCTabBarController"}};
static NGWCSlot *NGWCSlotFor(id obj) {
    for (Class c = object_getClass(obj); c; c = class_getSuperclass(c))
        for (NSUInteger i=0; i<sizeof(NGWCSlots)/sizeof(NGWCSlots[0]); i++) if (NGWCSlots[i].cls == c) return &NGWCSlots[i];
    return NULL;
}
static UIView *NGWCBar(id obj) {
    if (NGWCIsClass(obj, "WCTabBarView")) return obj;
    if (NGWCIsClass(obj, "WCTabBarController")) {
        id bar = NGWCObject(obj, "tabBarView");
        if (NGWCIsClass(bar, "WCTabBarView")) return bar;
    }
    return nil;
}
void NGWeChatNote(NSString *message) {
    static NSMutableDictionary<NSString *, NSNumber *> *counts;
    if (!NSThread.isMainThread || !message.length) return;
    if (!counts) counts = [NSMutableDictionary dictionary];
    NSInteger count = [counts[message] integerValue]; if (count >= 8) return; counts[message] = @(count + 1);
    NSString *line = [NSString stringWithFormat:@"0.2.34 %@\n", message];
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/27TabBar-WeChat.log"];
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    if (![fm fileExistsAtPath:path]) [fm createFileAtPath:path contents:nil attributes:nil];
    NSFileHandle *fd = [NSFileHandle fileHandleForWritingAtPath:path];
    @try { [fd seekToEndOfFile]; [fd writeData:[line dataUsingEncoding:NSUTF8StringEncoding]]; } @catch (NSException *e) { (void)e; }
    [fd closeFile];
}
static void NGWCRefresh(id obj) {
    if (!NSThread.isMainThread || !NGIsWeChatProcess()) return;
    UIView *bar = NGWCBar(obj); if (!bar) return;
    NSString *state = NGWeChatInputState(bar);
    if (state) NGWeChatNote([@"native-input-state " stringByAppendingString:state]);
    [NGWeChatTabsBridge update:bar];
}
static void NGWCLayout(UIView *bar, SEL cmd) {
    NGWCSlot *slot = NGWCSlotFor(bar); if (slot && slot->layout) ((void (*)(id, SEL))slot->layout)(bar, cmd);
    NGWCRefresh(bar);
}
static void NGWCWindow(UIView *obj, SEL cmd) {
    NGWCSlot *slot = NGWCSlotFor(obj); if (slot && slot->window) ((void (*)(id, SEL))slot->window)(obj, cmd);
    if (NGIsWeChatProcess()) { UIView *bar = NGWCBar(obj); if (bar) { if (!bar.window) [NGWeChatTabsBridge detach:bar]; else NGWCRefresh(bar); } }
}
static void NGWCSelected(id obj, SEL cmd, NSUInteger index) {
    NGWCSlot *slot = NGWCSlotFor(obj); if (slot && slot->selected) ((void (*)(id, SEL, NSUInteger))slot->selected)(obj, cmd, index);
    NGWCRefresh(obj);
}
static void NGWCUserSelection(id obj, SEL cmd, NSUInteger index) {
    NGWCSlot *slot = NGWCSlotFor(obj); if (slot && slot->userSelection) ((void (*)(id, SEL, NSUInteger))slot->userSelection)(obj, cmd, index);
    NGWCRefresh(obj);
}
static BOOL NGWCInstall(Class cls, const char *name, IMP replacement, IMP *original, unsigned argc, char argType) {
    if (!cls || *original) return *original != NULL;
    SEL sel = sel_registerName(name); Method m = class_getInstanceMethod(cls, sel);
    if (!m || method_getNumberOfArguments(m) != argc) return NO;
    char ret[16]={0}; method_getReturnType(m, ret, sizeof(ret)); if (ret[0] != 'v') return NO;
    if (argc == 3) { char arg[32]={0}; method_getArgumentType(m, 2, arg, sizeof(arg)); if (arg[0] != argType) return NO; }
    IMP old = method_getImplementation(m); if (!old || old == replacement) return NO;
    if (class_addMethod(cls, sel, replacement, method_getTypeEncoding(m))) *original = old;
    else *original = method_setImplementation(m, replacement);
    return *original && *original != replacement;
}
static BOOL NGWCHookClass(const char *name) {
    Class cls = NSClassFromString([NSString stringWithUTF8String:name]); if (!cls) return NO;
    NGWCSlot *slot = NULL;
    for (NSUInteger i=0; i<sizeof(NGWCSlots)/sizeof(NGWCSlots[0]); i++) if (!strcmp(NGWCSlots[i].name,name)) { slot=&NGWCSlots[i]; break; }
    if (!slot) return NO; slot->cls=cls;
    if (!strcmp(name,"WCTabBarController")) {
        BOOL selected=NGWCInstall(cls,"setSelectedIndex:",(IMP)NGWCSelected,&slot->selected,3,'Q');
        BOOL user=NGWCInstall(cls,"handleUserSelectionAtIndex:",(IMP)NGWCUserSelection,&slot->userSelection,3,'Q');
        return selected && user;
    }
    BOOL layout=NGWCInstall(cls,"layoutSubviews",(IMP)NGWCLayout,&slot->layout,2,0);
    BOOL window=NGWCInstall(cls,"didMoveToWindow",(IMP)NGWCWindow,&slot->window,2,0);
    BOOL selected=NGWCInstall(cls,"setSelectedIndex:",(IMP)NGWCSelected,&slot->selected,3,'Q');
    return layout && window && selected;
}
static void NGWCScanWindow(void);
static NSUInteger NGWCRetry;
static BOOL NGWCRetryScheduled;
static BOOL NGWCObserved;
static BOOL NGWCScanStarted;
static void NGWCAttemptInstall(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ NGWCAttemptInstall(); });
        return;
    }
    if (!NGIsWeChatProcess()) return;
    BOOL viewReady = NGWCHookClass("WCTabBarView");
    BOOL controllerReady = NGWCHookClass("WCTabBarController");
    NGWeChatNote([NSString stringWithFormat:@"install-attempt=%lu view=%d controller=%d", (unsigned long)NGWCRetry, viewReady, controllerReady]);
    if (!NGWCScanStarted) {
        NGWCScanStarted = YES;
        NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) { (void)t; NGWCScanWindow(); }];
        timer.tolerance = 0.1;
        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    }
    if ((!viewReady || !controllerReady) && NGWCRetry < 30 && !NGWCRetryScheduled) {
        NGWCRetryScheduled = YES; NGWCRetry++;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ NGWCRetryScheduled=NO; NGWCAttemptInstall(); });
    }
}

static void NGWCScanWindow(void) {
    if (!NGIsWeChatProcess() || !NSThread.isMainThread) return;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    UIWindow *window = UIApplication.sharedApplication.keyWindow ?: UIApplication.sharedApplication.windows.firstObject;
#pragma clang diagnostic pop
    if (!window) return;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:window];
    NSUInteger scanned = 0, wcBars = 0, mmBars = 0;
    for (NSUInteger i = 0; i < queue.count && scanned < 400; i++, scanned++) {
        UIView *view = queue[i];
        if (NGWCIsClass(view, "WCTabBarView")) {
            CGRect box = [view convertRect:view.bounds toView:window];
            if (view.window && box.size.width >= 280 && box.size.height >= 40 && box.size.height <= 140) {
                wcBars++;
                [NGWeChatTabsBridge update:view];
            }
        } else if (NGWCIsClass(view, "MMTabBar")) {
            mmBars++;
        }
        if (queue.count + view.subviews.count <= 400) [queue addObjectsFromArray:view.subviews];
    }
    static NSUInteger lastWC, lastMM; static BOOL loggedNone;
    if (wcBars != lastWC || mmBars != lastMM) {
        lastWC = wcBars; lastMM = mmBars;
        NGWeChatNote([NSString stringWithFormat:@"scan wctabbar=%lu mmtabbar=%lu scanned=%lu", (unsigned long)wcBars, (unsigned long)mmBars, (unsigned long)scanned]);
    }
    if (!loggedNone && wcBars == 0 && scanned > 0) {
        static NSUInteger emptyTicks; emptyTicks++;
        if (emptyTicks >= 12) { loggedNone = YES; NGWeChatNote([NSString stringWithFormat:@"scan-no-wctabbar mmtabbar=%lu scanned=%lu", (unsigned long)mmBars, (unsigned long)scanned]); }
    }
}
void NGWeChatInstallHooks(void) {
    NGWeChatNote([NSString stringWithFormat:@"loaded pid=%d bid=%@ name=%@", getpid(), NSBundle.mainBundle.bundleIdentifier ?: @"nil", NSProcessInfo.processInfo.processName]);
    if (!NGWCObserved) {
        NGWCObserved = YES;
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            (void)note; NGWCRetry = 0; NGWCAttemptInstall();
        }];
        [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            (void)note; NGWCAttemptInstall();
        }];
    }
    NGWCAttemptInstall();
}
