import Foundation

enum LookFilter: String, CaseIterable, Identifiable, Codable {
    case none, sepia, blackWhite, noir, faded, vintage, instant, greenTerminal
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "None"
        case .sepia: return "Sepia"
        case .blackWhite: return "Black & White"
        case .noir: return "Noir"
        case .faded: return "Faded"
        case .vintage: return "Vintage"
        case .instant: return "Instant"
        case .greenTerminal: return "Green Phosphor"
        }
    }
}

enum GlitchMode: String, CaseIterable, Identifiable, Codable {
    case intermittent, constant
    var id: String { rawValue }
    var label: String { self == .intermittent ? "Random bursts" : "Constant" }
}

enum LatencyMode: String, CaseIterable, Identifiable, Codable {
    case off, fixed, random
    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: return "Off"
        case .fixed: return "Fixed"
        case .random: return "Random"
        }
    }
}

struct EffectSettings: Codable, Equatable {
    var bypass = false

    // Color
    var look: LookFilter = .none
    var lookIntensity = 1.0

    // CRT
    var crtEnabled = false
    var crtScanlines = 0.5
    var crtCurvature = 0.5
    var crtBloom = 0.4
    var crtFlicker = 0.3

    // Satellite / analog static
    var staticEnabled = false
    var staticSnow = 0.25        // constant snow level
    var signalQuality = 0.7      // lower = more dropouts, rolling, color loss

    // Digital glitches
    var glitchEnabled = false
    var glitchMode: GlitchMode = .intermittent
    var glitchIntensity = 0.5
    var glitchRGBSplit = true
    var glitchTearing = true
    var glitchBlocks = true

    // Network simulation
    var latencyMode: LatencyMode = .off
    var latencyMs = 300.0        // fixed latency, or minimum for random
    var latencyMaxMs = 1500.0    // maximum for random
    var fps = 30
    var freezesPerMinute = 0.0
    var bandwidthDrops = false

    static let maxLatencyMs = 4000.0

    private static let key = "GlitchCam.EffectSettings.v1"

    static func load() -> EffectSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(EffectSettings.self, from: data) else { return EffectSettings() }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

/// Thread-safe holder read by the video pipeline, written by the UI and hotkeys.
final class SharedState {
    private let lock = NSLock()
    private var _settings = EffectSettings.load()

    // Momentary triggers (seconds since boot)
    private var _glitchBurstUntil: TimeInterval = 0
    private var _signalLossUntil: TimeInterval = 0
    private var _lagSpikeUntil: TimeInterval = 0
    private var _manualFreeze = false

    var settings: EffectSettings {
        get { lock.lock(); defer { lock.unlock() }; return _settings }
        set { lock.lock(); _settings = newValue; lock.unlock() }
    }

    private var _document = OverlayDocument.load()

    /// Overlays and the active scene.
    var document: OverlayDocument {
        get { lock.lock(); defer { lock.unlock() }; return _document }
        set { lock.lock(); _document = newValue; lock.unlock() }
    }

    struct Triggers {
        var glitchBurstUntil: TimeInterval
        var signalLossUntil: TimeInterval
        var lagSpikeUntil: TimeInterval
        var manualFreeze: Bool
    }

    var triggers: Triggers {
        lock.lock(); defer { lock.unlock() }
        return Triggers(glitchBurstUntil: _glitchBurstUntil, signalLossUntil: _signalLossUntil,
                        lagSpikeUntil: _lagSpikeUntil, manualFreeze: _manualFreeze)
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func triggerGlitchBurst(seconds: TimeInterval = 1.5) {
        lock.lock(); _glitchBurstUntil = now + seconds; lock.unlock()
    }

    func triggerSignalLoss(seconds: TimeInterval = 2.0) {
        lock.lock(); _signalLossUntil = now + seconds; lock.unlock()
    }

    func triggerLagSpike(seconds: TimeInterval = 4.0) {
        lock.lock(); _lagSpikeUntil = now + seconds; lock.unlock()
    }

    private var _cornerShotToken = 0
    /// Bumped to ask the bouncing logo to line up a corner hit.
    var cornerShotToken: Int { lock.lock(); defer { lock.unlock() }; return _cornerShotToken }
    func requestCornerShot() { lock.lock(); _cornerShotToken += 1; lock.unlock() }

    @discardableResult
    func toggleFreeze() -> Bool {
        lock.lock(); defer { lock.unlock() }
        _manualFreeze.toggle()
        return _manualFreeze
    }

    var isFrozen: Bool {
        lock.lock(); defer { lock.unlock() }
        return _manualFreeze
    }
}
