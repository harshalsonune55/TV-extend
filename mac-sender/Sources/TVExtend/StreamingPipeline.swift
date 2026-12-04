import CoreGraphics
import CoreMedia
import Foundation
import Network
import VirtualDisplayBridge

enum PipelineError: LocalizedError {
    case virtualDisplayUnsupported
    case virtualDisplayFailed
    case noScreenRecordingPermission

    var errorDescription: String? {
        switch self {
        case .virtualDisplayUnsupported:
            return "This macOS version doesn't expose the virtual display API."
        case .virtualDisplayFailed:
            return "macOS refused to create the virtual display."
        case .noScreenRecordingPermission:
            return "Allow TV Extend in System Settings → Privacy & Security → Screen Recording, then quit and reopen the app."
        }
    }
}

/// virtual display -> ScreenCaptureKit -> VideoToolbox -> TCP
final class StreamingPipeline: @unchecked Sendable {
    struct Settings {
        var width: Int
        var height: Int
        var fps: Int
        var bitrate: Int
    }

    var onStatus: ((String) -> Void)?
    var onEnded: ((String?) -> Void)?

    private let settings: Settings
    private let captureQueue = DispatchQueue(label: "tvextend.capture", qos: .userInteractive)
    private var virtualDisplay: TVVirtualDisplay?
    private var capturer: ScreenCapturer?
    private var encoder: H264Encoder?
    private var sender: StreamSender?
    private var lastKeyframeRequest = Date.distantPast

    init(settings: Settings) {
        self.settings = settings
    }

    @MainActor
    func start(endpoint: NWEndpoint) async throws {
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
            throw PipelineError.noScreenRecordingPermission
        }
        guard TVVirtualDisplay.isSupported() else { throw PipelineError.virtualDisplayUnsupported }

        // 1. Extra monitor that macOS will extend the desktop onto.
        guard let display = TVVirtualDisplay(name: "Google TV",
                                             width: settings.width,
                                             height: settings.height,
                                             refreshRate: Double(settings.fps))
        else { throw PipelineError.virtualDisplayFailed }
        virtualDisplay = display
        onStatus?("Virtual display created")

        // 2. Encoder.
        let encoder = try H264Encoder(width: settings.width, height: settings.height,
                                      fps: settings.fps, bitrate: settings.bitrate)
        self.encoder = encoder

        // 3. Network.
        let sender = StreamSender(width: settings.width, height: settings.height, fps: settings.fps)
        self.sender = sender
        encoder.onEncoded = { [weak sender] data, isKey, pts in
            sender?.send(data, isKeyframe: isKey, ptsMicros: pts)
        }
        sender.onKeyframeNeeded = { [weak self] in self?.forceKeyframe() }
        sender.onStateChange = { [weak self] state in
            guard let self else { return }
            switch state {
            case .connecting: self.onStatus?("Connecting to TV…")
            case .connected: self.onStatus?("Streaming")
            case .waiting(let msg): self.onStatus?("Waiting for TV: \(msg)")
            case .failed(let msg): self.onEnded?("Connection failed: \(msg)")
            case .closed: break
            }
        }

        // 4. Capture.
        let capturer = ScreenCapturer(queue: captureQueue)
        self.capturer = capturer
        capturer.onFrame = { [weak encoder] pixelBuffer in
            encoder?.encode(pixelBuffer, pts: CMClockGetTime(CMClockGetHostTimeClock()))
        }
        capturer.onStop = { [weak self] error in
            self?.onEnded?(error.map { "Capture stopped: \($0.localizedDescription)" })
        }

        sender.connect(to: endpoint)
        do {
            try await capturer.start(displayID: display.displayID,
                                     width: settings.width, height: settings.height, fps: settings.fps)
        } catch {
            await stop()
            throw error
        }
    }

    @MainActor
    func stop() async {
        await capturer?.stop()
        capturer = nil
        sender?.close()
        sender = nil
        encoder?.invalidate()
        encoder = nil
        virtualDisplay = nil // removes the monitor; windows move back to the main screen
    }

    /// Ask for a keyframe and, if the screen is static, re-send the last frame so the
    /// TV gets a picture right away instead of waiting for something to change.
    private func forceKeyframe() {
        captureQueue.async { [weak self] in
            guard let self, let encoder = self.encoder else { return }
            let now = Date()
            if now.timeIntervalSince(self.lastKeyframeRequest) < 0.25 { return } // throttle
            self.lastKeyframeRequest = now
            encoder.requestKeyframe()
            if let last = self.capturer?.lastPixelBuffer {
                encoder.encode(last, pts: CMClockGetTime(CMClockGetHostTimeClock()))
            }
        }
    }
}
