#import "Host.h"
#import <objc/runtime.h>
#import <dispatch/dispatch.h>
#import <dlfcn.h>
#import <math.h>
#import <objc/message.h>

// The implementation lives in Swift; this narrow ObjC interface avoids importing a
// generated Swift header into the bridging header's own module.
@interface NGSystemTabsBridge : NSObject
+ (void)update:(UITabBar *)bar;
+ (void)detach:(UITabBar *)bar;
+ (void)suspend:(UITabBar *)bar;
+ (BOOL)usesOverlay:(UITabBar *)bar;
@end

typedef UIView *(*NGHitIMP)(UITabBar *, SEL, CGPoint, UIEvent *);
static NGHitIMP NGOrigHit;

static UIView *NGHit(UITabBar *bar, SEL cmd, CGPoint pt, UIEvent *event) {
    if (NSThread.isMainThread && [bar isKindOfClass:UITabBar.class] &&
        [NGSystemTabsBridge usesOverlay:bar]) return nil;
    return NGOrigHit(bar, cmd, pt, event);
}

static BOOL NGInstallHit(Class cls) {
    SEL sel = @selector(hitTest:withEvent:);
    Method method = class_getInstanceMethod(cls, sel);
    if (!method || method_getNumberOfArguments(method) != 4) return NO;
    char ret[8] = {0}, point[64] = {0}, event[8] = {0};
    method_getReturnType(method, ret, sizeof(ret));
    method_getArgumentType(method, 2, point, sizeof(point));
    method_getArgumentType(method, 3, event, sizeof(event));
    if (ret[0] != '@' || strcmp(point, @encode(CGPoint)) || event[0] != '@') return NO;
    NGHitIMP orig = (NGHitIMP)method_getImplementation(method);
    if (!orig || orig == NGHit) return NGOrigHit != NULL;
    NGOrigHit = orig;
    if (!class_addMethod(cls, sel, (IMP)NGHit, method_getTypeEncoding(method))) {
        NGOrigHit = (NGHitIMP)method_setImplementation(method, (IMP)NGHit);
    }
    return YES;
}

static NSUInteger NGTabCaptureDepth;
void NGSystemTabCaptureBegin(void) { NGTabCaptureDepth++; }
void NGSystemTabCaptureEnd(void) { if (NGTabCaptureDepth) NGTabCaptureDepth--; }
BOOL NGSystemTabIsCapturing(void) { return NGTabCaptureDepth != 0; }

static const UIControlEvents kNGPrimary = UIControlEventPrimaryActionTriggered;
static UIControlEvents NGActivationEvent(UIControl *control) {
    UIControlEvents events = control.allControlEvents;
    if (events & kNGPrimary) return kNGPrimary;
    if (events & UIControlEventTouchUpInside) return UIControlEventTouchUpInside;
    return 0;
}

