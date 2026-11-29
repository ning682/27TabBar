import UIKit
import QuartzCore

private struct WeChatTabData: Equatable {
    let identity: ObjectIdentifier
    let title: String
    let image: UIImage?
    let selectedImage: UIImage?
    let badge: String?
    let label: String?
    let enabled: Bool
    let redDot: Bool

    init(_ entry: NGWeChatTabEntry) {
        identity = ObjectIdentifier(entry.identity as AnyObject)
        title = entry.title ?? ""
        image = entry.image
        selectedImage = entry.selectedImage
        badge = entry.badge
        label = entry.label
        enabled = entry.enabled
        redDot = entry.redDot
    }

    func makeItem() -> TheseusTabBarItem {
        var item = TheseusTabBarItem(icon: image, selectedIcon: selectedImage, title: title)
        item.ngBadge = badge
        item.ngBadgeColor = .systemRed
        item.ngLabel = label ?? title
        item.ngEnabled = enabled
        return item
    }
}

// Own the touch boundary above the native WeChat container. The WeChat parent
// may hit-test only its own native controls and cancel descendant gestures.
@MainActor private enum WeChatTouchTrace {
    private static var counts: [String: Int] = [:]
    private static let io = DispatchQueue(label: "com.ning.27tabbar.wechat-trace", qos: .utility)
    static func note(_ event: String, _ detail: String = "") {
        let count = counts[event, default: 0]
        guard count < 8 else { return }
        counts[event] = count + 1
        let line = "0.2.41 \(event) \(detail)\n"
        guard let bytes = line.data(using: .utf8),
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let url = caches.appendingPathComponent("27TabBar-WeChat.log")
        io.async {
            if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
            guard let file = try? FileHandle(forWritingTo: url) else { return }
            defer { try? file.close() }
            do { try file.seekToEnd(); try file.write(contentsOf: bytes) } catch {}
        }
    }
}

@MainActor private final class WeChatTouchHost: UIView {
    weak var sourceBar: UIView?
    weak var target: TheseusTabBar?
    private var activeTouch: UITouch?
    private var lastPoint: CGPoint = .zero
    private var lastTime: TimeInterval = 0

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.02, isUserInteractionEnabled,
              let bar = sourceBar, let target, let window, bar.window === window,
              !target.isHidden, target.alpha > 0.02, target.isUserInteractionEnabled else { return nil }
        var ancestor: UIView? = bar
        while let view = ancestor {
            guard !view.isHidden, view.alpha > 0.02, view.isUserInteractionEnabled else { return nil }
            if view === window { break }
            ancestor = view.superview
        }
        let local = target.convert(point, from: self)
        guard target.point(inside: local, with: event) else { return nil }
        WeChatTouchTrace.note("touch-routed", "direct")
        return self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let touch = touches.first, let target else { return }
        activeTouch = touch
        let point = touch.location(in: target)
        lastPoint = point
        lastTime = touch.timestamp
        target.scriptedTouchBegan(at: point)
        WeChatTouchTrace.note("direct-began", "x=\(Int(point.x))")
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first(where: { $0 === activeTouch }), let target else { return }
        let point = touch.location(in: target)
        let dt = max(touch.timestamp - lastTime, 1.0 / 240.0)
        let velocity = CGPoint(x: (point.x - lastPoint.x) / dt, y: (point.y - lastPoint.y) / dt)
        lastPoint = point
        lastTime = touch.timestamp
        target.scriptedTouchMoved(to: point, velocity: velocity)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first(where: { $0 === activeTouch }), let target else { return }
        let point = touch.location(in: target)
        target.scriptedTouchEnded(at: point)
        WeChatTouchTrace.note("direct-ended", "x=\(Int(point.x))")
        activeTouch = nil
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first(where: { $0 === activeTouch }), let target else { return }
        target.scriptedTouchCancelled()
        WeChatTouchTrace.note("direct-cancelled")
        activeTouch = nil
    }
}

