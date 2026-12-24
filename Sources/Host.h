#pragma once
#import <UIKit/UIKit.h>
#import "TabBarRuntime.h"
#import "LGShaderTypes.h"

NS_ASSUME_NONNULL_BEGIN
NSArray<UIView *> * _Nullable NGSystemTabControls(UITabBar *bar, NSInteger expectedCount);
NSString * _Nullable NGSystemTabButtonTitle(UIView *control, NSString * _Nullable badgeValue);
BOOL NGSystemTabImageIsVisible(UIImage * _Nullable image);
UIImage * _Nullable NGSystemTabButtonImage(UIView *control);
UIImage * _Nullable NGSystemTabBarIconForTab(UITabBar *bar, UIView *control, NSInteger index, NSInteger count);
UIImage * _Nullable NGSystemTabBarIconForState(UITabBar *bar, UIView *control, NSInteger index, NSInteger count, BOOL selected);
NSString * _Nullable NGSystemTabBadgeValue(UITabBar *bar, UIView *control, NSInteger index);
BOOL NGSystemTabItemIsSearch(UITabBarItem *item, UIView *control, NSString * _Nullable title);
UIView *NGSystemTabCreateSearchButton(void (^onTap)(void));
void NGSystemTabConfigureSearchButton(UIView *button,
                                      UIImage * _Nullable icon,
                                      UIImage * _Nullable selectedIcon,
                                      NSString * _Nullable title,
                                      NSString * _Nullable accessibilityLabel,
                                      NSString * _Nullable badge,
                                      UIColor * _Nullable badgeColor,
                                      UIColor *selectedTint,
                                      UIColor *unselectedTint,
                                      BOOL selected,
                                      BOOL enabled,
                                      BOOL dark,
                                      UIUserInterfaceStyle overrideStyle);
void NGSystemTabTeardownSearchButton(UIView *button);
BOOL NGSystemTabIsQQHost(void);
UIView * _Nullable NGSystemTabSecondaryHostView(UITabBar *bar);
UIView * _Nullable NGSystemTabPreferredHostView(UITabBar *bar);
NSInteger NGSystemTabTransitionState(UITabBar *bar);
BOOL NGSystemTabSecondaryHidden(UITabBar *bar);
UIUserInterfaceStyle NGSystemTabEffectiveStyle(UITabBar *bar, UIUserInterfaceStyle baseStyle);
NSUInteger NGSystemTabQQThemeRevision(void);
void NGSystemTabBumpQQThemeRevision(void);
NSArray<NSString *> *NGSystemTabHostThemeNotificationNames(void);
UIColor *NGSystemTabPreferredSelectedTint(UITabBar *bar, UIUserInterfaceStyle effectiveStyle, UIView * _Nullable selectedControl);
UIColor * _Nullable NGSystemTabPreferredUnselectedTint(UITabBar *bar, UIUserInterfaceStyle effectiveStyle);
void NGSystemTabSyncSecondaryMask(UITabBar *bar, BOOL presented);
BOOL NGSystemTabControlSelected(UIView *control);
BOOL NGSystemTabControlEnabled(UIView *control);
NSInteger NGSystemTabSelectedIndex(UITabBar *bar, NSArray<UIView *> *controls);
BOOL NGActivateSystemTabControl(UITabBar *bar, UIView *control, NSInteger index);
void NGSystemTabCaptureBegin(void);
void NGSystemTabCaptureEnd(void);
BOOL NGSystemTabIsCapturing(void);
void NGSystemTabNote(NSString *reason, UITabBar * _Nullable bar);
NSString * _Nullable NGTabResourceBundlePath(void);
void NGSystemTabWatchBarLayer(UITabBar *bar, CALayer *mask);
void NGSystemTabUnwatchBarLayer(UITabBar *bar);
NS_ASSUME_NONNULL_END
