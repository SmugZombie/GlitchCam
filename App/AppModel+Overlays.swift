import Foundation
import SwiftUI

extension AppModel {
    // MARK: Persistence

    func scheduleDocumentSave() {
        documentSaveWorkCancel()
        let doc = document
        let work = DispatchWorkItem { doc.save() }
        setDocumentSaveWork(work)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    // MARK: Scenes

    func setScene(_ kind: SceneKind) { document.scene.active = kind }

    func toggleScene(_ kind: SceneKind) {
        document.scene.active = document.scene.active == kind ? .none : kind
    }

    func chooseSceneImage() {
        guard let picked = ImageLibrary.pickAndImport() else { return }
        let old = document.scene.customImageFile
        document.scene.customImageFile = picked.file
        if let old { deleteImageIfUnused(old) }
    }

    // MARK: Bouncing logo

    func toggleBounce() { document.bounce.enabled.toggle() }

    /// Lines the logo up to hit the corner it is heading for in about a second.
    func hitCornerNow() {
        if !document.bounce.enabled { document.bounce.enabled = true }
        shared.requestCornerShot()
    }

    func chooseBounceLogo() {
        guard let picked = ImageLibrary.pickAndImport() else { return }
        let old = document.bounce.logoFile
        document.bounce.logoFile = picked.file
        if let old { deleteImageIfUnused(old) }
    }

    func useBuiltInBounceLogo() {
        guard let old = document.bounce.logoFile else { return }
        document.bounce.logoFile = nil
        deleteImageIfUnused(old)
    }

    // MARK: Overlays

    var selectedOverlay: Binding<Overlay>? {
        guard let id = selectedOverlayID, document.overlays.contains(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { self.document.overlays.first(where: { $0.id == id }) ?? Overlay(name: "", kind: .text) },
            set: { newValue in self.updateOverlay(id) { $0 = newValue } }
        )
    }

    func addImageOverlay() {
        guard let picked = ImageLibrary.pickAndImport() else { return }
        var ov = Overlay(name: picked.name, kind: .image, imageFile: picked.file)
        ov.aspect = picked.aspect
        ov.lockAspect = true
        ov.w = 0.3
        ov.fitHeightToAspect()
        if ov.h > 0.6 { ov.h = 0.6; ov.w = ov.h * ov.aspect * Double(CameraPipeline.height) / Double(CameraPipeline.width) }
        ov.x = (1 - ov.w) / 2
        ov.y = (1 - ov.h) / 2
        insert(ov)
    }

    func addTextOverlay() {
        var ov = Overlay(name: "Text", kind: .text)
        ov.text = "Your text here"
        ov.aspect = Drawing.textAspect(for: ov)
        ov.w = 0.4
        ov.fitHeightToAspect()
        ov.x = (1 - ov.w) / 2
        ov.y = (1 - ov.h) / 2
        insert(ov)
    }

    func addLowerThird() {
        var ov = Overlay(name: "Lower third", kind: .text)
        ov.text = "Your Name · Your Title"
        ov.background = RGBA(r: 0.05, g: 0.05, b: 0.08, a: 0.75)
        ov.aspect = Drawing.textAspect(for: ov)
        ov.w = 0.42
        ov.fitHeightToAspect()
        ov.x = 0.04
        ov.y = 0.94 - ov.h
        ov.affectedByEffects = false
        insert(ov)
    }

    private func insert(_ ov: Overlay) {
        document.overlays.append(ov)
        selectedOverlayID = ov.id
    }

    /// Applies `change`; when a text overlay's look changes, keeps its height and refits the width.
    func updateOverlay(_ id: UUID, _ change: (inout Overlay) -> Void) {
        guard let i = document.overlays.firstIndex(where: { $0.id == id }) else { return }
        var ov = document.overlays[i]
        let before = ov
        change(&ov)
        if ov.kind == .text, ov.text != before.text || ov.font != before.font || ov.bold != before.bold || ov.background != before.background {
            ov.aspect = Drawing.textAspect(for: ov)
            ov.w = ov.h * ov.aspect * Double(CameraPipeline.height) / Double(CameraPipeline.width)
        }
        if ov.lockAspect && !before.lockAspect { ov.fitHeightToAspect() }
        document.overlays[i] = ov
    }

    func deleteOverlay(_ id: UUID) {
        guard let i = document.overlays.firstIndex(where: { $0.id == id }) else { return }
        let removed = document.overlays.remove(at: i)
        if selectedOverlayID == id { selectedOverlayID = nil }
        if let file = removed.imageFile { deleteImageIfUnused(file) }
    }

    func moveOverlay(_ id: UUID, up: Bool) {
        guard let i = document.overlays.firstIndex(where: { $0.id == id }) else { return }
        let j = up ? i + 1 : i - 1
        guard document.overlays.indices.contains(j) else { return }
        document.overlays.swapAt(i, j)
    }

    func resetOverlaySize(_ id: UUID) {
        updateOverlay(id) { $0.fitHeightToAspect() }
    }

    private func deleteImageIfUnused(_ file: String) {
        let used = document.overlays.contains { $0.imageFile == file } || document.scene.customImageFile == file
            || document.bounce.logoFile == file
        if !used { ImageLibrary.delete(file: file) }
    }
}
