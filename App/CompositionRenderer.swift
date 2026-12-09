import AppKit
import CoreImage
import Foundation

/// Renders scenes and overlay layers. Not thread-safe: use from the video queue only.
final class CompositionRenderer {
    let width: CGFloat
    let height: CGFloat
    var rect: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }

    private var imageCache: [String: CIImage] = [:]
    private var textCache: [String: CIImage] = [:]
    private var sceneCache: [String: CIImage] = [:]
    private var spinner: CIImage?
    private var frozenFrame: CIImage?
    private var lastScene: SceneKind = .none

    init(width: Int, height: Int) {
        self.width = CGFloat(width)
        self.height = CGFloat(height)
    }

    // MARK: - Scenes

    /// Full-frame scene image, or nil when the live camera should show.
    func sceneImage(_ s: SceneSettings, camera: CIImage?, now: TimeInterval) -> CIImage? {
        if s.active != lastScene {
            // Reconnecting freezes on the frame that was live when it started.
            if s.active == .reconnecting { frozenFrame = camera }
            lastScene = s.active
        }
        switch s.active {
        case .none:
            return nil
        case .reconnecting:
            return reconnecting(s, now: now)
        case .offAir:
            return cached("offair|\(s.offAirCaption)") { offAirCard(caption: s.offAirCaption) }
        case .standBy:
            return cached("standby|\(s.standByTitle)|\(s.standBySubtitle)") { standByCard(s) }
        case .noSignal:
            return cached("nosignal|\(s.noSignalText)") { noSignalCard(s.noSignalText) }
        case .customImage:
            guard let file = s.customImageFile else { return cached("noimage") { messageCard("Choose an image for this scene") } }
            return cached("img|\(file)|\(s.customImageFill)") { customImageCard(file: file, fill: s.customImageFill) }
        case .customText:
            return cached("text|\(s.customText)|\(s.customTextFont)|\(s.customTextColor)|\(s.customBackground)") { customTextCard(s) }
        }
    }

    private func cached(_ key: String, _ make: () -> CIImage?) -> CIImage? {
        if let img = sceneCache[key] { return img }
        if sceneCache.count > 12 { sceneCache.removeAll() }
        let img = make()?.cropped(to: rect)
        sceneCache[key] = img
        return img
    }

    private func ci(_ cg: CGImage?) -> CIImage? { cg.map { CIImage(cgImage: $0) } }

    private func reconnecting(_ s: SceneSettings, now: TimeInterval) -> CIImage {
        var out: CIImage
        if let frozenFrame {
            out = frozenFrame.clampedToExtent()
                .applyingGaussianBlur(sigma: 16)
                .cropped(to: rect)
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.6, kCIInputBrightnessKey: -0.2])
        } else {
            out = CIImage(color: CIColor(red: 0.1, green: 0.1, blue: 0.12)).cropped(to: rect)
        }

        // Classic 12-spoke spinner, stepping like the system one.
        let spin = spinnerImage()
        let step = CGFloat(Int(now * 12) % 12)
        let center = CGPoint(x: width / 2, y: height / 2 + 50)
        let rotated = spin
            .transformed(by: CGAffineTransform(translationX: -spin.extent.width / 2, y: -spin.extent.height / 2))
            .transformed(by: CGAffineTransform(rotationAngle: -step * .pi / 6))
            .transformed(by: CGAffineTransform(translationX: center.x, y: center.y))
        out = rotated.composited(over: out)

        let title = text(s.reconnectingTitle, font: .systemFont(ofSize: 44, weight: .semibold), color: .white)
        let subtitle = text(s.reconnectingSubtitle, font: .systemFont(ofSize: 24, weight: .regular),
                            color: RGBA(r: 1, g: 1, b: 1, a: 0.8))
        if let title { out = place(title, centerX: width / 2, centerY: height / 2 - 40).composited(over: out) }
        if let subtitle { out = place(subtitle, centerX: width / 2, centerY: height / 2 - 90).composited(over: out) }
        return out.cropped(to: rect)
    }

    private func spinnerImage() -> CIImage {
        if let spinner { return spinner }
        let size = 120
        let img = Drawing.card(width: size, height: size) { ctx, _ in
            ctx.translateBy(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
            for i in 0..<12 {
                let alpha = 0.18 + 0.82 * CGFloat(i) / 11
                ctx.saveGState()
                ctx.rotate(by: CGFloat(i) * .pi / 6)
                ctx.setFillColor(CGColor(gray: 1, alpha: alpha))
                let path = CGPath(roundedRect: CGRect(x: -5, y: 24, width: 10, height: 30), cornerWidth: 5, cornerHeight: 5, transform: nil)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.restoreGState()
            }
        }
        let ci = ci(img) ?? CIImage.empty()
        spinner = ci
        return ci
    }

    private func text(_ string: String, font: NSFont, color: RGBA) -> CIImage? {
        let key = "scene|\(string)|\(font.fontName)|\(font.pointSize)|\(color)"
        if let img = textCache[key] { return img }
        let img = ci(Drawing.textImage(string, font: font, color: color, background: .clear))
        textCache[key] = img
        return img
    }

    private func place(_ img: CIImage, centerX: CGFloat, centerY: CGFloat) -> CIImage {
        img.transformed(by: CGAffineTransform(translationX: centerX - img.extent.width / 2 - img.extent.minX,
                                              y: centerY - img.extent.height / 2 - img.extent.minY))
    }

    /// SMPTE-style color bars.
    private func offAirCard(caption: String) -> CIImage? {
        ci(Drawing.card(width: Int(width), height: Int(height)) { ctx, size in
            let w = size.width, h = size.height, bar = w / 7
            func fill(_ x: CGFloat, _ y: CGFloat, _ bw: CGFloat, _ bh: CGFloat, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat) {
                ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
                ctx.fill(CGRect(x: x, y: y, width: bw + 0.5, height: bh))
            }
            let top: [(CGFloat, CGFloat, CGFloat)] = [(0.75, 0.75, 0.75), (0.75, 0.75, 0), (0, 0.75, 0.75), (0, 0.75, 0),
                                                      (0.75, 0, 0.75), (0.75, 0, 0), (0, 0, 0.75)]
            let mid: [(CGFloat, CGFloat, CGFloat)] = [(0, 0, 0.75), (0.07, 0.07, 0.07), (0.75, 0, 0.75), (0.07, 0.07, 0.07),
                                                      (0, 0.75, 0.75), (0.07, 0.07, 0.07), (0.75, 0.75, 0.75)]
            for (i, c) in top.enumerated() { fill(CGFloat(i) * bar, h * 0.33, bar, h * 0.67, c.0, c.1, c.2) }
            for (i, c) in mid.enumerated() { fill(CGFloat(i) * bar, h * 0.25, bar, h * 0.08, c.0, c.1, c.2) }
            let wide = bar * 5 / 4
            let bottom: [(CGFloat, CGFloat, CGFloat)] = [(0, 0.13, 0.3), (1, 1, 1), (0.2, 0, 0.42), (0.07, 0.07, 0.07)]
            for (i, c) in bottom.enumerated() { fill(CGFloat(i) * wide, 0, wide, h * 0.25, c.0, c.1, c.2) }
            let pluge: [CGFloat] = [0.03, 0.07, 0.11]
            for (i, v) in pluge.enumerated() { fill(5 * bar + CGFloat(i) * bar / 3, 0, bar / 3, h * 0.25, v, v, v) }
            fill(6 * bar, 0, bar, h * 0.25, 0.07, 0.07, 0.07)

            if !caption.isEmpty {
                let str = Drawing.attributed(caption, font: .monospacedSystemFont(ofSize: 54, weight: .bold), color: .white)
                let ts = Drawing.measure(str)
                let box = CGRect(x: (w - ts.width) / 2 - 36, y: h * 0.62 - ts.height / 2 - 18, width: ts.width + 72, height: ts.height + 36)
                ctx.setFillColor(CGColor(gray: 0, alpha: 1))
                ctx.fill(box)
                Drawing.drawCentered(str, center: CGPoint(x: box.midX, y: box.midY))
            }
        })
    }

    private func standByCard(_ s: SceneSettings) -> CIImage? {
        ci(Drawing.card(width: Int(width), height: Int(height)) { ctx, size in
            let colors = [CGColor(srgbRed: 0.12, green: 0.2, blue: 0.5, alpha: 1), CGColor(srgbRed: 0.02, green: 0.03, blue: 0.12, alpha: 1)] as CFArray
            let gradient = CGGradient(colorsSpace: Drawing.colorSpace, colors: colors, locations: [0, 1])!
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: size.width * 0.65, options: .drawsAfterEndLocation)
            // Retro frame
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.35))
            ctx.setLineWidth(4)
            ctx.stroke(CGRect(x: 60, y: 60, width: size.width - 120, height: size.height - 120))
            let title = Drawing.attributed(s.standByTitle, font: .systemFont(ofSize: 84, weight: .heavy), color: .white)
            let sub = Drawing.attributed(s.standBySubtitle, font: .systemFont(ofSize: 30, weight: .medium), color: NSColor(white: 1, alpha: 0.8))
            Drawing.drawCentered(title, center: CGPoint(x: c.x, y: c.y + 30), maxWidth: size.width - 200)
            Drawing.drawCentered(sub, center: CGPoint(x: c.x, y: c.y - 60), maxWidth: size.width - 200)
        })
    }

    private func noSignalCard(_ text: String) -> CIImage? {
        ci(Drawing.card(width: Int(width), height: Int(height)) { ctx, size in
            ctx.setFillColor(CGColor(srgbRed: 0.02, green: 0.1, blue: 0.78, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: size))
            let str = Drawing.attributed(text, font: .monospacedSystemFont(ofSize: 72, weight: .bold), color: .white)
            Drawing.drawCentered(str, center: CGPoint(x: size.width / 2, y: size.height / 2), maxWidth: size.width - 160)
        })
    }

    private func messageCard(_ text: String) -> CIImage? {
        ci(Drawing.card(width: Int(width), height: Int(height)) { ctx, size in
            ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
            ctx.fill(CGRect(origin: .zero, size: size))
            let str = Drawing.attributed(text, font: .systemFont(ofSize: 32, weight: .medium), color: NSColor(white: 1, alpha: 0.7))
            Drawing.drawCentered(str, center: CGPoint(x: size.width / 2, y: size.height / 2))
        })
    }

    private func customImageCard(file: String, fill: Bool) -> CIImage? {
        guard let img = image(file: file) else { return messageCard("Image not found") }
        let e = img.extent
        let scale = fill ? max(width / e.width, height / e.height) : min(width / e.width, height / e.height)
        let scaled = img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let placed = scaled.transformed(by: CGAffineTransform(translationX: (width - scaled.extent.width) / 2,
                                                              y: (height - scaled.extent.height) / 2))
        return placed.composited(over: CIImage(color: .black).cropped(to: rect))
    }

    private func customTextCard(_ s: SceneSettings) -> CIImage? {
        ci(Drawing.card(width: Int(width), height: Int(height)) { ctx, size in
            ctx.setFillColor(s.customBackground.cgColor)
            ctx.fill(CGRect(origin: .zero, size: size))
            let str = Drawing.attributed(s.customText, font: s.customTextFont.nsFont(size: 80, bold: true), color: s.customTextColor.nsColor)
            Drawing.drawCentered(str, center: CGPoint(x: size.width / 2, y: size.height / 2), maxWidth: size.width - 160)
        })
    }

    // MARK: - Overlays

    /// Composites the visible overlays whose `affectedByEffects` matches, bottom to top.
    func composite(_ overlays: [Overlay], over base: CIImage, affectedByEffects: Bool) -> CIImage {
        var out = base
        for ov in overlays where ov.visible && ov.affectedByEffects == affectedByEffects {
            guard let content = content(for: ov) else { continue }
            let target = CGRect(x: ov.x * width, y: (1 - ov.y - ov.h) * height, width: ov.w * width, height: ov.h * height)
            let e = content.extent
            guard target.width > 1, target.height > 1, e.width > 0, e.height > 0 else { continue }
            var placed = content
                .transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
                .transformed(by: CGAffineTransform(scaleX: target.width / e.width, y: target.height / e.height))
                .transformed(by: CGAffineTransform(translationX: target.minX, y: target.minY))
            if ov.opacity < 0.999 {
                placed = placed.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: ov.opacity)])
            }
            out = placed.composited(over: out)
        }
        return out.cropped(to: rect)
    }

    private func content(for ov: Overlay) -> CIImage? {
        switch ov.kind {
        case .image:
            return ov.imageFile.flatMap { image(file: $0) }
        case .text:
            let key = "\(ov.text)|\(ov.font)|\(ov.bold)|\(ov.textColor)|\(ov.background)"
            if let img = textCache[key] { return img }
            if textCache.count > 48 { textCache.removeAll() }
            let img = ci(Drawing.textImage(for: ov))
            textCache[key] = img
            return img
        }
    }

    private func image(file: String) -> CIImage? {
        if let img = imageCache[file] { return img }
        if imageCache.count > 24 { imageCache.removeAll() }
        let img = ci(ImageLibrary.loadCGImage(file: file))
        imageCache[file] = img
        return img
    }
}
