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

private let ngIsWeChatHost: Bool = {
    if Bundle.main.executableURL?.lastPathComponent == "WeChat" { return true }
    if NSClassFromString("MMTabBar") != nil { return true }
    guard let id = Bundle.main.bundleIdentifier else { return false }
    return id == "com.tencent.xin" || id.hasPrefix("com.tencent.xin.")
        || (id.hasPrefix("com.tencent.") && id.hasSuffix(".xin"))
}()

private struct NGTabBarAdaptiveLayout {
    static let barHeight: CGFloat = 62
    static let searchGap: CGFloat = 8
    static let edgeMargin: CGFloat = 14

    static func compute(barWidth: CGFloat, mainCount: Int, hasSearch: Bool, adaptive: Bool, isRTL: Bool) -> (mainX: CGFloat, mainWidth: CGFloat, searchX: CGFloat?, searchSize: CGFloat) {
        let maxWidth = max(barWidth - edgeMargin * 2, 0)
        guard maxWidth > 0 else { return (edgeMargin, 0, nil, barHeight) }
        if !hasSearch {
            let mainW: CGFloat
            if !adaptive || mainCount >= 5 {
                mainW = maxWidth
            } else if mainCount == 4 {
                mainW = min(maxWidth, max(308, (barWidth * 0.80).rounded()))
            } else if mainCount == 3 {
                mainW = min(maxWidth, max(264, (barWidth * 0.69).rounded()))
            } else {
                mainW = min(maxWidth, max(214, (barWidth * 0.56).rounded()))
            }
            let mainX = mainW >= maxWidth - 0.5 ? edgeMargin : ((barWidth - mainW) * 0.5).rounded()
            return (mainX, mainW, nil, barHeight)
        }
        let searchSize = barHeight
        let maxMain = max(maxWidth - searchGap - searchSize, 120)
        let mainW: CGFloat
        if !adaptive || mainCount >= 4 {
            mainW = maxMain
        } else if mainCount == 3 {
            mainW = min(maxMain, max(246, (barWidth * 0.64).rounded()))
        } else {
            mainW = min(maxMain, max(196, (barWidth * 0.50).rounded()))
        }
        let totalW = mainW + searchGap + searchSize
        let startX = totalW >= maxWidth - 0.5 ? edgeMargin : ((barWidth - totalW) * 0.5).rounded()
        if isRTL {
            let searchX = startX
            let mainX = searchX + searchSize + searchGap
            return (mainX, mainW, searchX, searchSize)
        }
        let mainX = startX
        let searchX = mainX + mainW + searchGap
        return (mainX, mainW, searchX, searchSize)
    }
}

