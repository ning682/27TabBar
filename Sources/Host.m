#import "Host.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <dispatch/dispatch.h>
#import <dlfcn.h>
#import <math.h>
#import <objc/message.h>

// The implementation lives in Swift; this narrow ObjC interface avoids importing a
// generated Swift header into the bridging header's own module.
@interface NGSystemTabsBridge : NSObject
+ (void)update:(UITabBar *)bar;
+ (void)syncBar:(UITabBar *)bar;
+ (void)detach:(UITabBar *)bar;
+ (void)suspend:(UITabBar *)bar;
+ (BOOL)usesOverlay:(UITabBar *)bar;
+ (CALayer *)maskForBar:(UITabBar *)bar;
+ (UIView *)overlayViewForBar:(UITabBar *)bar;
+ (CGRect)overlayFrameInBar:(UITabBar *)bar;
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

static BOOL NGViewIsInside(UIView *view, UIView *container) {
    for (UIView *cursor = view; cursor; cursor = cursor.superview) {
        if (cursor == container) return YES;
    }
    return NO;
}

static BOOL NGIsNeteaseTabBar(UITabBar *bar) {
    if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.netease.cloudmusic"]) return NO;
    Class cls = NSClassFromString(@"NMTabBar");
    return cls && [bar isKindOfClass:cls];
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

    // NetEase exposes its custom tab button views through
    // NMTabBarController.buttonsArray. Use this only for its own NMTabBar and
    // only when the dictionary maps exactly one visible view per UITabBarItem.
    if (NGIsNeteaseTabBar(bar)) {
        UIResponder *responder = (UIResponder *)bar;
        while ((responder = responder.nextResponder)) {
            if (![responder isKindOfClass:UIViewController.class]) continue;
            if ([NSStringFromClass(object_getClass(responder)) containsString:@"NMTabBarController"] &&
                [responder respondsToSelector:NSSelectorFromString(@"buttonsArray")]) {
                id value = ((id (*)(id, SEL))objc_msgSend)(responder, NSSelectorFromString(@"buttonsArray"));
                if ([value isKindOfClass:NSDictionary.class]) {
                    NSArray *values = [value allValues];
                    if (values.count == count) {
                        NSMutableArray<UIView *> *custom = [NSMutableArray arrayWithCapacity:count];
                        BOOL valid = YES;
                        for (id object in values) {
                            if (![object isKindOfClass:UIView.class] || [object isHidden] ||
                                !NGViewIsInside((UIView *)object, bar) ||
                                CGRectIsEmpty([(UIView *)object bounds])) { valid = NO; break; }
                            [custom addObject:object];
                        }
                        if (valid) {
                            NSArray<UIView *> *validated = NGValidatedControls(bar, custom, count);
                            if (validated) return validated;
                        }
                    }
                }
            }
            break;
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
    // NetEase's NMTabBarController owns the buttonClicked: path. Forward the
    // selected native control through it when it is a UIControl; this preserves
    // the app's own delegate, analytics, and selection bookkeeping.
    if (NGIsNeteaseTabBar(bar) && [control isKindOfClass:UIView.class]) {
        UIResponder *responder = (UIResponder *)bar;
        while ((responder = responder.nextResponder)) {
            if (![responder isKindOfClass:UIViewController.class]) continue;
            SEL clicked = NSSelectorFromString(@"buttonClicked:");
            Method method = class_getInstanceMethod([responder class], clicked);
            if ([NSStringFromClass([responder class]) containsString:@"NMTabBarController"] &&
                method && method_getNumberOfArguments(method) == 3) {
                char ret[8] = {0}, arg[8] = {0};
                method_getReturnType(method, ret, sizeof(ret));
                method_getArgumentType(method, 2, arg, sizeof(arg));
                if (ret[0] == 'v' && arg[0] == '@') {
                    ((void (*)(id, SEL, id))objc_msgSend)(responder, clicked, control);
                    return YES;
                }
            }
            break;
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

static BOOL NGInTabSnapshot;

static UIView *NGOverlayForBar(UITabBar *bar) {
    if (!NSThread.isMainThread || NGInTabSnapshot || NGSystemTabIsCapturing()) return nil;
    if (![bar isKindOfClass:UITabBar.class]) return nil;
    return [NGSystemTabsBridge overlayViewForBar:bar];
}

static CGRect NGOverlayRectInBar(UITabBar *bar, UIView *glass) {
    CGRect saved = [NGSystemTabsBridge overlayFrameInBar:bar];
    if (!CGRectIsNull(saved) && saved.size.width > 0 && saved.size.height > 0) {
        return saved;
    }
    if (glass.superview && glass.superview == bar.superview) {
        return CGRectOffset(glass.frame, -bar.frame.origin.x, -bar.frame.origin.y);
    }
    return [bar convertRect:glass.bounds fromView:glass];
}

static BOOL NGOverlayVisibleForSnapshot(UIView *glass) {
    return glass && !glass.hidden && glass.alpha > 0.01 &&
           glass.bounds.size.width > 0 && glass.bounds.size.height > 0;
}

typedef UIView *(*NGSnapshotIMP)(UITabBar *, SEL, BOOL);
typedef UIView *(*NGResizableSnapshotIMP)(UITabBar *, SEL, CGRect, BOOL, UIEdgeInsets);
typedef BOOL (*NGDrawHierarchyIMP)(UITabBar *, SEL, CGRect, BOOL);
typedef void (*NGLayerRenderIMP)(CALayer *, SEL, CGContextRef);
typedef void (*NGSetHiddenIMP)(UITabBar *, SEL, BOOL);

static NGSnapshotIMP NGOrigSnapshot;
static NGResizableSnapshotIMP NGOrigResizableSnapshot;
static NGDrawHierarchyIMP NGOrigDrawHierarchy;
static NGLayerRenderIMP NGOrigLayerRender;
static NGSnapshotIMP NGMMOrigSnapshot;
static NGSetHiddenIMP NGMMOrigSetHidden;

static UIView *NGBuildOverlaySnapshot(UITabBar *bar, UIView *glass, CGRect containerFrame, CGRect cropRect, BOOL afterUpdates) {
    UIView *container = [[UIView alloc] initWithFrame:containerFrame];
    container.backgroundColor = UIColor.clearColor;
    container.opaque = NO;
    container.clipsToBounds = NO;
    if (!glass || glass.bounds.size.width <= 0 || glass.bounds.size.height <= 0) return container;
    NGInTabSnapshot = YES;
    UIView *snap = nil;
    if (!glass.hidden && glass.alpha > 0.01 && glass.window) {
        snap = [glass snapshotViewAfterScreenUpdates:afterUpdates];
        if (!snap && !afterUpdates) {
            snap = [glass snapshotViewAfterScreenUpdates:YES];
        }
    } else {
        BOOL wasHidden = glass.hidden;
        CGFloat oldAlpha = glass.alpha;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        glass.hidden = NO;
        glass.alpha = 1.0;
        [CATransaction commit];
        snap = [glass snapshotViewAfterScreenUpdates:YES];
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        glass.hidden = wasHidden;
        glass.alpha = oldAlpha;
        [CATransaction commit];
    }
    if (snap) {
        CGRect rel = NGOverlayRectInBar(bar, glass);
        snap.frame = CGRectOffset(rel, -cropRect.origin.x, -cropRect.origin.y);
        [container addSubview:snap];
    }
    NGInTabSnapshot = NO;
    return container;
}

static UIView *NGSnapshotView(UITabBar *bar, SEL cmd, BOOL afterUpdates) {
    UIView *glass = NGOverlayForBar(bar);
    if (glass) {
        return NGBuildOverlaySnapshot(bar, glass, CGRectMake(0, 0, bar.bounds.size.width, bar.bounds.size.height), bar.bounds, afterUpdates);
    }
    return NGOrigSnapshot(bar, cmd, afterUpdates);
}

static UIView *NGSnapshotViewMM(UITabBar *bar, SEL cmd, BOOL afterUpdates) {
    UIView *glass = NGOverlayForBar(bar);
    if (glass) {
        // WeChat's MMTabBar -snapshotViewAfterScreenUpdates: sets the returned
        // container's frame to self.frame (not bounds). Match that contract.
        return NGBuildOverlaySnapshot(bar, glass, bar.frame, bar.bounds, afterUpdates);
    }
    return NGMMOrigSnapshot ? NGMMOrigSnapshot(bar, cmd, afterUpdates) : nil;
}

static BOOL NGIsWeChatTabBar(UITabBar *bar) {
    Class cls = NSClassFromString(@"MMTabBar");
    return cls && [bar isKindOfClass:cls];
}

static BOOL NGIsTabButtonView(UIView *view) {
    Class uiBtn = NSClassFromString(@"UITabBarButton");
    if (uiBtn && [view isKindOfClass:uiBtn]) return YES;
    Class mmItem = NSClassFromString(@"MMTabBarItemView");
    if (mmItem && [view isKindOfClass:mmItem]) return YES;
    Class mmMain = NSClassFromString(@"MMMainTabBarItemView");
    if (mmMain && [view isKindOfClass:mmMain]) return YES;
    return NO;
}

static BOOL NGViewContainsTabButton(UIView *view, NSUInteger depth) {
    if (NGIsTabButtonView(view)) return YES;
    if (depth >= 3) return NO;
    for (UIView *sub in view.subviews) {
        if (NGViewContainsTabButton(sub, depth + 1)) return YES;
    }
    return NO;
}

void NGSetWeChatTabBarBackgroundHidden(UITabBar *bar, BOOL hidden) {
    if (!NSThread.isMainThread || !bar || !NGIsWeChatTabBar(bar)) return;
    CGFloat targetAlpha = hidden ? 0.0 : 1.0;
    SEL bgSel = NSSelectorFromString(@"backgroundView");
    if ([bar respondsToSelector:bgSel]) {
        UIView *bg = ((UIView *(*)(id, SEL))objc_msgSend)(bar, bgSel);
        if ([bg isKindOfClass:UIView.class]) {
            if (bg.alpha != targetAlpha) bg.alpha = targetAlpha;
            if (bg.hidden != hidden) bg.hidden = hidden;
        }
    }
    for (UIView *sub in bar.subviews) {
        if (sub.alpha != targetAlpha) sub.alpha = targetAlpha;
        if (!NGViewContainsTabButton(sub, 0) && sub.hidden != hidden) {
            sub.hidden = hidden;
        }
    }
}

static void NGSetHiddenMM(UITabBar *bar, SEL cmd, BOOL hidden) {
    if (NGMMOrigSetHidden) NGMMOrigSetHidden(bar, cmd, hidden);
    if (NGIsBaseBar(bar) && !NGSystemTabIsCapturing()) {
        [NGSystemTabsBridge syncBar:bar];
        [NGSystemTabsBridge update:bar];
    }
}

typedef void (*NGVoidIMP)(UITabBar *, SEL);
typedef void (*NGSetBgColorIMP)(UITabBar *, SEL, UIColor *, BOOL);
typedef void (*NGSetMaskIMP)(CALayer *, SEL, CALayer *);

static NGVoidIMP NGMMOrigDidMoveToSuperview;
static NGVoidIMP NGMMOrigAddCustomBg;
static NGSetBgColorIMP NGMMOrigSetTabBgColor;
static NGSetMaskIMP NGOrigLayerSetMask;

static void NGSuperviewMM(UITabBar *bar, SEL cmd) {
    if (NGMMOrigDidMoveToSuperview) NGMMOrigDidMoveToSuperview(bar, cmd);
    if (NGIsBaseBar(bar) && !NGSystemTabIsCapturing()) {
        [NGSystemTabsBridge syncBar:bar];
    }
}

static void NGAddCustomBgMM(UITabBar *bar, SEL cmd) {
    if (NGMMOrigAddCustomBg) NGMMOrigAddCustomBg(bar, cmd);
    if (NGIsBaseBar(bar) && !NGSystemTabIsCapturing()) {
        [NGSystemTabsBridge syncBar:bar];
    }
}

static void NGSetTabBgColorMM(UITabBar *bar, SEL cmd, UIColor *color, BOOL useBlur) {
    if (NGMMOrigSetTabBgColor) NGMMOrigSetTabBgColor(bar, cmd, color, useBlur);
    if (NGIsBaseBar(bar) && !NGSystemTabIsCapturing()) {
        [NGSystemTabsBridge syncBar:bar];
    }
}

static void NGSetMask(CALayer *layer, SEL cmd, CALayer *mask) {
    if (NSThread.isMainThread) {
        id delegate = layer.delegate;
        if (delegate && [delegate isKindOfClass:UITabBar.class] && NGIsWeChatTabBar((UITabBar *)delegate)) {
            CALayer *expected = [NGSystemTabsBridge maskForBar:(UITabBar *)delegate];
            if (expected && mask != expected) {
                NGOrigLayerSetMask(layer, cmd, expected);
                return;
            }
        }
    }
    NGOrigLayerSetMask(layer, cmd, mask);
}

static UIView *NGResizableSnapshotView(UITabBar *bar, SEL cmd, CGRect rect, BOOL afterUpdates, UIEdgeInsets capInsets) {
    UIView *glass = NGOverlayForBar(bar);
    if (glass) {
        return NGBuildOverlaySnapshot(bar, glass, CGRectMake(0, 0, rect.size.width, rect.size.height), rect, afterUpdates);
    }
    return NGOrigResizableSnapshot(bar, cmd, rect, afterUpdates, capInsets);
}

static BOOL NGDrawHierarchy(UITabBar *bar, SEL cmd, CGRect rect, BOOL afterUpdates) {
    UIView *glass = NGOverlayForBar(bar);
    if (glass) {
        if (!NGOverlayVisibleForSnapshot(glass)) return YES;
        NGInTabSnapshot = YES;
        CGRect rel = NGOverlayRectInBar(bar, glass);
        CGFloat sx = bar.bounds.size.width > 0 ? rect.size.width / bar.bounds.size.width : 1.0;
        CGFloat sy = bar.bounds.size.height > 0 ? rect.size.height / bar.bounds.size.height : 1.0;
        CGRect target = CGRectMake(rect.origin.x + rel.origin.x * sx,
                                   rect.origin.y + rel.origin.y * sy,
                                   rel.size.width * sx,
                                   rel.size.height * sy);
        BOOL ok = [glass drawViewHierarchyInRect:target afterScreenUpdates:afterUpdates];
        NGInTabSnapshot = NO;
        return ok;
    }
    return NGOrigDrawHierarchy(bar, cmd, rect, afterUpdates);
}

static void NGLayerRenderInContext(CALayer *layer, SEL cmd, CGContextRef ctx) {
    id delegate = layer.delegate;
    if (ctx && delegate && [delegate isKindOfClass:UITabBar.class]) {
        UITabBar *bar = (UITabBar *)delegate;
        UIView *glass = NGOverlayForBar(bar);
        if (glass) {
            if (NGOverlayVisibleForSnapshot(glass)) {
                NGInTabSnapshot = YES;
                CGRect rel = NGOverlayRectInBar(bar, glass);
                if (UIGraphicsGetCurrentContext() == ctx) {
                    [glass drawViewHierarchyInRect:rel afterScreenUpdates:NO];
                } else {
                    CGContextSaveGState(ctx);
                    CGContextTranslateCTM(ctx, rel.origin.x, rel.origin.y);
                    NGOrigLayerRender(glass.layer, cmd, ctx);
                    CGContextRestoreGState(ctx);
                }
                NGInTabSnapshot = NO;
            }
            return;
        }
    }
    NGOrigLayerRender(layer, cmd, ctx);
}

static void NGInstallChecked(Class cls, SEL sel, IMP replacement, IMP *original, unsigned nargs, char expectedRet) {
    Method method = class_getInstanceMethod(cls, sel);
    if (*original || !method || method_getNumberOfArguments(method) != nargs) return;
    char ret[8] = {0};
    method_getReturnType(method, ret, sizeof(ret));
    if (expectedRet == 'B') {
        if (ret[0] != 'B' && ret[0] != 'c') return;
    } else if (ret[0] != expectedRet) {
        return;
    }
    IMP impl = method_getImplementation(method);
    if (!impl || impl == replacement) return;
    *original = impl;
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
    NGInstallChecked(cls, @selector(snapshotViewAfterScreenUpdates:),
                     (IMP)NGSnapshotView, (IMP *)&NGOrigSnapshot, 3, '@');
    NGInstallChecked(cls, @selector(resizableSnapshotViewFromRect:afterScreenUpdates:withCapInsets:),
                     (IMP)NGResizableSnapshotView, (IMP *)&NGOrigResizableSnapshot, 5, '@');
    NGInstallChecked(cls, @selector(drawViewHierarchyInRect:afterScreenUpdates:),
                     (IMP)NGDrawHierarchy, (IMP *)&NGOrigDrawHierarchy, 4, 'B');
    NGInstallChecked(CALayer.class, @selector(renderInContext:),
                     (IMP)NGLayerRenderInContext, (IMP *)&NGOrigLayerRender, 3, 'v');
    Class custom = NSClassFromString(@"MMTabBar");
    if (custom && custom != UITabBar.class && [custom isSubclassOfClass:UITabBar.class]) {
        if (class_getMethodImplementation(custom, @selector(layoutSubviews)) != (IMP)NGLayout) {
            NGInstall(custom, @selector(layoutSubviews), (IMP)NGLayoutMM, &NGMMOrigLayout, 2);
        }
        if (class_getMethodImplementation(custom, @selector(didMoveToWindow)) != (IMP)NGWindow) {
            NGInstall(custom, @selector(didMoveToWindow), (IMP)NGWindowMM, &NGMMOrigWindow, 2);
        }
        if (class_getMethodImplementation(custom, @selector(snapshotViewAfterScreenUpdates:)) != (IMP)NGSnapshotView) {
            NGInstallChecked(custom, @selector(snapshotViewAfterScreenUpdates:),
                             (IMP)NGSnapshotViewMM, (IMP *)&NGMMOrigSnapshot, 3, '@');
        }
        NGInstallChecked(custom, @selector(setHidden:),
                         (IMP)NGSetHiddenMM, (IMP *)&NGMMOrigSetHidden, 3, 'v');
        NGInstallChecked(custom, @selector(didMoveToSuperview),
                         (IMP)NGSuperviewMM, (IMP *)&NGMMOrigDidMoveToSuperview, 2, 'v');
        SEL addBgSel = NSSelectorFromString(@"addCustomBackground");
        if (class_getInstanceMethod(custom, addBgSel)) {
            NGInstallChecked(custom, addBgSel,
                             (IMP)NGAddCustomBgMM, (IMP *)&NGMMOrigAddCustomBg, 2, 'v');
        }
        SEL setBgSel = NSSelectorFromString(@"setTabBarBackgroundColor:useBlur:");
        if (class_getInstanceMethod(custom, setBgSel)) {
            NGInstallChecked(custom, setBgSel,
                             (IMP)NGSetTabBgColorMM, (IMP *)&NGMMOrigSetTabBgColor, 4, 'v');
        }
        NGInstallChecked(CALayer.class, @selector(setMask:),
                         (IMP)NGSetMask, (IMP *)&NGOrigLayerSetMask, 3, 'v');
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
