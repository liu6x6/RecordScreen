@preconcurrency import AVFoundation
import Foundation

typealias VideoFrameHandler = (CVPixelBuffer, CMTime) -> Void

final class VideoFrameDelivery: @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [UUID: VideoFrameHandler] = [:]
    private let defaultSlot = UUID()

    /// Replaces the default handler slot (used by the recording pipeline).
    func setHandler(_ handler: VideoFrameHandler?) {
        lock.lock()
        if let handler {
            handlers[defaultSlot] = handler
        } else {
            handlers.removeValue(forKey: defaultSlot)
        }
        lock.unlock()
    }

    /// Adds an additional handler (e.g. a WebRTC publisher) and returns its slot ID.
    @discardableResult
    func addHandler(_ handler: @escaping VideoFrameHandler) -> UUID {
        let id = UUID()
        lock.lock()
        handlers[id] = handler
        lock.unlock()
        return id
    }

    func removeHandler(_ id: UUID) {
        lock.lock()
        handlers.removeValue(forKey: id)
        lock.unlock()
    }

    func deliver(pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        lock.lock()
        let current = Array(handlers.values)
        lock.unlock()
        for handler in current {
            handler(pixelBuffer, presentationTime)
        }
    }
}
