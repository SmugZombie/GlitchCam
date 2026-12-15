import AVFoundation
import SwiftUI

enum SidePanel: String, CaseIterable, Identifiable {
    case effects = "Effects", overlays = "Overlays", scenes = "Scenes", bounce = "Bounce"
    var id: String { rawValue }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var panel: SidePanel = .effects

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                PreviewView(layer: model.previewLayer)
                    .overlay { OverlayEditor() }
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(alignment: .topLeading) {
                        Text(model.settings.bypass ? "EFFECTS OFF" : (model.document.scene.active == .none ? "LIVE OUTPUT" : "SCENE: \(model.document.scene.active.label.uppercased())"))
                            .font(.caption.bold())
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(model.settings.bypass ? Color.gray : Color.red, in: Capsule())
                            .foregroundStyle(.white)
                            .padding(10)
                            .allowsHitTesting(false)
                    }

                StatusRows()

                Text("Triggers").font(.headline)
                HStack {
                    Button("Glitch Burst") { model.glitchBurst() }.help("⌃⌥⌘G")
                    Button("Signal Loss") { model.signalLoss() }.help("⌃⌥⌘S")
                    Button("Lag Spike") { model.lagSpike() }.help("⌃⌥⌘L")
                    Button(model.frozen ? "Unfreeze" : "Freeze") { model.toggleFreeze() }.help("⌃⌥⌘F")
                    Spacer()
                    Toggle("Effects", isOn: Binding(get: { !model.settings.bypass },
                                                    set: { model.settings.bypass = !$0 }))
                        .toggleStyle(.switch).help("⌃⌥⌘E. Off = clean camera: no effects, overlays or scenes.")
                }
                Text("Scenes").font(.headline)
                SceneButtons(columns: 4)

                Text("Hotkeys work from any app: ⌃⌥⌘ + G glitch · S signal loss · L lag spike · F freeze · E effects on/off · R reconnecting · O off air · B stand by · N back to live · D bouncing logo")
                    .font(.caption).foregroundStyle(.secondary)

                Text("Presets").font(.headline)
                HStack {
                    ForEach(AppModel.Preset.allCases) { p in
                        Button(p.rawValue) { model.apply(p) }
                    }
                }
                Spacer()
            }
            .padding(20)
            .frame(minWidth: 560)

            Divider()

            VStack(spacing: 0) {
                Picker("", selection: $panel) {
                    ForEach(SidePanel.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(12)
                switch panel {
                case .effects: ControlsForm()
                case .overlays: OverlaysPanel()
                case .scenes: ScenesPanel()
                case .bounce: BouncePanel()
                }
            }
            .frame(width: 420)
        }
    }
}

struct StatusRows: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("Camera", selection: $model.selectedCameraID) {
                    Text("Default").tag(String?.none)
                    if let id = model.selectedCameraID, !model.cameras.contains(where: { $0.uniqueID == id }) {
                        Text("Unavailable camera").tag(Optional(id))
                    }
                    ForEach(model.cameras, id: \.uniqueID) { cam in
                        Text(cam.localizedName).tag(Optional(cam.uniqueID))
                    }
                }
                .frame(maxWidth: 360)
                Button { model.refreshCameras() } label: { Image(systemName: "arrow.clockwise") }
            }
            if model.cameraStalled && !model.cameraDenied {
                Label("No video from the selected camera. Is it connected, awake and not in use by another app? Pick another camera above. Scenes still work.",
                      systemImage: "video.slash").foregroundStyle(.orange)
            }
            if model.cameraDenied {
                Label("Camera access denied: allow GlitchCam in System Settings › Privacy & Security › Camera",
                      systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            HStack(spacing: 6) {
                Circle().fill(model.sinkConnected ? Color.green : Color.orange).frame(width: 9, height: 9)
                Text(model.sinkConnected
                     ? "Virtual camera \"GlitchCam\" is live: pick it as the camera in Teams, Slack or Discord"
                     : "Waiting for virtual camera…")
            }
            HStack(spacing: 6) {
                Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary)
                Text(model.extensionStatus).foregroundStyle(.secondary)
                Spacer()
                Menu("Extension") {
                    Button("Reinstall") { model.reinstallExtension() }
                    Button("Uninstall") { model.uninstallExtension() }
                }
                .fixedSize()
            }
        }
        .font(.callout)
    }
}

