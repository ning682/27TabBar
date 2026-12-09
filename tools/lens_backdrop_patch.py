#!/usr/bin/env python3
"""Deterministic post-stage patch for hosted TabBar drag-lens backdrop capture.

Keeps immutable Upstream/ (including original TheseusShaders.metal) untouched.
Fixes the long-press lens seeing sharp page text/icons through ngHostedPlatter
(and dark-mode lightVeil leak) without pure-color fallback outside the bar:
  1. Exclude the TabBar itself during the lens's local page capture, extend
     visible edges, then run a fast 3-pass vImageBoxConvolve_ARGB8888 blur
     (16pt Gaussian approximation) on the tiny 0.5x capture buffer.
  2. Composite the crisp hosted TabBar platter (light/dark matched, 94% opaque
     over the blurred page so zero page text/icons leak while colorful cards
     stay natural) + sharp bar rim (shade & plusLighter glow) + fading pill
     onto the blurred backdrop before handing it to the unmodified Metal shader.
"""


def replace_once(text, old, new, label):
    count = text.count(old)
    if count != 1:
        raise ValueError(f'lens_backdrop_patch anchor {label!r} matched {count} times (expected 1)')
    return text.replace(old, new, 1)


def patch_capture_compensation(s):
    s = replace_once(
        s,
        '''    private static func apply(to view: UIView, in root: UIView, region: CGRect?, entries: inout [Entry]) {
        guard !view.isHidden, view.alpha > 0.01 else { return }
        // An unclipped ancestor may have in-range descendants even when its
        // own rect is outside the capture. Prune only proven clipped branches.
        if let region, view !== root, view.clipsToBounds,
           !view.convert(view.bounds, to: root).intersects(region) { return }

        if let effectView = view as? UIVisualEffectView, effectView.effect != nil {''',
        '''    private static func apply(to view: UIView, in root: UIView, region: CGRect?, entries: inout [Entry]) {
        guard !view.isHidden, view.alpha > 0.01 else { return }
        // Skip compensating off-region effect views and template icons (e.g. page
        // content far above the tab bar), while still traversing unclipped ancestors
        // so overflowing children inside the capture region remain compensated.
        let intersects: Bool
        if let region, view !== root {
            intersects = view.convert(view.bounds, to: root).intersects(region)
            if !intersects && view.clipsToBounds { return }
        } else {
            intersects = true
        }

        if intersects, let effectView = view as? UIVisualEffectView, effectView.effect != nil {''',
        'CaptureCompensation region intersection',
    )
    s = replace_once(
        s,
        '        if let glass = view as? TheseusView, let host = glass.captureMetalHost {\n',
        '        if intersects, let glass = view as? TheseusView, let host = glass.captureMetalHost {\n',
        'CaptureCompensation TheseusView intersection',
    )
    s = replace_once(
        s,
        '''        if #available(iOS 13.0, *),
           let imageView = view as? UIImageView,''',
        '''        if intersects, #available(iOS 13.0, *),
           let imageView = view as? UIImageView,''',
        'CaptureCompensation UIImageView intersection',
    )
    return s


