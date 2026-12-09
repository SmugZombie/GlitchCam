import Foundation
import CoreMediaIO
import CoreVideo
import CoreText
import CoreGraphics
import IOKit.audio
import os.log

// Shared constants. Keep in sync with App/VirtualCameraSink.swift.
enum GlitchCamConstants {
    static let deviceName = "GlitchCam"
    static let deviceUID = "6B0F1D2E-7A3C-4C1E-9E55-61C7A11CC0DE"
    static let sourceStreamName = "GlitchCam.Video"
    static let sinkStreamName = "GlitchCam.Sink"
    static let width: Int32 = 1280
    static let height: Int32 = 720
    static let frameRate: Int32 = 30
    /// After this many seconds without frames from the app, show the idle card.
    static let sinkTimeout: TimeInterval = 2.0
}

private let log = OSLog(subsystem: "com.omnilabs.glitchcam.camera", category: "extension")

// MARK: - Device

final class CameraDeviceSource: NSObject, CMIOExtensionDeviceSource {
    private(set) var device: CMIOExtensionDevice!
    private var sourceStream: SourceStreamSource!
    private var sinkStream: SinkStreamSource!

    private let videoDescription: CMFormatDescription
    private var placeholderBuffer: CVPixelBuffer?

    private let queue = DispatchQueue(label: "glitchcam.extension", qos: .userInteractive)
    private var outputTimer: DispatchSourceTimer?
    private var sinkTimer: DispatchSourceTimer?
    private var streamingCounter = 0

    // Latest frame received from the GlitchCam app (guarded by `queue`).
    private var latestFrame: CVPixelBuffer?
    private var latestFrameTime: TimeInterval = 0
    private var sinkClient: CMIOExtensionClient?
    private var sinkRunning = false

    init(localizedName: String) {
        var desc: CMFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                                       codecType: kCVPixelFormatType_32BGRA,
                                       width: GlitchCamConstants.width,
                                       height: GlitchCamConstants.height,
                                       extensions: nil,
                                       formatDescriptionOut: &desc)
        videoDescription = desc!
        super.init()

        device = CMIOExtensionDevice(localizedName: localizedName,
                                     deviceID: UUID(uuidString: GlitchCamConstants.deviceUID)!,
                                     legacyDeviceID: GlitchCamConstants.deviceUID,
                                     source: self)

        let frameDuration = CMTime(value: 1, timescale: GlitchCamConstants.frameRate)
        let format = CMIOExtensionStreamFormat(formatDescription: videoDescription,
                                               maxFrameDuration: frameDuration,
                                               minFrameDuration: frameDuration,
                                               validFrameDurations: nil)