struct ControlsForm: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("Color") {
                Picker("Filter", selection: $model.settings.look) {
                    ForEach(LookFilter.allCases) { Text($0.label).tag($0) }
                }
                if model.settings.look != .none {
                    LabeledSlider("Strength", value: $model.settings.lookIntensity)
                }
            }

            Section {
                Toggle("CRT monitor", isOn: $model.settings.crtEnabled)
                if model.settings.crtEnabled {
                    LabeledSlider("Scanlines", value: $model.settings.crtScanlines)
                    LabeledSlider("Curvature", value: $model.settings.crtCurvature)
                    LabeledSlider("Bloom", value: $model.settings.crtBloom)
                    LabeledSlider("Flicker", value: $model.settings.crtFlicker)
                }
            } header: { Text("CRT") }

            Section {
                Toggle("Satellite / analog static", isOn: $model.settings.staticEnabled)
                if model.settings.staticEnabled {
                    LabeledSlider("Snow", value: $model.settings.staticSnow)
                    LabeledSlider("Signal quality", value: $model.settings.signalQuality)
                    Text("Lower quality means more dropouts, color loss, rolling picture and interference lines.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("Static") }

            Section {
                Toggle("Digital glitches", isOn: $model.settings.glitchEnabled)
                if model.settings.glitchEnabled {
                    Picker("Timing", selection: $model.settings.glitchMode) {
                        ForEach(GlitchMode.allCases) { Text($0.label).tag($0) }
                    }
                    LabeledSlider("Intensity", value: $model.settings.glitchIntensity)
                    Toggle("Compression blocks", isOn: $model.settings.glitchBlocks)
                    Toggle("Line tearing", isOn: $model.settings.glitchTearing)
                    Toggle("RGB split", isOn: $model.settings.glitchRGBSplit)
                }
            } header: { Text("Glitch") }

            Section {
                Picker("Latency", selection: $model.settings.latencyMode) {
                    ForEach(LatencyMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if model.settings.latencyMode == .fixed {
                    MsSlider("Delay", value: $model.settings.latencyMs)
                } else if model.settings.latencyMode == .random {
                    MsSlider("Minimum", value: $model.settings.latencyMs)
                    MsSlider("Maximum", value: $model.settings.latencyMaxMs)
                }
                Picker("Frame rate", selection: $model.settings.fps) {
                    ForEach([30, 20, 15, 10, 5, 2], id: \.self) { Text("\($0) fps").tag($0) }
                }
                HStack {
                    Text("Random freezes")
                    Slider(value: $model.settings.freezesPerMinute, in: 0...12, step: 0.5)
                    Text("\(model.settings.freezesPerMinute, specifier: "%.1f")/min")
                        .monospacedDigit().frame(width: 60, alignment: .trailing)
                }
                Toggle("Bandwidth drops (blurry low-res spells)", isOn: $model.settings.bandwidthDrops)
                Text("Video delay is not applied to your microphone, so lips go out of sync like a real bad connection.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Network") }
        }
        .formStyle(.grouped)
    }
}

struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    init(_ title: String, value: Binding<Double>) { self.title = title; _value = value }
    var body: some View {
        HStack {
            Text(title)
            Slider(value: $value, in: 0...1)
            Text("\(Int(value * 100))%").monospacedDigit().frame(width: 42, alignment: .trailing)
        }
    }
}

struct MsSlider: View {
    let title: String
    @Binding var value: Double
    init(_ title: String, value: Binding<Double>) { self.title = title; _value = value }
    var body: some View {
        HStack {
            Text(title)
            Slider(value: $value, in: 0...EffectSettings.maxLatencyMs, step: 50)
            Text("\(Int(value)) ms").monospacedDigit().frame(width: 64, alignment: .trailing)
        }
    }
}

struct PreviewView: NSViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer = CALayer()
        view.layer?.backgroundColor = NSColor.black.cgColor
        layer.frame = view.bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer?.addSublayer(layer)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