void NGSystemTabNote(NSString *reason, UITabBar *bar) {
    static NSMutableDictionary<NSString *, NSNumber *> *counts;
    if (!NSThread.isMainThread) return;
    if (!counts) counts = [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%@/%@", reason, bar ? NSStringFromClass(object_getClass(bar)) : @"process"];
    NSInteger count = [counts[key] integerValue];
    if (count >= 200) return;
    counts[key] = @(count + 1);
    NSString *line = [NSString stringWithFormat:@"%@ %@ bars=%lu selected=%@ view=%.0fx%.0f\n", [NSDate date], key, (unsigned long)bar.items.count, bar.selectedItem ? @"yes" : @"no", bar.bounds.size.width, bar.bounds.size.height];
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/TheseusSystemTabs.log"];
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    if (![fm fileExistsAtPath:path]) [fm createFileAtPath:path contents:nil attributes:nil];
    NSFileHandle *fd = [NSFileHandle fileHandleForWritingAtPath:path];
    @try { [fd seekToEndOfFile]; [fd writeData:[line dataUsingEncoding:NSUTF8StringEncoding]]; } @catch (NSException *e) { (void)e; }
    [fd closeFile];
}

// Diagnostic channel. Identical behaviour to NGSystemTabNote, but keeps the
// sub-second ordering and a free-form detail string so one reproduction is
// enough to name the exact cause instead of guessing.
void NGSystemTabTrace(NSString *reason, UITabBar *bar, NSString *detail) {
    static NSMutableDictionary<NSString *, NSNumber *> *counts;
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    if (!NSThread.isMainThread) return;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.dateFormat = @"HH:mm:ss.SSS";
    });
    if (!counts) counts = [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%@/%@", reason, bar ? NSStringFromClass(object_getClass(bar)) : @"process"];
    NSInteger count = [counts[key] integerValue];
    if (count >= 400) return;
    counts[key] = @(count + 1);
    NSString *line = [NSString stringWithFormat:@"%@ %@ %@\n", [formatter stringFromDate:[NSDate date]], key, detail ?: @""];
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/TheseusSystemTabs.log"];
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    if (![fm fileExistsAtPath:path]) [fm createFileAtPath:path contents:nil attributes:nil];
    NSFileHandle *fd = [NSFileHandle fileHandleForWritingAtPath:path];
    @try { [fd seekToEndOfFile]; [fd writeData:[line dataUsingEncoding:NSUTF8StringEncoding]]; } @catch (NSException *e) { (void)e; }
    [fd closeFile];
}

static NSArray<UIView *> *NGValidatedControls(UITabBar *bar, NSMutableArray<UIView *> *controls, NSUInteger count) {
    if (controls.count != count) return nil;
    [controls sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        CGFloat ax = [a convertPoint:CGPointMake(CGRectGetMidX(a.bounds), CGRectGetMidY(a.bounds)) toView:bar].x;
        CGFloat bx = [b convertPoint:CGPointMake(CGRectGetMidX(b.bounds), CGRectGetMidY(b.bounds)) toView:bar].x;
        return ax < bx ? NSOrderedAscending : (ax > bx ? NSOrderedDescending : NSOrderedSame);
    }];
    if (bar.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) {
        controls = [[controls.reverseObjectEnumerator allObjects] mutableCopy];
    }
    CGFloat last = NAN;
    for (UIView *control in controls) {
        CGRect frame = [control convertRect:control.bounds toView:bar];
        CGFloat center = CGRectGetMidX(frame);
        if (!isfinite(center) || frame.size.width < 20 || !CGRectContainsPoint(bar.bounds, CGPointMake(center, CGRectGetMidY(frame))) || (isfinite(last) && fabs(last-center) < 15)) return nil;
        last = center;
    }
    return controls;
}

NSArray<UIView *> *NGSystemTabControls(UITabBar *bar, NSInteger expectedCount) {
    if (expectedCount < 2 || expectedCount > 5 || !bar.window) return nil;
    NSUInteger count = (NSUInteger)expectedCount;

    // Custom bars (e.g. WeChat's MMTabBar) publish their item views directly and
    // never create UITabBarButton.
    SEL viewsSel = NSSelectorFromString(@"tabBarItemViews");
    NSArray *provided = nil;
    if ([bar respondsToSelector:viewsSel]) {
        id value = ((id (*)(id, SEL))objc_msgSend)(bar, viewsSel);
        if ([value isKindOfClass:NSArray.class]) provided = value;
    }
    SEL atSel = NSSelectorFromString(@"tabBarItemViewAtIndex:");
    if (provided.count != count && [bar respondsToSelector:atSel]) {
        NSMutableArray *built = [NSMutableArray arrayWithCapacity:count];
        for (NSUInteger i = 0; i < count; i++) {
            id view = ((id (*)(id, SEL, NSInteger))objc_msgSend)(bar, atSel, (NSInteger)i);
            if (![view isKindOfClass:UIView.class]) { built = nil; break; }
            [built addObject:view];
        }
        provided = built;
    }
    if (provided.count == count) {
        NSMutableArray<UIView *> *custom = [NSMutableArray arrayWithCapacity:count];
        for (UIView *view in provided) {
            if (![view isKindOfClass:UIView.class] || view.hidden || CGRectIsEmpty(view.bounds)) { custom = nil; break; }
            [custom addObject:view];
        }
        if (custom) {
            NSArray<UIView *> *validated = NGValidatedControls(bar, custom, count);
            if (validated) return validated;
        }
    }

    Class button = NSClassFromString(@"UITabBarButton");
    if (!button) return nil;
    NSMutableArray<UIView *> *controls = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<UIView *> *queue = [bar.subviews mutableCopy];
    for (NSUInteger index = 0; index < queue.count && index < 128; index++) {
        UIView *view = queue[index];
        if (view.hidden) continue;
        if ([view isKindOfClass:button] && [view isKindOfClass:UIControl.class]) {
            if (CGRectIsEmpty(view.bounds)) return nil;
            [controls addObject:view];
        } else {
            [queue addObjectsFromArray:view.subviews];
        }
        if (queue.count > 128 || controls.count > count) return nil;
    }
    return NGValidatedControls(bar, controls, count);
}

