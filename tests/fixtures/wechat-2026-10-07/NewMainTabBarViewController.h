@class MMTabbarItem, MoreViewController, NSString, NSArray, NewMainFrameViewController, NSMutableArray, ContactsViewController, FindFriendEntryViewController;
@protocol MainTabBarControllerDelegate;

@interface NewMainTabBarViewController : WCTabBarController <UITabBarControllerDelegate, WCLazyInitObjectProtocol, MMNewTipsMgrExt, MainTabBarControllerProtocol> {
    unsigned int m_whatHasInit;
    NewMainFrameViewController *m_mainFrameViewController;
    MMTabbarItem *m_mainFrameTabItem;
    ContactsViewController *m_contactsViewController;
    MMTabbarItem *m_contacsTabItem;
    FindFriendEntryViewController *m_findFriendEntryViewController;
    MMTabbarItem *m_findFrientTabItem;
    MoreViewController *m_moreViewController;
    MMTabbarItem *m_moreTabItem;
    NSMutableArray *m_arrViewController;
    BOOL haveLazyInit;
    BOOL _mainFrameTabInteractionsEnabled;
    id<MainTabBarControllerDelegate> _mainDelegate;
}

@property (nonatomic) BOOL mainFrameTabInteractionsEnabled;
@property (weak, nonatomic) id<MainTabBarControllerDelegate> mainDelegate;
@property (nonatomic) BOOL haveLazyInit;

- (id)getCurrentViewController;
- (id)tabBarItemAtIndex:(unsigned long long)a0;
- (void)moveFromToTabIndex:(unsigned long long)a0 lastSelectedIsFindPage:(BOOL)a1;
- (void)OnMainFrameDoubleClicked:(id)a0;
- (void)OnMainFrameSingleClicked:(id)a0;
- (void)OnMainFrameLongPressed:(id)a0;
- (void)OnMainTabBarHiddenChange:(BOOL)a0;
- (BOOL)tabBarController:(id)a0 shouldSelectViewController:(id)a1;
- (void)tabBarController:(id)a0 didSelectViewController:(id)a1;
- (void)preloadRedDotLogic:(BOOL)a0 selectedIndex:(unsigned long long)a1 findFriendPageIndex:(long long)a2;
- (void)checkDBCorrupt;
- (id)tabBarController:(id)a0 animationControllerForTransitionFromViewController:(id)a1 toViewController:(id)a2;
- (void)makeSureFrame;
- (void)setMainFrameTabInteractionsEnabled:(BOOL)a0;
- (void)handleMoreTabLongPress;
- (void)p_tryToInitAllControllers;
- (void)p_createTabBarItems;
- (void)p_createSlimViewControllers;
- (id)p_getNewMainFrameViewController;
- (void)p_createNewMainFrameViewController;
- (id)p_getContactsViewController;
- (void)p_createContactsViewController;
- (id)p_getFindFriendEntryViewController;
- (void)p_createFindFriendViewController;
- (id)p_getMoreViewController;
- (void)p_createMoreViewController;
- (void)onCaptureScreen:(id)a0;
- (id)mainDelegate;
- (void)setMainDelegate:(id)a0;
- (BOOL)mainFrameTabInteractionsEnabled;

@end
