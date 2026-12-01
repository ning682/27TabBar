import UIKit
import QuartzCore

extension Bundle {
    static let module: Bundle = {
        resourceBundle ?? .main
    }()
    static let resourceBundle: Bundle? = {
        guard let path = NGTabResourceBundlePath() else { return nil }
        return Bundle(path: path)
    }()
    static let hasTabMetalResources = resourceBundle?.url(forResource: "default", withExtension: "metallib") != nil
}

private struct TabData: Equatable {
    let identity: ObjectIdentifier
    let title: String?
    let icon: UIImage?
    let selectedIcon: UIImage?
    let accessibility: String?
    let badge: String?
    let badgeColor: UIColor?
    let enabled: Bool

    @MainActor init(_ item: UITabBarItem, _ control: UIView, selected: Bool, previous: TabData?) {
        identity = ObjectIdentifier(item)
        // Keep only metadata from this exact item if UIKit is rebuilding its button.
        let native = NGTabPresentation.title(item.title) ?? NGTabPresentation.title(NGSystemTabButtonTitle(control, item.badgeValue))
        title = native ?? previous?.title ?? NGTabPresentation.shortLabel(item.accessibilityLabel)
            ?? NGTabPresentation.shortLabel((control as? UIControl)?.accessibilityLabel)
        let rendered = item.image != nil && item.selectedImage != nil ? nil : NGSystemTabButtonImage(control)
        icon = item.image ?? (selected ? nil : rendered) ?? previous?.icon
            ?? (rendered ?? item.selectedImage)?.withRenderingMode(.alwaysTemplate)
        selectedIcon = item.selectedImage ?? (selected ? rendered : nil) ?? previous?.selectedIcon
        accessibility = item.accessibilityLabel ?? (control as? UIControl)?.accessibilityLabel
        badge = item.badgeValue
        badgeColor = item.badgeColor
        enabled = item.isEnabled && NGSystemTabControlEnabled(control)
    }

    func makeItem() -> TheseusTabBarItem {
        var item = TheseusTabBarItem(icon: icon, selectedIcon: selectedIcon, title: title)
        item.ngLabel = accessibility
        item.ngBadge = badge
        item.ngBadgeColor = badgeColor
        item.ngEnabled = enabled
        return item
    }
}

@MainActor private final class SystemTabsPresentationTicker: NSObject {
    weak var state: SystemTabsState?
    @objc func step() { state?.syncPresentation() }
}

@MainActor private final class SystemTabsState {
    weak var native: UITabBar?
    let glass = TheseusTabBar(frame: .zero)
    let nativeMask = CALayer()
    var data: [TabData] = []
    var timer: Timer?
    var scrollSample: [ObjectIdentifier: CGPoint] = [:]
    var activationPending = false
    var refreshTick = 0
    private(set) var isPresented = false
    private var metalPresented = false
    private var generation: UInt64 = 0
    private var presentationLink: CADisplayLink?
    private var presentationTicker: SystemTabsPresentationTicker?
    private var lastSyncFrame: CGRect = .null
    private var barHiddenSince: CFTimeInterval?
    private var lastGoodFrame: CGRect = .null
    fileprivate var hostAnchor: CGPoint?
    private var lastParkedAt: CFTimeInterval?
    private var popSlideAt: CFTimeInterval?
    private var lastPresentedOrigin: CGPoint?
    private var lastPresentedAt: CFTimeInterval?

    init(_ bar: UITabBar) {
        native = bar
        nativeMask.backgroundColor = UIColor.clear.cgColor
        glass.autoresizingMask = []
        glass.barHeight = 63
        glass.ngUseHostPosition = true
        glass.ngActivateNative = { [weak self] index in self?.activate(index) }
    }

    deinit {
        timer?.invalidate()
        presentationLink?.invalidate()
    }