        sourceStream = SourceStreamSource(localizedName: GlitchCamConstants.sourceStreamName,
                                          streamID: UUID(), streamFormat: format, device: device)
        sinkStream = SinkStreamSource(localizedName: GlitchCamConstants.sinkStreamName,
                                      streamID: UUID(), streamFormat: format, device: device)
        do {
            try device.addStream(sourceStream.stream)
            try device.addStream(sinkStream.stream)
        } catch {
            fatalError("Failed to add streams: \(error.localizedDescription)")
        }
        placeholderBuffer = Self.makePlaceholder()
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.deviceTransportType, .deviceModel] }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let props = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) {
            props.transportType = kIOAudioDeviceTransportTypeVirtual
        }
        if properties.contains(.deviceModel) {
            props.model = "GlitchCam Virtual Camera"
        }
        return props
    }

    func setDeviceProperties(_ deviceProperties: CMIOExtensionDeviceProperties) throws {}

    // MARK: Output (frames going to Teams / Slack / Discord)

    func startStreaming() {
        queue.async {
            self.streamingCounter += 1
            guard self.outputTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: self.queue)
            timer.schedule(deadline: .now(), repeating: 1.0 / Double(GlitchCamConstants.frameRate), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.emitFrame() }
            timer.resume()
            self.outputTimer = timer
        }
    }

    func stopStreaming() {
        queue.async {
            self.streamingCounter = max(0, self.streamingCounter - 1)
            if self.streamingCounter == 0 {
                self.outputTimer?.cancel()
                self.outputTimer = nil
            }
        }
    }

    private func emitFrame() {
        let now = ProcessInfo.processInfo.systemUptime
        let frame: CVPixelBuffer?
        if let latest = latestFrame, now - latestFrameTime < GlitchCamConstants.sinkTimeout {
            frame = latest
        } else {
            frame = placeholderBuffer
        }
        guard let pixelBuffer = frame else { return }

        var formatDesc: CMFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault,
                                                           imageBuffer: pixelBuffer,
                                                           formatDescriptionOut: &formatDesc) == noErr,
              let formatDesc else { return }

        let hostTime = CMClockGetTime(CMClockGetHostTimeClock())
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: GlitchCamConstants.frameRate),
                                        presentationTimeStamp: hostTime,
                                        decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault,
                                                       imageBuffer: pixelBuffer,
                                                       formatDescription: formatDesc,
                                                       sampleTiming: &timing,
                                                       sampleBufferOut: &sampleBuffer) == noErr,
              let sampleBuffer else { return }

        sourceStream.stream.send(sampleBuffer,
                                 discontinuity: [],
                                 hostTimeInNanoseconds: UInt64(hostTime.seconds * Double(NSEC_PER_SEC)))
    }

    // MARK: Sink (frames coming from the GlitchCam app)

    private var consumedCount = 0
    private var consumeErrorCount = 0
    private var emptyCount = 0

    func startSink(client: CMIOExtensionClient) {
        os_log(.default, log: log, "DIAG startSink")
        queue.async {
            self.sinkClient = client
            self.sinkRunning = true
            guard self.sinkTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: self.queue)
            // Poll twice per output frame so we never fall behind the app.
            timer.schedule(deadline: .now(), repeating: 1.0 / Double(GlitchCamConstants.frameRate * 2), leeway: .milliseconds(1))
            timer.setEventHandler { [weak self] in self?.consumeSinkBuffer() }
            timer.resume()
            self.sinkTimer = timer
        }
    }

    func stopSink() {
        os_log(.default, log: log, "DIAG stopSink")
        queue.async {
            self.sinkRunning = false
            self.sinkClient = nil
            self.sinkTimer?.cancel()
            self.sinkTimer = nil
            self.latestFrame = nil
        }
    }

    private func consumeSinkBuffer() {
        guard sinkRunning, let client = sinkClient else { return }
        sinkStream.stream.consumeSampleBuffer(from: client) { [weak self] sampleBuffer, sequenceNumber, _, _, error in
            guard let self else { return }
            guard let sampleBuffer else {
                self.queue.async {
                    if let error {
                        self.consumeErrorCount += 1
                        if self.consumeErrorCount <= 3 || self.consumeErrorCount % 300 == 0 {
                            let ns = error as NSError
                            os_log(.default, log: log, "DIAG consume error #%{public}d: domain %{public}@ code %{public}d %{public}@ userInfo %{public}@",
                                   self.consumeErrorCount, ns.domain, ns.code, ns.localizedDescription, ns.userInfo.description)
                        }
                    } else { self.emptyCount += 1 }
                    let total = self.consumeErrorCount + self.emptyCount
                    if total == 1 || total % 300 == 0 {
                        os_log(.default, log: log, "DIAG consume: no buffer (errors %{public}d, empty %{public}d) last error: %{public}@",
                               self.consumeErrorCount, self.emptyCount, String(describing: error))
                    }
                }
                return
            }
            self.queue.async {
                self.consumedCount += 1
                if self.consumedCount == 1 || self.consumedCount % 300 == 0 {
                    os_log(.default, log: log, "DIAG consumed %{public}d frames from app", self.consumedCount)
                }
            }
            let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
            let hostNanos = UInt64(CMClockGetTime(CMClockGetHostTimeClock()).seconds * Double(NSEC_PER_SEC))
            self.sinkStream.stream.notifyScheduledOutputChanged(
                CMIOExtensionScheduledOutput(sequenceNumber: sequenceNumber, hostTimeInNanoseconds: hostNanos))
            self.queue.async {
                if let imageBuffer {
                    self.latestFrame = imageBuffer
                    self.latestFrameTime = ProcessInfo.processInfo.systemUptime
                }
            }
        }
    }

    // MARK: Placeholder card shown when the app is not running

    private static func makePlaceholder() -> CVPixelBuffer? {
        let w = Int(GlitchCamConstants.width), h = Int(GlitchCamConstants.height)
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        var pb: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb) == kCVReturnSuccess,
              let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return pb }
        ctx.setFillColor(CGColor(red: 0.08, green: 0.08, blue: 0.10, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        func draw(_ text: String, size: CGFloat, y: CGFloat, alpha: CGFloat) {
            let font = CTFontCreateWithName("Helvetica Neue" as CFString, size, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: alpha),
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            ctx.textPosition = CGPoint(x: (CGFloat(w) - CGFloat(width)) / 2, y: y)
            CTLineDraw(line, ctx)
        }
        draw("GlitchCam", size: 64, y: CGFloat(h) / 2, alpha: 0.9)
        draw("Open the GlitchCam app to start the camera", size: 28, y: CGFloat(h) / 2 - 60, alpha: 0.55)
        return pb
    }
}

