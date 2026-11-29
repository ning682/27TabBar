@class WCTabBarItem, UIImageView, UIView, UILabel;

@interface WCTabBarItemView : UIControl {
    WCTabBarItem *_item;
    UIView *_customContentView;
    UIView *_badgeView;
    UIImageView *_imageView;
    UILabel *_titleLabel;
    UILabel *_badgeLabel;
}

@property (retain, nonatomic) WCTabBarItem *item;
@property (retain, nonatomic) UIView *customContentView;
@property (retain, nonatomic) UIImageView *imageView;
@property (retain, nonatomic) UILabel *titleLabel;
@property (retain, nonatomic) UILabel *badgeLabel;
@property (retain, nonatomic) UIView *badgeView;

- (id)initWithItem:(id)a0;
- (id)initWithItem:(id)a0 contentView:(id)a1;
- (void)setupDefaultContent;
- (void)updateWithItem:(id)a0;
- (void)copyTransitionVisualStateFromView:(id)a0;
- (void)updateAccessibilityTraits;
- (void)updateDefaultContent;
- (id)item;
- (void)setItem:(id)a0;
- (id)customContentView;
- (void)setCustomContentView:(id)a0;
- (id)badgeView;
- (void)setBadgeView:(id)a0;
- (id)imageView;
- (void)setImageView:(id)a0;
- (id)titleLabel;
- (void)setTitleLabel:(id)a0;
- (id)badgeLabel;
- (void)setBadgeLabel:(id)a0;

@end