    /// UIKit animates pushes and pops on the bar's presentation layer while the
    /// model frame is already final. Following it per frame keeps the replacement
    /// bar glued to the real bar instead of hanging behind or flashing into view.
    private func startPresentationTracking() {
        guard presentationLink == nil else { return }
        let ticker = SystemTabsPresentationTicker()
        ticker.state = self
        let link = CADisplayLink(target: ticker, selector: Selector("step"))
        link.preferredFramesPerSecond = 60
        link.add(to: .main, forMode: .common)
        presentationTicker = ticker
        presentationLink = link
    }

    private func stopPresentationTracking() {
        presentationLink?.invalidate()
        presentationLink = nil
        presentationTicker = nil
        lastSyncFrame = .null
    }

    private func ngTreeSnapshot(_ parent: UIView) -> String {
        parent.subviews.suffix(7).map { view in
            let name = NSStringFromClass(type(of: view))
            return "\(name)[\(Int(view.frame.minX)),\(Int(view.frame.minY)) \(Int(view.frame.width))x\(Int(view.frame.height)) h\(view.isHidden ? 1 : 0) a\(String(format: "%.2f", Double(view.alpha)))]"
        }.joined(separator: " ")
    }

    fileprivate func syncPresentation() {
        guard let bar = native, let parent = bar.superview, glass.superview === parent,
              let win = bar.window else {
            stopPresentationTracking()
            glass.isHidden = true
            if let bar = native {
                NGSystemTabTrace("diag-sync-bailed", bar,
                                 "parent=\(bar.superview != nil) sameParent=\(glass.superview === bar.superview) window=\(bar.window != nil) barHidden=\(bar.isHidden)")
            }
            return
        }
        let model = bar.layer
        let presentation = model.presentation()
        let origin = presentation?.frame.origin ?? model.frame.origin
        let opacity = CGFloat(presentation?.opacity ?? model.opacity)
        let anchor = hostAnchor ?? model.frame.origin
        let target = glass.ngHostFrame.offsetBy(dx: origin.x - anchor.x,
                                                dy: origin.y - anchor.y)
        let targetInWindow = parent.convert(target, to: win)
        let mmClass = NSClassFromString("MMTabBar")
        let weChat = mmClass.map { bar.isKind(of: $0) } ?? false

        // WeChat hides the real bar for a moment in the middle of push/pop and
        // animates its own snapshot of the bar instead. Collapsing our glass on
        // that flag is exactly what made the native bar show first and ours
        // second. Keep our bar alive for a short grace window; a bar that stays
        // hidden (chat page) still collapses.
        let now = ProcessInfo.processInfo.systemUptime
        if abs(model.frame.minX) > 50 || abs(bar.frame.minX) > 50 { lastParkedAt = now }
        if bar.isHidden {
            if barHiddenSince == nil {
                barHiddenSince = now
                if weChat {
                    NGSystemTabTrace("diag-bar-hidden", bar,
                                     "parent=" + ngTreeSnapshot(parent) + " || win=" + ngTreeSnapshot(win))
                }
            }
        } else {
            barHiddenSince = nil
        }
        let hiddenFor = barHiddenSince.map { now - $0 } ?? 0
        // A pop parks the bar off-screen a beat before hiding it; a push to the
        // chat page does not. Only that case keeps our bar alive, otherwise the
        // chat page showed our bar for 400 ms and it vanished again.
        let parkedRecently = lastParkedAt.map { now - $0 < 0.35 } ?? false
        let graceWhileHidden = weChat && hiddenFor < 0.4 && parkedRecently
        let offscreen = !win.bounds.intersects(targetInWindow)
        var hidden = bar.isCustomizing || opacity <= 0.005 || (bar.isHidden && !graceWhileHidden)
        if !hidden && offscreen { hidden = !graceWhileHidden }

        // WeChat parks the real bar at x = -430 and then lets its copy slide in.
        // Following the bar layer made our bar swing left and back; drive our
        // own single slide-in from the left instead and ignore the bar's motion.
        if weChat && abs(model.frame.minX) > 50 { popSlideAt = now }
        var sliding = false
        if weChat, let start = popSlideAt {
            let elapsed = now - start
            if elapsed < 0.32 {
                sliding = true
                hidden = false
                let t = min(1.0, elapsed / 0.30)
                let eased = 1 - pow(1 - t, 3)
                var frame = glass.ngHostFrame
                frame.origin.x = glass.ngHostFrame.minX - 430 * CGFloat(1 - eased)
                glass.frame = frame
                lastSyncFrame = frame
            } else {
                popSlideAt = nil
            }
        }
        if glass.isHidden != hidden {
            glass.isHidden = hidden
            NGSystemTabTrace(hidden ? "diag-glass-hide" : "diag-glass-show", bar,
                             String(format: "hidden=%d barHidden=%d alpha=%.2f sameParent=%d target=%.1f,%.1f %.1fx%.1f maskOurs=%d hiddenFor=%.0fms",
                                    hidden ? 1 : 0, bar.isHidden ? 1 : 0, Double(opacity),
                                    glass.superview === parent ? 1 : 0,
                                    Double(targetInWindow.origin.x), Double(targetInWindow.origin.y),
                                    Double(targetInWindow.size.width), Double(targetInWindow.size.height),
                                    bar.layer.mask === nativeMask ? 1 : 0,
                                    Double(hiddenFor * 1000))
                             + " tree=" + ngTreeSnapshot(parent))
        }
        if !hidden && !sliding {
            // While WeChat parks the real bar off-screen and animates its copy,
            // keep our bar frozen at the last on-screen position instead of
            // following it out of the window.
            let frozen = bar.isHidden && offscreen && lastGoodFrame != .null
            let frame = frozen ? lastGoodFrame : target
            if glass.alpha != opacity { glass.alpha = opacity }
            if lastSyncFrame != frame {
                glass.frame = frame
                lastSyncFrame = frame
            }
            if !frozen { lastGoodFrame = target }
        }
        if bar.layer.mask !== nativeMask { bar.layer.mask = nativeMask }
        if nativeMask.frame != bar.bounds { nativeMask.frame = bar.bounds }
    }