// MARK: - Source stream (what video apps read)

final class SourceStreamSource: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    let device: CMIOExtensionDevice
    private let streamFormat: CMIOExtensionStreamFormat

    init(localizedName: String, streamID: UUID, streamFormat: CMIOExtensionStreamFormat, device: CMIOExtensionDevice) {
        self.device = device
        self.streamFormat = streamFormat
        super.init()
        stream = CMIOExtensionStream(localizedName: localizedName, streamID: streamID,
                                     direction: .source, clockType: .hostTime, source: self)
    }

    var formats: [CMIOExtensionStreamFormat] { [streamFormat] }
    var activeFormatIndex: Int = 0

    var availableProperties: Set<CMIOExtensionProperty> { [.streamActiveFormatIndex, .streamFrameDuration] }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let props = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { props.activeFormatIndex = 0 }
        if properties.contains(.streamFrameDuration) {
            props.frameDuration = CMTime(value: 1, timescale: GlitchCamConstants.frameRate)
        }
        return props
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {
        if let idx = streamProperties.activeFormatIndex { activeFormatIndex = idx }
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool { true }

    func startStream() throws {
        (device.source as? CameraDeviceSource)?.startStreaming()
    }

    func stopStream() throws {
        (device.source as? CameraDeviceSource)?.stopStreaming()
    }
}

// MARK: - Sink stream (what the GlitchCam app writes into)

final class SinkStreamSource: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    let device: CMIOExtensionDevice
    private let streamFormat: CMIOExtensionStreamFormat
    private var client: CMIOExtensionClient?

    init(localizedName: String, streamID: UUID, streamFormat: CMIOExtensionStreamFormat, device: CMIOExtensionDevice) {
        self.device = device
        self.streamFormat = streamFormat
        super.init()
        stream = CMIOExtensionStream(localizedName: localizedName, streamID: streamID,
                                     direction: .sink, clockType: .hostTime, source: self)
    }

    var formats: [CMIOExtensionStreamFormat] { [streamFormat] }
    var activeFormatIndex: Int = 0

    var availableProperties: Set<CMIOExtensionProperty> {
        [.streamActiveFormatIndex, .streamFrameDuration, .streamSinkBufferQueueSize,
         .streamSinkBuffersRequiredForStartup, .streamSinkBufferUnderrunCount, .streamSinkEndOfData]
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let props = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { props.activeFormatIndex = 0 }
        if properties.contains(.streamFrameDuration) {
            props.frameDuration = CMTime(value: 1, timescale: GlitchCamConstants.frameRate)
        }
        if properties.contains(.streamSinkBufferQueueSize) { props.sinkBufferQueueSize = 1 }
        if properties.contains(.streamSinkBuffersRequiredForStartup) { props.sinkBuffersRequiredForStartup = 1 }
        if properties.contains(.streamSinkBufferUnderrunCount) { props.sinkBufferUnderrunCount = 0 }
        if properties.contains(.streamSinkEndOfData) { props.sinkEndOfData = 0 }
        return props
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {
        if let idx = streamProperties.activeFormatIndex { activeFormatIndex = idx }
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        self.client = client
        return true
    }

    func startStream() throws {
        guard let client else { return }
        os_log(.default, log: log, "DIAG sink startStream from pid %{public}d", client.pid)
        (device.source as? CameraDeviceSource)?.startSink(client: client)
    }

    func stopStream() throws {
        (device.source as? CameraDeviceSource)?.stopSink()
    }
}

// MARK: - Provider

final class CameraProviderSource: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider!
    private var deviceSource: CameraDeviceSource!

    init(clientQueue: DispatchQueue?) {
        super.init()
        provider = CMIOExtensionProvider(source: self, clientQueue: clientQueue)
        deviceSource = CameraDeviceSource(localizedName: GlitchCamConstants.deviceName)
        do {
            try provider.addDevice(deviceSource.device)
        } catch {
            fatalError("Failed to add device: \(error.localizedDescription)")
        }
    }

    func connect(to client: CMIOExtensionClient) throws {}
    func disconnect(from client: CMIOExtensionClient) {}

    var availableProperties: Set<CMIOExtensionProperty> { [.providerManufacturer] }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let props = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) { props.manufacturer = "GlitchCam" }
        return props
    }

    func setProviderProperties(_ providerProperties: CMIOExtensionProviderProperties) throws {}
}
