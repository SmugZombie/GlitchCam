import AppKit
import CoreGraphics

/// CoreGraphics + AppKit text helpers. Safe to use off the main thread.
enum Drawing {
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    static func context(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: max(1, width), height: max(1, height), bitsPerComponent: 8, bytesPerRow: 0,
                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// Runs `body` with an AppKit graphics context bound to `ctx`, so NSString/NSBezierPath drawing works.
    static func withAppKit(_ ctx: CGContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        body()
        NSGraphicsContext.restoreGraphicsState()
    }

    static func attributed(_ text: String, font: NSFont, color: NSColor) -> NSAttributedString {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        return NSAttributedString(string: text.isEmpty ? " " : text, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: para,
        ])
    }

    static func measure(_ str: NSAttributedString, maxWidth: CGFloat = 4000) -> CGSize {
        let r = str.boundingRect(with: CGSize(width: maxWidth, height: 4000), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return CGSize(width: ceil(r.width), height: ceil(r.height))
    }

    /// Draws `str` centered on `center` (call inside `withAppKit`).
    static func drawCentered(_ str: NSAttributedString, center: CGPoint, maxWidth: CGFloat = 4000) {
        let size = measure(str, maxWidth: maxWidth)
        let rect = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        str.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    /// Text on an optional rounded background, tightly sized. Rendered large so it stays sharp when scaled.
    static func textImage(_ text: String, font: NSFont, color: RGBA, background: RGBA, maxWidth: CGFloat = 4000) -> CGImage? {
        let str = attributed(text, font: font, color: color.nsColor)
        let size = measure(str, maxWidth: maxWidth)
        let pad = background.a > 0.001 ? font.pointSize * 0.35 : font.pointSize * 0.08
        let w = Int(size.width + pad * 2), h = Int(size.height + pad * 2)
        guard let ctx = context(width: w, height: h) else { return nil }
        withAppKit(ctx) {
            if background.a > 0.001 {
                background.nsColor.setFill()
                NSBezierPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), xRadius: pad * 0.6, yRadius: pad * 0.6).fill()
            }
            str.draw(with: CGRect(x: pad, y: pad, width: size.width, height: size.height),
                     options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
        return ctx.makeImage()
    }

    static let overlayFontSize: CGFloat = 96

    static func textImage(for overlay: Overlay) -> CGImage? {
        textImage(overlay.text, font: overlay.font.nsFont(size: overlayFontSize, bold: overlay.bold),
                  color: overlay.textColor, background: overlay.background)
    }

    /// Natural width/height of a text overlay's content.
    static func textAspect(for overlay: Overlay) -> Double {
        guard let img = textImage(for: overlay) else { return 3 }
        return Double(img.width) / Double(max(1, img.height))
    }

    /// Full-frame card drawn with CoreGraphics (origin bottom-left).
    static func card(width: Int, height: Int, _ draw: (CGContext, CGSize) -> Void) -> CGImage? {
        guard let ctx = context(width: width, height: height) else { return nil }
        withAppKit(ctx) { draw(ctx, CGSize(width: width, height: height)) }
        return ctx.makeImage()
    }
}
