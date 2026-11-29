import UIKit
import Darwin

private enum TestFailure: Error { case check(String) }

@main final class WeChatNativeTestApp: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private var checks = 0
    private func check(_ condition: @autoclosure () -> Bool, _ reason: String) throws {
        guard condition() else { throw TestFailure.check(reason) }
        checks += 1
    }
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = NewMainTabBarViewController()
        self.window = window
        window.makeKeyAndVisible()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await self.runTests()
        }
        return true
    }
    private func runTests() async {
        var result: [String: Any]
        var inputTrace: [String] = []
        do {
            guard let window, let owner = window.rootViewController as? NewMainTabBarViewController,
                  let bar = owner.tabBarView else { throw TestFailure.check("fixture missing") }
            window.layoutIfNeeded()
            // Exact 0.2.40 device state: both models enabled, all native controls disabled.
            // The replacement owns input and the controller owns business selection.
            for index in 0..<4 {
                bar.tabItems[index].isEnabled = true
                bar.items[index].isEnabled = true
                bar.itemViews[index].isEnabled = false
            }
            WeChatTabsBridge.update(bar)
            let host = window.subviews.first { $0.subviews.contains { $0 is TheseusTabBar } }
            guard let host, let glass = host.subviews.compactMap({ $0 as? TheseusTabBar }).first else {
                throw TestFailure.check("production bridge did not mount overlay")
            }
            glass.layoutIfNeeded()
            let productionTrace = glass.ngInputTrace
            glass.ngInputTrace = { text in inputTrace.append(text); productionTrace?(text) }
            try check(glass.items.count == 4, "production items missing")
            try check(glass.items.allSatisfy { $0.ngEnabled }, "disabled native buttons vetoed controller input")
            try check(host.superview === window, "host not in native UIWindow")
            let points = (0..<4).map { index in glass.convert(CGPoint(x: glass.bounds.width * (CGFloat(index) + 0.5) / 4, y: glass.bounds.midY), to: window) }
            for point in points { try check(window.hitTest(point, with: nil) === host, "UIKit did not hit input host") }
            try check(window.hitTest(CGPoint(x: 20, y: 100), with: nil) !== host, "host intercepted content")
            let input = NGTestTouch()
            input.testWindow = window
            func touch(_ start: Int, _ end: Int, cancel: Bool = false) async {
                input.testPoint = points[start]; input.testTimestamp += 1
                host.touchesBegan([input], with: nil)
                input.testTimestamp += 0.1; input.testPoint = points[end]
                if start != end { host.touchesMoved([input], with: nil) }
                if cancel { host.touchesCancelled([input], with: nil) }
                else { host.touchesEnded([input], with: nil) }
                try? await Task.sleep(nanoseconds: 180_000_000)
            }
            for target in [1, 3, 0, 2] {
                let before = owner.userSelectionCalls
                await touch(target, target)
                try check(owner.userSelectionCalls == before + 1, "tap did not enter controller user selection")
                try check(owner.selectedIndex == UInt(target) && bar.selectedIndex == UInt(target) && glass.selectedIndex == target, "tap readback mismatch")
            }
            for target in [3, 0, 2, 1] {
                let before = owner.userSelectionCalls
                await touch(Int(bar.selectedIndex), target)
                try check(owner.userSelectionCalls == before + 1, "drag did not enter controller user selection exactly once")
                try check(owner.selectedIndex == UInt(target) && bar.selectedIndex == UInt(target) && glass.selectedIndex == target, "drag readback mismatch")
            }
            WeChatTabsBridge.update(bar)
            try check(glass.items[2].ngEnabled, "enabled model blocked by disabled presentation control")
            await touch(2, 2)
            try check(bar.selectedIndex == 2 && glass.selectedIndex == 2, "controller selection failed with disabled native button")
            bar.items[0].isEnabled = true
            bar.tabItems[0].isEnabled = true
            let movingTouch = NGTestTouch()
            movingTouch.testWindow = window
            movingTouch.testTimestamp = input.testTimestamp + 1
            movingTouch.testPoint = points[1]
            host.touchesBegan([movingTouch], with: nil)
            movingTouch.testTimestamp += 0.1
            movingTouch.testPoint = points[2]
            host.touchesMoved([movingTouch], with: nil)
            host.touchesEnded([movingTouch], with: nil)
            try check(glass.ngHostIsInteracting, "release animation was not active for eligibility regression")
            bar.tabItems[0].isEnabled = false
            WeChatTabsBridge.update(bar)
            try check(!glass.items[0].ngEnabled, "controller model disabled ignored during release animation")
            try? await Task.sleep(nanoseconds: 180_000_000)
            bar.tabItems[0].isEnabled = true
            WeChatTabsBridge.update(bar)
            try check(glass.items[0].ngEnabled, "controller model re-enable was not propagated")
            bar.tabItems[0].isEnabled = false
            WeChatTabsBridge.update(bar)
            try check(!glass.items[0].ngEnabled, "controller model disabled ignored")
            let beforeDisabled = owner.userSelectionCalls
            await touch(0, 0)
            try check(owner.userSelectionCalls == beforeDisabled && bar.selectedIndex == 2, "disabled business item submitted")
            bar.tabItems[0].isEnabled = true
            WeChatTabsBridge.update(bar)
            bar.rejectSelection = true
            let rejectedBefore = owner.userSelectionCalls
            let completedBefore = owner.completedSelections
            await touch(3, 3)
            try check(owner.userSelectionCalls == rejectedBefore + 1, "rejected selection not submitted exactly once")
            try check(owner.completedSelections == completedBefore, "shouldSelect rejection completed selection")
            try check(bar.selectedIndex == 2 && owner.selectedIndex == 2 && glass.selectedIndex == 2, "native rejection was overwritten")
            try check(bar.calls == 0, "controller path fell back through disabled native buttons")
            try check(bar.itemViews.allSatisfy { !$0.isEnabled }, "adapter force-enabled native controls")
            bar.rejectSelection = false
            let beforeCancel = owner.userSelectionCalls
            await touch(1, 3, cancel: true)
            try check(owner.userSelectionCalls == beforeCancel && bar.selectedIndex == 2, "cancelled drag committed")
            let mask = bar.layer.mask
            try check(mask != nil, "native view not masked")
            WeChatTabsBridge.detach(bar)
            try check(host.superview == nil && bar.layer.mask == nil, "detach left input host or mask")
            result = ["status": "passed", "checks": checks, "ui": "real UIKit window and controls", "input": "synthetic UITouch through production touches handlers", "device_test": false]
        } catch {
            result = ["status": "failed", "checks": checks, "reason": String(describing: error)]
        }
        result["input_trace"] = inputTrace
        let output = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("wechat-native-result.json")
        try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: output)
        print(result)
        exit(result["status"] as? String == "passed" ? 0 : 1)
    }
}
