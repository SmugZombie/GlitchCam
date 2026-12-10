// Renders the GlitchCam app icon and writes the AppIcon asset catalog.
// Usage: swift tools/make-icon.swift App/Assets.xcassets
import AppKit
import CoreGraphics

let S: CGFloat = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func ctx(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

// macOS icon grid: 824pt body centered in 1024 with ~185pt corners.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
let center = CGPoint(x: 512, y: 520)

/// The camera lens in one flat color (used for the colored glitch ghosts).
func lensMask(_ color: CGColor) -> CGImage {
    let c = ctx(Int(S), Int(S))
    c.setFillColor(color)
    c.addEllipse(in: CGRect(x: center.x - 272, y: center.y - 272, width: 544, height: 544))
    c.fillPath()
    return c.makeImage()!
}

/// The full-detail lens.
func lens() -> CGImage {
    let c = ctx(Int(S), Int(S))
    func circle(_ r: CGFloat) -> CGRect { CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2) }
    func radial(_ r: CGFloat, _ colors: [CGColor], _ locs: [CGFloat], offset: CGPoint = .zero) {
        c.saveGState()
        c.addEllipse(in: circle(r)); c.clip()
        let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locs)!
        let start = CGPoint(x: center.x + offset.x, y: center.y + offset.y)
        c.drawRadialGradient(g, startCenter: start, startRadius: 0, endCenter: center, endRadius: r, options: .drawsAfterEndLocation)
        c.restoreGState()
    }
    // Barrel
    radial(272, [rgb(0.32, 0.32, 0.38), rgb(0.12, 0.12, 0.16)], [0.6, 1])
    c.setStrokeColor(rgb(1, 1, 1, 0.18)); c.setLineWidth(6)
    c.strokeEllipse(in: circle(266))
    // Grip ring ticks
    c.saveGState()
    c.translateBy(x: center.x, y: center.y)
    for i in 0..<48 {
        c.saveGState(); c.rotate(by: CGFloat(i) * .pi / 24)
        c.setFillColor(rgb(0, 0, 0, 0.35)); c.fill(CGRect(x: -3, y: 226, width: 6, height: 30))
        c.restoreGState()
    }
    c.restoreGState()
    // Inner bezel and glass
    radial(214, [rgb(0.05, 0.05, 0.07), rgb(0.02, 0.02, 0.03)], [0, 1])
    radial(178, [rgb(0.30, 0.10, 0.55), rgb(0.06, 0.08, 0.28), rgb(0.01, 0.01, 0.05)], [0, 0.55, 1], offset: CGPoint(x: -40, y: 40))
    radial(92, [rgb(0.02, 0.02, 0.04), rgb(0, 0, 0)], [0, 1])
    // Iris tint
    c.setStrokeColor(rgb(0.25, 0.9, 1, 0.35)); c.setLineWidth(5)
    c.strokeEllipse(in: circle(130))
    // Reflections
    c.setFillColor(rgb(1, 1, 1, 0.85))
    c.fillEllipse(in: CGRect(x: center.x - 112, y: center.y + 52, width: 74, height: 50))
    c.setFillColor(rgb(1, 1, 1, 0.35))
    c.fillEllipse(in: CGRect(x: center.x + 58, y: center.y - 98, width: 34, height: 24))
    return c.makeImage()!
}

func renderIcon() -> CGImage {
    let c = ctx(Int(S), Int(S))
    // Drop shadow + body
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0, 0, 0.45))
    c.addPath(bodyPath); c.setFillColor(rgb(0.05, 0.04, 0.1)); c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(bodyPath); c.clip()
    let bg = CGGradient(colorsSpace: space, colors: [rgb(0.17, 0.08, 0.32), rgb(0.04, 0.03, 0.09)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Compose lens with RGB-split ghosts into one layer
    let layer = ctx(Int(S), Int(S))
    layer.setBlendMode(.screen)
    layer.draw(lensMask(rgb(0, 0.85, 1, 0.9)), in: CGRect(x: -26, y: 4, width: S, height: S))
    layer.draw(lensMask(rgb(1, 0.1, 0.55, 0.9)), in: CGRect(x: 26, y: -4, width: S, height: S))
    layer.setBlendMode(.normal)
    layer.draw(lens(), in: CGRect(x: 0, y: 0, width: S, height: S))
    let composed = layer.makeImage()!

    // Draw the layer in horizontal strips; glitch bands are displaced sideways.
    let bands: [(y: CGFloat, h: CGFloat, dx: CGFloat)] = [(612, 34, 58), (430, 22, -46), (338, 14, 30)]
    var y: CGFloat = 0
    while y < S {
        let band = bands.first { y >= $0.y && y < $0.y + $0.h }
        let h: CGFloat = band?.h ?? (bands.map { $0.y }.filter { $0 > y }.min().map { $0 - y } ?? (S - y))
        let dx = band?.dx ?? 0
        c.saveGState()
        c.clip(to: CGRect(x: 0, y: y, width: S, height: h))
        c.draw(composed, in: CGRect(x: dx, y: 0, width: S, height: S))
        if band != nil {  // tint displaced strips
            c.setBlendMode(.screen)
            c.setFillColor(dx > 0 ? rgb(0, 0.6, 0.8, 0.25) : rgb(0.8, 0, 0.5, 0.25))
            c.fill(CGRect(x: center.x - 300 + dx, y: y, width: 600, height: h))
        }
        c.restoreGState()
        y += h
    }

    // Scanlines
    c.setFillColor(rgb(0, 0, 0, 0.22))
    var sy: CGFloat = 100
    while sy < 924 { c.fill(CGRect(x: 100, y: sy, width: 824, height: 4)); sy += 10 }

    // REC dot
    c.setShadow(offset: .zero, blur: 24, color: rgb(1, 0.15, 0.2, 0.9))
    c.setFillColor(rgb(1, 0.18, 0.25))
    c.fillEllipse(in: CGRect(x: 768, y: 770, width: 64, height: 64))
    c.setShadow(offset: .zero, blur: 0, color: nil)

    // Glass sheen on the body
    let sheen = CGGradient(colorsSpace: space, colors: [rgb(1, 1, 1, 0.10), rgb(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 600), options: [])
    c.restoreGState()

    // Hairline edge
    c.addPath(bodyPath); c.setStrokeColor(rgb(1, 1, 1, 0.12)); c.setLineWidth(3); c.strokePath()
    return c.makeImage()!
}

func png(_ img: CGImage, size: Int, to url: URL) {
    let c = ctx(size, size)
    c.interpolationQuality = .high
    c.draw(img, in: CGRect(x: 0, y: 0, width: size, height: size))
    let rep = NSBitmapImageRep(cgImage: c.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "App/Assets.xcassets")
let set = out.appendingPathComponent("AppIcon.appiconset")
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
try! #"{ "info" : { "author" : "xcode", "version" : 1 } }"#.write(to: out.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)

let icon = renderIcon()
var images: [String] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        png(icon, size: pt * scale, to: set.appendingPathComponent(name))
        images.append(#"    { "filename" : "\#(name)", "idiom" : "mac", "scale" : "\#(scale)x", "size" : "\#(pt)x\#(pt)" }"#)
    }
}
let json = "{\n  \"images\" : [\n" + images.joined(separator: ",\n") + "\n  ],\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n"
try! json.write(to: set.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("Wrote \(set.path)")
