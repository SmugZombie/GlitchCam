import AVFoundation
import Carbon
import Combine
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    let shared = SharedState()
    let previewLayer = AVSampleBufferDisplayLayer()
    private lazy var pipeline = CameraPipeline(shared: shared)
    private let extensionManager = ExtensionManager()

    @Published var settings: EffectSettings {
        didSet {
            guard settings != oldValue else { return }
            shared.settings = settings
            settings.save()
        }
    }
    @Published var document: OverlayDocument {
        didSet {
            guard document != oldValue else { return }
            if document.scene.active != oldValue.scene.active, document.scene.glitchOnSwitch, !settings.bypass {
                shared.triggerGlitchBurst(seconds: 0.35)
            }
            shared.document = document
            scheduleDocumentSave()
        }
    }
    @Published var selectedOverlayID: UUID?
    private var documentSaveWork: DispatchWorkItem?
    func documentSaveWorkCancel() { documentSaveWork?.cancel() }
    func setDocumentSaveWork(_ work: DispatchWorkItem) { documentSaveWork = work }

    @Published var extensionStatus = "Checking camera extension…"
    @Published var sinkConnected = false
    @Published var cameraDenied = false
    @Published var cameraStalled = false
    @Published var cornerHits = UserDefaults.standard.integer(forKey: "GlitchCam.cornerHits") {
        didSet { UserDefaults.standard.set(cornerHits, forKey: "GlitchCam.cornerHits") }
    }
    @Published var cameras: [AVCaptureDevice] = []
    @Published var frozen = false
    @Published var selectedCameraID: String? = UserDefaults.standard.string(forKey: "GlitchCam.camera") {
        didSet {
            UserDefaults.standard.set(selectedCameraID, forKey: "GlitchCam.camera")
            pipeline.start(cameraID: selectedCameraID)
        }
    }

    init() {
        settings = shared.settings
        document = shared.document
        previewLayer.videoGravity = .resizeAspect
        previewLayer.backgroundColor = NSColor.black.cgColor
    }

    private var started = false

    func start() {
        guard !started else { return }
        started = true
        extensionManager.onStatus = { [weak self] status in
            Task { @MainActor in self?.extensionStatus = status }
        }
        extensionManager.install()

        let layer = previewLayer
        pipeline.onFrame = { sample in
            let renderer = layer.sampleBufferRenderer
            if renderer.status == .failed { renderer.flush() }
            renderer.enqueue(sample)
        }
        pipeline.onCornerHit = { [weak self] in
            Task { @MainActor in self?.cornerHits += 1 }
        }
        pipeline.onCameraStallChange = { [weak self] stalled in
            Task { @MainActor in self?.cameraStalled = stalled }
        }
        pipeline.onSinkConnectionChange = { [weak self] connected in
            Task { @MainActor in self?.sinkConnected = connected }
        }

        registerHotKeys()
        refreshCameras()

        AVCaptureDevice.requestAccess(for: .video) { granted in
            Task { @MainActor in
                self.cameraDenied = !granted
                if granted {
                    self.refreshCameras()
                    self.pipeline.start(cameraID: self.selectedCameraID)
                }
            }
        }
    }

    func refreshCameras() {
        cameras = CameraPipeline.availableCameras()
    }

    func reinstallExtension() { extensionManager.install() }
    func uninstallExtension() { extensionManager.uninstall() }

    // MARK: Triggers

    func glitchBurst() { shared.triggerGlitchBurst() }
    func signalLoss() { shared.triggerSignalLoss() }
    func lagSpike() { shared.triggerLagSpike() }
    func toggleFreeze() { frozen = shared.toggleFreeze() }
    func toggleBypass() { settings.bypass.toggle() }

    private func registerHotKeys() {
        let hk = HotKeyCenter.shared
        hk.register(keyCode: kVK_ANSI_G) { [weak self] in self?.glitchBurst() }
        hk.register(keyCode: kVK_ANSI_S) { [weak self] in self?.signalLoss() }
        hk.register(keyCode: kVK_ANSI_L) { [weak self] in self?.lagSpike() }
        hk.register(keyCode: kVK_ANSI_F) { [weak self] in self?.toggleFreeze() }
        hk.register(keyCode: kVK_ANSI_E) { [weak self] in self?.toggleBypass() }
        hk.register(keyCode: kVK_ANSI_R) { [weak self] in self?.toggleScene(.reconnecting) }
        hk.register(keyCode: kVK_ANSI_O) { [weak self] in self?.toggleScene(.offAir) }
        hk.register(keyCode: kVK_ANSI_B) { [weak self] in self?.toggleScene(.standBy) }
        hk.register(keyCode: kVK_ANSI_N) { [weak self] in self?.setScene(.none) }
        hk.register(keyCode: kVK_ANSI_D) { [weak self] in self?.toggleBounce() }
    }

    // MARK: Presets

    enum Preset: String, CaseIterable, Identifiable {
        case clean = "Clean"
        case badWiFi = "Bad Wi‑Fi"
        case satellite = "Satellite Feed"
        case retroCRT = "Retro CRT"
        case brokenCodec = "Broken Codec"
        case lostSignal = "Lost Signal"
        var id: String { rawValue }
    }

    func apply(_ preset: Preset) {
        var s = EffectSettings()
        switch preset {
        case .clean:
            break
        case .badWiFi:
            s.latencyMode = .random; s.latencyMs = 150; s.latencyMaxMs = 1800
            s.fps = 15; s.freezesPerMinute = 3; s.bandwidthDrops = true
            s.glitchEnabled = true; s.glitchMode = .intermittent; s.glitchIntensity = 0.35
            s.glitchRGBSplit = false; s.glitchTearing = false; s.glitchBlocks = true
        case .satellite:
            s.look = .vintage; s.lookIntensity = 0.7
            s.staticEnabled = true; s.staticSnow = 0.3; s.signalQuality = 0.55
            s.crtEnabled = true; s.crtScanlines = 0.35; s.crtCurvature = 0.25; s.crtBloom = 0.3; s.crtFlicker = 0.3
            s.latencyMode = .fixed; s.latencyMs = 700
        case .retroCRT:
            s.look = .faded; s.lookIntensity = 0.6
            s.crtEnabled = true; s.crtScanlines = 0.6; s.crtCurvature = 0.7; s.crtBloom = 0.5; s.crtFlicker = 0.5
            s.staticEnabled = true; s.staticSnow = 0.12; s.signalQuality = 0.9
        case .brokenCodec:
            s.glitchEnabled = true; s.glitchMode = .constant; s.glitchIntensity = 0.7
            s.latencyMode = .random; s.latencyMs = 100; s.latencyMaxMs = 900
        case .lostSignal:
            s.look = .blackWhite
            s.staticEnabled = true; s.staticSnow = 0.6; s.signalQuality = 0.15
            s.crtEnabled = true; s.crtScanlines = 0.4; s.crtCurvature = 0.4; s.crtBloom = 0.2; s.crtFlicker = 0.6
        }
        settings = s
    }
}