NSString *NGSystemTabButtonTitle(UIView *control, NSString *badgeValue) {
    // Do not use badge text or a full accessibility utterance as a visible title.
    NSMutableArray<UIView *> *queue = [control.subviews mutableCopy];
    NSString *title = nil;
    for (NSUInteger i = 0; i < queue.count && i < 32; ++i) {
        UIView *view = queue[i];
        NSString *name = NSStringFromClass(object_getClass(view));
        if ([name rangeOfString:@"badge" options:NSCaseInsensitiveSearch].location != NSNotFound) continue;
        if ([view isKindOfClass:UILabel.class]) {
            UILabel *label = (UILabel *)view;
            NSString *text = [label.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (text.length > 0 && ![text isEqualToString:badgeValue] && (!view.hidden || title == nil)) {
                if (!view.hidden) return text;
                title = text;
            }
        }
        if (queue.count + view.subviews.count <= 32) [queue addObjectsFromArray:view.subviews];
    }
    return title;
}

UIImage *NGSystemTabButtonImage(UIView *control) {
    NSMutableArray<UIView *> *queue = [control.subviews mutableCopy];
    UIImage *hiddenImage = nil;
    for (NSUInteger i = 0; i < queue.count && i < 32; ++i) {
        UIView *view = queue[i];
        NSString *name = NSStringFromClass(object_getClass(view));
        if ([name rangeOfString:@"badge" options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [name rangeOfString:@"background" options:NSCaseInsensitiveSearch].location != NSNotFound) continue;
        if ([view isKindOfClass:UIImageView.class]) {
            UIImageView *imageView = (UIImageView *)view;
            UIImage *image = imageView.image;
            if (image && image.size.width > 0 && image.size.height > 0 &&
                image.size.width <= 96 && image.size.height <= 96) {
                if (!view.hidden && view.alpha > 0.01) return image;
                if (!hiddenImage) hiddenImage = image;
            }
        }
        if (queue.count + view.subviews.count <= 32) [queue addObjectsFromArray:view.subviews];
    }
    return hiddenImage;
}

BOOL NGSystemTabControlSelected(UIView *control) {
    if (![control respondsToSelector:@selector(isSelected)]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(control, @selector(isSelected));
}

BOOL NGSystemTabControlEnabled(UIView *control) {
    if ([control isKindOfClass:UIControl.class]) return ((UIControl *)control).enabled;
    return YES;
}

NSInteger NGSystemTabSelectedIndex(UITabBar *bar, NSArray<UIView *> *controls) {
    if (bar.selectedItem && bar.items) {
        NSUInteger index = [bar.items indexOfObjectIdenticalTo:bar.selectedItem];
        if (index != NSNotFound && index < controls.count) return (NSInteger)index;
    }
    for (NSUInteger i = 0; i < controls.count; i++) {
        if (NGSystemTabControlSelected(controls[i])) return (NSInteger)i;
    }
    // WeChat keeps selection in its tab bar controller, not in the UITabBar item state.
    UIResponder *responder = (UIResponder *)bar;
    SEL sel = @selector(selectedIndex);
    while ((responder = responder.nextResponder)) {
        if (![responder isKindOfClass:UIViewController.class]) continue;
        if ([responder respondsToSelector:sel]) {
            NSInteger index = ((NSInteger (*)(id, SEL))objc_msgSend)(responder, sel);
            if (index >= 0 && (NSUInteger)index < controls.count) return index;
        }
        break;
    }
    return -1;
}

BOOL NGActivateSystemTabControl(UITabBar *bar, UIView *control, NSInteger index) {
    if (!bar || !control || !control.window || !bar.window || index < 0) return NO;
    Class buttonClass = NSClassFromString(@"UITabBarButton");
    if (buttonClass && [control isKindOfClass:buttonClass] && [control isKindOfClass:UIControl.class]) {
        UIControl *button = (UIControl *)control;
        if (!button.enabled) return NO;
        // UIKit handles selection before dispatching its private control event.
        SEL buttonUp = NSSelectorFromString(@"_buttonUp:");
        Method method = class_getInstanceMethod(object_getClass(bar), buttonUp);
        if (method && method_getNumberOfArguments(method) == 3) {
            char ret[8] = {0}, arg[8] = {0};
            method_getReturnType(method, ret, sizeof(ret));
            method_getArgumentType(method, 2, arg, sizeof(arg));
            if (ret[0] == 'v' && arg[0] == '@') {
                ((void (*)(id, SEL, id))objc_msgSend)(bar, buttonUp, control);
                return YES;
            }
        }
        UIControlEvents nativeEvent = NGActivationEvent(button);
        if (nativeEvent) {
            [button sendActionsForControlEvents:nativeEvent];
            return YES;
        }
    }
    // Custom bars route their own item views (WeChat's WCTabBarView path).
    SEL touchUp = NSSelectorFromString(@"onItemViewTouchUpInside:");
    if ([bar respondsToSelector:touchUp]) {
        ((void (*)(id, SEL, id))objc_msgSend)(bar, touchUp, control);
        return YES;
    }
    // Custom item views (WeChat's MMTabBarItemView) have no control events; the
    // owning tab bar controller owns selection and implements setSelectedIndex:.
    UIResponder *responder = (UIResponder *)bar;
    while ((responder = responder.nextResponder)) {
        if (![responder isKindOfClass:UIViewController.class]) continue;
        if ([responder respondsToSelector:@selector(setSelectedIndex:)]) {
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(responder, @selector(setSelectedIndex:), index);
            return YES;
        }
        break;
    }
    if ([control isKindOfClass:UIControl.class]) {
        UIControlEvents event = NGActivationEvent((UIControl *)control);
        if (!event) { NGSystemTabNote(@"no-button-action", bar); return NO; }
        [(UIControl *)control sendActionsForControlEvents:event];
        return YES;
    }
    return NO;
}

NSString *NGTabResourceBundlePath(void) {
    Dl_info info = {0};
    if (!dladdr((const void *)&NGTabResourceBundlePath, &info) || !info.dli_fname) return nil;
    NSString *file = [NSFileManager.defaultManager stringWithFileSystemRepresentation:info.dli_fname length:strlen(info.dli_fname)];
    return [file.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"TheseusSystemTabsResources.bundle"];
}

static BOOL NGIsBaseBar(UITabBar *bar) {
    return NSThread.isMainThread && [bar isKindOfClass:UITabBar.class];
}

static void (*NGOrigLayout)(UITabBar *, SEL);
static void (*NGOrigWindow)(UITabBar *, SEL);
static void (*NGOrigSelected)(UITabBar *, SEL, UITabBarItem *);

static void NGLayout(UITabBar *bar, SEL cmd) {
    NGOrigLayout(bar, cmd);
    if (NGIsBaseBar(bar) && !NGSystemTabIsCapturing()) {
        NGSystemTabNote(@"layout", bar);
        [NGSystemTabsBridge update:bar];
    }
}

static void NGWindow(UITabBar *bar, SEL cmd) {
    NGOrigWindow(bar, cmd);
    if (NGIsBaseBar(bar)) {
        if (!bar.window) [NGSystemTabsBridge suspend:bar];
        else [NGSystemTabsBridge update:bar];
    }
}

static void NGSelected(UITabBar *bar, SEL cmd, UITabBarItem *item) {
    NGOrigSelected(bar, cmd, item);
    if (NGIsBaseBar(bar) && bar.window) [bar setNeedsLayout];
}

// WeChat's MMTabBar overrides layoutSubviews/didMoveToWindow, so the UITabBar
// hooks above never run for it. Install the same notifications on that class.
static IMP NGMMOrigLayout;
static IMP NGMMOrigWindow;

static void NGLayoutMM(UITabBar *bar, SEL cmd) {
    if (NGMMOrigLayout) ((void (*)(id, SEL))NGMMOrigLayout)(bar, cmd);
    if (NGIsBaseBar(bar) && !NGSystemTabIsCapturing()) [NGSystemTabsBridge update:bar];
}

static void NGWindowMM(UITabBar *bar, SEL cmd) {
    if (NGMMOrigWindow) ((void (*)(id, SEL))NGMMOrigWindow)(bar, cmd);
    if (NGIsBaseBar(bar)) {
        if (!bar.window) [NGSystemTabsBridge suspend:bar];
        else [NGSystemTabsBridge update:bar];
    }
}

// ---- Diagnosis only: report the native bar's own mutations ----
static BOOL NGIsWeChatBar(UITabBar *bar) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = NSClassFromString(@"MMTabBar"); });
    return cls && [bar isKindOfClass:cls];
}

