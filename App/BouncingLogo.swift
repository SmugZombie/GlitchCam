import AppKit
import CoreImage
import Foundation

/// DVD-player-style bouncing logo with a corner-hit celebration.
/// Not thread-safe: use from the video queue only.
final class BouncingLogo {
    private let W: CGFloat
    private let H: CGFloat
    private var rect: CGRect { CGRect(x: 0, y: 0, width: W, height: H) }

    // Motion (CI coordinates: origin bottom-left; `pos` is the logo's bottom-left corner).
    private var pos: CGPoint?
    private var dir = CGVector(dx: 1, dy: 1)
    private var lastTime: TimeInterval?
    private var lastHitX: TimeInterval = -.infinity
    private var lastHitY: TimeInterval = -.infinity
    private var lastShotToken = 0

    // Color
    private var bounceHue = Double.random(in: 0..<1)

    // Logo cache
    private var logoKey: String?
    private var logo: CIImage?

    // Celebration
    private struct Particle {
        var p: CGPoint, v: CGVector, rot: CGFloat, spin: CGFloat, size: CGFloat, hue: CGFloat, round: Bool
    }
    private var celebrationStart: TimeInterval?
    private var particles: [Particle] = []
    private static let celebrationLength: TimeInterval = 3.5
    /// Two walls hit within this window count as a corner hit.
    private static let cornerTolerance: TimeInterval = 0.05

    /// Called on the video queue when the logo hits a corner.
    var onCornerHit: (() -> Void)?

    init(width: Int, height: Int) {
        W = CGFloat(width)
        H = CGFloat(height)
    }

    func reset() {
        pos = nil
        lastTime = nil
        celebrationStart = nil
        particles = []
    }

    /// Advances the animation to `now` and composites the logo (and any celebration) over `base`.
    func render(_ s: BounceSettings, over base: CIImage, now: TimeInterval, shotToken: Int) -> CIImage {
        guard let logo = logoImage(s) else { return base }
        let dt = min(0.1, max(0, now - (lastTime ?? now)))
        lastTime = now

        let w = CGFloat(s.size) * W
        let h = w * logo.extent.height / max(1, logo.extent.width)
        let maxX = max(0, W - w), maxY = max(0, H - h)
        let speed = CGFloat(s.pixelsPerSecond)

        var p = pos ?? CGPoint(x: .random(in: 0...maxX), y: .random(in: 0...maxY))
        if pos == nil {
            dir = CGVector(dx: Bool.random() ? 1 : -1, dy: Bool.random() ? 1 : -1)
        }
        p.x = min(max(p.x, 0), maxX)
        p.y = min(max(p.y, 0), maxY)

        if shotToken != lastShotToken {
            lastShotToken = shotToken
            p = cornerShotStart(maxX: maxX, maxY: maxY, speed: speed)
        }

        // Move, bounce off the walls, and detect corners.
        p.x += dir.dx * speed * CGFloat(dt)
        p.y += dir.dy * speed * CGFloat(dt)
        var hitX = false, hitY = false
        if p.x <= 0 { p.x = 0; dir.dx = 1; hitX = true } else if p.x >= maxX { p.x = maxX; dir.dx = -1; hitX = true }
        if p.y <= 0 { p.y = 0; dir.dy = 1; hitY = true } else if p.y >= maxY { p.y = maxY; dir.dy = -1; hitY = true }
        if hitX { lastHitX = now }
        if hitY { lastHitY = now }
        if hitX || hitY {
            if s.colorMode == .onBounce { bounceHue = Self.nextHue(after: bounceHue) }
            if abs(lastHitX - lastHitY) <= Self.cornerTolerance {
                lastHitX = -.infinity
                lastHitY = -.infinity
                // Which corner: the walls the logo just left behind (its direction has flipped).
                let corner = CGPoint(x: dir.dx > 0 ? 0 : W, y: dir.dy > 0 ? 0 : H)
                onCornerHit?()
                if s.celebrate { startCelebration(at: corner, now: now) }
            }
        }
        pos = p

        // Tint and place the logo.
        var img = tinted(logo, s, now: now, isBuiltIn: s.logoFile == nil)
        let e = img.extent
        img = img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .transformed(by: CGAffineTransform(scaleX: w / e.width, y: h / e.height))
            .transformed(by: CGAffineTransform(translationX: p.x, y: p.y))
        var out = img.composited(over: base)

        if let layer = celebrationLayer(now: now) { out = layer.composited(over: out) }
        return out.cropped(to: rect)
    }