def patch_background_capture_draw(s):
    s = replace_once(
        s,
        'import Metal\nimport UIKit\n',
        'import Accelerate\nimport Metal\nimport QuartzCore\nimport UIKit\n',
        'BackgroundCaptureDraw imports',
    )
    s = replace_once(
        s,
        '''    private let device: MTLDevice
    private var context: CGContext?
    private var textures: [MTLTexture] = []
    private var textureIndex = 0
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()''',
        '''    private final class CaptureResources {
        let width: Int
        let height: Int
        let byteCost: Int
        let context: CGContext
        let textures: [MTLTexture]
        var textureIndex = 0
        var lastUsed: UInt64

        init?(device: MTLDevice, width: Int, height: Int, colorSpace: CGColorSpace, lastUsed: UInt64) {
            let (pixels, pixelsOverflow) = width.multipliedReportingOverflow(by: height)
            let (byteCost, bytesOverflow) = pixels.multipliedReportingOverflow(by: 16)
            guard !pixelsOverflow, !bytesOverflow else { return nil }
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            ) else { return nil }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            var textures: [MTLTexture] = []
            for _ in 0..<3 {
                guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
                textures.append(texture)
            }
            self.width = width
            self.height = height
            self.byteCost = byteCost
            self.context = context
            self.textures = textures
            self.lastUsed = lastUsed
        }
    }

    final class CachedBackdropStrip {
        weak var sourceView: UIView?
        let region: CGRect
        let effectiveScale: CGFloat
        let width: Int
        let height: Int
        let bytesPerRow: Int
        let pixels: [UInt8]
        let blurRadius: CGFloat
        let isDark: Bool

        init(sourceView: UIView, region: CGRect, effectiveScale: CGFloat, width: Int, height: Int,
             bytesPerRow: Int, pixels: [UInt8], blurRadius: CGFloat, isDark: Bool) {
            self.sourceView = sourceView
            self.region = region
            self.effectiveScale = effectiveScale
            self.width = width
            self.height = height
            self.bytesPerRow = bytesPerRow
            self.pixels = pixels
            self.blurRadius = blurRadius
            self.isDark = isDark
        }
    }

    private let device: MTLDevice
    private var resources: [CaptureResources] = []
    private var resourceClock: UInt64 = 0
    private let maxCachedSizes = 3
    private let maxCachedBytes = 16 * 1024 * 1024
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private var blurScratch: [UInt8] = []
    private var cachedStrip: CachedBackdropStrip?''',
        'BackgroundCaptureDraw LRU pool and blurScratch',
    )
    s = replace_once(
        s,
        '''    func captureTexture(
        from sourceView: UIView,
        region: CGRect,
        scale: CGFloat = 1.0,
        excludedViews: [UIView] = [],
        opaqueBackdrop: Bool = false,
        limitCompensation: Bool = false
    ) -> (texture: MTLTexture, meanColor: CaptureColor)? {
        let hiddenStates = excludedViews.map { $0.isHidden }
        excludedViews.forEach { $0.isHidden = true }

        // Must follow the exclusion hiding above so excluded subtrees are skipped.
        let compensation = CaptureCompensation.begin(in: sourceView, region: limitCompensation ? region : nil)

        defer {
            CaptureCompensation.end(compensation)
            for (view, wasHidden) in zip(excludedViews, hiddenStates) {
                view.isHidden = wasHidden
            }
        }

        let screenScale = sourceView.window?.screen.scale ?? UIScreen.main.scale
        let effectiveScale = screenScale * scale
        let width = Int(ceil(region.width * effectiveScale - 0.001))
        let height = Int(ceil(region.height * effectiveScale - 0.001))
        guard width > 0, height > 0 else { return nil }

        if context?.width != width || context?.height != height {
            context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            )
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            textures = (0..<3).compactMap { _ in device.makeTexture(descriptor: descriptor) }
        }
        guard let ctx = context, let data = ctx.data, textures.count == 3 else { return nil }''',
        '''    func captureTexture(
        from sourceView: UIView,
        region: CGRect,
        scale: CGFloat = 1.0,
        excludedViews: [UIView] = [],
        opaqueBackdrop: Bool = false,
        limitCompensation: Bool = false,
        backdropBlurRadius: CGFloat = 0,
        backdropOverlay: ((CGContext, UIView) -> Void)? = nil,
        backdropStripRegion: CGRect? = nil
    ) -> (texture: MTLTexture, meanColor: CaptureColor)? {
        let screenScale = sourceView.window?.screen.scale ?? UIScreen.main.scale
        let effectiveScale = screenScale * scale
        let width = Int(ceil(region.width * effectiveScale - 0.001))
        let height = Int(ceil(region.height * effectiveScale - 0.001))
        guard width > 0, height > 0 else { return nil }

        resourceClock &+= 1
        let capture: CaptureResources
        if let cached = resources.first(where: { $0.width == width && $0.height == height }) {
            cached.lastUsed = resourceClock
            capture = cached
        } else {
            guard let created = CaptureResources(device: device, width: width, height: height,
                                                 colorSpace: colorSpace, lastUsed: resourceClock) else { return nil }
            if created.byteCost <= maxCachedBytes {
                while !resources.isEmpty,
                      resources.count >= maxCachedSizes || resources.reduce(0, { $0 + $1.byteCost }) > maxCachedBytes - created.byteCost {
                    guard let oldest = resources.indices.min(by: { resources[$0].lastUsed < resources[$1].lastUsed }) else { break }
                    resources.remove(at: oldest)
                }
                resources.append(created)
            }
            capture = created
        }
        let ctx = capture.context
        guard let data = ctx.data else { return nil }

        // Cached blurred backdrop strip: capture & blur the full bar-wide strip ONCE
        // per drag gesture instead of re-rasterizing the entire host view hierarchy
        // via layer.render(in:) on every drag frame (60-120 Hz).
        if backdropBlurRadius > 0,
           let stripRect = backdropStripRegion,
           stripRect.width > 0, stripRect.height > 0 {
            let aligned = Self.alignedStripRect(stripRect, scale: effectiveScale)
            let dark = sourceView.traitCollection.userInterfaceStyle == .dark
            let strip: CachedBackdropStrip?
            if let existing = cachedStrip,
               existing.sourceView === sourceView,
               existing.region == aligned,
               abs(existing.effectiveScale - effectiveScale) < 0.001,
               abs(existing.blurRadius - backdropBlurRadius) < 0.01,
               existing.isDark == dark {
                strip = existing
            } else {
                let built = Self.buildBackdropStrip(
                    from: sourceView,
                    alignedRegion: aligned,
                    effectiveScale: effectiveScale,
                    excludedViews: excludedViews,
                    limitCompensation: limitCompensation,
                    backdropBlurRadius: backdropBlurRadius,
                    colorSpace: colorSpace,
                    scratch: &blurScratch
                )
                cachedStrip = built
                strip = built
            }
            if let strip {
                ctx.saveGState()
                Self.blitBackdropStrip(
                    strip,
                    region: region,
                    effectiveScale: effectiveScale,
                    into: data,
                    width: width,
                    height: height,
                    bytesPerRow: ctx.bytesPerRow
                )
                ctx.translateBy(x: 0, y: CGFloat(height))
                ctx.scaleBy(x: effectiveScale, y: -effectiveScale)
                ctx.translateBy(x: -region.origin.x, y: -region.origin.y)
                if let backdropOverlay {
                    UIGraphicsPushContext(ctx)
                    backdropOverlay(ctx, sourceView)
                    UIGraphicsPopContext()
                }
                ctx.restoreGState()
                capture.textureIndex = (capture.textureIndex + 1) % capture.textures.count
                let texture = capture.textures[capture.textureIndex]
                texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: data, bytesPerRow: ctx.bytesPerRow)
                return (texture, Self.meanColor(of: data, width: width, height: height, bytesPerRow: ctx.bytesPerRow))
            }
        }

        let hiddenStates = excludedViews.map { $0.isHidden }
        var compensation: [CaptureCompensation.Entry] = []
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            excludedViews.forEach { $0.isHidden = true }
            // Must follow the exclusion hiding above so excluded subtrees are skipped.
            compensation = CaptureCompensation.begin(in: sourceView, region: limitCompensation ? region : nil)
        }
        CATransaction.commit()

        var restored = false
        func restoreVisibility() {
            guard !restored else { return }
            restored = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            UIView.performWithoutAnimation {
                CaptureCompensation.end(compensation)
                for (view, wasHidden) in zip(excludedViews, hiddenStates) {
                    view.isHidden = wasHidden
                }
            }
            CATransaction.commit()
        }
        defer { restoreVisibility() }''',
        'BackgroundCaptureDraw signature, strip fast path and LRU checkout',
    )
    s = replace_once(
        s,
        '''        ctx.saveGState()
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        if opaqueBackdrop {
            ctx.setFillColor(UIColor.systemBackground.resolvedColor(with: sourceView.traitCollection).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: effectiveScale, y: -effectiveScale)
        ctx.translateBy(x: -region.origin.x, y: -region.origin.y)

        // layer.render(in:), not drawHierarchy: drawHierarchy snapshots the screen,
        // including this glass's own last frame, and feeds the glass back into itself.
        UIGraphicsPushContext(ctx)
        sourceView.layer.render(in: ctx)
        UIGraphicsPopContext()
        ctx.restoreGState()
        CaptureEdges.extend(
            data,
            width: width,
            height: height,
            bytesPerRow: ctx.bytesPerRow,
            region: region,
            visible: CaptureEdges.visibleBounds(of: sourceView),
            scale: effectiveScale
        )''',
        '''        ctx.saveGState()
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        if opaqueBackdrop || backdropBlurRadius > 0 {
            let winBg = sourceView.window?.backgroundColor?.resolvedColor(with: sourceView.traitCollection)
            let floorColor = (winBg != nil && winBg!.cgColor.alpha >= 0.99)
                ? winBg!
                : UIColor.systemBackground.resolvedColor(with: sourceView.traitCollection)
            ctx.setFillColor(floorColor.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: effectiveScale, y: -effectiveScale)
        ctx.translateBy(x: -region.origin.x, y: -region.origin.y)

        // layer.render(in:), not drawHierarchy: drawHierarchy snapshots the screen,
        // including this glass's own last frame, and feeds the glass back into itself.
        UIGraphicsPushContext(ctx)
        sourceView.layer.render(in: ctx)
        UIGraphicsPopContext()
        restoreVisibility()
        CaptureEdges.extend(
            data,
            width: width,
            height: height,
            bytesPerRow: ctx.bytesPerRow,
            region: region,
            visible: CaptureEdges.visibleBounds(of: sourceView),
            scale: effectiveScale
        )
        if backdropBlurRadius > 0 {
            Self.blurPremultipliedBGRA(
                data,
                width: width,
                height: height,
                bytesPerRow: ctx.bytesPerRow,
                sigmaPoints: backdropBlurRadius,
                effectiveScale: effectiveScale,
                scratch: &blurScratch
            )
        }
        if let backdropOverlay {
            UIGraphicsPushContext(ctx)
            backdropOverlay(ctx, sourceView)
            UIGraphicsPopContext()
        }
        ctx.restoreGState()''',
        'BackgroundCaptureDraw two-step capture',
    )
    s = replace_once(
        s,
        '''        textureIndex = (textureIndex + 1) % 3
        let texture = textures[textureIndex]''',
        '''        capture.textureIndex = (capture.textureIndex + 1) % capture.textures.count
        let texture = capture.textures[capture.textureIndex]''',
        'BackgroundCaptureDraw LRU ring advance',
    )
    s = replace_once(
        s,
        '    private static func meanColor(of data: UnsafeMutableRawPointer, width: Int, height: Int, bytesPerRow: Int) -> CaptureColor {\n',
        '    static func meanColor(of data: UnsafeMutableRawPointer, width: Int, height: Int, bytesPerRow: Int) -> CaptureColor {\n',
        'BackgroundCaptureDraw expose meanColor',
    )
    s = replace_once(
        s,
        '''    func invalidate() {
        context = nil
        textures = []
    }
}''',
        '''    /// Fast 3-pass box blur approximating a Gaussian of `sigmaPoints` in premultiplied BGRA8888.
    /// Reuses a single backing buffer for both the ping-pong pixels and vImage's
    /// internal temporary workspace (zero heap allocations per drag frame).
    static func blurPremultipliedBGRA(
        _ data: UnsafeMutableRawPointer,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        sigmaPoints: CGFloat,
        effectiveScale: CGFloat,
        scratch: inout [UInt8]
    ) {
        guard sigmaPoints > 0.1, effectiveScale > 0, width >= 3, height >= 3, bytesPerRow >= width * 4 else { return }
        let byteCount = bytesPerRow * height
        let sigmaPx = sigmaPoints * effectiveScale
        var k = Int(floor(sigmaPx * 3.0 * sqrt(2.0 * CGFloat.pi) / 4.0 + 0.5))
        if k < 3 { k = 3 }
        if k > 65 { k = 65 }
        if (k & 1) == 0 { k += 1 }
        let kernel = UInt32(k)
        let flags = vImage_Flags(kvImageEdgeExtend)
        let ok = vImage_Error(kvImageNoError)
        var primary = vImage_Buffer(
            data: data,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: bytesPerRow
        )
        var probe = vImage_Buffer(
            data: data,
            height: vImagePixelCount(height),
            width: vImagePixelCount(width),
            rowBytes: bytesPerRow
        )
        let tempQuery = vImageBoxConvolve_ARGB8888(
            &primary, &probe, nil, 0, 0, kernel, kernel, nil,
            vImage_Flags(kvImageEdgeExtend) | vImage_Flags(kvImageGetTempBufferSize)
        )
        let tempBytes = tempQuery > 0 ? Int(tempQuery) : 0
        let alignedPixels = (byteCount + 15) & ~15
        let totalNeeded = alignedPixels + tempBytes
        if scratch.count < totalNeeded {
            scratch = [UInt8](repeating: 0, count: totalNeeded)
        }
        scratch.withUnsafeMutableBytes { raw in
            guard let scratchBase = raw.baseAddress else { return }
            let workBuffer: UnsafeMutableRawPointer? = tempBytes > 0 ? scratchBase.advanced(by: alignedPixels) : nil
            var temp = vImage_Buffer(
                data: scratchBase,
                height: vImagePixelCount(height),
                width: vImagePixelCount(width),
                rowBytes: bytesPerRow
            )
            guard vImageBoxConvolve_ARGB8888(&primary, &temp, workBuffer, 0, 0, kernel, kernel, nil, flags) == ok else { return }
            guard vImageBoxConvolve_ARGB8888(&temp, &primary, workBuffer, 0, 0, kernel, kernel, nil, flags) == ok else { return }
            guard vImageBoxConvolve_ARGB8888(&primary, &temp, workBuffer, 0, 0, kernel, kernel, nil, flags) == ok else { return }
            memcpy(data, scratchBase, byteCount)
        }
    }

    func invalidate() {
        resources.removeAll()
        resourceClock = 0
        cachedStrip = nil
        blurScratch.removeAll(keepingCapacity: false)
    }

    func invalidateBackdropStrip() {
        cachedStrip = nil
    }

    static func alignedStripRect(_ rect: CGRect, scale: CGFloat) -> CGRect {
        guard scale > 0, rect.width > 0, rect.height > 0 else { return .zero }
        let minX = floor(rect.minX * scale) / scale
        let minY = floor(rect.minY * scale) / scale
        let maxX = ceil(rect.maxX * scale) / scale
        let maxY = ceil(rect.maxY * scale) / scale
        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    static func buildBackdropStrip(
        from sourceView: UIView,
        alignedRegion: CGRect,
        effectiveScale: CGFloat,
        excludedViews: [UIView],
        limitCompensation: Bool,
        backdropBlurRadius: CGFloat,
        colorSpace: CGColorSpace,
        scratch: inout [UInt8]
    ) -> CachedBackdropStrip? {
        let width = Int((alignedRegion.width * effectiveScale).rounded())
        let height = Int((alignedRegion.height * effectiveScale).rounded())
        guard width >= 3, height >= 3, width <= 4096, height <= 2048 else { return nil }
        let bytesPerRow = width * 4
        let (byteCount, overflow) = bytesPerRow.multipliedReportingOverflow(by: height)
        guard !overflow, byteCount <= 8 * 1024 * 1024 else { return nil }

        let hiddenStates = excludedViews.map { $0.isHidden }
        var compensation: [CaptureCompensation.Entry] = []
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            excludedViews.forEach { $0.isHidden = true }
            compensation = CaptureCompensation.begin(in: sourceView, region: limitCompensation ? alignedRegion : nil)
        }
        CATransaction.commit()

        var restored = false
        func restoreVisibility() {
            guard !restored else { return }
            restored = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            UIView.performWithoutAnimation {
                CaptureCompensation.end(compensation)
                for (view, wasHidden) in zip(excludedViews, hiddenStates) {
                    view.isHidden = wasHidden
                }
            }
            CATransaction.commit()
        }
        defer { restoreVisibility() }

        var pixels = [UInt8](repeating: 0, count: byteCount)
        let rendered: Bool = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: colorSpace,
                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                  ) else { return false }
            ctx.saveGState()
            let winBg = sourceView.window?.backgroundColor?.resolvedColor(with: sourceView.traitCollection)
            let floorColor = (winBg != nil && winBg!.cgColor.alpha >= 0.99)
                ? winBg!
                : UIColor.systemBackground.resolvedColor(with: sourceView.traitCollection)
            ctx.setFillColor(floorColor.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: effectiveScale, y: -effectiveScale)
            ctx.translateBy(x: -alignedRegion.origin.x, y: -alignedRegion.origin.y)
            UIGraphicsPushContext(ctx)
            sourceView.layer.render(in: ctx)
            UIGraphicsPopContext()
            ctx.restoreGState()
            restoreVisibility()
            CaptureEdges.extend(
                base,
                width: width,
                height: height,
                bytesPerRow: bytesPerRow,
                region: alignedRegion,
                visible: CaptureEdges.visibleBounds(of: sourceView),
                scale: effectiveScale
            )
            Self.blurPremultipliedBGRA(
                base,
                width: width,
                height: height,
                bytesPerRow: bytesPerRow,
                sigmaPoints: backdropBlurRadius,
                effectiveScale: effectiveScale,
                scratch: &scratch
            )
            return true
        }
        guard rendered else { return nil }
        return CachedBackdropStrip(
            sourceView: sourceView,
            region: alignedRegion,
            effectiveScale: effectiveScale,
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            pixels: pixels,
            blurRadius: backdropBlurRadius,
            isDark: sourceView.traitCollection.userInterfaceStyle == .dark
        )
    }

    static func blitBackdropStrip(
        _ strip: CachedBackdropStrip,
        region: CGRect,
        effectiveScale: CGFloat,
        into dst: UnsafeMutableRawPointer,
        width: Int,
        height: Int,
        bytesPerRow: Int
    ) {
        guard width > 0, height > 0, strip.width > 0, strip.height > 0,
              bytesPerRow >= width * 4 else { return }
        let offsetX = Int(((region.origin.x - strip.region.origin.x) * effectiveScale).rounded())
        let offsetY = Int(((region.origin.y - strip.region.origin.y) * effectiveScale).rounded())
        let dstBytes = dst.assumingMemoryBound(to: UInt8.self)
        let validStart = min(width, max(0, -offsetX))
        let validEnd = max(validStart, min(width, strip.width - offsetX))
        let copyPixels = validEnd - validStart
        strip.pixels.withUnsafeBytes { raw in
            guard let srcBytes = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for y in 0..<height {
                let srcY = min(max(y + offsetY, 0), strip.height - 1)
                let srcRow = srcBytes.advanced(by: srcY * strip.bytesPerRow)
                let dstRow = dstBytes.advanced(by: y * bytesPerRow)
                if validStart > 0 {
                    let b0 = srcRow[0], b1 = srcRow[1], b2 = srcRow[2], b3 = srcRow[3]
                    for x in 0..<validStart {
                        let o = x * 4
                        dstRow[o] = b0; dstRow[o + 1] = b1; dstRow[o + 2] = b2; dstRow[o + 3] = b3
                    }
                }
                if copyPixels > 0 {
                    memcpy(dstRow.advanced(by: validStart * 4),
                           srcRow.advanced(by: (validStart + offsetX) * 4),
                           copyPixels * 4)
                }
                if validEnd < width {
                    let last = (strip.width - 1) * 4
                    let b0 = srcRow[last], b1 = srcRow[last + 1], b2 = srcRow[last + 2], b3 = srcRow[last + 3]
                    for x in validEnd..<width {
                        let o = x * 4
                        dstRow[o] = b0; dstRow[o + 1] = b1; dstRow[o + 2] = b2; dstRow[o + 3] = b3
                    }
                }
            }
        }
    }
}''',
        'BackgroundCaptureDraw blur helper and invalidate',
    )
    return s