// ---- Diagnosis only: who copies or re-masks the bar ----
static IMP NGOrigLayerRender;
static IMP NGOrigSnapshotRequest;
static IMP NGOrigResizableSnapshotRequest;

static void NGRenderLog(CALayer *layer, SEL cmd, CGContextRef ctx) {
    id owner = layer.delegate;
    if ([owner isKindOfClass:UITabBar.class] && NGIsWeChatBar((UITabBar *)owner)) {
        NGSystemTabTrace(@"diag-render", (UITabBar *)owner, @"layer render requested");
    }
    if (NGOrigLayerRender) ((void (*)(id, SEL, CGContextRef))NGOrigLayerRender)(layer, cmd, ctx);
}

static id NGSnapshotRequestLog(UIView *view, SEL cmd, BOOL afterUpdates) {
    UITabBar *owner = [view isKindOfClass:UITabBar.class] ? (UITabBar *)view : nil;
    if (!owner) {
        for (UIView *p = view.superview; p; p = p.superview) {
            if ([p isKindOfClass:UITabBar.class]) { owner = (UITabBar *)p; break; }
        }
    }
    if (owner && NGIsWeChatBar(owner)) {
        NGSystemTabTrace(@"diag-snapshot", owner,
                         [NSString stringWithFormat:@"source=%@ after=%d blanked", NSStringFromClass(object_getClass(view)), afterUpdates]);
        // WeChat builds its own copy of the bar for the push/pop animation with
        // a layer render, which ignores the bar's mask and leaks the native bar
        // into the transition. Hand back a transparent stand-in of the same size.
        UIView *blank = [[UIView alloc] initWithFrame:view.bounds];
        blank.backgroundColor = UIColor.clearColor;
        blank.userInteractionEnabled = NO;
        return blank;
    }
    return NGOrigSnapshotRequest ? ((id (*)(id, SEL, BOOL))NGOrigSnapshotRequest)(view, cmd, afterUpdates) : nil;
}

