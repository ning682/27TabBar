#import "Host.h"

@interface WCTabBarItem : NSObject
@property(nonatomic,copy) NSString *title;
@property(nonatomic,strong) UIImage *image;
@property(nonatomic,strong) UIImage *selectedImage;
@property(nonatomic,strong) UIColor *titleColor;
@property(nonatomic,strong) UIColor *selectedTitleColor;
@property(nonatomic,getter=isEnabled) BOOL enabled;
@property(nonatomic,copy) NSString *badgeValue;
@property(nonatomic) BOOL showsRedDot;
@property(nonatomic,copy) NSString *accessibilityLabel;
@end

@interface WCTabBarItemView : UIControl
@property(nonatomic,strong) WCTabBarItem *item;
@property(nonatomic,strong) UIImageView *imageView;
@property(nonatomic,strong) UILabel *titleLabel;
@property(nonatomic,strong) UILabel *badgeLabel;
@property(nonatomic,strong) UIView *badgeView;
- (void)updateWithItem:(WCTabBarItem *)item;
@end

@interface WCTabBarView : UIView
@property(nonatomic,copy) NSArray<WCTabBarItem *> *tabItems;
@property(nonatomic,copy) NSArray<WCTabBarItemView *> *itemViews;
@property(nonatomic) NSUInteger selectedIndex;
@property(nonatomic,copy) void (^itemSelectionHandler)(NSUInteger index);
- (WCTabBarItemView *)itemViewAtIndex:(NSUInteger)index;
- (void)onItemViewTouchUpInside:(id)sender;
@end

@interface WCTabBarController : UIViewController
@property(nonatomic,copy) NSArray<UIViewController *> *viewControllers;
@property(nonatomic,strong) UIViewController *selectedViewController;
@property(nonatomic) NSUInteger selectedIndex;
@property(nonatomic,strong) WCTabBarView *tabBarView;
@property(nonatomic) NSUInteger shouldSelectCalls;
@property(nonatomic) NSUInteger didSelectCalls;
@property(nonatomic) NSUInteger userSelectionCalls;
@property(nonatomic) BOOL allowSelection;
- (BOOL)compatibilityShouldSelectViewController:(UIViewController *)vc atIndex:(NSUInteger)index;
- (void)compatibilityDidSelectViewController:(UIViewController *)vc atIndex:(NSUInteger)index previousIndex:(NSUInteger)previous;
- (void)handleUserSelectionAtIndex:(NSUInteger)index;
@end

@interface NewMainTabBarViewController : WCTabBarController
@end

@interface NGFixtureTouch : UITouch
@property(nonatomic,weak) UIWindow *fixtureWindow;
@property(nonatomic) CGPoint fixturePoint;
@property(nonatomic) NSTimeInterval fixtureTimestamp;
@end