def patch_view_layer_capture(s):
    s = replace_once(
        s,
        'import UIKit\n',
        'import UIKit\nimport QuartzCore\n',
        'ViewLayerCapture imports',
    )
    s = replace_once(
        s,
        '''    private var cache: [SurfaceDimensions: [IOSurface]] = [:]
    private let lock = NSLock()
    private let maxSurfacesPerSize = 5''',
        '''    private var cache: [SurfaceDimensions: [IOSurface]] = [:]
    private var insertionOrder: [SurfaceDimensions] = []
    private var totalCount = 0
    private var totalBytes = 0
    private let lock = NSLock()
    private let maxSurfacesPerSize = 5
    private let maxTotalCount = 12
    private let maxTotalBytes = 8 * 1024 * 1024''',
        'SurfacePool bounded cache properties',
    )
    s = replace_once(
        s,
        '''        if var available = cache[dimensions], !available.isEmpty {
            let surface = available.removeLast()
            cache[dimensions] = available
            return surface
        }''',
        '''        if var available = cache[dimensions], !available.isEmpty {
            let surface = available.removeLast()
            totalCount = max(0, totalCount - 1)
            totalBytes = max(0, totalBytes - IOSurfaceGetAllocSize(surface))
            if available.isEmpty {
                cache.removeValue(forKey: dimensions)
                insertionOrder.removeAll { $0 == dimensions }
            } else {
                cache[dimensions] = available
            }
            return surface
        }''',
        'SurfacePool request accounting',
    )
    s = replace_once(
        s,
        '''        guard (cache[dims]?.count ?? 0) < maxSurfacesPerSize else {
            return
        }

        cache[dims, default: []].append(surface)
    }

    func clearCache() {
        lock.lock()
        defer { lock.unlock() }
        cache.removeAll()
    }''',
        '''        let bytes = IOSurfaceGetAllocSize(surface)
        guard bytes <= maxTotalBytes, (cache[dims]?.count ?? 0) < maxSurfacesPerSize else {
            return
        }

        while (totalCount >= maxTotalCount || totalBytes + bytes > maxTotalBytes),
              let oldest = insertionOrder.first {
            if var bucket = cache[oldest], !bucket.isEmpty {
                let evicted = bucket.removeFirst()
                totalCount = max(0, totalCount - 1)
                totalBytes = max(0, totalBytes - IOSurfaceGetAllocSize(evicted))
                if bucket.isEmpty {
                    cache.removeValue(forKey: oldest)
                    insertionOrder.removeFirst()
                } else {
                    cache[oldest] = bucket
                }
            } else {
                cache.removeValue(forKey: oldest)
                insertionOrder.removeFirst()
            }
        }

        if cache[dims] == nil {
            insertionOrder.append(dims)
        }
        cache[dims, default: []].append(surface)
        totalCount += 1
        totalBytes += bytes
    }

    func clearCache() {
        lock.lock()
        defer { lock.unlock() }
        cache.removeAll()
        insertionOrder.removeAll()
        totalCount = 0
        totalBytes = 0
    }''',
        'SurfacePool bounded return/clear',
    )
    s = replace_once(
        s,
        '    private let surfacePool = SurfacePool()\n',
        '    private let surfacePool = SurfacePool()\n'
        '    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()\n'
        '    private var blurScratch: [UInt8] = []\n'
        '    private var cachedStrip: BackgroundCaptureDraw.CachedBackdropStrip?\n',
        'ViewLayerCapture colorSpace and blurScratch',
    )
    s = replace_once(
        s,
        '''    func captureTexture(
        from sourceView: UIView,
        region: CGRect,
        scale: CGFloat = 1.0,
        excludedViews: [UIView] = [],
        opaqueBackdrop: Bool = false,
        limitCompensation: Bool = false
    ) -> CaptureResult? {
        let previousVisibility = excludedViews.map { $0.isHidden }
        excludedViews.forEach { $0.isHidden = true }

        // Must follow the exclusion hiding above so excluded subtrees are skipped.
        let compensation = CaptureCompensation.begin(in: sourceView, region: limitCompensation ? region : nil)

        defer {
            CaptureCompensation.end(compensation)
            for (view, wasHidden) in zip(excludedViews, previousVisibility) {
                view.isHidden = wasHidden
            }
        }''',
        '''    func captureTexture(
        from sourceView: UIView,
        region: CGRect,
        scale: CGFloat = 1.0,
        excludedViews: [UIView] = [],
        opaqueBackdrop: Bool = false,
        limitCompensation: Bool = false,
        backdropBlurRadius: CGFloat = 0,
        backdropOverlay: ((CGContext, UIView) -> Void)? = nil,
        backdropStripRegion: CGRect? = nil
    ) -> CaptureResult? {
        let screenScaleForStrip = sourceView.window?.screen.scale ?? UIScreen.main.scale
        let renderScaleForStrip = screenScaleForStrip * scale
        var prebuiltStrip: BackgroundCaptureDraw.CachedBackdropStrip? = nil
        if backdropBlurRadius > 0,
           let stripRect = backdropStripRegion,
           stripRect.width > 0, stripRect.height > 0,
           region.width > 0, region.height > 0 {
            let aligned = BackgroundCaptureDraw.alignedStripRect(stripRect, scale: renderScaleForStrip)
            let dark = sourceView.traitCollection.userInterfaceStyle == .dark
            if let existing = cachedStrip,
               existing.sourceView === sourceView,
               existing.region == aligned,
               abs(existing.effectiveScale - renderScaleForStrip) < 0.001,
               abs(existing.blurRadius - backdropBlurRadius) < 0.01,
               existing.isDark == dark {
                prebuiltStrip = existing
            } else {
                let built = BackgroundCaptureDraw.buildBackdropStrip(
                    from: sourceView,
                    alignedRegion: aligned,
                    effectiveScale: renderScaleForStrip,
                    excludedViews: excludedViews,
                    limitCompensation: limitCompensation,
                    backdropBlurRadius: backdropBlurRadius,
                    colorSpace: colorSpace,
                    scratch: &blurScratch
                )
                cachedStrip = built
                prebuiltStrip = built
            }
        }

        let previousVisibility = prebuiltStrip == nil ? excludedViews.map { $0.isHidden } : []
        var compensation: [CaptureCompensation.Entry] = []
        if prebuiltStrip == nil {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            UIView.performWithoutAnimation {
                excludedViews.forEach { $0.isHidden = true }
                // Must follow the exclusion hiding above so excluded subtrees are skipped.
                compensation = CaptureCompensation.begin(in: sourceView, region: limitCompensation ? region : nil)
            }
            CATransaction.commit()
        }

        var restored = prebuiltStrip != nil
        func restoreVisibility() {
            guard !restored else { return }
            restored = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            UIView.performWithoutAnimation {
                CaptureCompensation.end(compensation)
                for (view, wasHidden) in zip(excludedViews, previousVisibility) {
                    view.isHidden = wasHidden
                }
            }
            CATransaction.commit()
        }
        defer { restoreVisibility() }''',
        'ViewLayerCapture signature and restore',
    )
    s = replace_once(
        s,
        '            bytesPerRow: bytesPerRow,\n            space: CGColorSpaceCreateDeviceRGB(),\n',
        '            bytesPerRow: bytesPerRow,\n            space: colorSpace,\n',
        'ViewLayerCapture cached colorSpace',
    )
    s = replace_once(
        s,
        '''        let meanColor = ctx.makeImage().map(CaptureStatistics.meanColor(of:)) ?? .grey(0.5)''',
        '''        let meanColor = BackgroundCaptureDraw.meanColor(
            of: baseAddress,
            width: pixelWidth,
            height: pixelHeight,
            bytesPerRow: bytesPerRow
        )''',
        'ViewLayerCapture direct meanColor',
    )
    s = replace_once(
        s,
        '''        ctx.clear(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        if opaqueBackdrop {
            ctx.setFillColor(UIColor.systemBackground.resolvedColor(with: sourceView.traitCollection).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        }
        ctx.translateBy(x: 0, y: CGFloat(pixelHeight))
        ctx.scaleBy(x: renderScale, y: -renderScale)
        ctx.translateBy(x: -region.origin.x, y: -region.origin.y)

        sourceView.layer.render(in: ctx)
        CaptureEdges.extend(
            baseAddress,
            width: pixelWidth,
            height: pixelHeight,
            bytesPerRow: bytesPerRow,
            region: region,
            visible: CaptureEdges.visibleBounds(of: sourceView),
            scale: renderScale
        )''',
        '''        ctx.saveGState()
        if let prebuiltStrip {
            BackgroundCaptureDraw.blitBackdropStrip(
                prebuiltStrip,
                region: region,
                effectiveScale: renderScale,
                into: baseAddress,
                width: pixelWidth,
                height: pixelHeight,
                bytesPerRow: bytesPerRow
            )
            ctx.translateBy(x: 0, y: CGFloat(pixelHeight))
            ctx.scaleBy(x: renderScale, y: -renderScale)
            ctx.translateBy(x: -region.origin.x, y: -region.origin.y)
        } else {
            ctx.clear(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
            if opaqueBackdrop || backdropBlurRadius > 0 {
                let winBg = sourceView.window?.backgroundColor?.resolvedColor(with: sourceView.traitCollection)
                let floorColor = (winBg != nil && winBg!.cgColor.alpha >= 0.99)
                    ? winBg!
                    : UIColor.systemBackground.resolvedColor(with: sourceView.traitCollection)
                ctx.setFillColor(floorColor.cgColor)
                ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
            }
            ctx.translateBy(x: 0, y: CGFloat(pixelHeight))
            ctx.scaleBy(x: renderScale, y: -renderScale)
            ctx.translateBy(x: -region.origin.x, y: -region.origin.y)

            UIGraphicsPushContext(ctx)
            sourceView.layer.render(in: ctx)
            UIGraphicsPopContext()
            restoreVisibility()
            CaptureEdges.extend(
                baseAddress,
                width: pixelWidth,
                height: pixelHeight,
                bytesPerRow: bytesPerRow,
                region: region,
                visible: CaptureEdges.visibleBounds(of: sourceView),
                scale: renderScale
            )
            if backdropBlurRadius > 0 {
                BackgroundCaptureDraw.blurPremultipliedBGRA(
                    baseAddress,
                    width: pixelWidth,
                    height: pixelHeight,
                    bytesPerRow: bytesPerRow,
                    sigmaPoints: backdropBlurRadius,
                    effectiveScale: renderScale,
                    scratch: &blurScratch
                )
            }
        }
        if let backdropOverlay {
            UIGraphicsPushContext(ctx)
            backdropOverlay(ctx, sourceView)
            UIGraphicsPopContext()
        }
        ctx.restoreGState()''',
        'ViewLayerCapture two-step capture',
    )
    s = replace_once(
        s,
        '''    func invalidate() {
        surfacePool.clearCache()
    }
}''',
        '''    func invalidate() {
        surfacePool.clearCache()
        cachedStrip = nil
        blurScratch.removeAll(keepingCapacity: false)
    }

    func invalidateBackdropStrip() {
        cachedStrip = nil
    }
}''',
        'ViewLayerCapture invalidate',
    )
    return s


