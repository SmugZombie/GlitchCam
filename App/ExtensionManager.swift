import Foundation
import SystemExtensions

/// Installs / removes the GlitchCam camera system extension.
final class ExtensionManager: NSObject, OSSystemExtensionRequestDelegate {
    static let extensionID = "com.omnilabs.glitchcam.camera"

    var onStatus: ((String) -> Void)?

    func install() {
        onStatus?("Installing camera extension…")
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: Self.extensionID, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func uninstall() {
        onStatus?("Removing camera extension…")
        let request = OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: Self.extensionID, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func request(_ request: OSSystemExtensionRequest,
                 actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        // Don't reload an identical build: that would drop the camera in any running call.
        if existing.bundleVersion == ext.bundleVersion && existing.bundleShortVersion == ext.bundleShortVersion {
            return .cancel
        }
        return .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        onStatus?("Approve GlitchCam in System Settings › General › Login Items & Extensions › Camera Extensions")
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        switch result {
        case .completed: onStatus?("Camera extension ready")
        case .willCompleteAfterReboot: onStatus?("Camera extension will be ready after a restart")
        @unknown default: onStatus?("Camera extension: \(result.rawValue)")
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        let nsError = error as NSError
        if nsError.domain == OSSystemExtensionErrorDomain,
           nsError.code == OSSystemExtensionError.requestCanceled.rawValue {
            onStatus?("Camera extension ready")
            return
        }
        if nsError.domain == OSSystemExtensionErrorDomain,
           nsError.code == OSSystemExtensionError.unsupportedParentBundleLocation.rawValue {
            onStatus?("Move GlitchCam.app to /Applications, then open it again")
            return
        }
        onStatus?("Extension error: \(error.localizedDescription)")
    }
}
