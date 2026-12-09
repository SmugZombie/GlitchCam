import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Turns a clean camera frame into a degraded one. Not thread-safe: call from the video queue only.
final class EffectsEngine {
    let rect: CGRect

    // Digital glitch scheduling
    private var nextBurstAt: TimeInterval = 0
    private var burstUntil: TimeInterval = 0

    // Satellite signal model
    private var signal: Double = 1
    private var signalTarget: Double = 1
    private var nextSignalChange: TimeInterval = 0
    private var dropoutUntil: TimeInterval = 0
    private var rollOffset: CGFloat = 0
    private var rollSpeed: CGFloat = 0
    private var rollUntil: TimeInterval = 0

    // Bandwidth drop episodes
    private var lowResUntil: TimeInterval = 0
    private var nextLowResAt: TimeInterval = 0
    private var lowResScale: CGFloat = 0.25

    // Latency model
    private var currentLatency: Double = 0
    private var latencyTarget: Double = 0
    private var nextLatencyChange: TimeInterval = 0

    // Random freezes
    private var freezeUntil: TimeInterval = 0

    init(width: CGFloat, height: CGFloat) {
        rect = CGRect(x: 0, y: 0, width: width, height: height)
    }

    // MARK: - Timing decisions (used by the pipeline)

    /// Latency in milliseconds that should be applied right now.
    func latency(settings s: EffectSettings, triggers t: SharedState.Triggers, now: TimeInterval, dt: Double) -> Double {
        var target: Double
        switch s.latencyMode {
        case .off:
            target = 0
            currentLatency = 0
        case .fixed:
            target = s.latencyMs
            currentLatency = target
        case .random:
            let lo = min(s.latencyMs, s.latencyMaxMs), hi = max(s.latencyMs, s.latencyMaxMs)
            if now >= nextLatencyChange {
                // Mostly hover near the low end, with occasional long stalls - like real congestion.
                let r = Double.random(in: 0...1)
                latencyTarget = lo + (hi - lo) * (r < 0.6 ? r * 0.4 : r)
                nextLatencyChange = now + Double.random(in: 1.0...6.0)
            }
            // Latency grows quickly (video stalls) and shrinks quickly (video jumps ahead).
            let rate = 900.0 * dt
            currentLatency += max(-rate, min(rate, latencyTarget - currentLatency))
            target = currentLatency
        }
        if t.lagSpikeUntil > now { target += 2000 }
        return min(target, EffectSettings.maxLatencyMs)
    }

    /// Whether the output should hold the previous frame right now.
    func shouldFreeze(settings s: EffectSettings, triggers t: SharedState.Triggers, now: TimeInterval, dt: Double) -> Bool {
        if t.manualFreeze { return true }
        if s.freezesPerMinute > 0, now >= freezeUntil,
           Double.random(in: 0...1) < s.freezesPerMinute / 60.0 * dt {
            freezeUntil = now + Double.random(in: 0.4...3.0)
        }
        return now < freezeUntil
    }

    // MARK: - Image processing

    func process(_ input: CIImage, previous: CIImage?, settings s: EffectSettings,
                 triggers t: SharedState.Triggers, now: TimeInterval, dt: Double) -> CIImage {
        var img = input

        img = applyLook(img, s)

        if s.bandwidthDrops { img = applyBandwidth(img, now: now) }

        let manualBurst = t.glitchBurstUntil > now
        if s.glitchEnabled || manualBurst {
            img = applyGlitch(img, previous: previous, s: s, now: now, forced: manualBurst)
        }

        let manualLoss = t.signalLossUntil > now
        if s.staticEnabled || manualLoss {
            img = applyStatic(img, s: s, now: now, dt: dt, forcedLoss: manualLoss)
        }

        if s.crtEnabled { img = applyCRT(img, s: s, now: now) }

        return img.cropped(to: rect)
    }

    // MARK: Color looks