def patch_display_link_driver(s):
    s = replace_once(
        s,
        '''            case .max:
                return 60''',
        '''            case .max:
                return Swift.max(60, Swift.min(UIScreen.main.maximumFramesPerSecond, 120))''',
        'DisplayLinkDriver ProMotion max FPS',
    )
    s = replace_once(
        s,
        '    private var nextSequence: Int = 0\n',
        '    private var nextSequence: Int = 0\n'
        '    private(set) var currentTickTimestamp: CFTimeInterval?\n',
        'DisplayLinkDriver currentTickTimestamp',
    )
    s = replace_once(
        s,
        '''            if #available(iOS 15.0, *) {
                let fps = Float(maxFPS)
                displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: fps, maximum: fps, preferred: fps)
            }''',
        '''            if #available(iOS 15.0, *) {
                let fps = Float(maxFPS)
                displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: min(fps, 60), maximum: fps, preferred: fps)
            }''',
        'DisplayLinkDriver adaptive frame rate range',
    )
    s = replace_once(
        s,
        '''        let timestamp = displayLink.timestamp
        // Half a frame of slack so jitter never starves a subscriber at the display rate.
        let slack = displayLink.duration * 0.5

        for link in activeLinks {
            let fps = max(link._preferredFramesPerSecond, 1)''',
        '''        let timestamp = displayLink.timestamp
        currentTickTimestamp = timestamp
        defer { currentTickTimestamp = nil }
        // Half a frame of slack so jitter never starves a subscriber at the display rate.
        let slack = displayLink.duration * 0.5

        for link in activeLinks {
            // An earlier callback may invalidate this subscription during the
            // same tick. Never deliver a stale callback from the snapshot.
            lock.lock()
            let stillActive = links[link.id]?.link === link && !link.isPaused
            lock.unlock()
            guard stillActive else { continue }
            let fps = max(link._preferredFramesPerSecond, 1)''',
        'DisplayLinkDriver tick guard',
    )
    return s


def patch_lens_morph(s):
    s = replace_once(
        s,
        '            link = DisplayLinkDriver.shared.add(framesPerSecond: .fps(60)) { [weak self] _ in',
        '            link = DisplayLinkDriver.shared.add(framesPerSecond: .max) { [weak self] _ in',
        'LensMorph Driver max FPS',
    )
    return s


