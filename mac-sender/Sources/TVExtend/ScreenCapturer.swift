import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case displayNotFound
    var errorDescription: String? {
        "The virtual display did not show up in ScreenCaptureKit. Check Screen Recording permission."
    }
}

/// Captures one display (our virtual TV screen) with ScreenCaptureKit.
final class ScreenCapturer: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// Called on `queue` for every new, complete frame.
    var onFrame: ((CVPixelBuffer) -> Void)?
    var onStop: ((Error?) -> Void)?

    let queue: DispatchQueue
    private var stream: SCStream?

    /// Most recent frame. ScreenCaptureKit sends nothing while the screen is still,
    /// so we re-encode this one when the TV (re)connects and needs a keyframe.
    private(set) var lastPixelBuffer: CVPixelBuffer?

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    func start(displayID: CGDirectDisplayID, width: Int, height: Int, fps: Int) async throws {
        // A freshly created virtual display can take a moment to appear.
        var target: SCDisplay?
        for _ in 0..<25 {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            target = content.displays.first { $0.displayID == displayID }
            if target != nil { break }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        guard let target else { throw CaptureError.displayNotFound }

        let filter = SCContentFilter(display: target, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange // NV12, what the encoder wants
        config.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2 // HD standard, matches the encoder tags
        config.showsCursor = true
        config.queueDepth = 6

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stop() async {
        guard let stream else { return }
        self.stream = nil
        try? await stream.stopCapture()
        queue.sync { lastPixelBuffer = nil }
    }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        guard
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
            let rawStatus = attachments.first?[.status] as? Int,
            let status = SCFrameStatus(rawValue: rawStatus),
            status == .complete,
            let pixelBuffer = sampleBuffer.imageBuffer
        else { return }

        lastPixelBuffer = pixelBuffer
        onFrame?(pixelBuffer)
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStop?(error)
    }
}