    func attach(to bar: UITabBar, in parent: UIView, at frame: CGRect) {
        generation &+= 1
        let mount = generation
        glass.ngExcludedBar = bar
        glass.ngApplyHostFrame(frame)
        glass.ngPrepareReplacement()
        glass.ngGlassDidPresent = { [weak self] in
            guard let self, self.generation == mount else { return }
            self.metalPresented = true
            self.glass.ngGlassDidPresent = nil
            NGSystemTabNote("replacement-metal-ready", self.native)
        }
        UIView.performWithoutAnimation {
            parent.insertSubview(glass, aboveSubview: bar)
            reveal(in: bar)
        }
        timer = Timer(timeInterval: 1.0 / 12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let bar = self.native, !self.glass.ngHostIsInteracting else { return }
                SystemTabsBridge.update(bar)
            }
        }
        if let timer {
            timer.tolerance = 0.02
            RunLoop.main.add(timer, forMode: .common)
        }
        startPresentationTracking()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.generation == mount, !self.metalPresented else { return }
            NGSystemTabNote("replacement-using-own-material", self.native)
            // Keep our own bar and its library fallback. A slow GPU frame must
            // never remove the replacement and reveal the system bar.
        }
    }

    func reveal(in bar: UITabBar) {
        guard !isPresented else { return }
        isPresented = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        nativeMask.frame = bar.bounds
        bar.layer.mask = nativeMask
        glass.alpha = 1
        CATransaction.commit()
        glass.isUserInteractionEnabled = true
        glass.accessibilityElementsHidden = false
    }

    private func syncAppearance(from bar: UITabBar) {
        // A transient mismatch of inherited traits is not a native override.
        let style = bar.overrideUserInterfaceStyle
        if glass.overrideUserInterfaceStyle != style { glass.overrideUserInterfaceStyle = style }
    }

    private func wantsHidden(_ bar: UITabBar, opacity: CGFloat) -> Bool {
        if bar.isCustomizing || opacity <= 0.005 { return true }
        guard bar.isHidden else {
            barHiddenSince = nil
            return false
        }
        let now = ProcessInfo.processInfo.systemUptime
        if abs(bar.frame.minX) > 50 { lastParkedAt = now }
        if barHiddenSince == nil { barHiddenSince = now }
        let hiddenFor = now - (barHiddenSince ?? now)
        let mm = NSClassFromString("MMTabBar")
        let weChat = mm.map { bar.isKind(of: $0) } ?? false
        let parkedRecently = lastParkedAt.map { now - $0 < 0.35 } ?? false
        return !(weChat && hiddenFor < 0.4 && parkedRecently)
    }

    func preserveReplacement(_ bar: UITabBar) {
        guard isPresented, glass.superview != nil else { return }
        syncAppearance(from: bar)
        if let parent = bar.superview, glass.superview === parent,
           let originalIndex = parent.subviews.firstIndex(where: { $0 === bar }),
           let replacementIndex = parent.subviews.firstIndex(where: { $0 === glass }),
           replacementIndex <= originalIndex {
            parent.insertSubview(glass, aboveSubview: bar)
            NGSystemTabTrace("diag-reordered", bar,
                             "glass=\(replacementIndex) bar=\(originalIndex) siblings=\(parent.subviews.count)")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        nativeMask.frame = bar.bounds
        if bar.layer.mask !== nativeMask { bar.layer.mask = nativeMask }
        let presentedAlpha = CGFloat(bar.layer.presentation()?.opacity ?? Float(bar.alpha))
        glass.isHidden = wantsHidden(bar, opacity: presentedAlpha)
        glass.alpha = presentedAlpha
        CATransaction.commit()
        glass.isUserInteractionEnabled = !glass.isHidden && bar.isUserInteractionEnabled
        if bar.window != nil { startPresentationTracking() } else { stopPresentationTracking() }
    }

    func suspend() {
        stopPresentationTracking()
        glass.isHidden = true
        glass.isUserInteractionEnabled = false
    }

    func detach() {
        generation &+= 1
        timer?.invalidate()
        timer = nil
        stopPresentationTracking()
        glass.ngGlassDidPresent = nil
        if let bar = native, bar.layer.mask === nativeMask {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bar.layer.mask = nil
            CATransaction.commit()
        }
        glass.removeFromSuperview()
    }

    func apply(_ tabs: [TabData], index: Int, bar: UITabBar, frame: CGRect) {
        // Do not write geometry during Theseus's press / stretch transform.
        if glass.ngHostFrame != frame {
            glass.ngApplyHostFrame(frame)
            hostAnchor = bar.frame.origin
        }
        if nativeMask.frame != bar.bounds {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            nativeMask.frame = bar.bounds
            CATransaction.commit()
        }
        if glass.effectiveUserInterfaceLayoutDirection != bar.effectiveUserInterfaceLayoutDirection {
            glass.semanticContentAttribute = bar.effectiveUserInterfaceLayoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
        }
        syncAppearance(from: bar)
        if glass.selectedTintColor != bar.tintColor { glass.selectedTintColor = bar.tintColor }
        let unselected = bar.unselectedItemTintColor ?? TheseusTabBar.nativeUnselectedTint
        if glass.unselectedTintColor != unselected { glass.unselectedTintColor = unselected }
        if tabs != data {
            if data.map(\.identity) == tabs.map(\.identity) {
                glass.ngRefreshItems(tabs.map { $0.makeItem() }, changed: tabs.indices.filter { tabs[$0] != data[$0] })
            } else {
                glass.items = tabs.map { $0.makeItem() }
            }
            data = tabs
        }
        if !activationPending { glass.ngApplySelection(index) }
        // Sample while a scroll view behind the bar is moving. Update stable
        // content at a slower cadence (e.g. badges, asynchronously loaded cells).
        guard !glass.ngHostIsInteracting else { return }
        refreshTick = (refreshTick + 1) % 8
        let scroll = sampleScroll(in: bar)
        if scroll != scrollSample || refreshTick == 0 {
            scrollSample = scroll
            glass.invalidateBackground()
        }
    }

    private func sampleScroll(in bar: UITabBar) -> [ObjectIdentifier: CGPoint] {
        guard let win = bar.window, let root = win.rootViewController?.viewIfLoaded else { return [:] }
        let box = glass.convert(glass.bounds, to: win).insetBy(dx: -20, dy: -60)
        var queue: [UIView] = [root]
        var visited = 0
        var result: [ObjectIdentifier: CGPoint] = [:]
        while let view = queue.popLast(), visited < 128 {
            visited += 1
            guard view !== bar, view !== glass, !view.isHidden, view.alpha > 0.02,
                  view.convert(view.bounds, to: win).intersects(box) else { continue }
            if let scroll = view as? UIScrollView { result[ObjectIdentifier(scroll)] = scroll.contentOffset }
            queue.append(contentsOf: view.subviews.prefix(32))
        }
        return result
    }

    private func activate(_ index: Int) -> Int? {
        guard let bar = native, !activationPending, let items = bar.items, items.indices.contains(index),
              data.indices.contains(index),
              let buttons = NGSystemTabControls(bar, items.count), buttons.indices.contains(index),
              ObjectIdentifier(items[index]) == data[index].identity else { return nil }
        activationPending = true
        defer {
            DispatchQueue.main.async { [weak self] in
                guard let self, let bar = self.native else { return }
                self.activationPending = false
                SystemTabsBridge.update(bar)
            }
        }
        guard items[index].isEnabled, NGSystemTabControlEnabled(buttons[index]) else { return nil }
        guard NGActivateSystemTabControl(bar, buttons[index], index) else {
            NGSystemTabNote("native-action-rejected", bar)
            return nil
        }
        let selected = NGSystemTabSelectedIndex(bar, buttons)
        return selected >= 0 ? selected : index
    }
}