def patch_theseus_renderer(s):
    s = replace_once(
        s,
        '    var ngBackdropHeld = false\n',
        '    var ngBackdropHeld = false\n'
        '    var ngBackdropBlurRadius: CGFloat = 0\n'
        '    var ngBackdropOverlay: ((CGContext, UIView) -> Void)?\n'
        '    var ngBackdropStripRegion: (() -> CGRect?)?\n'
        '    var ngBackdropOverlaySignature: (() -> Int)?\n'
        '    private static let idleCacheGrace: TimeInterval = 3\n'
        '    private var idleCleanup: DispatchWorkItem?\n'
        '    private var idleCleanupGeneration: UInt64 = 0\n'
        '    private var lastRenderedDisplayTimestamp: CFTimeInterval?\n'
        '    private var ngDrawableStarved = false\n'
        '    private var lastHostedFrameSignature: Int?\n',
        'TheseusRenderer properties',
    )
    s = replace_once(
        s,
        '''                guard self.ngDrawableEpoch == epoch, self.isRendering,
                      let layer, self.metalLayer === layer else { return }
                self.ngReadyDrawable = drawable
            }''',
        '''                guard self.ngDrawableEpoch == epoch, self.isRendering,
                      let layer, self.metalLayer === layer else { return }
                self.ngReadyDrawable = drawable
                if drawable != nil, self.ngDrawableStarved, !self.isShuttingDown {
                    self.ngDrawableStarved = false
                    self.render()
                }
            }''',
        'TheseusRenderer prefetch starvation wake',
    )
    s = replace_once(
        s,
        '''    deinit {
        stopRendering()
    }

    func startRendering() {
        guard !isRendering else { return }

        currentRefractionQuality = TheseusSettings.shared.effectiveRefractionQuality

        displayLink = DisplayLinkDriver.shared.add(
            framesPerSecond: .fps(continuousUpdate ? 60 : currentRefractionQuality.frameRate),
            priority: .render
        ) { [weak self] _ in
            self?.render()
        }
        displayLink?.isPaused = false
        isRendering = true
        // Reopening the lens does not make pre-pause work complete.
        if !ngNonblockingRendering { markAllFramesCompleted() }
    }''',
        '''    deinit {
        stopRendering(scheduleCleanup: false)
        cancelIdleCleanup()
        NotificationCenter.default.removeObserver(self)
    }

    func startRendering() {
        cancelIdleCleanup()
        guard !isRendering else { return }

        currentRefractionQuality = TheseusSettings.shared.effectiveRefractionQuality
        lastHostedFrameSignature = nil

        displayLink = DisplayLinkDriver.shared.add(
            framesPerSecond: continuousUpdate ? .max : .fps(currentRefractionQuality.frameRate),
            priority: .render
        ) { [weak self] _ in
            self?.render()
        }
        displayLink?.isPaused = false
        isRendering = true
        // Reopening the lens does not make pre-pause work complete.
        if !ngNonblockingRendering {
            markAllFramesCompleted()
        } else if let layer = metalLayer {
            ngPrefetchDrawable(layer)
        }
    }

    func invalidateBackdropStrip() {
        viewLayerCapture?.invalidateBackdropStrip()
        backgroundCaptureDraw?.invalidateBackdropStrip()
        lastHostedFrameSignature = nil
        setNeedsRender()
    }''',
        'TheseusRenderer deinit, startRendering, prefetch and strip invalidation',
    )
    s = replace_once(
        s,
        '''    func stopRendering() {
        guard isRendering else { return }

        isShuttingDown = true

        displayLink?.isPaused = true
        displayLink?.invalidate()
        displayLink = nil
        isRendering = false

        if ngNonblockingRendering {
            ngDrawableEpoch &+= 1
            ngReadyDrawable = nil
        } else {
            waitForGPUCompletion()
            markAllFramesCompleted()
        }

        isShuttingDown = false
    }''',
        '''    func stopRendering(scheduleCleanup: Bool = true) {
        guard isRendering else { return }

        isShuttingDown = true

        displayLink?.isPaused = true
        displayLink?.invalidate()
        displayLink = nil
        isRendering = false
        lastRenderedDisplayTimestamp = nil
        ngDrawableStarved = false
        lastHostedFrameSignature = nil

        if ngNonblockingRendering {
            ngDrawableEpoch &+= 1
            ngReadyDrawable = nil
        } else if Thread.isMainThread {
            drainGPUWithoutBlocking()
        } else {
            waitForGPUCompletion()
            markAllFramesCompleted()
        }

        isShuttingDown = false
        if scheduleCleanup { scheduleIdleCleanup() }
    }

    private func cancelIdleCleanup() {
        idleCleanupGeneration &+= 1
        idleCleanup?.cancel()
        idleCleanup = nil
    }

    private func scheduleIdleCleanup() {
        cancelIdleCleanup()
        let generation = idleCleanupGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !self.isRendering,
                  self.idleCleanupGeneration == generation else { return }
            self.idleCleanup = nil
            self.purgeCachedResources()
        }
        idleCleanup = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleCacheGrace, execute: work)
    }

    private func purgeCachedResources() {
        texturePool.drain()
        viewLayerCapture?.invalidate()
        backgroundCaptureDraw?.invalidate()
        itemLayerContext = nil
        itemLayerTextures.removeAll()
        itemLayerTextureIndex = 0
        blurKernelCalculator.invalidateCache()
        frostCoarseKernel.invalidateCache()
        frostFillKernel.invalidateCache()
        lastHostedFrameSignature = nil
    }

    private func drainGPUWithoutBlocking() {
        let drainedThroughFrame = frameCounter
        guard drainedThroughFrame > lastCompletedFrame else { return }
        guard let flushBuffer = context.commandQueue.makeCommandBuffer() else { return }
        // Register before commit; a delayed stop completion must not mark
        // subsequently restarted rendering as complete.
        flushBuffer.addCompletedHandler { [weak self] _ in
            self?.lastCompletedFrame = drainedThroughFrame
        }
        flushBuffer.commit()
    }''',
        'TheseusRenderer stopRendering and idle cleanup',
    )
    s = replace_once(
        s,
        '''    func updateSourceView(_ view: UIView?) {
        sourceView = view
        viewLayerCapture?.invalidate()
        backgroundCaptureDraw?.invalidate()
        setNeedsRender()
    }''',
        '''    func updateSourceView(_ view: UIView?) {
        guard sourceView !== view else { return }
        sourceView = view
        viewLayerCapture?.invalidate()
        backgroundCaptureDraw?.invalidate()
        lastHostedFrameSignature = nil
        setNeedsRender()
    }''',
        'TheseusRenderer updateSourceView guard',
    )
    s = replace_once(
        s,
        '''    private func render() {
        guard !isShuttingDown, !ngBackdropHeld else { return }
        if hostView?.isHidden == true { return }
        guard shouldRender() else { return }

        let framesInFlight = frameCounter - lastCompletedFrame
        guard framesInFlight < (ngNonblockingRendering ? 2 : Self.maxFramesInFlight) else { return }

        guard let metalLayer = metalLayer,
              let drawable = (ngNonblockingRendering ? ngTakeDrawable(metalLayer) : metalLayer.nextDrawable()) else {
            return
        }''',
        '''    private func computeHostedFrameSignature(metalLayer: CAMetalLayer) -> Int? {
        guard let stripRegion = ngBackdropStripRegion?(),
              let sourceView = sourceView else { return nil }
        let viewFrame = hostView?.bounds ?? metalLayer.frame
        let captureRegion = calculateCaptureRegion(viewFrame: viewFrame, in: sourceView)
        let config = configuration
        var hasher = Hasher()
        func q(_ value: CGFloat, _ step: CGFloat = 20) -> Int {
            value.isFinite ? Int((value * step).rounded()) : 0
        }
        hasher.combine(q(captureRegion.origin.x))
        hasher.combine(q(captureRegion.origin.y))
        hasher.combine(q(captureRegion.size.width))
        hasher.combine(q(captureRegion.size.height))
        hasher.combine(q(stripRegion.origin.x, 4))
        hasher.combine(q(stripRegion.origin.y, 4))
        hasher.combine(q(stripRegion.size.width, 4))
        hasher.combine(q(stripRegion.size.height, 4))
        hasher.combine(q(metalLayer.drawableSize.width, 2))
        hasher.combine(q(metalLayer.drawableSize.height, 2))
        if let layer = hostView?.layer {
            let f = layer.frame
            hasher.combine(q(f.origin.x))
            hasher.combine(q(f.origin.y))
            hasher.combine(q(f.size.width))
            hasher.combine(q(f.size.height))
            let t = layer.transform
            hasher.combine(q(t.m11, 1000))
            hasher.combine(q(t.m22, 1000))
        }
        hasher.combine(q(config.shape.widthInset))
        hasher.combine(q(config.shape.heightInset))
        hasher.combine(q(config.shape.cornerRadius))
        hasher.combine(q(config.lensFill, 500))
        hasher.combine(q(config.lensRimScale, 500))
        hasher.combine(q(config.lensRefractionScale, 500))
        hasher.combine(q(config.lensShadowOpacity, 500))
        hasher.combine(q(config.refraction.thickness, 200))
        hasher.combine(q(config.theme.luminanceLift, 500))
        hasher.combine(hostView?.traitCollection.userInterfaceStyle == .dark)
        hasher.combine(ngBackdropOverlaySignature?() ?? 0)
        return hasher.finalize()
    }

    private func render() {
        guard !isShuttingDown, !ngBackdropHeld else { return }
        if hostView?.isHidden == true { return }
        if let tick = DisplayLinkDriver.shared.currentTickTimestamp,
           lastRenderedDisplayTimestamp == tick {
            return
        }
        guard shouldRender() else { return }

        guard let metalLayer = metalLayer else { return }
        let hostedSignature = computeHostedFrameSignature(metalLayer: metalLayer)
        if let hostedSignature, !needsRender, lastHostedFrameSignature == hostedSignature {
            return
        }

        let framesInFlight = frameCounter - lastCompletedFrame
        guard framesInFlight < (ngNonblockingRendering ? 2 : Self.maxFramesInFlight) else { return }

        guard let drawable = (ngNonblockingRendering ? ngTakeDrawable(metalLayer) : metalLayer.nextDrawable()) else {
            if ngNonblockingRendering { ngDrawableStarved = true }
            return
        }
        ngDrawableStarved = false''',
        'TheseusRenderer same-tick dedup, stationary dirty check and starvation tracking',
    )
    s = replace_once(
        s,
        '''        guard didCommit else {
            frameCounter -= 1
            return
        }

        needsRender = false''',
        '''        guard didCommit else {
            frameCounter -= 1
            return
        }

        if let tick = DisplayLinkDriver.shared.currentTickTimestamp {
            lastRenderedDisplayTimestamp = tick
        }
        lastHostedFrameSignature = hostedSignature
        needsRender = false''',
        'TheseusRenderer same-tick dedup and signature record',
    )
    s = replace_once(
        s,
        '''    private func updateDisplayLinkFrameRate() {
        guard let link = displayLink else { return }

        let targetFPS = continuousUpdate ? 60 : currentRefractionQuality.frameRate
        link.preferredFramesPerSecond = targetFPS
    }''',
        '''    private func updateDisplayLinkFrameRate() {
        guard let link = displayLink else { return }

        let targetFPS = continuousUpdate ? DisplayLinkDriver.FramesPerSecond.max.preferredFPS : currentRefractionQuality.frameRate
        link.preferredFramesPerSecond = targetFPS
    }''',
        'TheseusRenderer max FPS during drag',
    )
    s = replace_once(
        s,
        '''        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )''',
        '''        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAppDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )''',
        'TheseusRenderer background notification',
    )
    s = replace_once(
        s,
        '''    @objc private func handleMemoryWarning() {
        texturePool.drain()
        viewLayerCapture?.invalidate()
        backgroundCaptureDraw?.invalidate()
        blurKernelCalculator.invalidateCache()
    }

    @objc private func handleAppWillResignActive() {
        stopRendering()
        texturePool.trimExcess()
    }''',
        '''    @objc private func handleMemoryWarning() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.handleMemoryWarning() }
            return
        }
        cancelIdleCleanup()
        purgeCachedResources()
    }

    @objc private func handleAppWillResignActive() {
        stopRendering()
        texturePool.trimExcess()
    }

    @objc private func handleAppDidEnterBackground() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.handleAppDidEnterBackground() }
            return
        }
        stopRendering(scheduleCleanup: false)
        cancelIdleCleanup()
        purgeCachedResources()
    }''',
        'TheseusRenderer memory/background purge',
    )
    s = replace_once(
        s,
        '''                    opaqueBackdrop: (hostView as? TheseusView)?.ngOpaqueBackdrop == true,
                    limitCompensation: ngNonblockingRendering
                  ) else {
                return false
            }
            sourceTexture = captureResult.texture''',
        '''                    opaqueBackdrop: (hostView as? TheseusView)?.ngOpaqueBackdrop == true,
                    limitCompensation: ngNonblockingRendering,
                    backdropBlurRadius: ngBackdropBlurRadius,
                    backdropOverlay: ngBackdropOverlay,
                    backdropStripRegion: ngBackdropStripRegion?()
                  ) else {
                return false
            }
            sourceTexture = captureResult.texture''',
        'TheseusRenderer surfaceBased call',
    )
    s = replace_once(
        s,
        '''                    opaqueBackdrop: (hostView as? TheseusView)?.ngOpaqueBackdrop == true,
                    limitCompensation: ngNonblockingRendering
                  ) else {
                return false
            }
            sourceTexture = capture.texture''',
        '''                    opaqueBackdrop: (hostView as? TheseusView)?.ngOpaqueBackdrop == true,
                    limitCompensation: ngNonblockingRendering,
                    backdropBlurRadius: ngBackdropBlurRadius,
                    backdropOverlay: ngBackdropOverlay,
                    backdropStripRegion: ngBackdropStripRegion?()
                  ) else {
                return false
            }
            sourceTexture = capture.texture''',
        'TheseusRenderer layerRendering call',
    )
    return s



