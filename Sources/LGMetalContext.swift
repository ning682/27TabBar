import Foundation
import Metal
import UIKit

/// Pure @glass-hq/liquid-glass Metal context (zero legacy Theseus code).
final class LGMetalContext {
    static let shared: LGMetalContext? = LGMetalContext()

    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let blurPipelineState: MTLRenderPipelineState
    let glassPipelineState: MTLRenderPipelineState
    let clearEmptyTexture: MTLTexture

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            return nil
        }

        let library: MTLLibrary?
        if let url = Bundle.module.url(forResource: "default", withExtension: "metallib") {
            library = try? device.makeLibrary(URL: url)
        } else if let url = Bundle.resourceBundle?.url(forResource: "default", withExtension: "metallib") {
            library = try? device.makeLibrary(URL: url)
        } else {
            library = device.makeDefaultLibrary()
        }

        guard let lib = library,
              let vert = lib.makeFunction(name: "lgVertexPassthrough"),
              let blurFrag = lib.makeFunction(name: "lgBlurPyramidFragment"),
              let glassFrag = lib.makeFunction(name: "lgGlassFragment") else {
            return nil
        }

        let blurDesc = MTLRenderPipelineDescriptor()
        blurDesc.vertexFunction = vert
        blurDesc.fragmentFunction = blurFrag
        blurDesc.colorAttachments[0].pixelFormat = .bgra8Unorm

        let glassDesc = MTLRenderPipelineDescriptor()
        glassDesc.vertexFunction = vert
        glassDesc.fragmentFunction = glassFrag
        glassDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        glassDesc.colorAttachments[0].isBlendingEnabled = false

        guard let blurPSO = try? device.makeRenderPipelineState(descriptor: blurDesc),
              let glassPSO = try? device.makeRenderPipelineState(descriptor: glassDesc) else {
            return nil
        }

        let emptyDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        )
        emptyDesc.usage = .shaderRead
        guard let emptyTex = device.makeTexture(descriptor: emptyDesc) else { return nil }
        var zero: UInt32 = 0
        emptyTex.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 4)

        self.device = device
        self.commandQueue = queue
        self.blurPipelineState = blurPSO
        self.glassPipelineState = glassPSO
        self.clearEmptyTexture = emptyTex
    }
}

/// Safe backdrop & content texture capturer for UIKit windows.
final class LGTextureCapturer {
    private var texture: MTLTexture?
    private var pixelBuffer: [UInt8] = []
    private var isCapturing = false

