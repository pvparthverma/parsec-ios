import AVFoundation

/// Hands compressed frames to the display layer, which decodes them in hardware.
///
/// Called from the connection's queue, so a busy main thread never delays a frame.
final class FrameRenderer: @unchecked Sendable {
    private let renderer: AVSampleBufferVideoRenderer
    private let lock = NSLock()
    private var needsKeyframe: (() -> Void)?

    var onNeedsKeyframe: (() -> Void)? {
        get { lock.withLock { needsKeyframe } }
        set { lock.withLock { needsKeyframe = newValue } }
    }

    init(layer: AVSampleBufferDisplayLayer) {
        renderer = layer.sampleBufferRenderer
    }

    /// The picture on screen right now.
    func currentPicture() -> CVPixelBuffer? { renderer.displayedPixelBuffer() }

    func show(_ sample: CMSampleBuffer) {
        // Happens after returning from the background, or when the decoder gives up.
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            if !sample.isKeyframe {
                onNeedsKeyframe?()
                return
            }
        }
        renderer.enqueue(sample)
    }
}

private extension CMSampleBuffer {
    var isKeyframe: Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(self, createIfNecessary: false) as? [[CFString: Any]] else { return true }
        return attachments.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
    }
}