def patch_theseus_view(s):
    s = replace_once(
        s,
        '''        if superview != nil {
            updateRenderingMode()
            if !isUsingFallback {
                setupRenderer()
                startRenderingIfAllowed()
            }
        } else {''',
        '''        if superview != nil {
            updateRenderingMode()
            if !isUsingFallback && window != nil && !isRenderPausedByOwner {
                setupRenderer()
                startRenderingIfAllowed()
            }
        } else {''',
        'TheseusView lazy didMoveToSuperview',
    )
    s = replace_once(
        s,
        '''        if let window = window {
            metalLayer?.contentsScale = window.screen.scale
            startRenderingIfAllowed()
            renderer?.setNeedsRender()
        } else {''',
        '''        if let window = window {
            metalLayer?.contentsScale = window.screen.scale
            if !isUsingFallback && !isRenderPausedByOwner {
                setupRenderer()
                startRenderingIfAllowed()
            }
            renderer?.setNeedsRender()
        } else {''',
        'TheseusView lazy didMoveToWindow',
    )
    s = replace_once(
        s,
        '''    public func resumeRendering() {
        isRenderPausedByOwner = false
        renderer?.isPausedExternally = false
        startRenderingIfAllowed()
    }''',
        '''    public func resumeRendering() {
        isRenderPausedByOwner = false
        if !isUsingFallback && window != nil {
            setupRenderer()
        }
        renderer?.isPausedExternally = false
        startRenderingIfAllowed()
    }''',
        'TheseusView lazy resumeRendering',
    )
    s = replace_once(
        s,
        '    var ngCaptureScale: CGFloat = 1 { didSet { renderer?.ngCaptureScale = ngCaptureScale } }\n',
        '    var ngCaptureScale: CGFloat = 1 { didSet { renderer?.ngCaptureScale = ngCaptureScale } }\n'
        '    var ngBackdropBlurRadius: CGFloat = 0 { didSet { renderer?.ngBackdropBlurRadius = ngBackdropBlurRadius } }\n'
        '    var ngBackdropOverlay: ((CGContext, UIView) -> Void)? { didSet { renderer?.ngBackdropOverlay = ngBackdropOverlay } }\n'
        '    var ngBackdropStripRegion: (() -> CGRect?)? { didSet { renderer?.ngBackdropStripRegion = ngBackdropStripRegion } }\n'
        '    var ngBackdropOverlaySignature: (() -> Int)? { didSet { renderer?.ngBackdropOverlaySignature = ngBackdropOverlaySignature } }\n'
        '    func ngInvalidateBackdropStrip() { renderer?.invalidateBackdropStrip() }\n',
        'TheseusView properties',
    )
    s = replace_once(
        s,
        '        renderer?.ngCaptureScale = ngCaptureScale\n',
        '        renderer?.ngCaptureScale = ngCaptureScale\n'
        '        renderer?.ngBackdropBlurRadius = ngBackdropBlurRadius\n'
        '        renderer?.ngBackdropOverlay = ngBackdropOverlay\n'
        '        renderer?.ngBackdropStripRegion = ngBackdropStripRegion\n'
        '        renderer?.ngBackdropOverlaySignature = ngBackdropOverlaySignature\n',
        'TheseusView setupRenderer',
    )
    return s


