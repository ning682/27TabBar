#import "WeChatNativeFixture.h"

@implementation WCTabBarItem
- (instancetype)init { if((self=[super init])){_title=@"Tab";_enabled=YES;_image=[UIImage systemImageNamed:@"circle"];_selectedImage=[UIImage systemImageNamed:@"circle.fill"];_titleColor=UIColor.systemGrayColor;_selectedTitleColor=UIColor.systemGreenColor;}return self; }
@end

@implementation WCTabBarItemView
- (instancetype)initWithFrame:(CGRect)frame {
    if((self=[super initWithFrame:frame])){
        _imageView=[UIImageView new];_imageView.contentMode=UIViewContentModeScaleAspectFit;_imageView.frame=CGRectMake(frame.size.width/2-12,5,24,24);_imageView.userInteractionEnabled=NO;[self addSubview:_imageView];
        _titleLabel=[UILabel new];_titleLabel.font=[UIFont systemFontOfSize:10];_titleLabel.textAlignment=NSTextAlignmentCenter;_titleLabel.frame=CGRectMake(0,32,frame.size.width,18);_titleLabel.userInteractionEnabled=NO;[self addSubview:_titleLabel];
        _badgeView=[UIView new];_badgeView.frame=CGRectMake(frame.size.width-13,2,7,7);_badgeView.layer.cornerRadius=3.5;_badgeView.backgroundColor=UIColor.systemRedColor;_badgeView.hidden=YES;_badgeView.userInteractionEnabled=NO;[self addSubview:_badgeView];
    }return self;
}
- (void)updateWithItem:(WCTabBarItem *)item { self.item=item;self.enabled=item.isEnabled;self.imageView.image=item.image;self.titleLabel.text=item.title;self.titleLabel.textColor=item.titleColor;self.badgeLabel.text=item.badgeValue;self.badgeView.hidden=!(item.showsRedDot || item.badgeValue.length); }
@end

@implementation WCTabBarView
- (WCTabBarItemView *)itemViewAtIndex:(NSUInteger)index { return index<self.itemViews.count?self.itemViews[index]:nil; }
- (void)onItemViewTouchUpInside:(id)sender {
    if(![sender isKindOfClass:UIControl.class])return;
    UIControl *control=sender;NSInteger index=control.tag;
    if(!control.enabled || index<0 || (NSUInteger)index>=self.tabItems.count || !self.itemSelectionHandler)return;
    self.itemSelectionHandler((NSUInteger)index);
}
@end

@implementation WCTabBarController
@synthesize selectedIndex=_selectedIndex, selectedViewController=_selectedViewController;
- (void)setSelectedIndex:(NSUInteger)index { _selectedIndex=index;_selectedViewController=index<self.viewControllers.count?self.viewControllers[index]:nil; }
- (UIViewController *)selectedViewController { return _selectedViewController; }
- (void)setSelectedViewController:(UIViewController *)controller { _selectedViewController=controller; }
- (BOOL)compatibilityShouldSelectViewController:(UIViewController *)vc atIndex:(NSUInteger)index { self.shouldSelectCalls++;return self.allowSelection && index<self.viewControllers.count && self.viewControllers[index]==vc; }
- (void)compatibilityDidSelectViewController:(UIViewController *)vc atIndex:(NSUInteger)index previousIndex:(NSUInteger)previous { (void)vc;(void)index;(void)previous;self.didSelectCalls++; }
- (void)handleUserSelectionAtIndex:(NSUInteger)index {
    self.userSelectionCalls++;
    if(index>=self.viewControllers.count)return;
    UIViewController *target=self.viewControllers[index];NSUInteger previous=self.selectedIndex;
    if(![self compatibilityShouldSelectViewController:target atIndex:index])return;
    self.selectedIndex=index;self.tabBarView.selectedIndex=index;
    [self compatibilityDidSelectViewController:target atIndex:index previousIndex:previous];
    [self didCompleteUserSelectionOfViewController:target];
}
- (void)didCompleteUserSelectionOfViewController:(UIViewController *)vc { (void)vc; }
@end

@implementation NewMainTabBarViewController
- (void)viewDidLoad {
    [super viewDidLoad];self.allowSelection=YES;
    self.viewControllers=@[[UIViewController new],[UIViewController new],[UIViewController new],[UIViewController new]];
    WCTabBarView *bar=[[WCTabBarView alloc]initWithFrame:CGRectMake(0,self.view.bounds.size.height-83,self.view.bounds.size.width,83)];
    NSMutableArray *models=[NSMutableArray array],*views=[NSMutableArray array];
    for(NSUInteger i=0;i<4;i++){
        WCTabBarItem *model=[WCTabBarItem new];model.title=@[@"WeChat",@"Contacts",@"Discover",@"Me"][i];
        WCTabBarItemView *item=[[WCTabBarItemView alloc]initWithFrame:CGRectMake((CGFloat)i*self.view.bounds.size.width/4,0,self.view.bounds.size.width/4,83)];item.tag=(NSInteger)i;
        [item updateWithItem:model];[bar addSubview:item];[models addObject:model];[views addObject:item];
    }
    bar.tabItems=models;bar.itemViews=views;
    __weak NewMainTabBarViewController *weakSelf=self;
    bar.itemSelectionHandler=^(NSUInteger index){[weakSelf handleUserSelectionAtIndex:index];};
    self.tabBarView=bar;[self.view addSubview:bar];
}
- (void)viewDidLayoutSubviews { [super viewDidLayoutSubviews];CGFloat w=self.view.bounds.size.width,h=83;self.tabBarView.frame=CGRectMake(0,self.view.bounds.size.height-h,w,h);for(NSUInteger i=0;i<4;i++)self.tabBarView.itemViews[i].frame=CGRectMake((CGFloat)i*w/4,0,w/4,h); }
@end

@implementation NGFixtureTouch
- (CGPoint)locationInView:(UIView *)view { return [view convertPoint:self.fixturePoint fromView:self.fixtureWindow]; }
- (NSTimeInterval)timestamp { return self.fixtureTimestamp; }
@end