static UIView *NGResizableSnapshotRequestLog(UIView *view, SEL cmd, CGRect rect, BOOL afterUpdates, UIEdgeInsets insets) {
    UITabBar *owner = [view isKindOfClass:UITabBar.class] ? (UITabBar *)view : nil;
    if (!owner) {
        for (UIView *p = view.superview; p; p = p.superview) {
            if ([p isKindOfClass:UITabBar.class]) { owner = (UITabBar *)p; break; }
        }
    }
    if (owner && NGIsWeChatBar(owner)) {
        NGSystemTabTrace(@"diag-snapshot-rect", owner,
                         [NSString stringWithFormat:@"source=%@ rect=%.0f,%.0f %.0fx%.0f", NSStringFromClass(object_getClass(view)),
                          rect.origin.x, rect.origin.y, rect.size.width, rect.size.height]);
    }
    if (NGOrigResizableSnapshotRequest) {
        return ((id (*)(id, SEL, CGRect, BOOL, UIEdgeInsets))NGOrigResizableSnapshotRequest)(view, cmd, rect, afterUpdates, insets);
    }
    return nil;
}

static IMP NGMMOrigSetHiddenLog;
static IMP NGMMOrigSetFrameLog;
static IMP NGMMOrigMovedToSuperview;

static void NGSetHiddenLog(UITabBar *bar, SEL cmd, BOOL hidden) {
    if (NGMMOrigSetHiddenLog) ((void (*)(id, SEL, BOOL))NGMMOrigSetHiddenLog)(bar, cmd, hidden);
    if (NGIsWeChatBar(bar)) NGSystemTabTrace(@"diag-setHidden", bar, hidden ? @"hidden=YES" : @"hidden=NO");
}