@MainActor private func ngEffectiveIsDark(for bar: UITabBar) -> Bool {
    let resolved = NGSystemTabEffectiveStyle(bar, bar.overrideUserInterfaceStyle)
    if resolved != .unspecified { return resolved == .dark }
    return bar.traitCollection.userInterfaceStyle == .dark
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
    let isDark: Bool
    let isSearch: Bool

    @MainActor init(_ item: UITabBarItem, _ control: UIView, in bar: UITabBar, index: Int, count: Int, selected: Bool, previous: TabData?) {
        identity = ObjectIdentifier(item)
        let dark = ngEffectiveIsDark(for: bar)
        isDark = dark
        let prev = previous?.isDark == dark ? previous : nil
        // Keep only metadata from this exact item if UIKit is rebuilding its button.
        let native = NGTabPresentation.title(item.title) ?? NGTabPresentation.title(NGSystemTabButtonTitle(control, item.badgeValue))
        title = native ?? previous?.title ?? NGTabPresentation.shortLabel(item.accessibilityLabel)
            ?? NGTabPresentation.shortLabel((control as? UIControl)?.accessibilityLabel)
        let itemImage = NGSystemTabImageIsVisible(item.image) ? item.image : nil
        let itemSelectedImage = NGSystemTabImageIsVisible(item.selectedImage) ? item.selectedImage : nil
        if NGSystemTabIsQQHost() {
            let qqNormal = itemImage ?? NGSystemTabBarIconForState(bar, control, index, count, false) ?? prev?.icon
            let qqSelected = itemSelectedImage ?? NGSystemTabBarIconForState(bar, control, index, count, true) ?? prev?.selectedIcon ?? qqNormal
            icon = qqNormal
            selectedIcon = qqSelected
        } else {
            let needsRendered = (selected && itemSelectedImage == nil) || (!selected && itemImage == nil)
            let rendered = needsRendered ? NGSystemTabBarIconForTab(bar, control, index, count) : nil
            let rawIcon = itemImage ?? (selected ? nil : rendered) ?? prev?.icon
                ?? (rendered ?? itemSelectedImage)?.withRenderingMode(.alwaysTemplate)
            let rawSelectedIcon = itemSelectedImage ?? (selected ? rendered : nil) ?? prev?.selectedIcon
            icon = ngIsWeChatHost ? rawIcon?.withRenderingMode(.alwaysTemplate) : rawIcon
            selectedIcon = ngIsWeChatHost ? rawSelectedIcon?.withRenderingMode(.alwaysTemplate) : rawSelectedIcon
        }
        accessibility = item.accessibilityLabel ?? (control as? UIControl)?.accessibilityLabel
        badge = NGSystemTabBadgeValue(bar, control, index)
        badgeColor = item.badgeColor
        enabled = item.isEnabled && NGSystemTabControlEnabled(control)
        isSearch = NGSystemTabItemIsSearch(item, control, title)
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
    private var isDetached = false
    private var fallbackWork: DispatchWorkItem?
    private var activationWork: DispatchWorkItem?
    var data: [TabData] = []
    var mainData: [TabData] = []
    var searchButton: LGSearchGlassButton?
    var searchNativeIndex: Int?
    var searchHostFrame: CGRect = .zero
    private var searchHostOffset: CGPoint = .zero
    private var hasSearchHostOffset = false
    private var lastSearchSyncFrame: CGRect = .null
    private var lastStandaloneSearchSetting = false
    private var lastAdaptiveWidthSetting = false
    private var lastIsSearchSelected = false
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
    private var hostOffset: CGPoint = .zero
    private var hasHostOffset = false
    private var idlePresentationFrames = 0
    private var transitionTrackUntil: TimeInterval = 0
    private var isBackgrounded = false
    private var pendingDeferredUpdate = false
    private var inTabActivation = false
    private var lastPeriodicBounds: CGRect = .null
    private var lastPeriodicFrame: CGRect = .null
    private var lastPeriodicTransform: CGAffineTransform = .identity
    private var lastPeriodicHidden = false
    private var lastPeriodicAlpha: CGFloat = -1
    private var lastPeriodicCustomizing = false
    private var lastPeriodicUserInteraction = true
    private var lastPeriodicSelected: ObjectIdentifier?
    private var lastPeriodicTint: UIColor?
    private var lastPeriodicUnselectedTint: UIColor?
    private var lastPeriodicDark = false
    private var lastPeriodicQQThemeRevision: UInt = 0
    private var lastPeriodicItemSnapshot: [(id: ObjectIdentifier, title: String?, badge: String?, badgeColor: UIColor?, accessibility: String?, enabled: Bool, image: ObjectIdentifier?, selectedImage: ObjectIdentifier?)] = []

    init(_ bar: UITabBar) {
        native = bar
        nativeMask.backgroundColor = UIColor.clear.cgColor
        glass.autoresizingMask = []
        glass.barHeight = 63
        glass.ngUseHostPosition = true
        glass.ngDeferDragActivation = ngIsWeChatHost || NGSystemTabIsQQHost()
        glass.ngActivateNative = { [weak self] index in self?.activate(index) }
        glass.ngOnInteractionEnded = { [weak self] in
            guard let self, self.pendingDeferredUpdate else { return }
            self.pendingDeferredUpdate = false
            guard self.canUpdate(), let bar = self.native else { return }
            DispatchQueue.main.async { [weak self, weak bar] in
                guard let self, let bar, self.canUpdate(), !self.glass.ngHostIsInteracting else { return }
                SystemTabsBridge.update(bar)
            }
        }
    }

    func markDeferredUpdate() {
        pendingDeferredUpdate = true
    }

    func reparentGlass(to parent: UIView, above anchor: UIView?) {
        let preserve = (glass.window != nil && glass.window === parent.window)
            || ((glass.ngHostIsInteracting || inTabActivation) && parent.window != nil)
        if preserve { glass.ngBeginReparenting() }
        defer { if preserve { glass.ngEndReparenting() } }
        glass.removeFromSuperview()
        if let anchor {
            parent.insertSubview(glass, aboveSubview: anchor)
        } else {
            parent.addSubview(glass)
        }
        if let search = searchButton {
            search.removeFromSuperview()
            parent.insertSubview(search, aboveSubview: glass)
        }
    }

    private func setMainSelectionPillHidden(_ hidden: Bool) {
        for child in glass.subviews {
            if let tv = child as? TheseusView {
                if tv.isHidden != hidden { tv.isHidden = hidden }
                if !hidden && tv.alpha < 0.99 { tv.alpha = 1 }
                return
            }
            for grand in child.subviews {
                if let tv = grand as? TheseusView {
                    if tv.isHidden != hidden { tv.isHidden = hidden }
                    if !hidden && tv.alpha < 0.99 { tv.alpha = 1 }
                    return
                }
            }
        }
    }

    private func teardownSearchButton() {
        glass.ngSetMergedSearchRect(nil)
        if let search = searchButton {
            search.onFlexChanged = nil
            search.onActivate = nil
            search.removeFromSuperview()
            searchButton = nil
        }
        searchNativeIndex = nil
        searchHostFrame = .zero
        searchHostOffset = .zero
        hasSearchHostOffset = false
        lastSearchSyncFrame = .null
        if lastIsSearchSelected {
            lastIsSearchSelected = false
            setMainSelectionPillHidden(false)
        }
    }

    private func ensureSearchButtonMounted(in parent: UIView) -> LGSearchGlassButton {
        if let existing = searchButton {
            if existing.superview !== parent {
                existing.removeFromSuperview()
                if glass.superview === parent {
                    parent.insertSubview(existing, aboveSubview: glass)
                } else {
                    parent.addSubview(existing)
                }
            }
            return existing
        }
        let created = LGSearchGlassButton(frame: .zero)
        created.onActivate = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let idx = self.searchNativeIndex else { return }
                _ = self.activate(idx)
            }
        }
        created.onFlexChanged = { [weak self, weak created] localRect, light in
            MainActor.assumeIsolated {
                guard let self, let btn = created else { return }
                let sFrame = btn.frame
                let gFrame = self.glass.frame
                let searchInGlass = CGRect(
                    x: (sFrame.minX - gFrame.minX) + localRect.minX,
                    y: (sFrame.minY - gFrame.minY) + localRect.minY,
                    width: localRect.width,
                    height: localRect.height
                )
                self.glass.ngSetMergedSearchRect(searchInGlass, light: light, searchView: btn)
            }
        }
        searchButton = created
        if glass.superview === parent {
            parent.insertSubview(created, aboveSubview: glass)
        } else {
            parent.addSubview(created)
        }
        return created
    }

    deinit {
        timer?.invalidate()
        presentationLink?.invalidate()
        fallbackWork?.cancel()
        activationWork?.cancel()
    }

    private func canUpdate() -> Bool {
        !isDetached && Thread.isMainThread && !NGSystemTabIsCapturing()
    }

    private func hasActiveAnimation(on bar: UITabBar, upTo win: UIWindow) -> Bool {
        let maxDepth = NGSystemTabIsQQHost() ? 12 : 6
        var layer: CALayer? = bar.layer
        var depth = 0
        while let current = layer, depth < maxDepth {
            if let keys = current.animationKeys(), !keys.isEmpty { return true }
            if current === win.layer { break }
            layer = current.superlayer
            depth += 1
        }
        return false
    }

    private func hasAncestorPresentationOffset(for parent: UIView, upTo win: UIWindow) -> Bool {
        let maxDepth = NGSystemTabIsQQHost() ? 12 : 6
        var view: UIView? = parent
        var depth = 0
        while let current = view, depth < maxDepth {
            if current === win { break }
            let model = current.layer
            if let pres = model.presentation(),
               pres.frame.origin != model.frame.origin || abs(pres.opacity - model.opacity) > 0.001 {
                return true
            }
            if let keys = model.animationKeys(), !keys.isEmpty { return true }
            view = current.superview
            depth += 1
        }
        return false
    }

    private func resolvedHostParent(for bar: UITabBar) -> (parent: UIView, qqPinned: Bool)? {
        if NGSystemTabIsQQHost(), let preferred = NGSystemTabPreferredHostView(bar) {
            return (preferred, true)
        }
        guard let parent = bar.superview else { return nil }
        return (parent, false)
    }

    private func qqPinnedFrames(in host: UIView, window win: UIWindow, bar: UITabBar) -> (main: CGRect, search: CGRect?) {
        let safeBottom = (host.window ?? win).safeAreaInsets.bottom
        let hasSearch = searchNativeIndex != nil
        let mainCount = max(mainData.count, max((bar.items?.count ?? 2) - (hasSearch ? 1 : 0), 2))
        let isRTL = bar.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let layout = NGTabBarAdaptiveLayout.compute(
            barWidth: host.bounds.width,
            mainCount: mainCount,
            hasSearch: hasSearch,
            adaptive: NG27TBAdaptiveWidthEnabled(),
            isRTL: isRTL
        )
        guard layout.mainWidth > 0, host.bounds.height > 0 else {
            return (glass.ngHostFrame, hasSearch && !searchHostFrame.isEmpty ? searchHostFrame : nil)
        }
        let y = host.bounds.maxY - safeBottom + 5 - NGTabBarAdaptiveLayout.barHeight
        let mainRect = CGRect(x: layout.mainX, y: y, width: layout.mainWidth, height: NGTabBarAdaptiveLayout.barHeight)
        let searchRect = layout.searchX.map { CGRect(x: $0, y: y, width: layout.searchSize, height: NGTabBarAdaptiveLayout.barHeight) }
        return (mainRect, searchRect)
    }

    private func qqPinnedFrame(in host: UIView, window win: UIWindow) -> CGRect {
        guard let bar = native else {
            let safeBottom = (host.window ?? win).safeAreaInsets.bottom
            let width = max(host.bounds.width - 28, 0)
            guard width > 0, host.bounds.height > 0 else { return glass.ngHostFrame }
            let y = host.bounds.maxY - safeBottom + 5 - 63
            return CGRect(x: 14, y: y, width: width, height: 63)
        }
        return qqPinnedFrames(in: host, window: win, bar: bar).main
    }

    func barRelativeSearchFrame(for bar: UITabBar) -> CGRect {
        guard let search = searchButton else { return .zero }
        if NGSystemTabIsQQHost(), let sp = search.superview, sp !== bar.superview,
           let sWin = search.window, sWin === bar.window, !search.frame.isEmpty {
            let mapped = bar.convert(search.frame, from: sp)
            if mapped.width > 0, mapped.height > 0, abs(mapped.minX) <= max(bar.bounds.width, 1) {
                return mapped
            }
        }
        if hasSearchHostOffset, !searchHostFrame.isEmpty {
            return CGRect(origin: searchHostOffset, size: searchHostFrame.size)
        }
        if let parent = bar.superview, search.superview === parent, !search.frame.isEmpty {
            let f = search.frame
            let dx = f.minX - bar.frame.minX
            let dy = f.minY - bar.frame.minY
            if abs(dx) <= max(bar.bounds.width, 1) {
                return CGRect(x: dx, y: dy, width: f.width, height: f.height)
            }
        }
        if !searchHostFrame.isEmpty {
            return CGRect(x: searchHostFrame.minX - bar.frame.minX,
                          y: searchHostFrame.minY - bar.frame.minY,
                          width: searchHostFrame.width, height: searchHostFrame.height)
        }
        return .zero
    }

    private func searchPresentationTarget(for bar: UITabBar) -> CGRect? {
        guard searchButton != nil, !searchHostFrame.isEmpty else { return nil }
        let model = bar.layer
        let presentation = model.presentation()
        if presentation == nil, let keys = model.animationKeys(), !keys.isEmpty {
            let held = (!lastSearchSyncFrame.isNull && !lastSearchSyncFrame.isEmpty) ? lastSearchSyncFrame : searchButton?.frame ?? searchHostFrame
            if !held.isEmpty { return held }
        }
        let origin = presentation?.frame.origin ?? model.frame.origin
        let dx = origin.x - model.frame.minX
        let dy = origin.y - model.frame.minY
        let baseOrigin = hasSearchHostOffset
            ? CGPoint(x: bar.frame.minX + searchHostOffset.x, y: bar.frame.minY + searchHostOffset.y)
            : searchHostFrame.origin
        var target = CGRect(x: baseOrigin.x + dx, y: baseOrigin.y + dy,
                            width: searchHostFrame.width, height: searchHostFrame.height)
        if NGSystemTabIsQQHost(), target.minY < searchHostFrame.minY - 40 {
            target.origin.y = searchHostFrame.minY
        }
        return target
    }

    private func isOffscreen(_ target: CGRect, parent: UIView, in win: UIWindow) -> Bool {
        guard !target.isEmpty else { return false }
        if win.bounds.intersects(parent.convert(target, to: win)) { return false }
        if hasAncestorPresentationOffset(for: parent, upTo: win) { return false }
        return true
    }

    func barRelativeOverlayFrame(for bar: UITabBar) -> CGRect {
        if NGSystemTabIsQQHost(), let sp = glass.superview, sp !== bar.superview,
           let gWin = glass.window, gWin === bar.window, !glass.frame.isEmpty {
            let mapped = bar.convert(glass.frame, from: sp)
            if mapped.width > 0, mapped.height > 0, abs(mapped.minX) <= max(bar.bounds.width, 1) {
                return mapped
            }
        }
        if hasHostOffset, !glass.ngHostFrame.isEmpty {
            return CGRect(origin: hostOffset, size: glass.ngHostFrame.size)
        }
        if let parent = bar.superview, glass.superview === parent, !glass.frame.isEmpty {
            let f = glass.frame
            let dx = f.minX - bar.frame.minX
            let dy = f.minY - bar.frame.minY
            if abs(dx) <= max(bar.bounds.width, 1) {
                return CGRect(x: dx, y: dy, width: f.width, height: f.height)
            }
        }
        if !glass.ngHostFrame.isEmpty {
            let dx = glass.ngHostFrame.minX - bar.frame.minX
            let dy = glass.ngHostFrame.minY - bar.frame.minY
            if abs(dx) <= max(bar.bounds.width, 1) {
                return CGRect(x: dx, y: dy, width: glass.ngHostFrame.width, height: glass.ngHostFrame.height)
            }
        }
        return CGRect(x: 14, y: 0, width: max(bar.bounds.width - 28, 0), height: 63)
    }

    @discardableResult
    private func ensureMountedAbove(_ bar: UITabBar) -> Bool {
        guard let resolved = resolvedHostParent(for: bar) else { return false }
        let parent = resolved.parent
        let secondary = NGSystemTabSecondaryHostView(bar)
        let secondaryInParent = secondary?.superview === parent ? secondary : nil
        let barInParent = bar.superview === parent
        var moved = false
        if glass.superview !== parent {
            reparentGlass(to: parent, above: secondaryInParent ?? (barInParent ? bar : nil))
            return true
        }
        if !barInParent && secondaryInParent == nil {
            if parent.subviews.last !== glass && (searchButton == nil || parent.subviews.last !== searchButton) {
                parent.bringSubviewToFront(glass)
                moved = true
            }
        } else {
            let siblings = parent.subviews
            let barIndex = barInParent ? (siblings.firstIndex(where: { $0 === bar }) ?? -1) : -1
            let secIndex = secondaryInParent.flatMap { s in siblings.firstIndex(where: { $0 === s }) } ?? -1
            let topNativeIndex = max(barIndex, secIndex)
            if topNativeIndex >= 0,
               let replacementIndex = siblings.firstIndex(where: { $0 === glass }),
               replacementIndex <= topNativeIndex {
                let anchor = (secIndex > barIndex ? secondaryInParent : nil) ?? bar
                parent.insertSubview(glass, aboveSubview: anchor)
                moved = true
            }
        }
        if let search = searchButton {
            if search.superview !== parent {
                search.removeFromSuperview()
                parent.insertSubview(search, aboveSubview: glass)
                moved = true
            } else {
                let siblings = parent.subviews
                let glassIdx = siblings.firstIndex(where: { $0 === glass }) ?? -1
                let searchIdx = siblings.firstIndex(where: { $0 === search }) ?? -1
                if glassIdx >= 0 && searchIdx <= glassIdx {
                    parent.insertSubview(search, aboveSubview: glass)
                    moved = true
                }
            }
        }
        return moved
    }

    private func presentationFrame(for bar: UITabBar) -> (target: CGRect, opacity: CGFloat, matchesModel: Bool) {
        let model = bar.layer
        let presentation = model.presentation()
        if presentation == nil, let keys = model.animationKeys(), !keys.isEmpty {
            let held = (!lastSyncFrame.isNull && !lastSyncFrame.isEmpty) ? lastSyncFrame : glass.frame
            if !held.isEmpty {
                let heldOpacity = glass.isHidden ? CGFloat(model.opacity) : max(glass.alpha, CGFloat(model.opacity))
                return (held, heldOpacity, false)
            }
        }
        let origin = presentation?.frame.origin ?? model.frame.origin
        let opacity = CGFloat(presentation?.opacity ?? model.opacity)
        let dx = origin.x - model.frame.minX
        let dy = origin.y - model.frame.minY
        let baseOrigin = hasHostOffset
            ? CGPoint(x: bar.frame.minX + hostOffset.x, y: bar.frame.minY + hostOffset.y)
            : glass.ngHostFrame.origin
        var target = CGRect(x: baseOrigin.x + dx, y: baseOrigin.y + dy,
                            width: glass.ngHostFrame.width, height: glass.ngHostFrame.height)
        if NGSystemTabIsQQHost(), !glass.ngHostFrame.isEmpty,
           target.minY < glass.ngHostFrame.minY - 40 {
            target.origin.y = glass.ngHostFrame.minY
        }
        let matchesModel = origin == model.frame.origin && abs(opacity - CGFloat(model.opacity)) <= 0.001
        return (target, opacity, matchesModel)
    }

    /// UIKit animates pushes and pops on the bar's presentation layer while the
    /// model frame is already final. Following it per frame keeps the replacement
    /// bar glued to the real bar instead of hanging behind or flashing into view.
    /// Automatically pauses once settled so idle pages and backgrounded apps do
    /// not run a 60 Hz display link.
    private func startPresentationTracking() {
        guard canUpdate(), !isBackgrounded, UIApplication.shared.applicationState != .background else { return }
        idlePresentationFrames = 0
        guard presentationLink == nil else { return }
        let ticker = SystemTabsPresentationTicker()
        ticker.state = self
        let link = CADisplayLink(target: ticker, selector: Selector("step"))
        if #available(iOS 15.0, *) {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        } else {
            link.preferredFramesPerSecond = 60
        }
        link.add(to: .main, forMode: .common)
        presentationTicker = ticker
        presentationLink = link
    }

    private func stopPresentationTracking() {
        presentationLink?.invalidate()
        presentationLink = nil
        presentationTicker = nil
        lastSyncFrame = .null
        lastSearchSyncFrame = .null
        idlePresentationFrames = 0
    }

    func wakePresentation(forDuration duration: TimeInterval = 0) {
        guard canUpdate(), isPresented, !isBackgrounded,
              UIApplication.shared.applicationState != .background else { return }
        if duration > 0 {
            let until = ProcessInfo.processInfo.systemUptime + duration
            if until > transitionTrackUntil { transitionTrackUntil = until }
        }
        syncPresentation()
        startPresentationTracking()
    }

    var isPresentationTrackingActive: Bool { presentationLink != nil }

    fileprivate func syncPresentation() {
        if isBackgrounded && UIApplication.shared.applicationState != .background {
            isBackgrounded = false
        }
        guard canUpdate(), !isBackgrounded, UIApplication.shared.applicationState != .background else {
            stopPresentationTracking()
            return
        }
        guard let bar = native else {
            stopPresentationTracking()
            glass.isHidden = true
            glass.isUserInteractionEnabled = false
            searchButton?.isHidden = true
            searchButton?.isUserInteractionEnabled = false
            return
        }
        if (!NGSystemTabIsQQHost() || (glass.window != nil && NGSystemTabTransitionState(bar) == 0)),
           glass.ngHostIsInteracting {
            if bar.layer.mask !== nativeMask || nativeMask.frame != bar.bounds {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                if bar.layer.mask !== nativeMask { bar.layer.mask = nativeMask }
                if nativeMask.frame != bar.bounds { nativeMask.frame = bar.bounds }
                CATransaction.commit()
            }
            NGSystemTabSyncSecondaryMask(bar, true)
            idlePresentationFrames += 1
            if idlePresentationFrames >= 2 {
                stopPresentationTracking()
            }
            return
        }
        guard let resolved = resolvedHostParent(for: bar), let win = bar.window else {
            if NGSystemTabIsQQHost(),
               let preferred = NGSystemTabPreferredHostView(bar),
               glass.superview === preferred,
               NGSystemTabTransitionState(bar) != 0 {
                stopPresentationTracking()
                glass.isUserInteractionEnabled = false
                searchButton?.isUserInteractionEnabled = false
                return
            }
            stopPresentationTracking()
            glass.isHidden = true
            glass.isUserInteractionEnabled = false
            searchButton?.isHidden = true
            searchButton?.isUserInteractionEnabled = false
            return
        }
        let parent = resolved.parent
        var changed = ensureMountedAbove(bar)
        guard glass.superview === parent else {
            stopPresentationTracking()
            glass.isHidden = true
            glass.isUserInteractionEnabled = false
            searchButton?.isHidden = true
            searchButton?.isUserInteractionEnabled = false
            return
        }
        let targetFrame: CGRect
        let targetSearchFrame: CGRect?
        let targetOpacity: CGFloat
        let hidden: Bool
        let interactive: Bool
        let matchesModel: Bool
        let keepTracking: Bool
        if resolved.qqPinned {
            let tState = NGSystemTabTransitionState(bar)
            let pinned = qqPinnedFrames(in: parent, window: win, bar: bar)
            targetFrame = pinned.main
            targetSearchFrame = pinned.search
            if tState != 0 {
                hidden = false
                targetOpacity = 1
                interactive = false
            } else {
                let barOpacity = CGFloat(bar.layer.presentation()?.opacity ?? bar.layer.opacity)
                hidden = bar.isHidden || bar.isCustomizing || NGSystemTabSecondaryHidden(bar) || barOpacity <= 0.005
                targetOpacity = barOpacity
                interactive = !hidden && bar.isUserInteractionEnabled
            }
            matchesModel = tState != 1
            keepTracking = tState == 1 || ProcessInfo.processInfo.systemUptime < transitionTrackUntil
        } else {
            let info = presentationFrame(for: bar)
            let offscreen = isOffscreen(info.target, parent: parent, in: win)
            hidden = bar.isHidden || bar.isCustomizing || NGSystemTabSecondaryHidden(bar) || info.opacity <= 0.005 || offscreen
            targetFrame = info.target
            targetSearchFrame = searchPresentationTarget(for: bar)
            targetOpacity = info.opacity
            interactive = !hidden && bar.isUserInteractionEnabled
            matchesModel = info.matchesModel
            keepTracking = ProcessInfo.processInfo.systemUptime < transitionTrackUntil || hasActiveAnimation(on: bar, upTo: win)
        }
        let needHidden = glass.isHidden != hidden
        let needAlpha = !hidden && abs(glass.alpha - targetOpacity) > 0.001
        let needFrame = !hidden && !glass.ngHostIsInteracting && !targetFrame.isEmpty && (lastSyncFrame != targetFrame || glass.frame != targetFrame)
        let needMask = bar.layer.mask !== nativeMask
        let needMaskFrame = nativeMask.frame != bar.bounds
        let search = searchButton
        let needSearchHidden = search != nil && search!.isHidden != hidden
        let needSearchAlpha = search != nil && !hidden && abs(search!.alpha - targetOpacity) > 0.001
        let needSearchFrame = search != nil && !hidden && targetSearchFrame != nil && !targetSearchFrame!.isEmpty &&
            (lastSearchSyncFrame != targetSearchFrame! || search!.frame != targetSearchFrame!)
        if needHidden || needAlpha || needFrame || needMask || needMaskFrame ||
           needSearchHidden || needSearchAlpha || needSearchFrame {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if needFrame {
                if resolved.qqPinned && glass.ngHostFrame != targetFrame {
                    glass.ngHostFrame = targetFrame
                }
                glass.frame = targetFrame
                lastSyncFrame = targetFrame
            }
            if needAlpha { glass.alpha = targetOpacity }
            if needHidden { glass.isHidden = hidden }
            if let search {
                if needSearchFrame, let sf = targetSearchFrame {
                    if resolved.qqPinned && searchHostFrame != sf { searchHostFrame = sf }
                    search.frame = sf
                    lastSearchSyncFrame = sf
                }
                if needSearchAlpha { search.alpha = targetOpacity }
                if needSearchHidden { search.isHidden = hidden }
            }
            if needMask { bar.layer.mask = nativeMask }
            if needMaskFrame { nativeMask.frame = bar.bounds }
            CATransaction.commit()
            changed = true
        }
        if hidden && !inTabActivation && glass.ngHostIsInteracting {
            glass.ngCancelInteractionIfNeeded()
        }
        if glass.isUserInteractionEnabled != interactive {
            glass.isUserInteractionEnabled = interactive
            changed = true
        }
        if let search, search.isUserInteractionEnabled != interactive {
            search.isUserInteractionEnabled = interactive
            changed = true
        }
        if timer == nil {
            startMetadataTimer(mount: generation)
        }
        NGSystemTabWatchBarLayer(bar, nativeMask)
        NGSystemTabSyncSecondaryMask(bar, true)

        if changed || !matchesModel || keepTracking {
            idlePresentationFrames = 0
        } else {
            idlePresentationFrames += 1
            if idlePresentationFrames >= 6 {
                stopPresentationTracking()
            }
        }
    }

    func repairForTouch(_ bar: UITabBar) {
        guard canUpdate(), isPresented, let resolved = resolvedHostParent(for: bar), let win = bar.window else { return }
        let parent = resolved.parent
        if isBackgrounded && UIApplication.shared.applicationState != .background {
            isBackgrounded = false
        }
        if activationWork == nil { activationPending = false }
        syncPresentation()
        // If presentation layer lags a non-animated opacity/frame restore by 1 commit,
        // trust the live visible model on touch so the first tap never drops.
        if resolved.qqPinned {
            if glass.superview === parent, NGSystemTabTransitionState(bar) == 0,
               !bar.isHidden, !bar.isCustomizing, !NGSystemTabSecondaryHidden(bar),
               bar.alpha > 0.01, bar.isUserInteractionEnabled {
                let pinned = qqPinnedFrames(in: parent, window: win, bar: bar)
                let target = pinned.main
                if !target.isEmpty {
                    if glass.isHidden { glass.isHidden = false }
                    if glass.alpha != bar.alpha { glass.alpha = bar.alpha }
                    if !glass.ngHostIsInteracting && glass.frame != target {
                        glass.ngHostFrame = target
                        glass.frame = target
                        lastSyncFrame = target
                    }
                    if !glass.isUserInteractionEnabled { glass.isUserInteractionEnabled = true }
                }
                if let search = searchButton, let sf = pinned.search, !sf.isEmpty {
                    if search.isHidden { search.isHidden = false }
                    if search.alpha != bar.alpha { search.alpha = bar.alpha }
                    if search.frame != sf {
                        searchHostFrame = sf
                        search.frame = sf
                        lastSearchSyncFrame = sf
                    }
                    if !search.isUserInteractionEnabled { search.isUserInteractionEnabled = true }
                }
            }
        } else if glass.superview === parent, !bar.isHidden, !bar.isCustomizing,
                  bar.alpha > 0.01, bar.isUserInteractionEnabled,
                  (bar.layer.animationKeys()?.isEmpty ?? true) {
            let baseOrigin = hasHostOffset
                ? CGPoint(x: bar.frame.minX + hostOffset.x, y: bar.frame.minY + hostOffset.y)
                : glass.ngHostFrame.origin
            let modelTarget = CGRect(origin: baseOrigin, size: glass.ngHostFrame.size)
            if !modelTarget.isEmpty && win.bounds.intersects(parent.convert(modelTarget, to: win)) {
                if glass.isHidden { glass.isHidden = false }
                if glass.alpha != bar.alpha { glass.alpha = bar.alpha }
                if !glass.ngHostIsInteracting && glass.frame != modelTarget {
                    glass.frame = modelTarget
                    lastSyncFrame = modelTarget
                }
                if !glass.isUserInteractionEnabled { glass.isUserInteractionEnabled = true }
                if let search = searchButton, !searchHostFrame.isEmpty {
                    let sOrigin = hasSearchHostOffset
                        ? CGPoint(x: bar.frame.minX + searchHostOffset.x, y: bar.frame.minY + searchHostOffset.y)
                        : searchHostFrame.origin
                    let sTarget = CGRect(origin: sOrigin, size: searchHostFrame.size)
                    if search.isHidden { search.isHidden = false }
                    if search.alpha != bar.alpha { search.alpha = bar.alpha }
                    if search.frame != sTarget {
                        search.frame = sTarget
                        lastSearchSyncFrame = sTarget
                    }
                    if !search.isUserInteractionEnabled { search.isUserInteractionEnabled = true }
                }
            }
        }
        glass.ngHealStuckInteraction()
    }

    func recordOffscreenPosition(for bar: UITabBar) {
        lastPeriodicBounds = bar.bounds
        lastPeriodicFrame = bar.frame
        lastPeriodicHidden = bar.isHidden
        lastPeriodicAlpha = bar.alpha
        lastPeriodicUserInteraction = bar.isUserInteractionEnabled
    }

    private func startMetadataTimer(mount: UInt64) {
        guard timer == nil, canUpdate(), isPresented, !isBackgrounded,
              UIApplication.shared.applicationState != .background else { return }
        let hosted = glass.ngUseHostPosition
        let interval: TimeInterval = hosted ? 0.5 : (1.0 / 12)
        let next = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.canUpdate(), !self.isBackgrounded, self.generation == mount,
                      let bar = self.native, !self.glass.ngHostIsInteracting else { return }
                if hosted && !self.needsPeriodicUpdate(for: bar) { return }
                SystemTabsBridge.update(bar)
            }
        }
        next.tolerance = hosted ? 0.15 : 0.02
        // Use .default mode in hosted apps so 0.5s metadata polling never fires
        // mid-scroll (UITrackingRunLoopMode) while other tweaks hook UIView/CALayer;
        // live tab/transition changes are still tracked immediately via hooks + presentationLink.
        RunLoop.main.add(next, forMode: hosted ? .default : .common)
        timer = next
    }

    private func recordPeriodicSnapshot(for bar: UITabBar) {
        lastPeriodicBounds = bar.bounds
        lastPeriodicFrame = bar.frame
        lastPeriodicTransform = bar.transform
        lastPeriodicHidden = bar.isHidden
        lastPeriodicAlpha = bar.alpha
        lastPeriodicCustomizing = bar.isCustomizing
        lastPeriodicUserInteraction = bar.isUserInteractionEnabled
        lastPeriodicSelected = bar.selectedItem.map(ObjectIdentifier.init)
        lastPeriodicTint = bar.tintColor
        lastPeriodicUnselectedTint = bar.unselectedItemTintColor
        lastPeriodicDark = ngEffectiveIsDark(for: bar)
        lastPeriodicQQThemeRevision = NGSystemTabQQThemeRevision()
        lastPeriodicItemSnapshot = (bar.items ?? []).map {
            (ObjectIdentifier($0), $0.title, $0.badgeValue, $0.badgeColor, $0.accessibilityLabel, $0.isEnabled,
             $0.image.map(ObjectIdentifier.init), $0.selectedImage.map(ObjectIdentifier.init))
        }
    }

    func needsPeriodicUpdate(for bar: UITabBar) -> Bool {
        if NG27TBStandaloneSearchEnabled() != lastStandaloneSearchSetting ||
           NG27TBAdaptiveWidthEnabled() != lastAdaptiveWidthSetting { return true }
        guard let win = bar.window, let resolved = resolvedHostParent(for: bar) else { return true }
        let parent = resolved.parent
        guard glass.superview === parent else { return true }
        if let search = searchButton, search.superview !== parent { return true }
        if parent.subviews.last !== glass && (searchButton == nil || parent.subviews.last !== searchButton) {
            let barInParent = bar.superview === parent
            let secView = NGSystemTabSecondaryHostView(bar)
            let secInParent = secView?.superview === parent ? secView : nil
            if !barInParent && secInParent == nil { return true }
            let siblings = parent.subviews
            let barIndex = barInParent ? (siblings.firstIndex(where: { $0 === bar }) ?? -1) : -1
            let secIndex = secInParent.flatMap { s in siblings.firstIndex(where: { $0 === s }) } ?? -1
            let topNativeIndex = max(barIndex, secIndex)
            if topNativeIndex >= 0,
               let replacementIndex = siblings.firstIndex(where: { $0 === glass }),
               replacementIndex <= topNativeIndex { return true }
        }
        if bar.layer.mask !== nativeMask || nativeMask.frame != bar.bounds { return true }
        if resolved.qqPinned {
            let tState = NGSystemTabTransitionState(bar)
            let target = qqPinnedFrame(in: parent, window: win)
            if tState != 0 {
                if glass.isHidden || glass.isUserInteractionEnabled || abs(glass.alpha - 1) > 0.005 { return true }
                if !target.isEmpty && glass.frame != target { return true }
                if tState == 1 { startPresentationTracking() }
                return false
            }
            let barOpacity = CGFloat(bar.layer.presentation()?.opacity ?? bar.layer.opacity)
            let expectedHidden = bar.isHidden || bar.isCustomizing || NGSystemTabSecondaryHidden(bar) || barOpacity <= 0.005
            let expectedInteractive = !expectedHidden && bar.isUserInteractionEnabled
            if glass.isHidden != expectedHidden || glass.isUserInteractionEnabled != expectedInteractive { return true }
            if !expectedHidden {
                if abs(glass.alpha - barOpacity) > 0.005 { return true }
                if !target.isEmpty && glass.frame != target { return true }
            }
        } else {
            let info = presentationFrame(for: bar)
            let offscreen = isOffscreen(info.target, parent: parent, in: win)
            let expectedHidden = bar.isHidden || bar.isCustomizing || NGSystemTabSecondaryHidden(bar) || info.opacity <= 0.005 || offscreen
            let expectedInteractive = !expectedHidden && bar.isUserInteractionEnabled
            if glass.isHidden != expectedHidden || glass.isUserInteractionEnabled != expectedInteractive { return true }
            if !expectedHidden {
                if abs(glass.alpha - info.opacity) > 0.005 { return true }
                if !info.target.isEmpty && glass.frame != info.target { return true }
            } else if offscreen && bar.bounds == lastPeriodicBounds && bar.frame == lastPeriodicFrame &&
                      bar.isHidden == lastPeriodicHidden && abs(bar.alpha - lastPeriodicAlpha) <= 0.001 &&
                      bar.isUserInteractionEnabled == lastPeriodicUserInteraction {
                if !info.matchesModel || hasActiveAnimation(on: bar, upTo: win) { startPresentationTracking() }
                return false
            }
            if !info.matchesModel {
                startPresentationTracking()
            }
        }
        if bar.bounds != lastPeriodicBounds || bar.frame != lastPeriodicFrame ||
           bar.transform != lastPeriodicTransform ||
           bar.isHidden != lastPeriodicHidden || bar.alpha != lastPeriodicAlpha ||
           bar.isCustomizing != lastPeriodicCustomizing ||
           bar.isUserInteractionEnabled != lastPeriodicUserInteraction { return true }
        if bar.tintColor !== lastPeriodicTint || bar.unselectedItemTintColor !== lastPeriodicUnselectedTint { return true }
        if ngEffectiveIsDark(for: bar) != lastPeriodicDark { return true }
        if NGSystemTabQQThemeRevision() != lastPeriodicQQThemeRevision { return true }
        if glass.overrideUserInterfaceStyle != NGSystemTabEffectiveStyle(bar, bar.overrideUserInterfaceStyle) { return true }
        if glass.effectiveUserInterfaceLayoutDirection != bar.effectiveUserInterfaceLayoutDirection { return true }
        if bar.selectedItem.map(ObjectIdentifier.init) != lastPeriodicSelected { return true }
        let items = bar.items ?? []
        if items.count != lastPeriodicItemSnapshot.count { return true }
        let qqControls = NGSystemTabIsQQHost() ? NGSystemTabControls(bar, items.count) : nil
        for (i, item) in items.enumerated() {
            let snap = lastPeriodicItemSnapshot[i]
            if snap.id != ObjectIdentifier(item) || snap.title != item.title ||
               snap.badge != item.badgeValue || snap.badgeColor !== item.badgeColor ||
               snap.accessibility != item.accessibilityLabel || snap.enabled != item.isEnabled ||
               snap.image != item.image.map(ObjectIdentifier.init) ||
               snap.selectedImage != item.selectedImage.map(ObjectIdentifier.init) { return true }
            if let qqControls, i < qqControls.count, i < data.count {
                if NGSystemTabBadgeValue(bar, qqControls[i], i) != data[i].badge { return true }
            }
        }
        if hasActiveAnimation(on: bar, upTo: win) { startPresentationTracking() }
        return false
    }

    func attach(to bar: UITabBar, in parent: UIView, at frame: CGRect) {
        guard canUpdate(), !isPresented else { return }
        generation &+= 1
        let mount = generation
        isBackgrounded = UIApplication.shared.applicationState == .background
        glass.ngExcludedBar = bar
        glass.ngApplyHostFrame(frame)
        glass.ngPrepareReplacement()
        guard canUpdate() else { return }
        glass.ngGlassDidPresent = { [weak self] in
            guard let self, self.canUpdate(), self.generation == mount else { return }
            self.metalPresented = true
            self.glass.ngGlassDidPresent = nil
            NGSystemTabNote("replacement-metal-ready", self.native)
        }
        UIView.performWithoutAnimation {
            guard canUpdate() else { return }
            if bar.superview === parent {
                parent.insertSubview(glass, aboveSubview: bar)
            } else {
                parent.addSubview(glass)
            }
            reveal(in: bar)
        }
        guard canUpdate(), isPresented, glass.superview === parent else {
            if !NGSystemTabIsCapturing() { glass.removeFromSuperview() }
            return
        }
        startMetadataTimer(mount: mount)
        startPresentationTracking()
        let fallback = DispatchWorkItem { [weak self] in
            guard let self, self.canUpdate(), self.generation == mount, !self.metalPresented else { return }
            NGSystemTabNote("replacement-using-own-material", self.native)
            // Keep our own bar and its library fallback. A slow GPU frame must
            // never remove the replacement and reveal the system bar.
            self.fallbackWork = nil
        }
        fallbackWork = fallback
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: fallback)
    }

    func reveal(in bar: UITabBar) {
        guard canUpdate(), !isPresented else { return }
        isPresented = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        nativeMask.frame = bar.bounds
        bar.layer.mask = nativeMask
        glass.alpha = 1
        CATransaction.commit()
        NGSystemTabWatchBarLayer(bar, nativeMask)
        NGSystemTabSyncSecondaryMask(bar, true)
        glass.isUserInteractionEnabled = true
        glass.accessibilityElementsHidden = false
    }

    private func syncAppearance(from bar: UITabBar) {
        guard canUpdate() else { return }
        // A transient mismatch of inherited traits is not a native override.
        let style = bar.overrideUserInterfaceStyle
        let resolved = NGSystemTabEffectiveStyle(bar, style)
        if glass.overrideUserInterfaceStyle != resolved { glass.overrideUserInterfaceStyle = resolved }
    }

    func preserveReplacement(_ bar: UITabBar) {
        guard canUpdate(), isPresented, (glass.superview != nil || bar.superview != nil) else { return }
        if isBackgrounded && UIApplication.shared.applicationState != .background {
            isBackgrounded = false
        }
        syncAppearance(from: bar)
        ensureMountedAbove(bar)
        let resolved = resolvedHostParent(for: bar)
        let targetFrame: CGRect
        let targetSearchFrame: CGRect?
        let targetOpacity: CGFloat
        let hidden: Bool
        let interactive: Bool
        let animating: Bool
        if let resolved, resolved.qqPinned, let win = bar.window ?? resolved.parent.window {
            let tState = NGSystemTabTransitionState(bar)
            let pinned = qqPinnedFrames(in: resolved.parent, window: win, bar: bar)
            targetFrame = pinned.main
            targetSearchFrame = pinned.search
            if tState != 0 {
                hidden = false
                targetOpacity = 1
                interactive = false
            } else {
                let barOpacity = CGFloat(bar.layer.presentation()?.opacity ?? bar.layer.opacity)
                hidden = bar.isHidden || bar.isCustomizing || NGSystemTabSecondaryHidden(bar) || barOpacity <= 0.005
                targetOpacity = barOpacity
                interactive = !hidden && bar.isUserInteractionEnabled
            }
            animating = tState == 1 || ProcessInfo.processInfo.systemUptime < transitionTrackUntil
        } else {
            let info = presentationFrame(for: bar)
            let offscreen: Bool
            if let win = bar.window, let parent = bar.superview {
                offscreen = isOffscreen(info.target, parent: parent, in: win)
            } else {
                offscreen = false
            }
            hidden = bar.isHidden || bar.isCustomizing || NGSystemTabSecondaryHidden(bar) || info.opacity <= 0.005 || offscreen
            targetFrame = info.target
            targetSearchFrame = searchPresentationTarget(for: bar)
            targetOpacity = info.opacity
            interactive = !hidden && bar.isUserInteractionEnabled
            if let win = bar.window {
                animating = hasActiveAnimation(on: bar, upTo: win) || !info.matchesModel || offscreen
                    || ProcessInfo.processInfo.systemUptime < transitionTrackUntil
            } else {
                animating = false
            }
        }
        let needMaskFrame = nativeMask.frame != bar.bounds
        let needMaskReassert = bar.layer.mask !== nativeMask
        let needHidden = glass.isHidden != hidden
        let needAlpha = abs(glass.alpha - targetOpacity) > 0.001
        let needFrame = !hidden && !glass.ngHostIsInteracting && !targetFrame.isEmpty && glass.frame != targetFrame
        let search = searchButton
        let needSearchHidden = search != nil && search!.isHidden != hidden
        let needSearchAlpha = search != nil && abs(search!.alpha - targetOpacity) > 0.001
        let needSearchFrame = search != nil && !hidden && targetSearchFrame != nil && !targetSearchFrame!.isEmpty && search!.frame != targetSearchFrame!
        if needMaskFrame || needMaskReassert || needHidden || needAlpha || needFrame ||
           needSearchHidden || needSearchAlpha || needSearchFrame {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if needMaskFrame { nativeMask.frame = bar.bounds }
            // Match standalone 27TabBar 0.5: restore nativeMask if UIKit clears it during layout.
            if bar.layer.mask !== nativeMask { bar.layer.mask = nativeMask }
            if needHidden { glass.isHidden = hidden }
            if needAlpha { glass.alpha = targetOpacity }
            if needFrame {
                if resolved?.qqPinned == true && glass.ngHostFrame != targetFrame {
                    glass.ngHostFrame = targetFrame
                }
                glass.frame = targetFrame
                lastSyncFrame = targetFrame
            }
            if let search {
                if needSearchHidden { search.isHidden = hidden }
                if needSearchAlpha { search.alpha = targetOpacity }
                if needSearchFrame, let sf = targetSearchFrame {
                    if resolved?.qqPinned == true && searchHostFrame != sf { searchHostFrame = sf }
                    search.frame = sf
                    lastSearchSyncFrame = sf
                }
            }
            CATransaction.commit()
        }
        NGSystemTabWatchBarLayer(bar, nativeMask)
        NGSystemTabSyncSecondaryMask(bar, true)
        if hidden && !inTabActivation && glass.ngHostIsInteracting {
            glass.ngCancelInteractionIfNeeded()
        }
        if glass.isUserInteractionEnabled != interactive {
            glass.isUserInteractionEnabled = interactive
        }
        if let search, search.isUserInteractionEnabled != interactive {
            search.isUserInteractionEnabled = interactive
        }
        if bar.window != nil, !isBackgrounded, UIApplication.shared.applicationState != .background {
            startMetadataTimer(mount: generation)
            if animating {
                startPresentationTracking()
            }
        } else {
            timer?.invalidate()
            timer = nil
            stopPresentationTracking()
        }
    }

    func suspend() {
        guard !NGSystemTabIsCapturing(), !inTabActivation else { return }
        timer?.invalidate()
        timer = nil
        stopPresentationTracking()
        glass.ngCancelInteractionIfNeeded()
        if let bar = native, NGSystemTabIsQQHost(),
           let preferred = NGSystemTabPreferredHostView(bar),
           glass.superview === preferred,
           NGSystemTabTransitionState(bar) != 0 {
            glass.isUserInteractionEnabled = false
            searchButton?.isUserInteractionEnabled = false
            return
        }
        glass.isHidden = true
        glass.isUserInteractionEnabled = false
        searchButton?.isHidden = true
        searchButton?.isUserInteractionEnabled = false
    }

    func pauseForBackground() {
        guard !isDetached else { return }
        isBackgrounded = true
        timer?.invalidate()
        timer = nil
        stopPresentationTracking()
        glass.ngCancelInteractionIfNeeded()
        var queue: [UIView] = [glass]
        var cursor = 0
        while cursor < queue.count, cursor < 4096 {
            let view = queue[cursor]
            cursor += 1
            if let surface = view as? TheseusView {
                surface.continuousUpdate = false
                surface.pauseRendering()
            }
            for child in view.subviews.prefix(128) {
                guard queue.count < 4096 else { break }
                queue.append(child)
            }
        }
    }

    func resumeFromBackground() {
        guard !isDetached else { return }
        isBackgrounded = false
        if isPresented, native?.window != nil {
            startMetadataTimer(mount: generation)
            startPresentationTracking()
        }
    }

    private func stopOwnedRendering() {
        var queue: [UIView] = [glass]
        var cursor = 0
        while cursor < queue.count, cursor < 4096 {
            let view = queue[cursor]
            cursor += 1
            view.layer.removeAllAnimations()
            for gesture in view.gestureRecognizers ?? [] { gesture.isEnabled = false }
            if let surface = view as? TheseusView {
                surface.continuousUpdate = false
                surface.pauseRendering()
            }
            for child in view.subviews.prefix(128) {
                guard queue.count < 4096 else { break }
                queue.append(child)
            }
        }
    }

    func detach() {
        guard !NGSystemTabIsCapturing() else { return }
        guard !isDetached else { return }
        isDetached = true
        generation &+= 1
        isPresented = false
        metalPresented = false
        activationPending = false
        fallbackWork?.cancel()
        fallbackWork = nil
        activationWork?.cancel()
        activationWork = nil
        timer?.invalidate()
        timer = nil
        stopPresentationTracking()
        glass.ngGlassDidPresent = nil
        glass.ngActivateNative = nil
        glass.isUserInteractionEnabled = false
        glass.accessibilityElementsHidden = true
        glass.isHidden = true
        stopOwnedRendering()
        if let bar = native {
            NGSystemTabUnwatchBarLayer(bar)
            NGSystemTabSyncSecondaryMask(bar, false)
            if bar.layer.mask === nativeMask {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                bar.layer.mask = nil
                CATransaction.commit()
            }
        }
        glass.removeFromSuperview()
        glass.ngExcludedBar = nil
        teardownSearchButton()
        data.removeAll()
        mainData.removeAll()
        scrollSample.removeAll()
        lastPeriodicItemSnapshot.removeAll()
        isBackgrounded = false
    }

    func apply(_ tabs: [TabData], index: Int, bar: UITabBar, frame: CGRect, searchIndex: Int?, searchFrame: CGRect?, hostParent: UIView) {
        guard canUpdate() else { return }
        lastStandaloneSearchSetting = NG27TBStandaloneSearchEnabled()
        lastAdaptiveWidthSetting = NG27TBAdaptiveWidthEnabled()
        if glass.superview == nil || glass.superview === bar.superview {
            hostOffset = CGPoint(x: frame.minX - bar.frame.minX, y: frame.minY - bar.frame.minY)
            hasHostOffset = true
        }
        // Do not write geometry during Theseus's press / stretch transform.
        if glass.ngHostFrame != frame {
            glass.ngApplyHostFrame(frame)
            lastSyncFrame = frame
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
        let effectiveStyle = NGSystemTabEffectiveStyle(bar, bar.overrideUserInterfaceStyle)
        let selectedControl: UIView? = {
            guard NGSystemTabIsQQHost(), let controls = NGSystemTabControls(bar, bar.items?.count ?? 0),
                  index >= 0, index < controls.count else { return nil }
            return controls[index]
        }()
        let selectedTint: UIColor
        if ngIsWeChatHost {
            selectedTint = bar.traitCollection.userInterfaceStyle == .dark ? .white : .black
        } else if NGSystemTabIsQQHost() {
            selectedTint = NGSystemTabPreferredSelectedTint(bar, effectiveStyle, selectedControl)
        } else {
            selectedTint = bar.tintColor
        }
        if glass.selectedTintColor != selectedTint { glass.selectedTintColor = selectedTint }
        let preferredUnselected = NGSystemTabIsQQHost()
            ? NGSystemTabPreferredUnselectedTint(bar, effectiveStyle)
            : bar.unselectedItemTintColor
        let unselected = preferredUnselected ?? TheseusTabBar.nativeUnselectedTint
        if glass.unselectedTintColor != unselected { glass.unselectedTintColor = unselected }

        let mainTabs: [TabData]
        let searchTab: TabData?
        if let sIdx = searchIndex, sIdx == tabs.count - 1, tabs.count >= 3, let sFrame = searchFrame, !sFrame.isEmpty {
            mainTabs = Array(tabs[0..<sIdx])
            searchTab = tabs[sIdx]
            searchNativeIndex = sIdx
            if searchButton?.superview == nil || searchButton?.superview === bar.superview {
                searchHostOffset = CGPoint(x: sFrame.minX - bar.frame.minX, y: sFrame.minY - bar.frame.minY)
                hasSearchHostOffset = true
            }
            searchHostFrame = sFrame
        } else {
            mainTabs = tabs
            searchTab = nil
            teardownSearchButton()
        }

        if mainTabs != mainData {
            if mainData.map(\.identity) == mainTabs.map(\.identity) {
                glass.ngRefreshItems(mainTabs.map { $0.makeItem() }, changed: mainTabs.indices.filter { mainTabs[$0] != mainData[$0] })
            } else {
                glass.items = mainTabs.map { $0.makeItem() }
            }
            mainData = mainTabs
        }
        data = tabs

        let searchSelected = (searchNativeIndex != nil && index == searchNativeIndex!)
        if let searchTab, let sFrame = searchFrame, !sFrame.isEmpty {
            let btn = ensureSearchButtonMounted(in: hostParent)
            btn.configure(
                icon: searchTab.icon,
                selectedIcon: searchTab.selectedIcon,
                accessibility: searchTab.accessibility ?? searchTab.title,
                badge: searchTab.badge,
                badgeColor: searchTab.badgeColor,
                selectedTint: selectedTint,
                unselectedTint: unselected,
                isSelected: searchSelected,
                isEnabled: searchTab.enabled
            )
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if btn.frame != sFrame {
                btn.frame = sFrame
                lastSearchSyncFrame = sFrame
            }
            if isPresented {
                btn.isHidden = glass.isHidden
                btn.alpha = glass.alpha
                btn.isUserInteractionEnabled = glass.isUserInteractionEnabled
            }
            let baseInGlass = CGRect(
                x: sFrame.minX - frame.minX,
                y: sFrame.minY - frame.minY,
                width: sFrame.width,
                height: sFrame.height
            )
            let deformed = btn.currentDeformedRect(restingFrame: baseInGlass)
            glass.ngSetMergedSearchRect(deformed, light: nil, searchView: btn)
            CATransaction.commit()
        }

        if !activationPending {
            if searchSelected {
                glass.ngApplySelection(-1)
                setMainSelectionPillHidden(true)
                lastIsSearchSelected = true
            } else {
                if lastIsSearchSelected {
                    setMainSelectionPillHidden(false)
                    lastIsSearchSelected = false
                }
                if index >= 0 && index < mainTabs.count {
                    glass.ngApplySelection(index)
                }
            }
        }
        recordPeriodicSnapshot(for: bar)
        // Hosted platter uses native UIVisualEffectView blur and ignores
        // invalidateBackground(); skip the 128-view scroll-tree BFS in hosted mode.
        guard !glass.ngHostIsInteracting, !glass.ngUseHostPosition else { return }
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
        guard canUpdate(), let bar = native, !activationPending, let items = bar.items, items.indices.contains(index),
              data.indices.contains(index),
              let buttons = NGSystemTabControls(bar, items.count), buttons.indices.contains(index),
              ObjectIdentifier(items[index]) == data[index].identity else { return nil }
        let mount = generation
        activationPending = true
        defer {
            activationWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.generation == mount else { return }
                self.activationWork = nil
                self.activationPending = false
                guard self.canUpdate(), let bar = self.native else { return }
                SystemTabsBridge.update(bar)
            }
            activationWork = work
            DispatchQueue.main.async(execute: work)
        }
        guard items[index].isEnabled, NGSystemTabControlEnabled(buttons[index]) else { return nil }
        let protectHost = (NGSystemTabIsQQHost() || ngIsWeChatHost) && glass.window != nil
        inTabActivation = true
        if protectHost { glass.ngBeginReparenting() }
        defer {
            if protectHost {
                ensureMountedAbove(bar)
                if let resolved = resolvedHostParent(for: bar), resolved.qqPinned,
                   let win = bar.window ?? resolved.parent.window {
                    let target = qqPinnedFrame(in: resolved.parent, window: win)
                    if !target.isEmpty && glass.frame != target {
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        glass.ngHostFrame = target
                        glass.frame = target
                        lastSyncFrame = target
                        CATransaction.commit()
                    }
                }
                glass.ngEndReparenting()
            }
            inTabActivation = false
        }
        guard NGActivateSystemTabControl(bar, buttons[index], index) else {
            NGSystemTabNote("native-action-rejected", bar)
            return nil
        }
        let selected = NGSystemTabSelectedIndex(bar, buttons)
        let resolvedIndex = selected >= 0 ? selected : index
        if let sIdx = searchNativeIndex, resolvedIndex == sIdx {
            glass.ngApplySelection(-1)
            setMainSelectionPillHidden(true)
            lastIsSearchSelected = true
        } else if lastIsSearchSelected {
            setMainSelectionPillHidden(false)
            lastIsSearchSelected = false
        }
        return resolvedIndex
    }
}