@MainActor private final class WeChatTabsState {
    weak var native: UIView?
    let glass = TheseusTabBar(frame: .zero)
    let touchHost = WeChatTouchHost(frame: .zero)
    let nativeMask = CALayer()
    let originalMask: CALayer?
    private var timer: Timer?
    private var data: [WeChatTabData] = []
    private var dots: [UIView] = []
    private var activationPending = false
    private var stopped = false
    private(set) var presented = false
    private(set) var sourceFrame = CGRect.zero

    init(_ bar: UIView) {
        native = bar
        originalMask = bar.layer.mask
        nativeMask.backgroundColor = UIColor.clear.cgColor
        glass.autoresizingMask = []
        touchHost.backgroundColor = .clear
        touchHost.clipsToBounds = false
        touchHost.isUserInteractionEnabled = true
        touchHost.isAccessibilityElement = false
        touchHost.sourceBar = bar
        touchHost.target = glass
        glass.barHeight = 63
        glass.ngUseHostPosition = true
        glass.ngExcludedBar = bar
        glass.ngActivateNative = { [weak self] index in self?.activate(index) }
        glass.ngInputTrace = { message in
            let stage = String(message.prefix(while: { $0 != " " }))
            WeChatTouchTrace.note("theseus-" + stage, message)
        }
        for _ in 0..<4 {
            let dot = UIView()
            dot.backgroundColor = .systemRed
            dot.isUserInteractionEnabled = false
            dot.isAccessibilityElement = false
            dot.layer.cornerRadius = 3
            dot.isHidden = true
            glass.addSubview(dot)
            dots.append(dot)
        }
    }

    deinit { timer?.invalidate() }

    private func mount(_ bar: UIView, window: UIWindow) {
        touchHost.frame = window.bounds
        touchHost.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        var branch: UIView = bar
        while let parent = branch.superview, parent !== window { branch = parent }
        guard branch.superview === window else { return }
        touchHost.isHidden = false
        if touchHost.superview !== window {
            touchHost.removeFromSuperview()
            window.insertSubview(touchHost, aboveSubview: branch)
        } else if let source = window.subviews.firstIndex(where: { $0 === branch }),
                  let host = window.subviews.firstIndex(where: { $0 === touchHost }), host <= source {
            window.insertSubview(touchHost, aboveSubview: branch)
        }
        if glass.superview !== touchHost { touchHost.addSubview(glass) }
    }

