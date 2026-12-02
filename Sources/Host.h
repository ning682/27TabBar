#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
NSArray<UIView *> * _Nullable NGSystemTabControls(UITabBar *bar, NSInteger expectedCount);
NSString * _Nullable NGSystemTabButtonTitle(UIView *control, NSString * _Nullable badgeValue);
UIImage * _Nullable NGSystemTabButtonImage(UIView *control);
BOOL NGSystemTabControlSelected(UIView *control);
BOOL NGSystemTabControlEnabled(UIView *control);
NSInteger NGSystemTabSelectedIndex(UITabBar *bar, NSArray<UIView *> *controls);
BOOL NGActivateSystemTabControl(UITabBar *bar, UIView *control, NSInteger index);
void NGSystemTabCaptureBegin(void);
void NGSystemTabCaptureEnd(void);
BOOL NGSystemTabIsCapturing(void);
void NGSystemTabNote(NSString *reason, UITabBar * _Nullable bar);
NSString * _Nullable NGTabResourceBundlePath(void);
BOOL NGIsWeChatTabBar(UITabBar *bar);
UIImage * _Nullable NGWeChatCaptureGlassImage(UIView *glass);
UIView *NGWeChatBuildSnapshotContainer(CGRect containerFrame, UIImage * _Nullable image, CGRect imageFrame);
UIImage * _Nullable NGWeChatBuildSnapshotImage(CGSize barSize, UIImage * _Nullable image, CGRect imageFrame);
NS_ASSUME_NONNULL_END