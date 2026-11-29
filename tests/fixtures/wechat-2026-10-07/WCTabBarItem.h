@class NSString, UIImage, UIColor;

@interface WCTabBarItem : NSObject <NSCopying> {
    BOOL _enabled;
    BOOL _showsRedDot;
    NSString *_title;
    UIImage *_image;
    UIImage *_selectedImage;
    UIColor *_titleColor;
    UIColor *_selectedTitleColor;
    NSString *_badgeValue;
    NSString *_accessibilityLabel;
    NSString *_accessibilityHint;
    NSString *_accessibilityIdentifier;
}

@property (copy, nonatomic) NSString *title;
@property (retain, nonatomic) UIImage *image;
@property (retain, nonatomic) UIImage *selectedImage;
@property (retain, nonatomic) UIColor *titleColor;
@property (retain, nonatomic) UIColor *selectedTitleColor;
@property (nonatomic, getter=isEnabled) BOOL enabled;
@property (copy, nonatomic) NSString *badgeValue;
@property (nonatomic) BOOL showsRedDot;
@property (copy, nonatomic) NSString *accessibilityLabel;
@property (copy, nonatomic) NSString *accessibilityHint;
@property (copy, nonatomic) NSString *accessibilityIdentifier;

- (id)title;
- (void)setTitle:(id)a0;
- (id)image;
- (void)setImage:(id)a0;
- (id)selectedImage;
- (void)setSelectedImage:(id)a0;
- (id)titleColor;
- (void)setTitleColor:(id)a0;
- (id)selectedTitleColor;
- (void)setSelectedTitleColor:(id)a0;
- (BOOL)isEnabled;
- (void)setEnabled:(BOOL)a0;
- (id)badgeValue;
- (void)setBadgeValue:(id)a0;
- (BOOL)showsRedDot;
- (void)setShowsRedDot:(BOOL)a0;
- (void).cxx_destruct;

@end