    func attach(_ bar: UIView, window: UIWindow, frame: CGRect) {
        sourceFrame = frame
        mount(bar, window: window)
        glass.ngApplyHostFrame(touchHost.convert(frame, from: window))
        WeChatTouchTrace.note("mounted-window-host", "frame=\(frame) gestures=\(glass.gestureRecognizers?.count ?? 0)")
        timer = Timer(timeInterval: 1.0 / 12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let bar = self.native, !self.stopped else { return }
                WeChatTabsBridge.update(bar)
            }
        }
        timer?.tolerance = 0.02
        if let timer { RunLoop.main.add(timer, forMode: .common) }
    }

    func apply(_ snapshot: NGWeChatTabSnapshot, bar: UIView, window: UIWindow, frame: CGRect) {
        guard !stopped else { return }
        mount(bar, window: window)
        if glass.overrideUserInterfaceStyle != bar.overrideUserInterfaceStyle {
            glass.overrideUserInterfaceStyle = bar.overrideUserInterfaceStyle
        }
        if !glass.ngHostIsInteracting && sourceFrame != frame {
            sourceFrame = frame
            glass.ngApplyHostFrame(touchHost.convert(frame, from: window))
        }
        // Eligibility must update even while the release animation is running.
        // It does not rebuild item views or change the lens animation.
        glass.ngRefreshEnabledStates(snapshot.entries.map { $0.enabled })
        if !glass.ngHostIsInteracting && !activationPending {
            let next = snapshot.entries.map { WeChatTabData($0) }
            if data != next {
                if data.map(\.identity) == next.map(\.identity) {
                    glass.ngRefreshItems(next.map { $0.makeItem() }, changed: next.indices.filter { next[$0] != data[$0] })
                } else {
                    glass.items = next.map { $0.makeItem() }
                }
                data = next
            }
            let selected = Int(snapshot.selectedIndex)
            let selectedColor = snapshot.entries[selected].selectedColor ?? bar.tintColor ?? .systemGreen
            let normalColor = snapshot.entries[selected].normalColor ?? TheseusTabBar.nativeUnselectedTint
            if glass.selectedTintColor != selectedColor { glass.selectedTintColor = selectedColor }
            if glass.unselectedTintColor != normalColor { glass.unselectedTintColor = normalColor }
            glass.ngApplySelection(selected)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        nativeMask.frame = bar.bounds
        if bar.layer.mask !== nativeMask { bar.layer.mask = nativeMask }
        glass.alpha = bar.alpha
        glass.isHidden = false
        CATransaction.commit()
        glass.isUserInteractionEnabled = true
        glass.accessibilityElementsHidden = false
        presented = true
        WeChatTouchTrace.note("native-input-state", NGWeChatInputState(bar))
        glass.layoutIfNeeded()
        let probe = CGPoint(x: frame.midX, y: frame.midY)
        let hit = window.hitTest(probe, with: nil)
        var route = hit
        while route != nil && route !== touchHost { route = route?.superview }
        WeChatTouchTrace.note("window-hit-direct-host", route === touchHost ? "yes" : "no")
        updateDots()
    }

    private func updateDots() {
        guard data.count == 4 else { return }
        // Dots have no text; keep them out of the library's badge/title rasterization.
        for index in 0..<4 {
            let dot = dots[index]
            let rtl = glass.effectiveUserInterfaceLayoutDirection == .rightToLeft
            let slot = rtl ? 3 - index : index
            let width = glass.bounds.width / 4
            dot.frame = CGRect(x: width * (CGFloat(slot) + 0.5) + 11, y: 6, width: 6, height: 6)
            dot.isHidden = !data[index].redDot || data[index].badge?.isEmpty == false
            glass.bringSubviewToFront(dot)
        }
    }

    func suspend() {
        guard presented else { return }
        if let bar = native, bar.layer.mask === nativeMask {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bar.layer.mask = originalMask
            CATransaction.commit()
        }
        glass.isHidden = true
        touchHost.isHidden = true
        presented = false
    }

    func detach() {
        guard !stopped else { return }
        stopped = true
        timer?.invalidate()
        timer = nil
        if let bar = native, bar.layer.mask === nativeMask {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bar.layer.mask = originalMask
            CATransaction.commit()
        }
        glass.ngGlassDidPresent = nil
        glass.ngApplyHostFrame(.zero) // the stable library cancels an in-flight drag on host-frame change
        glass.removeFromSuperview()
        touchHost.removeFromSuperview()
        presented = false
    }

    private func activate(_ index: Int) -> Int? {
        WeChatTouchTrace.note("selection-request", "index=" + String(index))
        guard !stopped else { WeChatTouchTrace.note("selection-reject-stopped"); return nil }
        guard !activationPending else { WeChatTouchTrace.note("selection-reject-pending"); return nil }
        guard let bar = native, bar.window != nil, data.indices.contains(index) else {
            WeChatTouchTrace.note("selection-reject-target"); return nil
        }
        // Native activation validates the live index, owner and enabled item itself.
        // Rendering snapshots and transient image/identity changes must not veto a tap.
        activationPending = true
        defer {
            DispatchQueue.main.async { [weak self] in
                guard let self, let bar = self.native, !self.stopped else { return }
                self.activationPending = false
                WeChatTabsBridge.update(bar)
            }
        }
        let result = NGWeChatActivateTab(bar, index)
        WeChatTouchTrace.note("native-selection", "requested=\(index) readback=\(result) status=" + NGWeChatLastActivationStatus())
        return (0..<4).contains(result) ? result : nil
    }
}