static void NGSetFrameLog(UITabBar *bar, SEL cmd, CGRect frame) {
    if (NGMMOrigSetFrameLog) ((void (*)(id, SEL, CGRect))NGMMOrigSetFrameLog)(bar, cmd, frame);
    if (NGIsWeChatBar(bar)) {
        NGSystemTabTrace(@"diag-setFrame", bar, [NSString stringWithFormat:@"%.1f,%.1f %.1fx%.1f",
                                                frame.origin.x, frame.origin.y, frame.size.width, frame.size.height]);
    }
}

static void NGMovedToSuperviewLog(UITabBar *bar, SEL cmd) {
    if (NGMMOrigMovedToSuperview) ((void (*)(id, SEL))NGMMOrigMovedToSuperview)(bar, cmd);
    if (NGIsWeChatBar(bar)) {
        UIView *parent = bar.superview;
        NGSystemTabTrace(@"diag-superview", bar, [NSString stringWithFormat:@"parent=%@ alpha=%.2f",
                                                 parent ? NSStringFromClass(object_getClass(parent)) : @"nil",
                                                 bar.alpha]);
    }
}

static void NGInstallAnyReturning(Class cls, SEL sel, IMP replacement, IMP *original, unsigned expectedArgs, char expectedReturn) {
    Method method = class_getInstanceMethod(cls, sel);
    if (!method || *original) return;
    if (method_getNumberOfArguments(method) != expectedArgs) return;
    char ret[8] = {0};
    method_getReturnType(method, ret, sizeof(ret));
    if (ret[0] != expectedReturn) return;
    IMP impl = method_getImplementation(method);
    if (!impl || impl == replacement) return;
    *original = impl;
    if (!class_addMethod(cls, sel, replacement, method_getTypeEncoding(method))) {
        *original = method_setImplementation(method, replacement);
    }
}

static void NGInstallAny(Class cls, SEL sel, IMP replacement, IMP *original, unsigned expectedArgs) {
    Method method = class_getInstanceMethod(cls, sel);
    if (!method || *original) return;
    if (method_getNumberOfArguments(method) != expectedArgs) return;
    char ret[8] = {0};
    method_getReturnType(method, ret, sizeof(ret));
    if (ret[0] != 'v') return;
    IMP impl = method_getImplementation(method);
    if (!impl || impl == replacement) return;
    *original = impl;
    if (!class_addMethod(cls, sel, replacement, method_getTypeEncoding(method))) {
        *original = method_setImplementation(method, replacement);
    }
}

