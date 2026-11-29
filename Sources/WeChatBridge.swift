import UIKit
import QuartzCore

private struct WeChatTabData: Equatable {
    let identity: ObjectIdentifier
    let title: String
    let icon: UIImage?
    let selectedIcon: UIImage?
    let accessibility: String?
    let badge: String?
    let titleColor: UIColor?
    let selectedTitleColor: UIColor?
    let enabled: Bool
    let redDot: Bool

    @MainActor init(_ entry: NGWeChatTabEntry) {
        identity = ObjectIdentifier(entry.identity as AnyObject); title = entry.title ?? ""
        icon = entry.image; selectedIcon = entry.selectedImage
        accessibility = entry.accessibilityLabel; badge = entry.badge
        titleColor = entry.titleColor; selectedTitleColor = entry.selectedTitleColor
        enabled = entry.enabled; redDot = entry.redDot
    }
    func makeItem() -> TheseusTabBarItem {
        var item = TheseusTabBarItem(icon: icon, selectedIcon: selectedIcon, title: title)
        item.ngLabel = accessibility; item.ngBadge = badge; item.ngEnabled = enabled
        return item
    }
}

@MainActor private final class WeChatTouchHost: UIView {
    weak var sourceBar: UIView?
    let glass: TheseusTabBar
    private var activeTouch: UITouch?
    private var priorPoint = CGPoint.zero
    private var priorTime: TimeInterval = 0
    init(glass: TheseusTabBar) {
        self.glass = glass; super.init(frame: .zero)
        backgroundColor = .clear; isUserInteractionEnabled = true
        isAccessibilityElement = false; isMultipleTouchEnabled = false
        addSubview(glass)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) unsupported") }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, glass.isUserInteractionEnabled, glass.frame.contains(point) else { return nil }
        return self
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let touch = touches.first, sourceBar?.window != nil else { return }
        activeTouch=touch; priorPoint=touch.location(in:glass); priorTime=touch.timestamp
        glass.scriptedTouchBegan(at:priorPoint)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch=touches.first, touch === activeTouch else { return }
        let point=touch.location(in:glass), time=touch.timestamp, dt=max(time-priorTime,1.0/240.0)
        glass.scriptedTouchMoved(to:point,velocity:CGPoint(x:(point.x-priorPoint.x)/dt,y:(point.y-priorPoint.y)/dt))
        priorPoint=point; priorTime=time
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent?) {
        guard let touch=touches.first,touch === activeTouch else{return}
        glass.scriptedTouchEnded(at:touch.location(in:glass)); activeTouch=nil
    }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent?) {
        guard let touch=touches.first,touch === activeTouch else{return}
        glass.scriptedTouchCancelled(); activeTouch=nil
    }
    func cancelInput(){if activeTouch != nil{glass.scriptedTouchCancelled()};activeTouch=nil}
}

