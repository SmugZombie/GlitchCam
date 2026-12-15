import SwiftUI

struct BouncePanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle("Show bouncing logo", isOn: $model.document.bounce.enabled)
                    .help("⌃⌥⌘D")
                Picker("Background", selection: $model.document.bounce.background) {
                    ForEach(BounceBackground.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("Over camera floats the logo across your video. Dark screen swaps your video for the classic idle-DVD-player screen. Scenes still take priority.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Bouncing Logo") }

            Section {
                HStack {
                    Text(model.document.bounce.logoFile == nil ? "DVD logo (built in)" : "Custom image")
                    Spacer()
                    if model.document.bounce.logoFile != nil {
                        Button("Use DVD Logo") { model.useBuiltInBounceLogo() }
                    }
                    Button("Choose Image…") { model.chooseBounceLogo() }
                }
                RangeSlider("Size", value: $model.document.bounce.size, in: 0.08...0.5) { "\(Int($0 * 100))%" }
                RangeSlider("Speed", value: $model.document.bounce.speed, in: 0...1) { "\(Int(60 + $0 * 420)) px/s" }
                Toggle("Effects apply to the logo", isOn: $model.document.bounce.affectedByEffects)
                    .help("On: CRT, static and glitches distort the logo too. Off: it's drawn cleanly on top.")
            } header: { Text("Logo") }

            Section {
                Picker("Color", selection: $model.document.bounce.colorMode) {
                    ForEach(BounceColorMode.allCases) { Text($0.label).tag($0) }
                }
                if model.document.bounce.colorMode == .rainbow {
                    RangeSlider("Cycle time", value: $model.document.bounce.rainbowCycle, in: 1...20) { String(format: "%.0f s", $0) }
                }
                Text("Custom logos are recolored by brightness, so any logo works, but fine detail in multicolored logos becomes one color. Choose Original colors to keep them as they are.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Color") }

            Section {
                Toggle("Celebrate when it hits a corner", isOn: $model.document.bounce.celebrate)
                LabeledContent("Corner hits so far", value: "\(model.cornerHits)")
                HStack {
                    Button("Hit a Corner Now") { model.hitCornerNow() }
                        .help("Lines the logo up to hit the corner it's heading for in about a second")
                    Button("Reset Count") { model.cornerHits = 0 }
                }
            } header: { Text("Corner Hits") }
        }
        .formStyle(.grouped)
    }
}

/// Slider with a custom range and value label.
struct RangeSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: (Double) -> String

    init(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>, format: @escaping (Double) -> String) {
        self.title = title
        _value = value
        self.range = range
        self.format = format
    }

    var body: some View {
        HStack {
            Text(title)
            Slider(value: $value, in: range)
            Text(format(value)).monospacedDigit().frame(width: 64, alignment: .trailing)
        }
    }
}
