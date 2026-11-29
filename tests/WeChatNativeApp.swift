import UIKit

private enum FixtureFailure:Error{case check(String)}
@main final class WeChatNativeTestApp:UIResponder,UIApplicationDelegate{
    var window:UIWindow?
    private var checks=0
    private var trace:[String]=[]
    private func check(_ value:@autoclosure()->Bool,_ message:String)throws{guard value() else{throw FixtureFailure.check(message)};checks += 1}
    func application(_ application:UIApplication,didFinishLaunchingWithOptions options:[UIApplication.LaunchOptionsKey:Any]?)->Bool{
        let win=UIWindow(frame:UIScreen.main.bounds);let owner=NewMainTabBarViewController();win.rootViewController=owner;window=win;win.makeKeyAndVisible()
        Task{@MainActor in try? await Task.sleep(nanoseconds:900_000_000);await runTests()}
        return true
    }
    @MainActor private func runTests()async{
        var result:[String:Any]
        do{
            guard let win=window,let owner=win.rootViewController as? NewMainTabBarViewController,let bar=owner.tabBarView else{throw FixtureFailure.check("fixture missing")}
            win.layoutIfNeeded()
            for model in bar.tabItems{try check(model.isEnabled,"business model unexpectedly disabled")}
            // Match the reported device state exactly: presentation controls disabled, business tabs enabled.
            for view in bar.itemViews{view.isEnabled=false}
            WeChatTabsBridge.update(bar)
            guard let touchHost=win.subviews.first(where:{$0.subviews.contains(where:{$0 is TheseusTabBar})}),
                  let glass=touchHost.subviews.compactMap({$0 as? TheseusTabBar}).first else{throw FixtureFailure.check("production adapter did not mount")}
            let points=(0..<4).map{i in glass.convert(CGPoint(x:glass.bounds.width*(CGFloat(i)+0.5)/4,y:glass.bounds.midY),to:win)}
            for p in points{try check(win.hitTest(p,with:nil)===touchHost,"window hit test missed transparent touch host")}
            let productionTrace=glass.ngInputTrace
            glass.ngInputTrace={message in self.trace.append(message);productionTrace?(message)}
            let touch=NGFixtureTouch();touch.fixtureWindow=win;touch.fixtureTimestamp=CACurrentMediaTime()
            func send(_ start:Int,_ end:Int,cancel:Bool=false)async{
                touch.fixturePoint=points[start];touch.fixtureTimestamp += 0.08;touchHost.touchesBegan([touch],with:nil)
                if start != end{touch.fixturePoint=points[end];touch.fixtureTimestamp += 0.12;touchHost.touchesMoved([touch],with:nil)}
                if cancel{touchHost.touchesCancelled([touch],with:nil)}else{touchHost.touchesEnded([touch],with:nil)}
                try? await Task.sleep(nanoseconds:180_000_000)
            }
            for target in [1,3,0,2]{
                let before=owner.userSelectionCalls
                await send(target,target)
                try check(owner.userSelectionCalls==before+1,"tap did not invoke WCTabBarController user route once")
                try check(owner.selectedIndex==target && bar.selectedIndex==target && glass.selectedIndex==target,"tap readback did not follow controller")
                try check(bar.itemViews.allSatisfy{!$0.isEnabled},"adapter force-enabled native controls")
            }
            for target in [3,0,2,1]{
                let before=owner.userSelectionCalls
                await send(Int(owner.selectedIndex),target)
                try check(owner.userSelectionCalls==before+1,"drag did not invoke controller user route once")
                try check(owner.selectedIndex==target && glass.selectedIndex==target,"drag selection readback mismatch")
            }
            let shouldBefore=owner.shouldSelectCalls,didBefore=owner.didSelectCalls,callsBefore=owner.userSelectionCalls
            owner.allowSelection=false;await send(2,0)
            try check(owner.userSelectionCalls==callsBefore+1 && owner.shouldSelectCalls==shouldBefore+1,"controller permission callback was bypassed")
            try check(owner.didSelectCalls==didBefore && owner.selectedIndex==1 && glass.selectedIndex==1,"rejected selection changed page")
            owner.allowSelection=true
            bar.tabItems[0].isEnabled=false
            WeChatTabsBridge.update(bar)
            let disabledBefore=owner.userSelectionCalls;await send(0,0)
            try check(owner.userSelectionCalls==disabledBefore,"disabled business item was submitted")
            bar.tabItems[0].isEnabled=true;WeChatTabsBridge.update(bar)
            let cancelBefore=owner.userSelectionCalls;await send(2,3,cancel:true)
            try check(owner.userSelectionCalls==cancelBefore,"cancelled drag was submitted")
            result=["status":"passed","checks":checks,"device_test":false,"fixture_inherits":"NewMainTabBarViewController : WCTabBarController","touch":"synthetic UITouch through production host","native_controls":"all disabled during accepted taps and drags","selection_route":"handleUserSelectionAtIndex: -> compatibilityShouldSelect -> selectedIndex/didSelect"]
        }catch{result=["status":"failed","checks":checks,"reason":String(describing:error),"device_test":false]}
        result["input_trace"]=trace
        let url=FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("wechat-header-native-result.json")
        if let data=try? JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]){try? data.write(to:url)}
        print(result)
        exit(result["status"] as? String == "passed" ? 0:1)
    }
}