@MainActor private final class WeChatTabsState {
    weak var native:UIView?
    let glass=TheseusTabBar(frame:.zero)
    lazy var host=WeChatTouchHost(glass:glass)
    let nativeMask=CALayer()
    var originalMask:CALayer?
    var data:[WeChatTabData]=[]
    var timer:Timer?
    var activationPending=false
    var isPresented=false
    private var generation:UInt64=0
    private var dots:[UIView]=[]
    init(_ bar:UIView){
        native=bar;nativeMask.backgroundColor=UIColor.clear.cgColor
        glass.autoresizingMask=[];glass.barHeight=63;glass.preferredItemWidth=66
        glass.ngUseHostPosition=true;glass.ngExcludedBar=bar
        glass.ngInputTrace={ message in NGWeChatNote("theseus-"+message) }
        glass.ngActivateNative={ [weak self] index in self?.activate(index) }
        for _ in 0..<4 {
            let dot=UIView();dot.backgroundColor = .systemRed;dot.isUserInteractionEnabled=false
            dot.isAccessibilityElement=false;dot.layer.cornerRadius=3;dot.isHidden=true
            glass.addSubview(dot);dots.append(dot)
        }
    }
    deinit{timer?.invalidate()}
    func attach(_ bar:UIView,window:UIWindow,frame:CGRect){
        generation &+= 1;let mount=generation
        var branch=bar
        while let parent=branch.superview,parent !== window{branch=parent}
        guard branch.superview===window else{return}
        if host.superview !== window{host.removeFromSuperview();window.insertSubview(host,aboveSubview:branch)}
        glass.ngApplyHostFrame(host.convert(frame,from:window))
        originalMask=bar.layer.mask;nativeMask.frame=bar.bounds
        CATransaction.begin();CATransaction.setDisableActions(true);bar.layer.mask=nativeMask;CATransaction.commit()
        host.isHidden=false;glass.isUserInteractionEnabled=true
        glass.ngGlassDidPresent={ [weak self] in
            guard let self,self.generation==mount else{return}
            NGSystemTabNote("wechat-glass-presented",nil);self.glass.ngGlassDidPresent=nil
        }
        timer?.invalidate()
        timer=Timer(timeInterval:1.0/12,repeats:true){[weak self] _ in
            MainActor.assumeIsolated{guard let self,let bar=self.native,!self.glass.ngHostIsInteracting else{return};WeChatTabsBridge.update(bar)}
        }
        if let timer{timer.tolerance=0.02;RunLoop.main.add(timer,forMode:.common)}
        isPresented=true
    }
    func apply(_ snapshot:NGWeChatTabSnapshot,bar:UIView,window:UIWindow,frame:CGRect){
        if host.superview !== window || !isPresented{attach(bar,window:window,frame:frame)}
        else{
            host.frame=window.bounds
            let nextFrame=host.convert(frame,from:window)
            if glass.ngHostFrame != nextFrame { glass.ngApplyHostFrame(nextFrame) }
            if bar.layer.mask !== nativeMask{bar.layer.mask=nativeMask};nativeMask.frame=bar.bounds
        }
        if glass.effectiveUserInterfaceLayoutDirection != bar.effectiveUserInterfaceLayoutDirection{
            glass.semanticContentAttribute=bar.effectiveUserInterfaceLayoutDirection == .rightToLeft ? .forceRightToLeft:.forceLeftToRight
        }
        let next=snapshot.entries.map(WeChatTabData.init)
        if next != data{
            if data.map(\.identity)==next.map(\.identity){glass.ngRefreshItems(next.map{$0.makeItem()},changed:next.indices.filter{next[$0] != data[$0]})}
            else{glass.items=next.map{$0.makeItem()}}
            data=next
        }
        let selected=Int(snapshot.selectedIndex);guard data.indices.contains(selected) else{return}
        let selectedColor=data[selected].selectedTitleColor ?? bar.tintColor ?? .systemGreen
        let normalColor=data[selected].titleColor ?? TheseusTabBar.nativeUnselectedTint
        if glass.selectedTintColor != selectedColor{glass.selectedTintColor=selectedColor}
        if glass.unselectedTintColor != normalColor{glass.unselectedTintColor=normalColor}
        glass.ngApplySelection(selected);updateDots();host.isHidden=false;host.isUserInteractionEnabled=true
    }
    private func updateDots(){
        guard data.count==4 else{return}
        for index in 0..<4{
            let slot=glass.effectiveUserInterfaceLayoutDirection == .rightToLeft ? 3-index:index
            let width=glass.bounds.width/4,dot=dots[index]
            dot.frame=CGRect(x:width*(CGFloat(slot)+0.5)+11,y:6,width:6,height:6)
            dot.isHidden = !data[index].redDot || data[index].badge?.isEmpty == false
            glass.bringSubviewToFront(dot)
        }
    }
    private func activate(_ index:Int)->Int?{
        guard !activationPending,let bar=native,bar.window != nil,data.indices.contains(index),data[index].enabled else{return nil}
        activationPending=true
        defer{DispatchQueue.main.async{[weak self] in guard let self,let bar=self.native else{return};self.activationPending=false;WeChatTabsBridge.update(bar)}}
        let selected=NGWeChatActivateTab(bar,index)
        NGSystemTabNote("wechat-selection-\(index)-readback-\(selected)",nil)
        return (0..<4).contains(selected) ? selected:nil
    }
    func detach(){
        generation &+= 1;timer?.invalidate();timer=nil;host.cancelInput();host.removeFromSuperview()
        if let bar=native,bar.layer.mask===nativeMask{bar.layer.mask=originalMask}
        glass.ngGlassDidPresent=nil;isPresented=false
    }
}

@MainActor @objc(NGWeChatTabsBridge) final class WeChatTabsBridge:NSObject{
    private static let states=NSMapTable<UIView,WeChatTabsState>.weakToStrongObjects()
    private static let updating=NSHashTable<UIView>.weakObjects()
    @objc(detach:) static func detach(_ bar:UIView){states.object(forKey:bar)?.detach();states.removeObject(forKey:bar)}
    private static func layoutFrame(_ bar:UIView,_ window:UIWindow)->CGRect?{
        guard window.traitCollection.userInterfaceIdiom == .phone,bar.isUserInteractionEnabled,!bar.isHidden,bar.alpha>0.02 else{return nil}
        let box=bar.convert(bar.bounds,to:window)
        guard box.width>=260,box.width>=window.bounds.width*0.9,box.height>=40,box.height<=112,
              box.intersects(window.bounds),abs(box.maxY-window.bounds.maxY)<=60 else{return nil}
        return CGRect(x:box.minX+14,y:window.bounds.maxY-window.safeAreaInsets.bottom+5-63,width:box.width-28,height:63)
    }
    @objc(update:) static func update(_ bar:UIView){
        guard Thread.isMainThread,NGIsWeChatProcess(),!NGSystemTabIsCapturing(),!updating.contains(bar) else{return}
        if states.object(forKey:bar)?.activationPending == true { return }
        updating.add(bar);defer{updating.remove(bar)}
        guard let window=bar.window else { NGWeChatNote("update-skip no-window"); states.object(forKey:bar)?.detach();states.removeObject(forKey:bar);return }
        guard let frame=layoutFrame(bar,window) else { NGWeChatNote("update-skip no-frame"); return }
        guard let snapshot=NGWeChatCopyTabs(bar) else { return }
        let state:WeChatTabsState
        if let old=states.object(forKey:bar){state=old}else{state=WeChatTabsState(bar);states.setObject(state,forKey:bar)}
        state.apply(snapshot,bar:bar,window:window,frame:frame)
    }
}
