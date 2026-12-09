import SwiftUI

struct OverlaysPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                HStack {
                    Button { model.addImageOverlay() } label: { Label("Image…", systemImage: "photo") }
                    Button { model.addTextOverlay() } label: { Label("Text", systemImage: "textformat") }
                    Button { model.addLowerThird() } label: { Label("Lower Third", systemImage: "rectangle.bottomthird.inset.filled") }
                }
                Text("Drag a layer on the preview to move it. Pull its corners to resize freely; hold Shift to keep proportions.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Add Overlay") }

            Section {
                if model.document.overlays.isEmpty {
                    Text("No overlays yet").foregroundStyle(.secondary)
                }
                ForEach(model.document.overlays.reversed()) { ov in
                    LayerRow(overlay: ov)
                }
            } header: { Text("Layers (top first)") }

            if let layer = model.selectedOverlay {
                LayerInspector(layer: layer)
            }
        }
        .formStyle(.grouped)
    }
}

private struct LayerRow: View {
    @EnvironmentObject var model: AppModel
    let overlay: Overlay

    var body: some View {
        let selected = model.selectedOverlayID == overlay.id
        HStack(spacing: 8) {
            Button {
                model.updateOverlay(overlay.id) { $0.visible.toggle() }
            } label: {
                Image(systemName: overlay.visible ? "eye" : "eye.slash")
                    .foregroundStyle(overlay.visible ? .primary : .secondary)
            }
            .buttonStyle(.borderless)
            .help(overlay.visible ? "Hide" : "Show")
            Image(systemName: overlay.kind == .image ? "photo" : "textformat").foregroundStyle(.secondary)
            Text(overlay.kind == .text ? overlay.text : overlay.name).lineLimit(1)
            Spacer()
            if !overlay.affectedByEffects {
                Image(systemName: "sparkles").foregroundStyle(.secondary).help("Drawn above effects")
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { model.selectedOverlayID = overlay.id }
        .listRowBackground(selected ? Color.accentColor.opacity(0.18) : Color.clear)
    }
}

private struct LayerInspector: View {
    @EnvironmentObject var model: AppModel
    let layer: Binding<Overlay>

    var body: some View {
        let ov = layer.wrappedValue
        Section {
            TextField("Name", text: layer.name)
            if ov.kind == .text {
                TextField("Text", text: layer.text, axis: .vertical).lineLimit(1...4)
                Picker("Font", selection: layer.font) {
                    ForEach(OverlayFont.allCases) { Text($0.label).tag($0) }
                }
                Toggle("Bold", isOn: layer.bold)
                ColorPicker("Text color", selection: layer.textColor.color, supportsOpacity: true)
                ColorPicker("Background", selection: layer.background.color, supportsOpacity: true)
            }
            LabeledSlider("Opacity", value: layer.opacity)
            Toggle("Effects apply to this layer", isOn: layer.affectedByEffects)
                .help("On: glitches, CRT and static distort the layer like the camera. Off: drawn cleanly on top.")
            Toggle("Lock aspect ratio", isOn: layer.lockAspect)
            HStack {
                Button { model.moveOverlay(ov.id, up: true) } label: { Label("Forward", systemImage: "square.2.layers.3d.top.filled") }
                Button { model.moveOverlay(ov.id, up: false) } label: { Label("Backward", systemImage: "square.2.layers.3d.bottom.filled") }
                Button("Reset Size") { model.resetOverlaySize(ov.id) }
            }
            Button(role: .destructive) { model.deleteOverlay(ov.id) } label: { Label("Delete Layer", systemImage: "trash") }
        } header: { Text("Selected Layer") }
    }
}

struct ScenesPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                SceneButtons(columns: 2)
                Toggle("Glitch when switching scenes", isOn: $model.document.scene.glitchOnSwitch)
                Text("Scenes cut in instantly (no latency) and still pass through color, CRT, static and glitch effects. Overlays stay on top.")
                    .font(.caption).foregroundStyle(.secondary)
            } header: { Text("Scenes") }

            Section("Reconnecting…") {
                TextField("Title", text: $model.document.scene.reconnectingTitle)
                TextField("Subtitle", text: $model.document.scene.reconnectingSubtitle)
                Text("Freezes on your last frame, blurs it and shows a spinner.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Off Air") {
                TextField("Caption (optional)", text: $model.document.scene.offAirCaption, prompt: Text("e.g. OFF AIR"))
            }
            Section("Please Stand By") {
                TextField("Title", text: $model.document.scene.standByTitle)
                TextField("Subtitle", text: $model.document.scene.standBySubtitle)
            }
            Section("No Signal") {
                TextField("Text", text: $model.document.scene.noSignalText)
            }
            Section("Custom Image") {
                HStack {
                    Button("Choose Image…") { model.chooseSceneImage() }
                    Text(model.document.scene.customImageFile == nil ? "None chosen" : "Image set")
                        .foregroundStyle(.secondary)
                }
                Picker("Scaling", selection: $model.document.scene.customImageFill) {
                    Text("Fill").tag(true)
                    Text("Fit").tag(false)
                }
                .pickerStyle(.segmented)
            }
            Section("Custom Text") {
                TextField("Text", text: $model.document.scene.customText, axis: .vertical).lineLimit(1...4)
                Picker("Font", selection: $model.document.scene.customTextFont) {
                    ForEach(OverlayFont.allCases) { Text($0.label).tag($0) }
                }
                ColorPicker("Text color", selection: $model.document.scene.customTextColor.color)
                ColorPicker("Background", selection: $model.document.scene.customBackground.color)
            }
        }
        .formStyle(.grouped)
    }
}

/// Grid of scene buttons; the active one is highlighted. Clicking the active scene returns to live camera.
struct SceneButtons: View {
    @EnvironmentObject var model: AppModel
    let columns: Int

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
            ForEach(SceneKind.allCases) { kind in
                let active = model.document.scene.active == kind
                Button {
                    kind == .none ? model.setScene(.none) : model.toggleScene(kind)
                } label: {
                    Label(kind.label, systemImage: kind.symbol)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 8)
                        .background(active ? Color.accentColor.opacity(0.85) : Color.secondary.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(active ? Color.white : Color.primary)
                }
                .buttonStyle(.plain)
                .help(kind.hotkey.map { "\(kind.label) (\($0))" } ?? kind.label)
            }
        }
    }
}