    /// Lines the logo up so it reaches the corner it is heading for in about a second.
    private func cornerShotStart(maxX: CGFloat, maxY: CGFloat, speed: CGFloat) -> CGPoint {
        let target = CGPoint(x: dir.dx > 0 ? maxX : 0, y: dir.dy > 0 ? maxY : 0)
        let t = min(1.2, maxX / speed, maxY / speed) * 0.98
        return CGPoint(x: target.x - dir.dx * speed * t, y: target.y - dir.dy * speed * t)
    }

    // MARK: Color

    private static func nextHue(after h: Double) -> Double {
        var n = Double.random(in: 0..<1)
        while abs(n - h) < 0.15 || abs(n - h) > 0.85 { n = Double.random(in: 0..<1) }
        return n
    }

    private static func rgb(hue: Double) -> (CGFloat, CGFloat, CGFloat) {
        let c = NSColor(hue: CGFloat(hue.truncatingRemainder(dividingBy: 1)), saturation: 0.85, brightness: 1, alpha: 1)
            .usingColorSpace(.sRGB) ?? .white
        return (c.redComponent, c.greenComponent, c.blueComponent)
    }

    private func tinted(_ img: CIImage, _ s: BounceSettings, now: TimeInterval, isBuiltIn: Bool) -> CIImage {
        let hue: Double
        switch s.colorMode {
        case .original: return img
        case .onBounce: hue = bounceHue
        case .rainbow: hue = (now / max(0.5, s.rainbowCycle)).truncatingRemainder(dividingBy: 1)
        }
        let (r, g, b) = Self.rgb(hue: hue)
        if isBuiltIn {
            // The built-in logo is white, so a straight multiply gives the exact color.
            return img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
            ])
        }
        // Any other logo: recolor by brightness so white, black and colorful logos all cycle.
        return img.applyingFilter("CIColorMonochrome", parameters: [
            kCIInputColorKey: CIColor(red: r, green: g, blue: b), kCIInputIntensityKey: 1.0,
        ])
    }

    // MARK: Logo

    private func logoImage(_ s: BounceSettings) -> CIImage? {
        let key = s.logoFile ?? "builtin"
        if key == logoKey, let logo { return logo }
        logoKey = key
        if let file = s.logoFile, let cg = ImageLibrary.loadCGImage(file: file) {
            logo = CIImage(cgImage: cg)
        } else {
            logo = Self.builtInLogo().map { CIImage(cgImage: $0) }
        }
        return logo
    }

    /// A white DVD-video-style mark: slanted heavy "DVD" over a flattened disc with "VIDEO" cut out.
    static func builtInLogo() -> CGImage? {
        Drawing.card(width: 640, height: 330) { ctx, size in
            ctx.setFillColor(.white)
            // Slanted wordmark
            let font = NSFont.systemFont(ofSize: 220, weight: .black)
            let word = Drawing.attributed("DVD", font: font, color: .white)
            ctx.saveGState()
            ctx.concatenate(CGAffineTransform(a: 1, b: 0, c: 0.22, d: 1, tx: -40, ty: 0))
            let kern = NSMutableAttributedString(attributedString: word)
            kern.addAttribute(.kern, value: -14, range: NSRange(location: 0, length: kern.length))
            Drawing.drawCentered(kern, center: CGPoint(x: size.width / 2 + 10, y: 205))
            ctx.restoreGState()
            // Disc
            let disc = CGRect(x: 40, y: 10, width: size.width - 80, height: 92)
            ctx.fillEllipse(in: disc)
            // "VIDEO" knocked out of the disc
            ctx.setBlendMode(.clear)
            let video = NSMutableAttributedString(attributedString:
                Drawing.attributed("V I D E O", font: .systemFont(ofSize: 44, weight: .heavy), color: .black))
            Drawing.drawCentered(video, center: CGPoint(x: disc.midX, y: disc.midY - 1))
            ctx.setBlendMode(.normal)
        }
    }

    // MARK: Celebration

    private func startCelebration(at corner: CGPoint, now: TimeInterval) {
        celebrationStart = now
        lastParticleTime = now
        let toCenter = atan2(H / 2 - corner.y, W / 2 - corner.x)
        particles = (0..<180).map { _ in
            let angle = toCenter + CGFloat.random(in: -0.75...0.75)
            let speed = CGFloat.random(in: 500...1600)
            return Particle(p: corner, v: CGVector(dx: cos(angle) * speed, dy: sin(angle) * speed),
                            rot: .random(in: 0...(.pi * 2)), spin: .random(in: -10...10),
                            size: .random(in: 9...18), hue: .random(in: 0..<1), round: Bool.random())
        }
    }

    private var lastParticleTime: TimeInterval = 0

    private func celebrationLayer(now: TimeInterval) -> CIImage? {
        guard let start = celebrationStart else { return nil }
        let t = now - start
        guard t < Self.celebrationLength else {
            celebrationStart = nil
            particles = []
            return nil
        }
        let dt = CGFloat(min(0.1, max(0, now - lastParticleTime)))
        lastParticleTime = now
        for i in particles.indices {
            particles[i].v.dy -= 850 * dt           // gravity
            particles[i].v.dx *= 1 - 0.6 * dt       // drag
            particles[i].p.x += particles[i].v.dx * dt
            particles[i].p.y += particles[i].v.dy * dt
            particles[i].rot += particles[i].spin * dt
        }
        let fade = t > Self.celebrationLength - 0.7 ? CGFloat((Self.celebrationLength - t) / 0.7) : 1
        let cg = Drawing.card(width: Int(W), height: Int(H)) { ctx, size in
            // Flash
            if t < 0.3 {
                ctx.setFillColor(CGColor(gray: 1, alpha: CGFloat(0.55 * (1 - t / 0.3))))
                ctx.fill(CGRect(origin: .zero, size: size))
            }
            // Confetti
            for p in particles {
                let c = NSColor(hue: p.hue, saturation: 0.9, brightness: 1, alpha: fade).cgColor
                ctx.saveGState()
                ctx.translateBy(x: p.p.x, y: p.p.y)
                ctx.rotate(by: p.rot)
                ctx.setFillColor(c)
                let r = CGRect(x: -p.size / 2, y: -p.size / 4, width: p.size, height: p.size / 2)
                if p.round { ctx.fillEllipse(in: r.insetBy(dx: p.size / 6, dy: -p.size / 8)) } else { ctx.fill(r) }
                ctx.restoreGState()
            }
            // "CORNER!" pops in and wobbles.
            let pop = t < 0.35 ? 0.4 + 0.75 * (t / 0.35) : 1.15 - 0.15 * min(1, (t - 0.35) / 0.25)
            let wobble = sin(t * 9) * 0.05 * max(0, 1 - t / 2)
            let hue = (t * 1.5).truncatingRemainder(dividingBy: 1)
            let color = NSColor(hue: CGFloat(hue), saturation: 0.8, brightness: 1, alpha: fade)
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: 0.7 * fade)
            shadow.shadowBlurRadius = 18
            let str = NSMutableAttributedString(attributedString:
                Drawing.attributed("CORNER!", font: .systemFont(ofSize: 150, weight: .black), color: color))
            str.addAttribute(.shadow, value: shadow, range: NSRange(location: 0, length: str.length))
            ctx.saveGState()
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            ctx.rotate(by: CGFloat(wobble))
            ctx.scaleBy(x: CGFloat(pop), y: CGFloat(pop))
            Drawing.drawCentered(str, center: .zero)
            ctx.restoreGState()
        }
        return cg.map { CIImage(cgImage: $0) }
    }
}
