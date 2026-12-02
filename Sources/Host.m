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
+ (void)prepareWeChatSnapshot:(UITabBar *)bar;
+ (UIView *)weChatSnapshotViewForBar:(UITabBar *)bar containerFrame:(CGRect)containerFrame cropOrigin:(CGPoint)cropOrigin;
+ (UIImage * _Nullable)weChatSnapshotImageForBar:(UITabBar *)bar;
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
    if (count >= 8) return;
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
static IMP NGMMOrigSetHidden;
static IMP NGMMOrigSnapshot;
static IMP NGMMOrigResizableSnapshot;
static IMP NGCUtilityOrigSnap;

BOOL NGIsWeChatTabBar(UITabBar *bar) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cls = NSClassFromString(@"MMTabBar"); });
    return cls && [bar isKindOfClass:cls];
}

UIImage *NGWeChatCaptureGlassImage(UIView *glass) {
    if (!NSThread.isMainThread || !glass || glass.hidden || glass.alpha <= 0.95) return nil;
    UIWindow *win = glass.window;
    if (!win || CGRectIsEmpty(glass.bounds)) return nil;
    CGRect rect = [glass convertRect:glass.bounds toView:win];
    if (CGRectIsEmpty(rect) || !CGRectContainsRect(win.bounds, rect)) return nil;
    UIView *hit = [win hitTest:CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect)) withEvent:nil];
    if (hit && ![hit isDescendantOfView:glass]) return nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = win.screen.scale;
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:rect.size format:format];
    NGSystemTabCaptureBegin();
    __block BOOL drawn = NO;
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        (void)context;
        UIBezierPath *pill = [UIBezierPath bezierPathWithRoundedRect:(CGRect){CGPointZero, rect.size}
                                                        cornerRadius:rect.size.height * 0.5];
        [pill addClip];
        drawn = [win drawViewHierarchyInRect:CGRectOffset(win.bounds, -rect.origin.x, -rect.origin.y)
                          afterScreenUpdates:NO];
    }];
    NGSystemTabCaptureEnd();
    return drawn ? image : nil;
}

UIImage *NGWeChatBuildSnapshotImage(CGSize barSize, UIImage *image, CGRect imageFrame) {
    if (!image || barSize.width <= 0 || barSize.height <= 0 ||
        imageFrame.size.width <= 0 || imageFrame.size.height <= 0) return nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = image.scale > 0 ? image.scale : UIScreen.mainScreen.scale;
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:barSize format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        (void)context;
        [image drawInRect:imageFrame];
    }];
}

UIView *NGWeChatBuildSnapshotContainer(CGRect containerFrame, UIImage *image, CGRect imageFrame) {
    UIView *container = [[UIView alloc] initWithFrame:containerFrame];
    container.backgroundColor = UIColor.clearColor;
    container.opaque = NO;
    container.clipsToBounds = NO;
    container.userInteractionEnabled = NO;
    container.accessibilityElementsHidden = YES;
    if (image && imageFrame.size.width > 0 && imageFrame.size.height > 0) {
        UIImageView *iv = [[UIImageView alloc] initWithImage:image];
        iv.frame = imageFrame;
        iv.backgroundColor = UIColor.clearColor;
        iv.opaque = NO;
        iv.userInteractionEnabled = NO;
        [container addSubview:iv];
    }
    return container;
}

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

static void NGSetHiddenMM(UITabBar *bar, SEL cmd, BOOL hidden) {
    if (hidden && NGIsBaseBar(bar) && !NGSystemTabIsCapturing()) {
        [NGSystemTabsBridge prepareWeChatSnapshot:bar];
    }
    if (NGMMOrigSetHidden) ((void (*)(id, SEL, BOOL))NGMMOrigSetHidden)(bar, cmd, hidden);
    if (NGIsBaseBar(bar) && !NGSystemTabIsCapturing()) [NGSystemTabsBridge update:bar];
}