    private func ensureTexture(device: MTLDevice, width: Int, height: Int) -> MTLTexture? {
        guard width > 0, height > 0 else { return nil }
        if let existing = texture, existing.width == width, existing.height == height {
            return existing
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        texture = device.makeTexture(descriptor: desc)
        return texture
    }

    @MainActor
    func captureWindowBackdrop(
        window: UIWindow,
        regionInWindow: CGRect,
        scale: CGFloat,
        excluding views: [UIView],
        device: MTLDevice,
        darkHint: Bool,
        outDarkness: UnsafeMutablePointer<Float>? = nil
    ) -> MTLTexture? {
        guard !isCapturing, !NGSystemTabIsCapturing(), !regionInWindow.isEmpty, scale > 0 else { return texture }
        let texW = max(1, Int(ceil(regionInWindow.width * scale)))
        let texH = max(1, Int(ceil(regionInWindow.height * scale)))
        guard texW <= 2048, texH <= 2048 else { return nil }
        guard let tex = ensureTexture(device: device, width: texW, height: texH) else { return nil }

        isCapturing = true
        defer { isCapturing = false }

        let bytesPerRow = texW * 4
        let needed = bytesPerRow * texH
        if pixelBuffer.count != needed {
            pixelBuffer = [UInt8](repeating: 0, count: needed)
        } else {
            pixelBuffer.withUnsafeMutableBytes { memset($0.baseAddress!, 0, needed) }
        }

        let prevOpacities = views.map { $0.layer.opacity }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for v in views { v.layer.opacity = 0.0 }
        CATransaction.commit()

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        NGSystemTabCaptureBegin()
        pixelBuffer.withUnsafeMutableBytes { raw in
            if let ctx = CGContext(
                data: raw.baseAddress,
                width: texW,
                height: texH,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) {
                ctx.translateBy(x: 0, y: CGFloat(texH))
                ctx.scaleBy(x: scale, y: -scale)
                ctx.translateBy(x: -regionInWindow.origin.x, y: -regionInWindow.origin.y)

                let fallbackBg: UIColor = darkHint ? UIColor(white: 0.11, alpha: 1) : UIColor(white: 0.96, alpha: 1)
                let bg = (window.backgroundColor != nil && window.backgroundColor != .clear) ? window.backgroundColor! : fallbackBg
                ctx.setFillColor(bg.cgColor)
                ctx.fill(regionInWindow)

                let layer = window.layer.presentation() ?? window.layer
                layer.render(in: ctx)
            }
        }
        NGSystemTabCaptureEnd()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, v) in views.enumerated() {
            v.layer.opacity = prevOpacities[i]
        }
        CATransaction.commit()

        pixelBuffer.withUnsafeBytes { raw in
            tex.replace(
                region: MTLRegionMake2D(0, 0, texW, texH),
                mipmapLevel: 0,
                withBytes: raw.baseAddress!,
                bytesPerRow: bytesPerRow
            )
        }

        if let darkPtr = outDarkness {
            var lumaSum: Double = 0
            var samples = 0
            let stepX = max(1, texW / 4)
            let stepY = max(1, texH / 4)
            var y = stepY / 2
            while y < texH {
                var x = stepX / 2
                while x < texW {
                    let idx = (y * texW + x) * 4
                    let b = Double(pixelBuffer[idx + 0]) / 255.0
                    let g = Double(pixelBuffer[idx + 1]) / 255.0
                    let r = Double(pixelBuffer[idx + 2]) / 255.0
                    lumaSum += 0.2126 * r + 0.7152 * g + 0.0722 * b
                    samples += 1
                    x += stepX
                }
                y += stepY
            }
            let avgLuma = samples > 0 ? (lumaSum / Double(samples)) : 0.5
            darkPtr.pointee = Float(1.0 - min(1.0, max(0.0, avgLuma)))
        }
        return tex
    }

    @MainActor
    func captureViewContent(
        view: UIView,
        regionInView: CGRect,
        scale: CGFloat,
        device: MTLDevice
    ) -> MTLTexture? {
        guard !isCapturing, !regionInView.isEmpty, scale > 0 else { return texture }
        let texW = max(1, Int(ceil(regionInView.width * scale)))
        let texH = max(1, Int(ceil(regionInView.height * scale)))
        guard texW <= 1024, texH <= 1024 else { return nil }
        guard let tex = ensureTexture(device: device, width: texW, height: texH) else { return nil }

        isCapturing = true
        defer { isCapturing = false }

        let bytesPerRow = texW * 4
        let needed = bytesPerRow * texH
        if pixelBuffer.count != needed {
            pixelBuffer = [UInt8](repeating: 0, count: needed)
        } else {
            pixelBuffer.withUnsafeMutableBytes { memset($0.baseAddress!, 0, needed) }
        }

        let prevOpacity = view.layer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.layer.opacity = 1.0
        CATransaction.commit()

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        pixelBuffer.withUnsafeMutableBytes { raw in
            if let ctx = CGContext(
                data: raw.baseAddress,
                width: texW,
                height: texH,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) {
                ctx.translateBy(x: 0, y: CGFloat(texH))
                ctx.scaleBy(x: scale, y: -scale)
                ctx.translateBy(x: -regionInView.origin.x, y: -regionInView.origin.y)
                view.layer.render(in: ctx)
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.layer.opacity = prevOpacity
        CATransaction.commit()

        pixelBuffer.withUnsafeBytes { raw in
            tex.replace(
                region: MTLRegionMake2D(0, 0, texW, texH),
                mipmapLevel: 0,
                withBytes: raw.baseAddress!,
                bytesPerRow: bytesPerRow
            )
        }
        return tex
    }
}
