import AppKit
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Colors

struct RGBA: Codable, Equatable, Hashable {
    var r: Double, g: Double, b: Double, a: Double

    static let white = RGBA(r: 1, g: 1, b: 1, a: 1)
    static let black = RGBA(r: 0, g: 0, b: 0, a: 1)
    static let clear = RGBA(r: 0, g: 0, b: 0, a: 0)

    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

    var color: Color {
        get { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
    }

    init(r: Double, g: Double, b: Double, a: Double) { self.r = r; self.g = g; self.b = b; self.a = a }

    init(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .white
        self.init(r: ns.redComponent, g: ns.greenComponent, b: ns.blueComponent, a: ns.alphaComponent)
    }
}

extension Binding where Value == RGBA {
    var color: Binding<Color> {
        Binding<Color>(get: { wrappedValue.color }, set: { wrappedValue = RGBA($0) })
    }
}

// MARK: - Overlays

enum OverlayKind: String, Codable { case image, text }

enum OverlayFont: String, Codable, CaseIterable, Identifiable {
    case system, rounded, mono, serif
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "System"
        case .rounded: return "Rounded"
        case .mono: return "Monospaced"
        case .serif: return "Serif"
        }
    }

    func nsFont(size: CGFloat, bold: Bool) -> NSFont {
        let weight: NSFont.Weight = bold ? .bold : .regular
        switch self {
        case .system:
            return .systemFont(ofSize: size, weight: weight)
        case .mono:
            return .monospacedSystemFont(ofSize: size, weight: weight)
        case .rounded, .serif:
            let base = NSFont.systemFont(ofSize: size, weight: weight)
            let design: NSFontDescriptor.SystemDesign = self == .rounded ? .rounded : .serif
            if let desc = base.fontDescriptor.withDesign(design), let f = NSFont(descriptor: desc, size: size) { return f }
            return base
        }
    }
}

/// A layer drawn on top of the video. Geometry is normalized to the 16:9 output, origin top-left.
struct Overlay: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var kind: OverlayKind
    var imageFile: String?

    var text = ""
    var font: OverlayFont = .system
    var bold = true
    var textColor = RGBA.white
    var background = RGBA(r: 0, g: 0, b: 0, a: 0.55)

    var x = 0.35, y = 0.35, w = 0.3, h = 0.3
    var opacity = 1.0
    var visible = true
    var affectedByEffects = true
    var lockAspect = false
    /// Natural pixel aspect ratio (width / height) of the content.
    var aspect = 1.0

    var outputAspect: Double { (w * Double(CameraPipeline.width)) / (h * Double(CameraPipeline.height)) }

    /// Normalized height that keeps the natural aspect for the current width.
    mutating func fitHeightToAspect() {
        h = (w * Double(CameraPipeline.width)) / (aspect * Double(CameraPipeline.height))
    }
}

// MARK: - Scenes

enum SceneKind: String, Codable, CaseIterable, Identifiable {
    case none, reconnecting, offAir, standBy, noSignal, customImage, customText
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "Live Camera"
        case .reconnecting: return "Reconnecting…"
        case .offAir: return "Off Air (Color Bars)"
        case .standBy: return "Please Stand By"
        case .noSignal: return "No Signal"
        case .customImage: return "Custom Image"
        case .customText: return "Custom Text"
        }
    }
    var symbol: String {
        switch self {
        case .none: return "video"
        case .reconnecting: return "wifi.exclamationmark"
        case .offAir: return "tv"
        case .standBy: return "exclamationmark.triangle"
        case .noSignal: return "antenna.radiowaves.left.and.right.slash"
        case .customImage: return "photo"
        case .customText: return "textformat"
        }
    }
    var hotkey: String? {
        switch self {
        case .none: return "⌃⌥⌘N"
        case .reconnecting: return "⌃⌥⌘R"
        case .offAir: return "⌃⌥⌘O"
        case .standBy: return "⌃⌥⌘B"
        default: return nil
        }
    }
}

struct SceneSettings: Codable, Equatable {
    var active: SceneKind = .none
    var glitchOnSwitch = true

    var reconnectingTitle = "Reconnecting…"
    var reconnectingSubtitle = "Your network connection is unstable"
    var offAirCaption = ""
    var standByTitle = "PLEASE STAND BY"
    var standBySubtitle = "We are experiencing technical difficulties"
    var noSignalText = "NO SIGNAL"

