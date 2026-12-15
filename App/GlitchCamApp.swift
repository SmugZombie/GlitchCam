import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        VirtualCameraSink.configureCoreMediaIO()
    }

    // Keep running with the window closed so the virtual camera keeps getting frames.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct GlitchCamApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("GlitchCam", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 1020, minHeight: 700)
                .task { model.start() }
        }
        .defaultSize(width: 1180, height: 760)

        MenuBarExtra("GlitchCam", systemImage: model.settings.bypass ? "video" : "video.badge.waveform") {
            MenuBarContent().environmentObject(model)
        }
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(model.settings.bypass ? "Turn Effects On  (⌃⌥⌘E)" : "Turn Effects Off  (⌃⌥⌘E)") { model.toggleBypass() }
        Divider()
        Button("Glitch Burst  (⌃⌥⌘G)") { model.glitchBurst() }
        Button("Signal Loss  (⌃⌥⌘S)") { model.signalLoss() }
        Button("Lag Spike  (⌃⌥⌘L)") { model.lagSpike() }
        Button(model.frozen ? "Unfreeze  (⌃⌥⌘F)" : "Freeze  (⌃⌥⌘F)") { model.toggleFreeze() }
        Divider()
        Menu("Scenes") {
            ForEach(SceneKind.allCases) { kind in
                Button((model.document.scene.active == kind ? "✓ " : "") + kind.label + (kind.hotkey.map { "  (\($0))" } ?? "")) {
                    kind == .none ? model.setScene(.none) : model.toggleScene(kind)
                }
            }
        }
        Button((model.document.bounce.enabled ? "✓ " : "") + "Bouncing Logo  (⌃⌥⌘D)") { model.toggleBounce() }
        Button("Hit a Corner") { model.hitCornerNow() }
        Menu("Presets") {
            ForEach(AppModel.Preset.allCases) { p in Button(p.rawValue) { model.apply(p) } }
        }
        Divider()
        Button("Show GlitchCam") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Quit GlitchCam") { NSApp.terminate(nil) }
    }
}
