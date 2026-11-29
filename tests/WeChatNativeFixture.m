#import "WeChatNativeFixture.h"

@implementation WCTabBarItem
- (instancetype)init {
    if ((self=[super init])) {
        _title=@"Tab"; _enabled=YES;
        _image=[UIImage systemImageNamed:@"circle"];
        _selectedImage=[UIImage systemImageNamed:@"circle.fill"];
        _selectedTitleColor=UIColor.systemGreenColor;
    }
    return self;
}
@end
@implementation WCTabBarItemView
@end
@implementation WCTabBarView
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self=[super initWithFrame:frame])) {
        NSMutableArray *models=[NSMutableArray array], *compatibility=[NSMutableArray array], *views=[NSMutableArray array];
        for (NSUInteger i=0;i<4;i++) {
            WCTabBarItem *item=[WCTabBarItem new]; item.title=[NSString stringWithFormat:@"Tab%lu",(unsigned long)i];
            UITabBarItem *native=[[UITabBarItem alloc] initWithTitle:item.title image:item.image selectedImage:item.selectedImage];
            WCTabBarItemView *view=[[WCTabBarItemView alloc] initWithFrame:CGRectMake(i*frame.size.width/4,0,frame.size.width/4,63)];
            view.item=item; view.tag=(NSInteger)i; [self addSubview:view];
            [models addObject:item]; [compatibility addObject:native]; [views addObject:view];
        }
        _tabItems=models; _items=compatibility; _itemViews=views;
        __weak WCTabBarView *weakSelf=self;
        _itemSelectionHandler=^(NSUInteger index){ if (!weakSelf.rejectSelection) weakSelf.selectedIndex=index; };
    }
    return self;
}
- (WCTabBarItemView *)itemViewAtIndex:(NSUInteger)index { return self.itemViews[index]; }
- (void)onItemViewTouchUpInside:(UIControl *)sender {
    if (!sender.enabled || sender.tag<0 || (NSUInteger)sender.tag>=self.tabItems.count || !self.itemSelectionHandler) return;
    self.calls++; self.itemSelectionHandler((NSUInteger)sender.tag);
}
@end
@implementation WCTabBarController
- (UIViewController *)selectedViewController {
    return self.selectedIndex < self.viewControllers.count ? self.viewControllers[self.selectedIndex] : nil;
}
- (BOOL)compatibilityShouldSelectViewController:(UIViewController *)controller atIndex:(NSUInteger)index {
    return !self.tabBarView.rejectSelection && index < self.viewControllers.count && self.viewControllers[index] == controller;
}
- (void)handleUserSelectionAtIndex:(NSUInteger)index {
    self.userSelectionCalls++;
    if (index >= self.viewControllers.count) return;
    UIViewController *target = self.viewControllers[index];
    if (![self compatibilityShouldSelectViewController:target atIndex:index]) return;
    self.selectedIndex = index;
    self.tabBarView.selectedIndex = index;
    self.completedSelections++;
}
@end
@implementation NewMainTabBarViewController
- (void)viewDidLoad {
    [super viewDidLoad]; self.view.backgroundColor=UIColor.whiteColor;
    self.viewControllers=@[[UIViewController new],[UIViewController new],[UIViewController new],[UIViewController new]];
    self.tabBarView=[[WCTabBarView alloc] initWithFrame:CGRectMake(0,self.view.bounds.size.height-83,self.view.bounds.size.width,83)];
    __weak NewMainTabBarViewController *weakSelf=self;
    self.tabBarView.itemSelectionHandler=^(NSUInteger index){ [weakSelf handleUserSelectionAtIndex:index]; };
    [self.view addSubview:self.tabBarView];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    self.tabBarView.frame=CGRectMake(0,self.view.bounds.size.height-83,self.view.bounds.size.width,83);
}
@end
@implementation NGTestTouch
- (CGPoint)locationInView:(UIView *)view { return [view convertPoint:self.testPoint fromView:self.testWindow]; }
- (NSTimeInterval)timestamp { return self.testTimestamp; }
@end
