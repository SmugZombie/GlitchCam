import AVFoundation
import CoreImage
import CoreVideo
import Foundation

/// Captures the real camera, delays and degrades frames, and sends them to the virtual camera and the preview.
final class CameraPipeline: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    static let width = 1280
    static let height = 720

    let shared: SharedState
    let sink = VirtualCameraSink()
    /// Called on the video queue with each frame sent out (for the on-screen preview).
    var onFrame: ((CMSampleBuffer) -> Void)?
    /// Called on the video queue when the virtual camera connection changes.
    var onSinkConnectionChange: ((Bool) -> Void)?

    private let session = AVCaptureSession()
    private let videoQueue = DispatchQueue(label: "glitchcam.video", qos: .userInteractive)
    private let ciContext = CIContext(options: [.cacheIntermediates: false, .name: "GlitchCam"])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let engine = EffectsEngine(width: CGFloat(CameraPipeline.width), height: CGFloat(CameraPipeline.height))
    private var delayPool: CVPixelBufferPool?
    private var outputPool: CVPixelBufferPool?

    private struct DelayedFrame { let time: TimeInterval; let buffer: CVPixelBuffer }
    private var delayQueue: [DelayedFrame] = []
    private var lastOutput: CVPixelBuffer?
    private var lastCamera: CVPixelBuffer?
    private var lastCameraFrameTime = ProcessInfo.processInfo.systemUptime
    private var cameraStalled = false
    private var watchdog: DispatchSourceTimer?
    /// Called on the video queue when the camera stops (true) or resumes (false) delivering frames.
    var onCameraStallChange: ((Bool) -> Void)?
    private let compositor = CompositionRenderer(width: CameraPipeline.width, height: CameraPipeline.height)
    private let bouncer = BouncingLogo(width: CameraPipeline.width, height: CameraPipeline.height)
    private var bouncerWasOn = false
    /// Called on the video queue when the bouncing logo hits a corner.
    var onCornerHit: (() -> Void)? {
        get { bouncer.onCornerHit }
        set { bouncer.onCornerHit = newValue }
    }
    private var lastEmit: TimeInterval = 0
    private var lastTick: TimeInterval = 0
    private var wasConnected = false
    private var currentInput: AVCaptureDeviceInput?

    init(shared: SharedState) {
        self.shared = shared
        super.init()
        delayPool = Self.makePool()
        outputPool = Self.makePool()
        startWatchdog()
    }

    private static func makePool() -> CVPixelBufferPool? {
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, [kCVPixelBufferPoolMinimumBufferCountKey: 4] as CFDictionary,
                                attrs as CFDictionary, &pool)
        return pool
    }

    // MARK: - Camera selection

    /// Real cameras only: our own virtual camera is excluded to avoid feedback loops.
    static func availableCameras() -> [AVCaptureDevice] {
        let types: [AVCaptureDevice.DeviceType]
        if #available(macOS 14.0, *) {
            types = [.builtInWideAngleCamera, .external, .continuityCamera, .deskViewCamera]
        } else {
            types = [.builtInWideAngleCamera, .externalUnknown]
        }
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
            .devices
            .filter { $0.localizedName != VirtualCameraSink.deviceName && $0.uniqueID != VirtualCameraSink.deviceUID }
    }

    func start(cameraID: String?) {
        videoQueue.async { [self] in
            session.beginConfiguration()
            if let currentInput { session.removeInput(currentInput) }
            let cams = Self.availableCameras()
            let device = cams.first(where: { $0.uniqueID == cameraID })
                ?? cams.first(where: { $0.deviceType == .builtInWideAngleCamera })
                ?? cams.first
            if let device, let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
                session.addInput(input)
                currentInput = input
            }
            if session.outputs.isEmpty {
                let output = AVCaptureVideoDataOutput()
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                output.alwaysDiscardsLateVideoFrames = true
                output.setSampleBufferDelegate(self, queue: videoQueue)
                if session.canAddOutput(output) { session.addOutput(output) }
            }
            if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        videoQueue.async { [self] in
            session.stopRunning()
            sink.disconnect()
        }
    }

    // MARK: - Per-frame processing

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let cameraBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastCameraFrameTime = ProcessInfo.processInfo.systemUptime
        process(cameraBuffer: cameraBuffer)
    }

    /// Keeps the output alive when the camera delivers nothing (unplugged, asleep, in use):
    /// scenes and overlays still render, and the UI learns that the camera has stalled.
    private func startWatchdog() {
        let timer = DispatchSource.makeTimerSource(queue: videoQueue)
        timer.schedule(deadline: .now() + 1, repeating: 1.0 / 30)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let idle = ProcessInfo.processInfo.systemUptime - self.lastCameraFrameTime
            if idle > 0.3 { self.process(cameraBuffer: nil) }
            let stalled = idle > 3
            if stalled != self.cameraStalled {
                self.cameraStalled = stalled
                self.onCameraStallChange?(stalled)
            }
        }
        timer.resume()
        watchdog = timer
    }

    private func process(cameraBuffer: CVPixelBuffer?) {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = lastTick == 0 ? 1.0 / 30 : min(0.25, now - lastTick)
        lastTick = now

        let connected = sink.connectIfNeeded()
        if connected != wasConnected {
            wasConnected = connected
            onSinkConnectionChange?(connected)
        }

        let settings = shared.settings
        let triggers = shared.triggers
        let rect = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)

        // 1. Scale the camera frame to 1280x720 (aspect fill) and push it into the delay line.
        if let cameraBuffer, let delayPool, let buffer = makeBuffer(from: delayPool) {
            let src = CIImage(cvPixelBuffer: cameraBuffer)
            let scale = max(rect.width / src.extent.width, rect.height / src.extent.height)
            let scaled = src.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let centered = scaled.transformed(by: CGAffineTransform(
                translationX: (rect.width - scaled.extent.width) / 2 - scaled.extent.minX,
                y: (rect.height - scaled.extent.height) / 2 - scaled.extent.minY)).cropped(to: rect)
            ciContext.render(centered, to: buffer, bounds: rect, colorSpace: colorSpace)
            delayQueue.append(DelayedFrame(time: now, buffer: buffer))
            let maxFrames = Int(EffectSettings.maxLatencyMs / 1000 * 30) + 30
            if delayQueue.count > maxFrames { delayQueue.removeFirst(delayQueue.count - maxFrames) }
        }

        // 2. Pick the newest frame that is old enough for the current latency.
        let latency = settings.bypass ? 0 : engine.latency(settings: settings, triggers: triggers, now: now, dt: dt) / 1000
        var candidate: CVPixelBuffer?
        if let idx = delayQueue.lastIndex(where: { $0.time <= now - latency }) {
            candidate = delayQueue[idx].buffer
            delayQueue.removeFirst(idx + 1)
        }

        // 3. Scenes and overlays. "Effects off" (bypass) means a clean camera: no scenes or overlays either.
        let doc = settings.bypass ? OverlayDocument() : shared.document
        let sceneActive = doc.scene.active != .none
        let bounce = doc.bounce
        if bounce.enabled != bouncerWasOn {
            bouncerWasOn = bounce.enabled
            if !bounce.enabled { bouncer.reset() }
        }
        // A dark-screen bouncing logo animates on its own, like a scene.
        let animated = sceneActive || (bounce.enabled && bounce.background == .dark)
        if let candidate { lastCamera = candidate }

        // 4. Frame-rate throttling and freezes hold the previous output (scenes keep animating).
        var hold = false
        if !settings.bypass && !animated {
            if settings.fps < 30, now - lastEmit < 1.0 / Double(settings.fps) - 0.004 { hold = true }
            if engine.shouldFreeze(settings: settings, triggers: triggers, now: now, dt: dt) { hold = true }
        }

        let source = candidate ?? (animated ? lastCamera : nil)
        if source != nil || animated, !hold || lastOutput == nil, let outputPool, let out = makeBuffer(from: outputPool) {
            let camera = source.map { CIImage(cvPixelBuffer: $0) }
            let darkScreen = bounce.enabled && bounce.background == .dark
                ? CIImage(color: CIColor(red: 0.015, green: 0.015, blue: 0.025)).cropped(to: rect) : nil
            var image = compositor.sceneImage(doc.scene, camera: camera, now: now)
                ?? darkScreen
                ?? camera
                ?? CIImage(color: .black).cropped(to: rect)
            let shotToken = shared.cornerShotToken
            if bounce.enabled && bounce.affectedByEffects {
                image = bouncer.render(bounce, over: image, now: now, shotToken: shotToken)
            }
            image = compositor.composite(doc.overlays, over: image, affectedByEffects: true)
            if !settings.bypass {
                let previous = lastOutput.map { CIImage(cvPixelBuffer: $0) }
                image = engine.process(image, previous: previous, settings: settings, triggers: triggers, now: now, dt: dt)
            }
            if bounce.enabled && !bounce.affectedByEffects {
                image = bouncer.render(bounce, over: image, now: now, shotToken: shotToken)
            }
            image = compositor.composite(doc.overlays, over: image, affectedByEffects: false)
            ciContext.render(image, to: out, bounds: rect, colorSpace: colorSpace)
            Self.setSerializableColorAttachments(out)
            lastOutput = out
            lastEmit = now
        }

        // 5. Always send the current output so the virtual camera stays live (repeats look like a freeze).
        guard let frame = lastOutput else { return }
        if let sample = makeSampleBuffer(frame, displayImmediately: false) { sink.enqueue(sample) }
        if let onFrame, let preview = makeSampleBuffer(frame, displayImmediately: true) { onFrame(preview) }
    }

    /// Frames cross into the camera extension over XPC. Core Image tags rendered buffers with a
    /// CGColorSpace object, which cannot be serialized and makes the extension reject every frame
    /// (CMIOExtensionSample Err -19646). Replace it with plain string color tags.
    private static func setSerializableColorAttachments(_ buffer: CVPixelBuffer) {
        CVBufferRemoveAllAttachments(buffer)
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    }

    private func makeBuffer(from pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        return buffer
    }

    private func makeSampleBuffer(_ pixelBuffer: CVPixelBuffer, displayImmediately: Bool) -> CMSampleBuffer? {
        var format: CMFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                           formatDescriptionOut: &format) == noErr,
              let format else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer,
                                                       formatDescription: format, sampleTiming: &timing,
                                                       sampleBufferOut: &sample) == noErr,
              let sample else { return nil }
        if displayImmediately, let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary],
           let first = attachments.first {
            first[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return sample
    }
}
