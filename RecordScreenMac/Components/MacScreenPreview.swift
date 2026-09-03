@preconcurrency import AVFoundation
import SwiftUI

/// Live preview of Mac screen capture frames backed by AVSampleBufferDisplayLayer.
struct MacScreenPreview: NSViewRepresentable {
    let service: MacScreenCaptureService

    func makeNSView(context: Context) -> SampleBufferPreviewView {
        let view = SampleBufferPreviewView()
        service.setSampleBufferHandler { [weak view] sampleBuffer in
            view?.enqueue(sampleBuffer)
        }
        return view
    }

    func updateNSView(_ nsView: SampleBufferPreviewView, context: Context) {}

    static func dismantleNSView(_ nsView: SampleBufferPreviewView, coordinator: ()) {
        nsView.flush()
    }
}

final class SampleBufferPreviewView: NSView {
    private let displayLayer = AVSampleBufferDisplayLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        displayLayer.videoGravity = .resizeAspect
        layer?.addSublayer(displayLayer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        displayLayer.frame = bounds
    }

    func enqueue(_ sampleBuffer: CMSampleBuffer) {
        guard sampleBuffer.isValid else { return }
        if displayLayer.status == .failed {
            displayLayer.flush()
        }
        displayLayer.enqueue(sampleBuffer)
    }

    func flush() {
        displayLayer.flush()
    }
}