@MainActor @objc(NGSystemTabsBridge) final class SystemTabsBridge: NSObject {
    private static let states = NSMapTable<UITabBar, SystemTabsState>.weakToStrongObjects()
    private static let observed = NSHashTable<UITabBar>.weakObjects()
    private static var refreshGeneration: UInt64 = 0
    private static let hostThemeNotifications: Set<Notification.Name> = Set(NGSystemTabHostThemeNotificationNames().map { Notification.Name($0) })
    private static let lifecycle: [NSObjectProtocol] = {
        let hostThemeSet = hostThemeNotifications
        return ([UIApplication.didBecomeActiveNotification,
            UIApplication.didEnterBackgroundNotification, UIApplication.protectedDataDidBecomeAvailableNotification,
            UIAccessibility.voiceOverStatusDidChangeNotification,
            UIAccessibility.reduceTransparencyStatusDidChangeNotification] + Array(hostThemeSet)).map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                let isBackground = note.name == UIApplication.didEnterBackgroundNotification
                let isForeground = note.name == UIApplication.didBecomeActiveNotification
                    || note.name == UIApplication.protectedDataDidBecomeAvailableNotification
                let isHostTheme = hostThemeSet.contains(note.name)
                MainActor.assumeIsolated {
                    let generation = refreshGeneration
                    if isHostTheme { NGSystemTabBumpQQThemeRevision() }
                    DispatchQueue.main.async {
                        guard generation == refreshGeneration else { return }
                        guard NG27TBIsEnabled() else { return }
                        guard !NGSystemTabIsCapturing() else { NG27TBDeferUntilCaptureEnds(); return }
                        if isBackground {
                            let owned = states.objectEnumerator()?.allObjects as? [SystemTabsState] ?? []
                            for state in owned { state.pauseForBackground() }
                            return
                        }
                        if isForeground {
                            let owned = states.objectEnumerator()?.allObjects as? [SystemTabsState] ?? []
                            for state in owned { state.resumeFromBackground() }
                        }
                        for bar in observed.allObjects.prefix(128) { update(bar) }
                    }
                }
            }
        }
    }()

    @objc(wakePresentation:) static func wakePresentation(_ bar: UITabBar) {
        guard Thread.isMainThread, NG27TBIsEnabled(), !NGSystemTabIsCapturing() else { return }
        states.object(forKey: bar)?.wakePresentation()
    }

    @objc(wakeTransition:duration:) static func wakeTransition(_ bar: UITabBar, duration: Double) {
        guard Thread.isMainThread, NG27TBIsEnabled(), !NGSystemTabIsCapturing() else { return }
        states.object(forKey: bar)?.wakePresentation(forDuration: max(duration, 0))
    }

    @objc(suspend:) static func suspend(_ bar: UITabBar) {
        guard Thread.isMainThread, NG27TBIsEnabled() else { return }
        guard !NGSystemTabIsCapturing() else { NG27TBDeferUntilCaptureEnds(); return }
        states.object(forKey: bar)?.suspend()
    }

    @objc(detach:) static func detach(_ bar: UITabBar) {
        guard Thread.isMainThread else { return }
        guard !NGSystemTabIsCapturing() else { NG27TBDeferUntilCaptureEnds(); return }
        let state = states.object(forKey: bar)
        states.removeObject(forKey: bar)
        state?.detach()
    }

    @objc static func detachAll() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { detachAll() }
            return
        }
        guard !NGSystemTabIsCapturing() else { NG27TBDeferUntilCaptureEnds(); return }
        refreshGeneration &+= 1
        let owned = states.objectEnumerator()?.allObjects as? [SystemTabsState] ?? []
        states.removeAllObjects()
        observed.removeAllObjects()
        for state in owned { state.detach() }
    }

    // Called directly when the switch turns ON while an app is already open.
    @objc static func refreshVisible() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { refreshVisible() }
            return
        }
        guard NG27TBIsEnabled() else { return }
        guard !NGSystemTabIsCapturing() else { NG27TBDeferUntilCaptureEnds(); return }
        let generation = refreshGeneration
        let app = UIApplication.shared
        guard app.applicationState != .background else { return }
        let maxScenes = 16, maxCandidates = 128, maxWindows = 32
        let maxNodes = 4096, maxDepth = 48, maxChildren = 128
        var windows: [UIWindow] = []
        var seen = Set<ObjectIdentifier>()
        var candidates = 0
        func append(_ window: UIWindow) {
            guard windows.count < maxWindows, !window.isHidden, window.alpha > 0.01,
                  window.traitCollection.userInterfaceIdiom == .phone,
                  seen.insert(ObjectIdentifier(window)).inserted else { return }
            windows.append(window)
        }
        for scene in app.connectedScenes.prefix(maxScenes) {
            guard let scene = scene as? UIWindowScene,
                  scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive else { continue }
            for window in scene.windows.prefix(maxCandidates) {
                guard candidates < maxCandidates, windows.count < maxWindows else { break }
                candidates += 1
                append(window)
            }
        }
        for window in app.windows.prefix(maxCandidates) {
            guard windows.count < maxWindows else { break }
            append(window)
        }
        var queue = windows.map { ($0 as UIView, 0) }
        var cursor = 0
        while cursor < queue.count, cursor < maxNodes {
            guard generation == refreshGeneration, NG27TBIsEnabled() else { return }
            guard !NGSystemTabIsCapturing() else { NG27TBDeferUntilCaptureEnds(); return }
            let (view, depth) = queue[cursor]
            cursor += 1
            guard (view is UIWindow || view.window != nil), !view.isHidden, !view.layer.isHidden, view.alpha > 0.01,
                  !(view is TheseusTabBar) else { continue }
            if let bar = view as? UITabBar {
                update(bar)
                if let st = states.object(forKey: bar) {
                    st.glass.invalidateBackground()
                }
                continue
            }
            guard depth < maxDepth else { continue }
            for child in view.subviews.prefix(maxChildren) {
                guard queue.count < maxNodes else { break }
                queue.append((child, depth + 1))
            }
        }
    }

    private static func standaloneSearchIndex(in tabs: [TabData]) -> Int? {
        guard NG27TBStandaloneSearchEnabled(), tabs.count >= 3 else { return nil }
        let last = tabs.count - 1
        return tabs[last].isSearch ? last : nil
    }

    private static func layoutFrames(for bar: UITabBar, in win: UIWindow, parent: UIView, mainCount: Int, hasSearch: Bool) -> (main: CGRect, search: CGRect?)? {
        let box = bar.convert(bar.bounds, to: win)
        let visibleBottom = win.bounds.maxY
        guard win.traitCollection.userInterfaceIdiom == .phone,
              box.width.isFinite, box.height.isFinite, box.minX.isFinite, box.minY.isFinite,
              box.width >= 260, box.width >= win.bounds.width * 0.90,
              box.height >= 40, box.height <= 112,
              box.intersects(win.bounds), abs(box.maxY - visibleBottom) <= 12 else { return nil }
        let y = min(box.maxY, visibleBottom) - win.safeAreaInsets.bottom + 5 - NGTabBarAdaptiveLayout.barHeight
        let isRTL = bar.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let layout = NGTabBarAdaptiveLayout.compute(
            barWidth: box.width,
            mainCount: mainCount,
            hasSearch: hasSearch,
            adaptive: NG27TBAdaptiveWidthEnabled(),
            isRTL: isRTL
        )
        let mainWin = CGRect(x: box.minX + layout.mainX, y: y, width: layout.mainWidth, height: NGTabBarAdaptiveLayout.barHeight)
        let mainResult = parent.convert(mainWin, from: win)
        guard mainResult.width > 0 && mainResult.height > 0 else { return nil }
        var searchResult: CGRect? = nil
        if let sx = layout.searchX {
            let searchWin = CGRect(x: box.minX + sx, y: y, width: layout.searchSize, height: NGTabBarAdaptiveLayout.barHeight)
            let converted = parent.convert(searchWin, from: win)
            if converted.width > 0 && converted.height > 0 { searchResult = converted }
        }
        return (mainResult, searchResult)
    }

    @objc(update:) static func update(_ bar: UITabBar) {
        guard Thread.isMainThread else { return }
        guard NG27TBIsEnabled() else {
            if NGSystemTabIsCapturing() { NG27TBDeferUntilCaptureEnds(); return }
            detach(bar)
            return
        }
        guard !NGSystemTabIsCapturing() else { NG27TBDeferUntilCaptureEnds(); return }
        observed.add(bar)
        _ = lifecycle
        let previous = states.object(forKey: bar)
        if previous?.glass.ngHostIsInteracting == true {
            previous?.markDeferredUpdate()
            previous?.preserveReplacement(bar)
            return
        }
        guard let win = bar.window, let parent = bar.superview else { previous?.suspend(); return }
        let qqPreferred = NGSystemTabIsQQHost() ? NGSystemTabPreferredHostView(bar) : nil
        let hostParent = qqPreferred ?? parent
        if let previous, previous.isPresented, previous.glass.superview !== hostParent {
            previous.reparentGlass(to: hostParent, above: bar.superview === hostParent ? bar : nil)
        }
        previous?.preserveReplacement(bar)
        // Native selection can synchronously trigger layout. Reassert the mask,
        // but leave content/selection work to the already queued readback.
        if previous?.activationPending == true { return }
        // These conditions suppress updates, not the claimed replacement. Model
        // or presentation alpha during a tab transition never restores native UI.
        guard UIApplication.shared.applicationState != .background,
              !bar.isHidden, !bar.isCustomizing,
              bar.isUserInteractionEnabled else { return }
        if let previous, previous.isPresented,
           !previous.data.isEmpty,
           previous.data.allSatisfy({ $0.icon != nil || $0.selectedIcon != nil }),
           !previous.needsPeriodicUpdate(for: bar) {
            return
        }
        guard previous?.isPresented == true || (!UIAccessibility.isVoiceOverRunning && !UIAccessibility.isReduceTransparencyEnabled) else { return }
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
        guard previous?.isPresented == true || Bundle.hasTabMetalResources else {
            NGSystemTabNote("resources-unavailable", bar); return
        }
        let oldData = previous?.data ?? []
        let tabs = items.indices.map { i in
            let item = items[i]
            return TabData(item, buttons[i], in: bar, index: i, count: items.count, selected: i == index,
                           previous: oldData.first { $0.identity == ObjectIdentifier(item) }
                               ?? (oldData.indices.contains(i) ? oldData[i] : nil))
        }
        guard tabs.allSatisfy({ $0.title != nil || $0.icon != nil || $0.selectedIcon != nil }) else {
            NGSystemTabNote("tab-content-update-deferred", bar); return
        }
        let searchIndex = standaloneSearchIndex(in: tabs)
        let mainCount = searchIndex != nil ? (tabs.count - 1) : tabs.count
        guard let frames = layoutFrames(for: bar, in: win, parent: hostParent, mainCount: mainCount, hasSearch: searchIndex != nil) else {
            previous?.recordOffscreenPosition(for: bar)
            NGSystemTabNote("geometry-update-deferred", bar); return
        }
        let state: SystemTabsState
        if let previous, previous.isPresented, previous.glass.superview === hostParent {
            state = previous
        } else {
            detach(bar)
            state = SystemTabsState(bar)
            guard !NGSystemTabIsCapturing() else { return }
            states.setObject(state, forKey: bar)
            state.glass.selectedIndex = (searchIndex != nil && index == searchIndex!) ? -1 : index
            state.glass.preferredItemWidth = 66
            state.glass.ngHostFrame = frames.main
            state.apply(tabs, index: index, bar: bar, frame: frames.main, searchIndex: searchIndex, searchFrame: frames.search, hostParent: hostParent)
            state.attach(to: bar, in: hostParent, at: frames.main)
            if state.searchButton != nil {
                state.preserveReplacement(bar)
            }
            if searchIndex != nil && index == searchIndex! {
                state.apply(tabs, index: index, bar: bar, frame: frames.main, searchIndex: searchIndex, searchFrame: frames.search, hostParent: hostParent)
            }
            return
        }
        state.apply(tabs, index: index, bar: bar, frame: frames.main, searchIndex: searchIndex, searchFrame: frames.search, hostParent: hostParent)
    }

    @objc(usesOverlay:) static func usesOverlay(_ bar: UITabBar) -> Bool {
        guard Thread.isMainThread, NG27TBIsEnabled(), !NGSystemTabIsCapturing(),
              let state = states.object(forKey: bar), state.isPresented else { return false }
        return state.glass.superview != nil && bar.layer.mask === state.nativeMask
    }

    @objc(hasPresentedOverlay:) static func hasPresentedOverlay(_ bar: UITabBar) -> Bool {
        guard Thread.isMainThread, NG27TBIsEnabled(), !NGSystemTabIsCapturing(),
              let state = states.object(forKey: bar), state.isPresented else { return false }
        return true
    }

    @objc(overlayViewForBar:) static func overlayViewForBar(_ bar: UITabBar) -> UIView? {
        guard Thread.isMainThread, NG27TBIsEnabled(), !NGSystemTabIsCapturing(),
              let state = states.object(forKey: bar), state.isPresented else { return nil }
        return state.glass
    }

    @objc(overlayFrameInBar:) static func overlayFrameInBar(_ bar: UITabBar) -> CGRect {
        guard Thread.isMainThread, NG27TBIsEnabled(), !NGSystemTabIsCapturing(),
              let state = states.object(forKey: bar), state.isPresented else { return .zero }
        return state.barRelativeOverlayFrame(for: bar)
    }

    @objc(overlayForHitTest:) static func overlayForHitTest(_ bar: UITabBar) -> UIView? {
        guard Thread.isMainThread, NG27TBIsEnabled(), !NGSystemTabIsCapturing(),
              let state = states.object(forKey: bar), state.isPresented else { return nil }
        guard bar.layer.mask === state.nativeMask else { return nil }
        if bar.window != nil, bar.superview != nil {
            state.repairForTouch(bar)
        }
        guard state.glass.superview != nil,
              !state.glass.isHidden, state.glass.alpha > 0.01,
              state.glass.isUserInteractionEnabled else { return nil }
        return state.glass
    }

    @objc(searchOverlayViewForBar:) static func searchOverlayViewForBar(_ bar: UITabBar) -> UIView? {
        guard Thread.isMainThread, NG27TBIsEnabled(), !NGSystemTabIsCapturing(),
              let state = states.object(forKey: bar), state.isPresented else { return nil }
        return state.searchButton
    }

    @objc(searchOverlayFrameInBar:) static func searchOverlayFrameInBar(_ bar: UITabBar) -> CGRect {
        guard Thread.isMainThread, NG27TBIsEnabled(), !NGSystemTabIsCapturing(),
              let state = states.object(forKey: bar), state.isPresented else { return .zero }
        return state.barRelativeSearchFrame(for: bar)
    }

    @objc(searchOverlayForHitTest:) static func searchOverlayForHitTest(_ bar: UITabBar) -> UIView? {
        guard Thread.isMainThread, NG27TBIsEnabled(), !NGSystemTabIsCapturing(),
              let state = states.object(forKey: bar), state.isPresented else { return nil }
        guard bar.layer.mask === state.nativeMask else { return nil }
        if bar.window != nil, bar.superview != nil {
            state.repairForTouch(bar)
        }
        guard let search = state.searchButton,
              search.superview != nil,
              !search.isHidden, search.alpha > 0.01,
              search.isUserInteractionEnabled else { return nil }
        return search
    }
}