// WeChat's MMTabBar builds its own transition snapshot by rendering its native
// subviews directly, bypassing bar.layer.mask. Supply a container carrying our
// cached 27TabBar glass snapshot so the bar stays attached to Home during push/pop.
static UIView *NGSnapshotMM(UITabBar *bar, SEL cmd, BOOL afterUpdates) {
    if (NGIsBaseBar(bar) && [NGSystemTabsBridge usesOverlay:bar]) {
        [NGSystemTabsBridge prepareWeChatSnapshot:bar];
        return [NGSystemTabsBridge weChatSnapshotViewForBar:bar containerFrame:bar.frame cropOrigin:CGPointZero];
    }
    return NGMMOrigSnapshot ? ((UIView *(*)(id, SEL, BOOL))NGMMOrigSnapshot)(bar, cmd, afterUpdates) : nil;
}

static UIView *NGResizableSnapshotMM(UITabBar *bar, SEL cmd, CGRect rect, BOOL afterUpdates, UIEdgeInsets capInsets) {
    if (NGIsBaseBar(bar) && [NGSystemTabsBridge usesOverlay:bar]) {
        [NGSystemTabsBridge prepareWeChatSnapshot:bar];
        return [NGSystemTabsBridge weChatSnapshotViewForBar:bar
                                             containerFrame:CGRectMake(0, 0, rect.size.width, rect.size.height)
                                                 cropOrigin:rect.origin];
    }
    return NGMMOrigResizableSnapshot
        ? ((UIView *(*)(id, SEL, CGRect, BOOL, UIEdgeInsets))NGMMOrigResizableSnapshot)(bar, cmd, rect, afterUpdates, capInsets)
        : nil;
}

static UIImage *NGCUtilitySnap(id cls, SEL cmd, UIView *view, BOOL opaque, BOOL checkCustom, BOOL renderWithLayer) {
    if (NSThread.isMainThread && [view isKindOfClass:UITabBar.class] && NGIsWeChatTabBar((UITabBar *)view) &&
        [NGSystemTabsBridge usesOverlay:(UITabBar *)view]) {
        [NGSystemTabsBridge prepareWeChatSnapshot:(UITabBar *)view];
        UIImage *img = [NGSystemTabsBridge weChatSnapshotImageForBar:(UITabBar *)view];
        if (img) return img;
    }
    return NGCUtilityOrigSnap
        ? ((UIImage *(*)(id, SEL, UIView *, BOOL, BOOL, BOOL))NGCUtilityOrigSnap)(cls, cmd, view, opaque, checkCustom, renderWithLayer)
        : nil;
}

static void NGInstallChecked(Class cls, SEL sel, IMP replacement, IMP *original, unsigned nargs, char retType) {
    Method method = class_getInstanceMethod(cls, sel);
    if (*original || !method || method_getNumberOfArguments(method) != nargs) return;
    char ret[8] = {0};
    method_getReturnType(method, ret, sizeof(ret));
    if (ret[0] != retType) return;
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
        NGInstallChecked(custom, @selector(setHidden:), (IMP)NGSetHiddenMM, &NGMMOrigSetHidden, 3, 'v');
        NGInstallChecked(custom, @selector(snapshotViewAfterScreenUpdates:), (IMP)NGSnapshotMM, &NGMMOrigSnapshot, 3, '@');
        NGInstallChecked(custom, @selector(resizableSnapshotViewFromRect:afterScreenUpdates:withCapInsets:),
                         (IMP)NGResizableSnapshotMM, &NGMMOrigResizableSnapshot, 5, '@');
        Class cUtil = NSClassFromString(@"CUtility");
        if (cUtil) {
            NGInstallChecked(object_getClass(cUtil),
                             NSSelectorFromString(@"snapshotForUIView:opaque:checkCustomImpl:renderWithLayer:"),
                             (IMP)NGCUtilitySnap, &NGCUtilityOrigSnap, 6, '@');
        }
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