def patch_theseus_tabbar(s):
    s = replace_once(
        s,
        '''    private func ngAcceptGesture(_ gesture: UIGestureRecognizer) -> Bool {
        let owner = ObjectIdentifier(gesture)
        switch gesture.state {
        case .began:
            guard !isDragging, isUserInteractionEnabled, slotFrames.indices.contains(selectedIndex) else { return false }
            let index = findClosestItemIndex(to: gesture.location(in: contentView))
            guard items.indices.contains(index), items[index].ngEnabled else { return false }
            return ngGestureGate.begin(owner)
        case .changed: return ngGestureGate.accepts(owner)
        case .ended, .cancelled, .failed: return ngGestureGate.end(owner)
        default: return false
        }
    }''',
        '''    private func ngAcceptGesture(_ gesture: UIGestureRecognizer) -> Bool {
        let owner = ObjectIdentifier(gesture)
        switch gesture.state {
        case .began:
            guard !isDragging, isUserInteractionEnabled, slotFrames.indices.contains(selectedIndex) else { return false }
            let otherLive = (gestureRecognizers ?? []).contains {
                $0 !== gesture && ($0.state == .began || $0.state == .changed)
            }
            if !otherLive { ngGestureGate.clear() }
            let index = findClosestItemIndex(to: gesture.location(in: contentView))
            guard items.indices.contains(index), items[index].ngEnabled else { return false }
            return ngGestureGate.begin(owner)
        case .changed: return ngGestureGate.accepts(owner)
        case .ended, .cancelled, .failed: return ngGestureGate.end(owner)
        default: return false
        }
    }

    func ngCancelInteractionIfNeeded() {
        ngGestureGate.clear()
        if isDragging || isCollapsingLens {
            endDragImmediately()
        }
    }

    func ngHealStuckInteraction() {
        let hasLiveGesture = (gestureRecognizers ?? []).contains {
            $0.state == .began || $0.state == .changed
        }
        guard !hasLiveGesture else { return }
        ngGestureGate.clear()
        if isDragging || (isCollapsingLens && lensMorphAnimator?.isRunning != true) {
            endDragImmediately()
        }
    }

    public override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if ngUseHostPosition {
            ngHealStuckInteraction()
        }
        return super.hitTest(point, with: event)
    }''',
        'TheseusTabBar gesture gate self-heal helpers',
    )
    s = replace_once(
        s,
        '        lensActivityLink = DisplayLinkDriver.shared.add(framesPerSecond: .fps(60)) { [weak self] timestamp in',
        '        lensActivityLink = DisplayLinkDriver.shared.add(framesPerSecond: .max) { [weak self] timestamp in',
        'TheseusTabBar lensActivityLink max FPS',
    )
    s = replace_once(
        s,
        '        if let bar = ngExcludedBar { theseusView?.setCaptureExcludedViews([bar]) }\n',
        '        if ngUseHostPosition { theseusView?.setCaptureExcludedViews(exclusions) }\n'
        '        else if let bar = ngExcludedBar { theseusView?.setCaptureExcludedViews([bar]) }\n',
        'TheseusTabBar layoutSubviews exclusions',
    )
    s = replace_once(
        s,
        '''        glassView.ngCaptureScale = ngUseHostPosition ? 0.5 : 1
        if let bar = ngExcludedBar { glassView.setCaptureExcludedViews([bar]) }''',
        '''        glassView.ngCaptureScale = ngUseHostPosition ? 0.5 : 1
        if ngUseHostPosition {
            glassView.ngBackdropBlurRadius = 16.0
            glassView.ngBackdropOverlay = { [weak self] context, sourceView in
                self?.ngDrawHostedLensBackdrop(in: context, from: sourceView)
            }
            glassView.ngBackdropStripRegion = { [weak self] in
                self?.ngHostedStripRegion()
            }
            glassView.ngBackdropOverlaySignature = { [weak self] in
                self?.ngHostedOverlaySignature() ?? 0
            }
            glassView.setCaptureExcludedViews([self, ngExcludedBar].compactMap { $0 })
        } else if let bar = ngExcludedBar {
            glassView.setCaptureExcludedViews([bar])
        }''',
        'TheseusTabBar setupTheseus',
    )
    s = replace_once(
        s,
        '''        if ngUseHostPosition { contentView.bringSubviewToFront(glassView) }
        glassView.resumeRendering()''',
        '''        if ngUseHostPosition {
            contentView.bringSubviewToFront(glassView)
            glassView.ngInvalidateBackdropStrip()
        }
        glassView.resumeRendering()''',
        'TheseusTabBar showTheseus fresh strip capture',
    )
    s = replace_once(
        s,
        '''        guard selectedIndex >= 0, selectedIndex < slotFrames.count else {
            glassView.isHidden = true
            glassView.continuousUpdate = false
            glassView.pauseRendering()
            setLensFill(0, rim: -1)''',
        '''        guard selectedIndex >= 0, selectedIndex < slotFrames.count else {
            isCollapsingLens = false
            glassView.isHidden = true
            glassView.continuousUpdate = false
            glassView.pauseRendering()
            glassView.ngInvalidateBackdropStrip()
            setLensFill(0, rim: -1)''',
        'TheseusTabBar hideTheseus early-return cleanup',
    )
    s = replace_once(
        s,
        '''            if let glassView = glassView {
                glassView.isHidden = true
                glassView.layer.transform = CATransform3DIdentity
                glassView.continuousUpdate = false
                glassView.pauseRendering()
            }
            self.setLensFill(0, rim: -1)''',
        '''            if let glassView = glassView {
                glassView.isHidden = true
                glassView.layer.transform = CATransform3DIdentity
                glassView.continuousUpdate = false
                glassView.pauseRendering()
                glassView.ngInvalidateBackdropStrip()
            }
            self.setLensFill(0, rim: -1)''',
        'TheseusTabBar hideTheseus completion strip release',
    )
    s = replace_once(
        s,
        '''    /// Scales only the lens's item twins; the bar's own items never change size.
    private func setLensItemProgress(_ progress: CGFloat) {
        lensItemProgress = progress
        let scale = 1 + (lensMaterial.itemScale - 1) * progress
        let iconScale = 1 + (lensMaterial.iconScale - 1) * progress
        let raster = max(lensMaterial.itemScale, 1) * max(lensMaterial.iconScale, 1) * Self.liftScale
        for itemView in itemViews {
            itemView.lensScale = scale
            itemView.lensIconScale = iconScale
            itemView.lensRasterScale = raster
        }
    }''',
        '''    /// Scales only the lens's item twins; the bar's own items never change size.
    private func setLensItemProgress(_ progress: CGFloat) {
        lensItemProgress = progress
        guard !ngUseHostPosition else { return }
        let scale = 1 + (lensMaterial.itemScale - 1) * progress
        let iconScale = 1 + (lensMaterial.iconScale - 1) * progress
        let raster = max(lensMaterial.itemScale, 1) * max(lensMaterial.iconScale, 1) * Self.liftScale
        for itemView in itemViews {
            itemView.lensScale = scale
            itemView.lensIconScale = iconScale
            itemView.lensRasterScale = raster
        }
    }''',
        'TheseusTabBar skip hosted item twin scaling',
    )
    s = replace_once(
        s,
        '''    private func startLensStretch() {
        let table = pressStretchTable''',
        '''    private func startLensStretch() {
        guard !ngUseHostPosition else { return }
        let table = pressStretchTable''',
        'TheseusTabBar disable hosted vertical stretch wobble',
    )
    s = replace_once(
        s,
        '''        if let glassView = theseusView {
            glassView.isHidden = true
            glassView.alpha = 1
            glassView.layer.transform = CATransform3DIdentity
            glassView.continuousUpdate = false
            glassView.pauseRendering()
        }
        setLensFill(0, rim: -1)''',
        '''        if let glassView = theseusView {
            glassView.isHidden = true
            glassView.alpha = 1
            glassView.layer.transform = CATransform3DIdentity
            glassView.continuousUpdate = false
            glassView.pauseRendering()
            glassView.ngInvalidateBackdropStrip()
        }
        setLensFill(0, rim: -1)''',
        'TheseusTabBar endDragImmediately strip release',
    )
    s = replace_once(
        s,
        '''            displayLink = DisplayLinkDriver.shared.add(framesPerSecond: .fps(60)) { [weak self] timestamp in
                self?.update(at: timestamp)''',
        '''            displayLink = DisplayLinkDriver.shared.add(framesPerSecond: .max) { [weak self] timestamp in
                self?.update(at: timestamp)''',
        'SelectionAnimator max FPS',
    )
    s = replace_once(
        s,
        '        let dt = max(CGFloat(timestamp - lastTick), Self.frameInterval)\n',
        '        let dt = min(max(CGFloat(timestamp - lastTick), 1.0 / 240.0), 1.0 / 20.0)\n',
        'SelectionAnimator 120Hz safe dt clamp',
    )
    s = replace_once(
        s,
        '''        displayLink = DisplayLinkDriver.shared.add(framesPerSecond: .fps(60)) { [weak self] _ in
            self?.tick()''',
        '''        displayLink = DisplayLinkDriver.shared.add(framesPerSecond: .max) { [weak self] _ in
            self?.tick()''',
        'LensMorphAnimator max FPS',
    )
    s = replace_once(
        s,
        '''    private func drawLensItems(in context: CGContext, from sourceView: UIView) {
        guard itemsHiddenForCapture else { return }
        Self.render(itemViews.map(\\.captureTwinView), in: context, to: sourceView, within: context.boundingBoxOfClipPath)
    }''',
        '''    private func drawLensItems(in context: CGContext, from sourceView: UIView) {
        guard itemsHiddenForCapture else { return }
        Self.render(itemViews.map(\\.captureTwinView), in: context, to: sourceView, within: context.boundingBoxOfClipPath)
    }

    private func ngHostedStripRegion() -> CGRect? {
        guard ngUseHostPosition, let sourceView = theseusSourceView,
              !backgroundView.frame.isEmpty else { return nil }
        let expanded = backgroundView.frame.insetBy(dx: -44, dy: -36)
        let rect = contentView.convert(expanded, to: sourceView)
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite,
              rect.width > 0, rect.height > 0 else { return nil }
        return rect
    }

    private func ngHostedOverlaySignature() -> Int {
        func q(_ value: CGFloat, _ step: CGFloat) -> Int {
            value.isFinite ? Int((value * step).rounded()) : 0
        }
        var hasher = Hasher()
        hasher.combine(backgroundView.isHidden)
        hasher.combine(q(backgroundView.alpha, 100))
        hasher.combine(systemIsDark)
        hasher.combine(UIAccessibility.isReduceTransparencyEnabled)
        hasher.combine(barShadowLayer.isHidden)
        hasher.combine(q(CGFloat(barShadowLayer.opacity), 100))
        hasher.combine(selectedIndex)
        hasher.combine(hoveredIndex)
        hasher.combine(tintedSelection)
        hasher.combine(items.count)
        hasher.combine(selectionView.isHidden)
        if !selectionView.isHidden {
            hasher.combine(q(selectionView.alpha, 100))
            let sf = selectionView.layer.frame
            hasher.combine(q(sf.origin.x, 10))
            hasher.combine(q(sf.origin.y, 10))
            hasher.combine(q(sf.size.width, 10))
            hasher.combine(q(sf.size.height, 10))
        }
        return hasher.finalize()
    }

    /// Step 2 of hosted lens capture: draws the crisp opaque-matched bar platter,
    /// sharp rim shade/glow, shadow and fading selection pill onto the blurred page.
    private func ngDrawHostedLensBackdrop(in context: CGContext, from sourceView: UIView) {
        guard ngUseHostPosition, !backgroundView.isHidden, backgroundView.alpha > 0.01 else { return }
        let clipRect = context.boundingBoxOfClipPath

        if !barShadowLayer.isHidden,
           let rawShadow = barShadowLayer.contents,
           CFGetTypeID(rawShadow as CFTypeRef) == CGImage.typeID {
            let shadowImage = rawShadow as! CGImage
            let contentToSource = Self.affineTransform(from: contentView, to: sourceView)
            let shadowFrame = barShadowLayer.frame
            if !shadowFrame.isEmpty, shadowFrame.applying(contentToSource).intersects(clipRect) {
                context.saveGState()
                context.concatenate(contentToSource)
                if barShadowLayer.opacity < 1 { context.setAlpha(CGFloat(barShadowLayer.opacity)) }
                context.translateBy(x: shadowFrame.minX, y: shadowFrame.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(shadowImage, in: CGRect(origin: .zero, size: shadowFrame.size))
                context.restoreGState()
            }
        }

        let platterFrame = ngHostedPlatter.frame
        guard !platterFrame.isEmpty else { return }
        let bgToSource = Self.affineTransform(from: backgroundView, to: sourceView)
        let dark = systemIsDark
        let reduce = UIAccessibility.isReduceTransparencyEnabled
        let platterColor = UIColor(white: dark ? 0.16 : 0.98, alpha: reduce ? 1.0 : 0.94)
        let radius = max(0, min(ngHostedPlatter.layer.cornerRadius, min(platterFrame.width, platterFrame.height) * 0.5))

        context.saveGState()
        context.concatenate(bgToSource)
        if backgroundView.alpha < 1 { context.setAlpha(backgroundView.alpha) }
        let platterPath = CGPath(roundedRect: platterFrame, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.addPath(platterPath)
        context.setFillColor(platterColor.cgColor)
        context.fillPath()

        if !barEdgeShadeLayer.isHidden,
           let rawShade = barEdgeShadeLayer.contents,
           CFGetTypeID(rawShade as CFTypeRef) == CGImage.typeID {
            let shadeImage = rawShade as! CGImage
            let shadeFrame = barEdgeShadeLayer.frame
            if !shadeFrame.isEmpty {
                context.saveGState()
                context.translateBy(x: shadeFrame.minX, y: shadeFrame.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(shadeImage, in: CGRect(origin: .zero, size: shadeFrame.size))
                context.restoreGState()
            }
        }

        if !barEdgeGlowLayer.isHidden,
           let rawGlow = barEdgeGlowLayer.contents,
           CFGetTypeID(rawGlow as CFTypeRef) == CGImage.typeID {
            let glowImage = rawGlow as! CGImage
            let glowFrame = barEdgeGlowLayer.frame
            if !glowFrame.isEmpty {
                context.saveGState()
                context.setBlendMode(.plusLighter)
                context.translateBy(x: glowFrame.minX, y: glowFrame.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(glowImage, in: CGRect(origin: .zero, size: glowFrame.size))
                context.restoreGState()
            }
        }
        context.restoreGState()

        if !selectionView.isHidden, selectionView.alpha > 0.005 {
            let selToSource = Self.affineTransform(from: selectionView, to: sourceView)
            if !selectionView.bounds.isEmpty, selectionView.bounds.applying(selToSource).intersects(clipRect) {
                context.saveGState()
                context.concatenate(selToSource)
                selectionView.layer.render(in: context)
                context.restoreGState()
            }
        }
    }''',
        'TheseusTabBar ngDrawHostedLensBackdrop',
    )
    return s


