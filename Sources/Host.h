#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
NSArray<UIControl *> * _Nullable NGSystemTabControls(UITabBar *bar, NSInteger expectedCount);
NSString * _Nullable NGSystemTabButtonTitle(UIControl *control, NSString * _Nullable badgeValue);
UIImage * _Nullable NGSystemTabButtonImage(UIControl *control);
BOOL NGActivateSystemTabControl(UITabBar *bar, UIControl *control);
void NGSystemTabCaptureBegin(void);
void NGSystemTabCaptureEnd(void);
BOOL NGSystemTabIsCapturing(void);
void NGSystemTabNote(NSString *reason, UITabBar * _Nullable bar);

@interface NGWeChatTabEntry : NSObject
@property(nonatomic, strong) id identity;
@property(nonatomic, copy, nullable) NSString *title;
@property(nonatomic, strong, nullable) UIImage *image;
@property(nonatomic, strong, nullable) UIImage *selectedImage;
@property(nonatomic, copy, nullable) NSString *accessibilityLabel;
@property(nonatomic, copy, nullable) NSString *badge;
@property(nonatomic, strong, nullable) UIColor *titleColor;
@property(nonatomic, strong, nullable) UIColor *selectedTitleColor;
@property(nonatomic) BOOL enabled;
@property(nonatomic) BOOL redDot;
@end
@interface NGWeChatTabSnapshot : NSObject
@property(nonatomic, copy) NSArray<NGWeChatTabEntry *> *entries;
@property(nonatomic) NSInteger selectedIndex;
@end
BOOL NGIsWeChatProcess(void);
NGWeChatTabSnapshot * _Nullable NGWeChatCopyTabs(UIView *bar);
NSInteger NGWeChatActivateTab(UIView *bar, NSInteger index);
NSString * _Nullable NGWeChatInputState(UIView *bar);
void NGWeChatNote(NSString *message);
void NGWeChatInstallHooks(void);

NSString * _Nullable NGTabResourceBundlePath(void);
NS_ASSUME_NONNULL_END