@MainActor @objc(NGWeChatTabsBridge) final class WeChatTabsBridge: NSObject {
    private static let states = NSMapTable<UIView, WeChatTabsState>.weakToStrongObjects()
    private static let updating = NSHashTable<UIView>.weakObjects()
    private static let observed = NSHashTable<UIView>.weakObjects()
    private static let lifecycle: [NSObjectProtocol] = [UIApplication.didBecomeActiveNotification,
        UIApplication.didEnterBackgroundNotification,
        UIAccessibility.voiceOverStatusDidChangeNotification,
        UIAccessibility.reduceTransparencyStatusDidChangeNotification].map { name in
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            DispatchQueue.main.async { for bar in observed.allObjects { update(bar) } }
        }
    }

    @objc(usesOverlay:) static func usesOverlay(_ bar: UIView) -> Bool {
        states.object(forKey: bar)?.presented == true
    }

    @objc(detach:) static func detach(_ bar: UIView) {
        states.object(forKey: bar)?.detach()
        states.removeObject(forKey: bar)
    }

    private static func hasPresentedController(_ controller: UIViewController) -> Bool {
        if let presented = controller.presentedViewController, !presented.isBeingDismissed { return true }
        return controller.children.contains { hasPresentedController($0) }
    }

    private static func layoutFrame(_ bar: UIView, window: UIWindow) -> CGRect? {
        guard window.traitCollection.userInterfaceIdiom == .phone else { return nil }
        var ancestor: UIView? = bar
        while let view = ancestor {
            guard !view.isHidden, view.alpha > 0.02, view.isUserInteractionEnabled else { return nil }
            if view === window { break }
            ancestor = view.superview
        }
        let box = bar.convert(bar.bounds, to: window)
        guard box.width.isFinite, box.height.isFinite, box.minX.isFinite, box.minY.isFinite,
              box.width >= 260, box.width >= window.bounds.width * 0.9,
              (40...112).contains(box.height), box.intersects(window.bounds),
              abs(box.maxY - window.bounds.maxY) <= window.safeAreaInsets.bottom + 12 else { return nil }
        let rect = CGRect(x: box.minX + 14, y: window.bounds.maxY - window.safeAreaInsets.bottom + 5 - 63,
                          width: box.width - 28, height: 63)
        return rect
    }

    @objc(update:) static func update(_ bar: UIView) {
        guard Thread.isMainThread, NGIsWeChatProcess(), !NGSystemTabIsCapturing(), !updating.contains(bar) else { return }
        updating.add(bar)
        defer { updating.remove(bar) }
        observed.add(bar)
        _ = lifecycle
        guard UIApplication.shared.applicationState != .background,
              !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isReduceTransparencyEnabled,
              let window = bar.window, bar.superview != nil,
              bar.isUserInteractionEnabled else {
            detach(bar)
            return
        }
        if let root = window.rootViewController, hasPresentedController(root) {
            states.object(forKey: bar)?.suspend()
            return
        }
        guard let frame = layoutFrame(bar, window: window),
              let snapshot = NGWeChatCopyTabs(bar), snapshot.entries.count == 4,
              (0..<4).contains(snapshot.selectedIndex), Bundle.hasTabMetalResources else {
            detach(bar)
            return
        }
        let state: WeChatTabsState
        if let current = states.object(forKey: bar) {
            state = current
        } else {
            state = WeChatTabsState(bar)
            states.setObject(state, forKey: bar)
            state.attach(bar, window: window, frame: frame)
        }
        state.glass.semanticContentAttribute = bar.effectiveUserInterfaceLayoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
        state.apply(snapshot, bar: bar, window: window, frame: frame)
    }
}