@MainActor @objc(NGSystemTabsBridge) final class SystemTabsBridge: NSObject {
    private static let states = NSMapTable<UITabBar, SystemTabsState>.weakToStrongObjects()
    private static let observed = NSHashTable<UITabBar>.weakObjects()
    private static let lifecycle: [NSObjectProtocol] = [UIApplication.didBecomeActiveNotification,
        UIApplication.didEnterBackgroundNotification, UIApplication.protectedDataDidBecomeAvailableNotification,
        UIAccessibility.voiceOverStatusDidChangeNotification,
        UIAccessibility.reduceTransparencyStatusDidChangeNotification].map { name in
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            DispatchQueue.main.async {
                for bar in observed.allObjects { update(bar) }
            }
        }
    }

    @objc(suspend:) static func suspend(_ bar: UITabBar) {
        states.object(forKey: bar)?.suspend()
    }

    @objc(detach:) static func detach(_ bar: UITabBar) {
        states.object(forKey: bar)?.detach()
        states.removeObject(forKey: bar)
    }

    private static func layoutFrame(for bar: UITabBar, in win: UIWindow, parent: UIView) -> CGRect? {
        let box = bar.convert(bar.bounds, to: win)
        let visibleBottom = win.bounds.maxY
        let ok = win.traitCollection.userInterfaceIdiom == .phone
            && box.width.isFinite && box.height.isFinite && box.minX.isFinite && box.minY.isFinite
            && box.width >= 260 && box.width >= win.bounds.width * 0.90
            && box.height >= 40 && box.height <= 112
            && box.intersects(win.bounds) && abs(box.maxY - visibleBottom) <= 12
        guard ok else {
            NGSystemTabTrace("diag-geometry-reject", bar,
                             String(format: "box=%.1f,%.1f %.1fx%.1f win=%.0fx%.0f safeBottom=%.1f parent=%@",
                                    Double(box.origin.x), Double(box.origin.y),
                                    Double(box.size.width), Double(box.size.height),
                                    Double(win.bounds.width), Double(win.bounds.height),
                                    Double(win.safeAreaInsets.bottom),
                                    NSStringFromClass(type(of: parent))))
            return nil
        }
        let y = min(box.maxY, visibleBottom) - win.safeAreaInsets.bottom + 5 - 63
        let rect = CGRect(x: box.minX + 14, y: y, width: box.width - 28, height: 63)
        let result = parent.convert(rect, from: win)
        return result.width > 0 && result.height > 0 ? result : nil
    }

    @objc(update:) static func update(_ bar: UITabBar) {
        guard Thread.isMainThread, !NGSystemTabIsCapturing() else { return }
        observed.add(bar)
        _ = lifecycle
        let previous = states.object(forKey: bar)
        if previous?.glass.ngHostIsInteracting == true {
            previous?.preserveReplacement(bar)
            return
        }
        guard let win = bar.window, let parent = bar.superview else {
            previous?.suspend(); return
        }
        if let previous, previous.glass.superview !== parent {
            previous.glass.removeFromSuperview()
            parent.insertSubview(previous.glass, aboveSubview: bar)
        }
        previous?.preserveReplacement(bar)
        // Native selection can synchronously trigger layout. Reassert the mask,
        // but leave content/selection work to the already queued readback.
        if previous?.activationPending == true { return }
        // These conditions suppress updates, not the claimed replacement. Model
        // or presentation alpha during a tab transition never restores native UI.
        guard UIApplication.shared.applicationState != .background,
              !bar.isHidden, !bar.isCustomizing,
              bar.isUserInteractionEnabled else {
            if previous != nil, let mm = NSClassFromString("MMTabBar"), bar.isKind(of: mm) {
                NGSystemTabTrace("diag-update-suppressed", bar,
                                 "appState=\(UIApplication.shared.applicationState == .background ? 1 : 0) barHidden=\(bar.isHidden) customizing=\(bar.isCustomizing) interactive=\(bar.isUserInteractionEnabled)")
            }
            return
        }
        guard previous != nil || (!UIAccessibility.isVoiceOverRunning && !UIAccessibility.isReduceTransparencyEnabled) else { return }
        guard let frame = layoutFrame(for: bar, in: win, parent: parent) else {
            NGSystemTabNote("geometry-update-deferred", bar); return
        }
        guard let items = bar.items, let buttons = NGSystemTabControls(bar, items.count) else {
            NGSystemTabNote("native-buttons-update-deferred", bar); return
        }
        var index = NGSystemTabSelectedIndex(bar, buttons)
        if index < 0 || index >= items.count, let selected = bar.selectedItem,
           let found = items.firstIndex(where: { $0 === selected }) {
            index = found
        }
        if index < 0 || index >= items.count {
            NGSystemTabNote("selected-item-update-deferred", bar); return
        }
        if !NGSystemTabControlSelected(buttons[index]) { NGSystemTabNote("native-selected-mismatch", bar) }
        guard previous != nil || Bundle.hasTabMetalResources else {
            NGSystemTabNote("resources-unavailable", bar); return
        }
        let oldData = previous?.data ?? []
        let tabs = items.indices.map { i in
            let item = items[i]
            return TabData(item, buttons[i], selected: i == index,
                           previous: oldData.first { $0.identity == ObjectIdentifier(item) }
                               ?? (oldData.indices.contains(i) ? oldData[i] : nil))
        }
        guard tabs.allSatisfy({ $0.title != nil || $0.icon != nil || $0.selectedIcon != nil }) else {
            NGSystemTabNote("tab-content-update-deferred", bar); return
        }
        let state: SystemTabsState
        if let previous, previous.glass.superview === parent {
            state = previous
        } else {
            detach(bar)
            state = SystemTabsState(bar)
            states.setObject(state, forKey: bar)
            state.glass.selectedIndex = index
            state.glass.preferredItemWidth = 66
            state.glass.ngHostFrame = frame
            state.hostAnchor = bar.frame.origin
            state.apply(tabs, index: index, bar: bar, frame: frame)
            state.attach(to: bar, in: parent, at: frame)
            return
        }
        state.apply(tabs, index: index, bar: bar, frame: frame)
    }

    @objc(usesOverlay:) static func usesOverlay(_ bar: UITabBar) -> Bool {
        guard let state = states.object(forKey: bar) else { return false }
        return state.glass.superview != nil && bar.layer.mask === state.nativeMask
    }
}
