import CoreMediaIO
import CoreMedia
import Foundation
import os.log

/// Writes frames into the GlitchCam camera extension's sink stream.
/// Keep these constants in sync with CameraExtension/CameraProvider.swift.
final class VirtualCameraSink {
    static let deviceName = "GlitchCam"
    static let deviceUID = "6B0F1D2E-7A3C-4C1E-9E55-61C7A11CC0DE"
    static let sinkStreamName = "GlitchCam.Sink"

    private let log = OSLog(subsystem: "com.omnilabs.glitchcam", category: "sink")
    private var deviceID: CMIODeviceID = 0
    private var sinkStreamID: CMIOStreamID = 0
    private var queue: CMSimpleQueue?
    private var lastAttempt: TimeInterval = 0

    private(set) var isConnected = false

    /// Call once at launch, before anything touches CoreMediaIO. Lets CMIO process device-list
    /// changes on its own thread so a newly installed or upgraded GlitchCam device shows up
    /// without restarting the app.
    static func configureCoreMediaIO() {
        // 0x726E6C70 = 'rnlp' = kCMIOHardwarePropertyRunLoop (not exported to Swift).
        var addr = CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(0x726E_6C70),
                                             mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                             mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var runLoop: Unmanaged<CFRunLoop>? = nil
        let size = UInt32(MemoryLayout<Unmanaged<CFRunLoop>?>.size)
        withUnsafeMutablePointer(to: &runLoop) { ptr in
            _ = CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &addr, 0, nil, size, ptr)
        }
    }

    /// Try to find the virtual camera and start its sink. Cheap to call repeatedly; retries every 2 s.
    @discardableResult
    func connectIfNeeded() -> Bool {
        if isConnected { return true }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastAttempt > 2 else { return false }
        lastAttempt = now

        guard let device = findDevice() else { return false }
        guard let stream = findSinkStream(device: device) else { return false }

        var queueRef: Unmanaged<CMSimpleQueue>?
        let err = CMIOStreamCopyBufferQueue(stream, { _, _, _ in }, nil, &queueRef)
        guard err == noErr, let q = queueRef?.takeUnretainedValue() else {
            os_log(.error, log: log, "CMIOStreamCopyBufferQueue failed: %d", err)
            return false
        }
        let startErr = CMIODeviceStartStream(device, stream)
        guard startErr == noErr else {
            os_log(.error, log: log, "CMIODeviceStartStream failed: %d", startErr)
            return false
        }
        deviceID = device
        sinkStreamID = stream
        queue = q
        isConnected = true
        os_log(.default, log: log, "Connected to GlitchCam (device %{public}d, sink stream %{public}d)", device, stream)
        return true
    }

    func disconnect() {
        guard isConnected else { return }
        CMIODeviceStopStream(deviceID, sinkStreamID)
        queue = nil
        isConnected = false
    }

    func enqueue(_ sampleBuffer: CMSampleBuffer) {
        guard isConnected, let queue else { return }
        // If the extension stopped draining (e.g. it was reloaded), reconnect.
        if !deviceStillPresent() {
            os_log(.default, log: log, "GlitchCam device went away; will reconnect")
            isConnected = false
            self.queue = nil
            return
        }
        // Queue full means the extension is behind; drop this frame rather than add lag.
        guard CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue) else { return }
        let element = Unmanaged.passRetained(sampleBuffer)
        if CMSimpleQueueEnqueue(queue, element: element.toOpaque()) != noErr {
            element.release()
        }
    }

    // MARK: - CoreMediaIO lookups

    private var presenceCheckCounter = 0
    private func deviceStillPresent() -> Bool {
        presenceCheckCounter += 1
        guard presenceCheckCounter % 60 == 0 else { return true }
        return allDevices().contains(deviceID)
    }

    private func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    private func objectIDs(of object: CMIOObjectID, selector: Int) -> [CMIOObjectID] {
        var addr = address(selector)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(object, &addr, 0, nil, size, &used, &ids) == noErr else { return [] }
        return ids
    }

    private func string(of object: CMIOObjectID, selector: Int) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard CMIOObjectGetPropertyData(object, &addr, 0, nil, size, &used, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private func allDevices() -> [CMIODeviceID] {
        objectIDs(of: CMIOObjectID(kCMIOObjectSystemObject), selector: Int(kCMIOHardwarePropertyDevices))
    }

    private func findDevice() -> CMIODeviceID? {
        for device in allDevices() {
            let uid = string(of: device, selector: Int(kCMIODevicePropertyDeviceUID))
            let name = string(of: device, selector: Int(kCMIOObjectPropertyName))
            if uid == Self.deviceUID || name == Self.deviceName { return device }
        }
        return nil
    }

    private func findSinkStream(device: CMIODeviceID) -> CMIOStreamID? {
        let streams = objectIDs(of: device, selector: Int(kCMIODevicePropertyStreams))
        if let named = streams.first(where: { string(of: $0, selector: Int(kCMIOObjectPropertyName)) == Self.sinkStreamName }) {
            return named
        }
        // Fallback: the extension registers source first, sink second.
        return streams.count >= 2 ? streams[1] : nil
    }
}