    var customImageFile: String?
    var customImageFill = true

    var customText = "Be right back"
    var customTextFont: OverlayFont = .rounded
    var customTextColor = RGBA.white
    var customBackground = RGBA(r: 0.1, g: 0.1, b: 0.14, a: 1)
}

// MARK: - Bouncing logo

enum BounceBackground: String, Codable, CaseIterable, Identifiable {
    case overCamera, dark
    var id: Self { self }
    var label: String { self == .overCamera ? "Over camera" : "Dark screen" }
}

enum BounceColorMode: String, Codable, CaseIterable, Identifiable {
    case rainbow, onBounce, original
    var id: Self { self }
    var label: String {
        switch self {
        case .rainbow: return "Rainbow"
        case .onBounce: return "New color each bounce"
        case .original: return "Original colors"
        }
    }
}

/// The DVD-player-style bouncing logo.
struct BounceSettings: Codable, Equatable {
    var enabled = false
    var background: BounceBackground = .overCamera
    /// Custom logo in the image library; nil uses the built-in DVD logo.
    var logoFile: String?
    /// Logo width as a fraction of the frame width.
    var size = 0.22
    /// 0...1, mapped to pixels per second.
    var speed = 0.35
    var colorMode: BounceColorMode = .rainbow
    /// Seconds for one trip around the color wheel.
    var rainbowCycle = 6.0
    var celebrate = true
    var affectedByEffects = true

    var pixelsPerSecond: Double { 60 + speed * 420 }
}

struct OverlayDocument: Codable, Equatable {
    var overlays: [Overlay] = []
    var scene = SceneSettings()
    var bounce = BounceSettings()

    private static let key = "GlitchCam.Overlays.v1"

    static func load() -> OverlayDocument {
        guard let data = UserDefaults.standard.data(forKey: key),
              var doc = try? JSONDecoder().decode(OverlayDocument.self, from: data) else { return OverlayDocument() }
        doc.scene.active = .none // never come back up in a scene
        return doc
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

// MARK: - Image library

/// Imported images are copied into Application Support so overlays survive the originals moving.
enum ImageLibrary {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("GlitchCam/Images", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func url(for file: String) -> URL { directory.appendingPathComponent(file) }

    /// Shows an open panel and imports the chosen image. Returns (file name, pixel aspect).
    @MainActor
    static func pickAndImport() -> (file: String, aspect: Double, name: String)? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Choose an image (PNG with transparency works best for overlays)"
        guard panel.runModal() == .OK, let src = panel.url else { return nil }
        let ext = src.pathExtension.isEmpty ? "png" : src.pathExtension.lowercased()
        let file = "\(UUID().uuidString).\(ext)"
        do {
            try FileManager.default.copyItem(at: src, to: url(for: file))
        } catch {
            NSAlert(error: error).runModal()
            return nil
        }
        let size = pixelSize(of: url(for: file)) ?? CGSize(width: 1, height: 1)
        return (file, Double(size.width / max(1, size.height)), src.deletingPathExtension().lastPathComponent)
    }

    static func pixelSize(of url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double,
              let h = props[kCGImagePropertyPixelHeight] as? Double else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// Loads an image downscaled to at most `maxPixel` on its long side, orientation applied.
    static func loadCGImage(file: String, maxPixel: Int = 1920) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url(for: file) as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    static func delete(file: String) {
        try? FileManager.default.removeItem(at: url(for: file))
    }
}


// MARK: - Tolerant decoding
// Settings saved by older versions lack newer keys; missing keys fall back to defaults
// instead of failing (which would wipe the user's overlays).

private extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, or fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }
}

extension OverlayDocument {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        overlays = c.value(.overlays, or: overlays)
        scene = c.value(.scene, or: scene)
        bounce = c.value(.bounce, or: bounce)
    }
}

extension BounceSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        enabled = c.value(.enabled, or: enabled)
        background = c.value(.background, or: background)
        logoFile = c.value(.logoFile, or: logoFile)
        size = c.value(.size, or: size)
        speed = c.value(.speed, or: speed)
        colorMode = c.value(.colorMode, or: colorMode)
        rainbowCycle = c.value(.rainbowCycle, or: rainbowCycle)
        celebrate = c.value(.celebrate, or: celebrate)
        affectedByEffects = c.value(.affectedByEffects, or: affectedByEffects)
    }
}