    private func applyLook(_ img: CIImage, _ s: EffectSettings) -> CIImage {
        let filtered: CIImage
        switch s.look {
        case .none: return img
        case .sepia: filtered = img.applyingFilter("CISepiaTone", parameters: [kCIInputIntensityKey: 1.0])
        case .blackWhite: filtered = img.applyingFilter("CIPhotoEffectMono", parameters: [:])
        case .noir: filtered = img.applyingFilter("CIPhotoEffectNoir", parameters: [:])
        case .faded: filtered = img.applyingFilter("CIPhotoEffectFade", parameters: [:])
        case .vintage: filtered = img.applyingFilter("CIPhotoEffectTransfer", parameters: [:])
        case .instant: filtered = img.applyingFilter("CIPhotoEffectInstant", parameters: [:])
        case .greenTerminal:
            filtered = img.applyingFilter("CIPhotoEffectMono", parameters: [:]).applyingFilter("CIFalseColor", parameters: [
                "inputColor0": CIColor(red: 0, green: 0.03, blue: 0),
                "inputColor1": CIColor(red: 0.35, green: 1.0, blue: 0.45),
            ])
        }
        if s.lookIntensity >= 0.999 { return filtered }
        return img.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: filtered,
            kCIInputTimeKey: s.lookIntensity,
        ]).cropped(to: rect)
    }

    // MARK: Bandwidth (resolution drops)

    private func applyBandwidth(_ img: CIImage, now: TimeInterval) -> CIImage {
        if nextLowResAt == 0 { nextLowResAt = now + Double.random(in: 5...15) }
        if now >= nextLowResAt && now >= lowResUntil {
            lowResUntil = now + Double.random(in: 2...8)
            lowResScale = CGFloat.random(in: 0.08...0.3)
            nextLowResAt = lowResUntil + Double.random(in: 8...30)
        }
        guard now < lowResUntil else { return img }
        return lowRes(img, scale: lowResScale)
    }

    private func lowRes(_ img: CIImage, scale: CGFloat) -> CIImage {
        let small = img.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0])
        let actual = small.extent.width / rect.width
        return small.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: 1 / actual, y: 1 / actual))
            .cropped(to: rect)
    }

    // MARK: Digital glitches

    private func applyGlitch(_ img: CIImage, previous: CIImage?, s: EffectSettings, now: TimeInterval, forced: Bool) -> CIImage {
        let intensity = forced ? max(0.7, s.glitchIntensity) : s.glitchIntensity
        var active = forced
        if !forced {
            switch s.glitchMode {
            case .constant:
                active = Double.random(in: 0...1) < 0.35 + 0.6 * intensity
            case .intermittent:
                if nextBurstAt == 0 { nextBurstAt = now + Double.random(in: 1...4) }
                if now >= nextBurstAt && now >= burstUntil {
                    burstUntil = now + Double.random(in: 0.15...(0.3 + 1.4 * intensity))
                    nextBurstAt = burstUntil + Double.random(in: 1.5...12) * (1.6 - intensity)
                }
                active = now < burstUntil && Double.random(in: 0...1) < 0.85
            }
        }
        guard active else { return img }

        let strength = CGFloat(intensity) * CGFloat.random(in: 0.4...1.0)
        // When glitches are triggered by hotkey with the section disabled, use every effect.
        let useAll = !s.glitchEnabled
        var out = img

        if useAll || s.glitchBlocks {
            out = macroblocks(out, previous: previous, count: Int(2 + 16 * strength))
        }
        if useAll || s.glitchTearing {
            out = tear(out, bands: Int(1 + 7 * strength), maxShift: 20 + 160 * strength, maxHeight: 10 + 70 * strength)
        }
        if useAll || s.glitchRGBSplit {
            let dx = CGFloat.random(in: 4...(6 + 30 * strength)) * (Bool.random() ? 1 : -1)
            out = rgbSplit(out, dx: dx, dy: CGFloat.random(in: -3...3))
        }
        return out
    }

    private func channel(_ img: CIImage, r: CGFloat, g: CGFloat, b: CGFloat) -> CIImage {
        img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
    }

    func rgbSplit(_ img: CIImage, dx: CGFloat, dy: CGFloat) -> CIImage {
        let c = img.clampedToExtent()
        let red = channel(c, r: 1, g: 0, b: 0).transformed(by: CGAffineTransform(translationX: dx, y: dy))
        let green = channel(c, r: 0, g: 1, b: 0)
        let blue = channel(c, r: 0, g: 0, b: 1).transformed(by: CGAffineTransform(translationX: -dx, y: -dy))
        return red
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: green])
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: blue])
            .cropped(to: rect)
    }

    private func tear(_ img: CIImage, bands: Int, maxShift: CGFloat, maxHeight: CGFloat) -> CIImage {
        let base = img.clampedToExtent()
        var out = img
        for _ in 0..<bands {
            let h = CGFloat.random(in: 2...max(3, maxHeight))
            let y = CGFloat.random(in: 0...(rect.height - h))
            let dx = CGFloat.random(in: -maxShift...maxShift)
            let band = base.transformed(by: CGAffineTransform(translationX: dx, y: 0))
                .cropped(to: CGRect(x: 0, y: y, width: rect.width, height: h))
            out = band.composited(over: out)
        }
        return out
    }

    /// Video-codec style corruption: pixelated, stale, smeared or green/magenta blocks on a 16px grid.
    private func macroblocks(_ img: CIImage, previous: CIImage?, count: Int) -> CIImage {
        var out = img
        let pixelated = img.applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: 24, kCIInputCenterKey: CIVector(x: 0, y: 0)])
        for _ in 0..<count {
            let w = CGFloat(16 * Int.random(in: 2...12)), h = CGFloat(16 * Int.random(in: 1...6))
            let x = CGFloat(16 * Int.random(in: 0...Int((rect.width - w) / 16)))
            let y = CGFloat(16 * Int.random(in: 0...Int((rect.height - h) / 16)))
            let block = CGRect(x: x, y: y, width: w, height: h)
            let patch: CIImage
            switch Int.random(in: 0..<10) {
            case 0...2:
                patch = pixelated.cropped(to: block)
            case 3...4:
                // Stale block from the previous output frame.
                patch = (previous ?? pixelated).cropped(to: block)
            case 5...7:
                // Smear: stretch the top row of the block downwards.
                let row = img.cropped(to: CGRect(x: x, y: y + h - 1, width: w, height: 1))
                patch = row
                    .transformed(by: CGAffineTransform(translationX: 0, y: -(y + h - 1))
                        .concatenating(CGAffineTransform(scaleX: 1, y: h))
                        .concatenating(CGAffineTransform(translationX: 0, y: y)))
                    .cropped(to: block)
            default:
                // Classic decoder error tint.
                let green = Bool.random()
                patch = pixelated.applyingFilter("CIColorMatrix", parameters: [
                    "inputBiasVector": green ? CIVector(x: -0.3, y: 0.35, z: -0.3, w: 0) : CIVector(x: 0.35, y: -0.3, z: 0.35, w: 0),
                ]).cropped(to: block)
            }
            out = patch.composited(over: out)
        }
        return out
    }

    // MARK: Satellite / analog static

    private func applyStatic(_ img: CIImage, s: EffectSettings, now: TimeInterval, dt: Double, forcedLoss: Bool) -> CIImage {
        let q = s.staticEnabled ? s.signalQuality : 1.0

        // Signal strength drifts around the chosen quality.
        if now >= nextSignalChange {
            signalTarget = min(1, max(0, q + Double.random(in: -0.6...0.3) * (1.1 - q)))
            nextSignalChange = now + Double.random(in: 0.5...4)
        }
        signal += (signalTarget - signal) * min(1, dt * 2.5)

        // Occasional total dropouts on weak links.
        if now >= dropoutUntil, Double.random(in: 0...1) < pow(1 - q, 2) * 0.6 * dt {
            dropoutUntil = now + Double.random(in: 0.2...1.8)
        }
        let dropout = forcedLoss || now < dropoutUntil
        let weakness = dropout ? 1.0 : (1 - signal)

        var out = img

        // Color fades out first as the signal weakens.
        if weakness > 0.15 {
            out = out.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: max(0, 1 - (weakness - 0.15) * 1.6),
                kCIInputContrastKey: 1 - weakness * 0.3,
                kCIInputBrightnessKey: weakness * 0.05,
            ])
        }

        // Horizontal hold wobble.
        if weakness > 0.3 {
            out = tear(out, bands: Int(weakness * 12), maxShift: CGFloat(weakness) * 25, maxHeight: 40)
        }

        // Vertical roll.
        if now >= rollUntil, weakness > 0.5, Double.random(in: 0...1) < weakness * 0.4 * dt {
            rollUntil = now + Double.random(in: 0.4...2.0)
            rollSpeed = CGFloat.random(in: 300...1400)
        }
        if now < rollUntil {
            rollOffset = (rollOffset + rollSpeed * CGFloat(dt)).truncatingRemainder(dividingBy: rect.height)
            out = roll(out, offset: rollOffset)
        } else {
            rollOffset = 0
        }

        // Interference lines.
        let lines = Int(weakness * 8) + (Double.random(in: 0...1) < s.staticSnow * 0.3 ? 1 : 0)
        for _ in 0..<lines {
            let h = CGFloat.random(in: 1...3)
            let y = CGFloat.random(in: 0...rect.height)
            let line = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: CGFloat.random(in: 0.2...0.7)))
                .cropped(to: CGRect(x: 0, y: y, width: rect.width, height: h))
            out = line.composited(over: out)
        }

        // Snow.
        let snowLevel = dropout ? 0.97 : min(1, s.staticSnow * 0.55 + pow(weakness, 1.5) * 0.9)
        if snowLevel > 0.01 {
            out = snow(alpha: snowLevel).composited(over: out)
        }
        return out
    }

    private func roll(_ img: CIImage, offset: CGFloat) -> CIImage {
        let a = img.transformed(by: CGAffineTransform(translationX: 0, y: -offset))
        let b = img.transformed(by: CGAffineTransform(translationX: 0, y: rect.height - offset))
        let bar = CIImage(color: .black).cropped(to: CGRect(x: 0, y: rect.height - offset - 14, width: rect.width, height: 28))
        return bar.composited(over: a.composited(over: b)).cropped(to: rect)
    }

    private func snow(alpha: Double) -> CIImage {
        let grain = CGFloat.random(in: 1.6...2.4)
        let noise = CIFilter.randomGenerator().outputImage!
            .transformed(by: CGAffineTransform(translationX: CGFloat.random(in: 0...2000), y: CGFloat.random(in: 0...2000)))
            .samplingNearest()
            .transformed(by: CGAffineTransform(scaleX: grain, y: grain * 0.8))
        return noise.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(alpha)),
        ]).cropped(to: rect)
    }

    // MARK: CRT

    private func applyCRT(_ img: CIImage, s: EffectSettings, now: TimeInterval) -> CIImage {
        var out = img

        // Slight convergence error.
        out = rgbSplit(out, dx: 1.5, dy: 0)

        if s.crtBloom > 0 {
            out = out.applyingFilter("CIBloom", parameters: [kCIInputRadiusKey: 8 + 10 * s.crtBloom, kCIInputIntensityKey: s.crtBloom])
                .cropped(to: rect)
        }

        // Scanlines.
        if s.crtScanlines > 0 {
            let stripes = CIFilter(name: "CIStripesGenerator", parameters: [
                "inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: CGFloat(s.crtScanlines * 0.75)),
                "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0),
                "inputWidth": 1.5,
                "inputSharpness": 0.4,
            ])!.outputImage!
                .transformed(by: CGAffineTransform(rotationAngle: .pi / 2))
                .cropped(to: rect)
            out = stripes.composited(over: out)
        }

        // Flicker and a slow rolling brightness band.
        if s.crtFlicker > 0 {
            let flicker = Double.random(in: -0.025...0.025) * s.crtFlicker + sin(now * 50) * 0.008 * s.crtFlicker
            out = out.applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: flicker])
            let bandY = CGFloat((now * 70).truncatingRemainder(dividingBy: Double(rect.height + 240))) - 120
            let bandColor = CIColor(red: 1, green: 1, blue: 1, alpha: CGFloat(0.05 * s.crtFlicker))
            let clear = CIColor(red: 1, green: 1, blue: 1, alpha: 0)
            let up = CIFilter(name: "CISmoothLinearGradient", parameters: [
                "inputPoint0": CIVector(x: 0, y: bandY), "inputPoint1": CIVector(x: 0, y: bandY + 60),
                "inputColor0": bandColor, "inputColor1": clear,
            ])!.outputImage!.cropped(to: CGRect(x: 0, y: bandY, width: rect.width, height: 60))
            let down = CIFilter(name: "CISmoothLinearGradient", parameters: [
                "inputPoint0": CIVector(x: 0, y: bandY), "inputPoint1": CIVector(x: 0, y: bandY - 60),
                "inputColor0": bandColor, "inputColor1": clear,
            ])!.outputImage!.cropped(to: CGRect(x: 0, y: bandY - 60, width: rect.width, height: 60))
            out = up.composited(over: down.composited(over: out))
        }

        // Curved glass: bulge, vignette and rounded black bezel.
        if s.crtCurvature > 0 {
            let c = CIVector(x: rect.midX, y: rect.midY)
            out = out.applyingFilter("CIBumpDistortion", parameters: [
                kCIInputCenterKey: c, kCIInputRadiusKey: rect.width * 0.85, kCIInputScaleKey: 0.3 * s.crtCurvature,
            ]).cropped(to: rect)
            out = out.applyingFilter("CIVignette", parameters: [kCIInputIntensityKey: 1.4 * s.crtCurvature, kCIInputRadiusKey: 1.6])
            let inset = CGFloat(6 + 22 * s.crtCurvature)
            let mask = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
                "inputExtent": CIVector(cgRect: rect.insetBy(dx: inset, dy: inset)),
                "inputRadius": 30 + 90 * s.crtCurvature,
                "inputColor": CIColor.white,
            ])!.outputImage!
            out = out.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: CIImage(color: .black).cropped(to: rect),
                kCIInputMaskImageKey: mask,
            ])
        }
        return out.cropped(to: rect)
    }
}