static void NGInstall(Class cls, SEL sel, IMP replacement, IMP *original, unsigned nargs) {
    Method method = class_getInstanceMethod(cls, sel);
    if (*original || !method || method_getNumberOfArguments(method) != nargs) return;
    char ret[8] = {0};
    method_getReturnType(method, ret, sizeof(ret));
    if (ret[0] != 'v') return;
    if (nargs == 3) {
        char arg[16] = {0};
        method_getArgumentType(method, 2, arg, sizeof(arg));
        if (arg[0] != '@') return;
    }
    IMP impl = method_getImplementation(method);
    if (!impl || impl == replacement) return;
    *original = impl;
    // Do not alter an inherited implementation on UIView.
    if (!class_addMethod(cls, sel, replacement, method_getTypeEncoding(method))) {
        *original = method_setImplementation(method, replacement);
    }
}

static void NGInstallAll(void) {
    NGSystemTabNote(@"loaded-own-replacement", nil);
    Class cls = UITabBar.class;
    if (!NGInstallHit(cls)) { NGSystemTabNote(@"hit-hook-rejected", nil); return; }
    NGInstall(cls, @selector(layoutSubviews), (IMP)NGLayout, (IMP *)&NGOrigLayout, 2);
    NGInstall(cls, @selector(didMoveToWindow), (IMP)NGWindow, (IMP *)&NGOrigWindow, 2);
    NGInstall(cls, @selector(setSelectedItem:), (IMP)NGSelected, (IMP *)&NGOrigSelected, 3);
    Class custom = NSClassFromString(@"MMTabBar");
    if (custom && custom != UITabBar.class && [custom isSubclassOfClass:UITabBar.class]) {
        if (class_getMethodImplementation(custom, @selector(layoutSubviews)) != (IMP)NGLayout) {
            NGInstall(custom, @selector(layoutSubviews), (IMP)NGLayoutMM, &NGMMOrigLayout, 2);
        }
        if (class_getMethodImplementation(custom, @selector(didMoveToWindow)) != (IMP)NGWindow) {
            NGInstall(custom, @selector(didMoveToWindow), (IMP)NGWindowMM, &NGMMOrigWindow, 2);
        }
        // Diagnosis only: log what WeChat does to its own bar around a
        // navigation transition. No behaviour is changed here.
        NGInstallAny(custom, @selector(setHidden:), (IMP)NGSetHiddenLog, &NGMMOrigSetHiddenLog, 3);
        NGInstallAny(custom, NSSelectorFromString(@"setFrame:"), (IMP)NGSetFrameLog, &NGMMOrigSetFrameLog, 3);
        NGInstallAny(custom, @selector(didMoveToSuperview), (IMP)NGMovedToSuperviewLog, &NGMMOrigMovedToSuperview, 2);
        NGInstallAnyReturning(CALayer.class, NSSelectorFromString(@"renderInContext:"), (IMP)NGRenderLog, &NGOrigLayerRender, 3, 'v');
        NGInstallAnyReturning(custom, @selector(snapshotViewAfterScreenUpdates:), (IMP)NGSnapshotRequestLog, &NGOrigSnapshotRequest, 3, '@');
        NGInstallAnyReturning(custom, @selector(resizableSnapshotViewFromRect:afterScreenUpdates:withCapInsets:), (IMP)NGResizableSnapshotRequestLog, &NGOrigResizableSnapshotRequest, 5, '@');
    }
    NGSystemTabNote(NGOrigLayout ? @"own-replacement-hooks-installed" : @"layout-hook-rejected", nil);
}

__attribute__((constructor)) static void NGStart(void) {
    NSBundle *main = NSBundle.mainBundle;
    NSString *identifier = main.bundleIdentifier;
    if (![main.bundlePath.pathExtension isEqualToString:@"app"] || !identifier.length ||
        [identifier isEqualToString:@"com.apple.springboard"]) return;
    if (NSThread.isMainThread) NGInstallAll();
    else dispatch_async(dispatch_get_main_queue(), ^{ NGInstallAll(); });
}
