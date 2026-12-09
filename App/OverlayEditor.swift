import AppKit
import SwiftUI

/// Interactive layer on top of the preview: select, move and freely resize overlays.
struct OverlayEditor: View {
    @EnvironmentObject var model: AppModel
    @State private var dragStart: Overlay?

    private enum Corner: CaseIterable, Identifiable {
        case topLeft, topRight, bottomLeft, bottomRight
        var id: Self { self }
        var isLeft: Bool { self == .topLeft || self == .bottomLeft }
        var isTop: Bool { self == .topLeft || self == .topRight }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { model.selectedOverlayID = nil }
                ForEach(model.document.overlays.filter(\.visible)) { ov in
                    box(ov, size: geo.size)
                }
            }
        }
    }

    private func frame(_ ov: Overlay, _ size: CGSize) -> CGRect {
        CGRect(x: ov.x * size.width, y: ov.y * size.height, width: ov.w * size.width, height: ov.h * size.height)
    }

    @ViewBuilder
    private func box(_ ov: Overlay, size: CGSize) -> some View {
        let r = frame(ov, size)
        let selected = model.selectedOverlayID == ov.id
        Rectangle()
            .fill(Color.white.opacity(0.001)) // hit target
            .overlay(
                Rectangle().strokeBorder(selected ? Color.accentColor : Color.white.opacity(0.45),
                                         style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: selected ? [] : [4, 3]))
            )
            .frame(width: max(r.width, 4), height: max(r.height, 4))
            .position(x: r.midX, y: r.midY)
            .gesture(moveGesture(ov, size))
            .help(ov.name)
        if selected {
            ForEach(Corner.allCases) { corner in
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Color.accentColor, lineWidth: 2))
                    .frame(width: 12, height: 12)
                    .padding(5) // larger grab area
                    .contentShape(Rectangle())
                    .position(x: corner.isLeft ? r.minX : r.maxX, y: corner.isTop ? r.minY : r.maxY)
                    .gesture(resizeGesture(ov, corner, size))
            }
        }
    }

    private func moveGesture(_ ov: Overlay, _ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if dragStart?.id != ov.id {
                    dragStart = ov
                    model.selectedOverlayID = ov.id
                }
                guard let s = dragStart else { return }
                model.updateOverlay(ov.id) {
                    $0.x = min(0.98, max(-s.w + 0.02, s.x + v.translation.width / size.width))
                    $0.y = min(0.98, max(-s.h + 0.02, s.y + v.translation.height / size.height))
                }
            }
            .onEnded { _ in dragStart = nil }
    }

    private func resizeGesture(_ ov: Overlay, _ corner: Corner, _ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if dragStart?.id != ov.id { dragStart = ov }
                guard let s = dragStart else { return }
                let dx = v.translation.width / size.width
                let dy = v.translation.height / size.height
                let minSize = 0.02
                var w = max(minSize, corner.isLeft ? s.w - dx : s.w + dx)
                var h = max(minSize, corner.isTop ? s.h - dy : s.h + dy)
                if s.lockAspect || NSEvent.modifierFlags.contains(.shift) {
                    let scale = max(w / s.w, h / s.h)
                    w = max(minSize, s.w * scale)
                    h = max(minSize, s.h * scale)
                }
                model.updateOverlay(ov.id) {
                    $0.w = w
                    $0.h = h
                    $0.x = corner.isLeft ? s.x + s.w - w : s.x
                    $0.y = corner.isTop ? s.y + s.h - h : s.y
                }
            }
            .onEnded { _ in dragStart = nil }
    }
}