def patch_texture_cache(s):
    s = replace_once(
        s,
        '''    private let device: MTLDevice
    private var availableTextures: [TextureDimensions: [MTLTexture]] = [:]
    private let lock = NSLock()
    private let maxPooledPerDimension = 5''',
        '''    private let device: MTLDevice
    private var availableTextures: [TextureDimensions: [MTLTexture]] = [:]
    private var insertionOrder: [TextureDimensions] = []
    private var totalPooledCount = 0
    private var totalPooledBytes = 0
    private let lock = NSLock()
    private let maxPooledPerDimension = 5
    private let maxTotalCount = 24
    private let maxTotalBytes = 8 * 1024 * 1024

    private static func estimatedBytes(width: Int, height: Int, mipmapped: Bool) -> Int {
        let base = max(width, 1) * max(height, 1) * 4
        return mipmapped ? (base * 4) / 3 : base
    }''',
        'TexturePool bounded cache properties',
    )
    s = replace_once(
        s,
        '''        if var pooled = availableTextures[dims], !pooled.isEmpty {
            let texture = pooled.removeLast()
            availableTextures[dims] = pooled
            return texture
        }''',
        '''        if var pooled = availableTextures[dims], !pooled.isEmpty {
            let texture = pooled.removeLast()
            totalPooledCount = max(0, totalPooledCount - 1)
            totalPooledBytes = max(0, totalPooledBytes - Self.estimatedBytes(width: dims.width, height: dims.height, mipmapped: dims.mipmapped))
            if pooled.isEmpty {
                availableTextures.removeValue(forKey: dims)
                insertionOrder.removeAll { $0 == dims }
            } else {
                availableTextures[dims] = pooled
            }
            return texture
        }''',
        'TexturePool checkout accounting',
    )
    s = replace_once(
        s,
        '''        guard (availableTextures[dims]?.count ?? 0) < maxPooledPerDimension else {
            return
        }

        availableTextures[dims, default: []].append(texture)
    }

    func drain() {
        lock.lock()
        defer { lock.unlock() }
        availableTextures.removeAll()
    }

    func trimExcess() {
        lock.lock()
        defer { lock.unlock() }

        for dims in availableTextures.keys {
            if let textures = availableTextures[dims], textures.count > 1 {
                availableTextures[dims] = Array(textures.suffix(1))
            }
        }
    }''',
        '''        let bytes = Self.estimatedBytes(width: dims.width, height: dims.height, mipmapped: dims.mipmapped)
        guard bytes <= maxTotalBytes, (availableTextures[dims]?.count ?? 0) < maxPooledPerDimension else {
            return
        }

        while (totalPooledCount >= maxTotalCount || totalPooledBytes + bytes > maxTotalBytes),
              let oldest = insertionOrder.first {
            if var bucket = availableTextures[oldest], !bucket.isEmpty {
                bucket.removeFirst()
                totalPooledCount = max(0, totalPooledCount - 1)
                totalPooledBytes = max(0, totalPooledBytes - Self.estimatedBytes(width: oldest.width, height: oldest.height, mipmapped: oldest.mipmapped))
                if bucket.isEmpty {
                    availableTextures.removeValue(forKey: oldest)
                    insertionOrder.removeFirst()
                } else {
                    availableTextures[oldest] = bucket
                }
            } else {
                availableTextures.removeValue(forKey: oldest)
                insertionOrder.removeFirst()
            }
        }

        if availableTextures[dims] == nil {
            insertionOrder.append(dims)
        }
        availableTextures[dims, default: []].append(texture)
        totalPooledCount += 1
        totalPooledBytes += bytes
    }

    func drain() {
        lock.lock()
        defer { lock.unlock() }
        availableTextures.removeAll()
        insertionOrder.removeAll()
        totalPooledCount = 0
        totalPooledBytes = 0
    }

    func trimExcess() {
        lock.lock()
        defer { lock.unlock() }

        for dims in Array(availableTextures.keys) {
            if let textures = availableTextures[dims], textures.count > 1 {
                let removed = textures.count - 1
                availableTextures[dims] = Array(textures.suffix(1))
                totalPooledCount = max(0, totalPooledCount - removed)
                totalPooledBytes = max(0, totalPooledBytes - removed * Self.estimatedBytes(width: dims.width, height: dims.height, mipmapped: dims.mipmapped))
            }
        }
    }''',
        'TexturePool bounded checkin/drain/trimExcess',
    )
    return s


def apply_lens_backdrop_patch(staged):
    patched = dict(staged)
    patched['DisplayLinkDriver.swift'] = patch_display_link_driver(patched['DisplayLinkDriver.swift'])
    patched['LensMorph.swift'] = patch_lens_morph(patched['LensMorph.swift'])
    patched['TheseusTextureCache.swift'] = patch_texture_cache(patched['TheseusTextureCache.swift'])
    patched['CaptureCompensation.swift'] = patch_capture_compensation(patched['CaptureCompensation.swift'])
    patched['BackgroundCaptureDraw.swift'] = patch_background_capture_draw(patched['BackgroundCaptureDraw.swift'])
    patched['ViewLayerCapture.swift'] = patch_view_layer_capture(patched['ViewLayerCapture.swift'])
    patched['TheseusRenderer.swift'] = patch_theseus_renderer(patched['TheseusRenderer.swift'])
    patched['TheseusView.swift'] = patch_theseus_view(patched['TheseusView.swift'])
    patched['TheseusTabBar.swift'] = patch_theseus_tabbar(patched['TheseusTabBar.swift'])
    return patched
