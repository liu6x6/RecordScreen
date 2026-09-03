import Foundation

/// Orchestrates sharing the captured Mac screen with a remote receiver Mac:
/// Bonjour discovery, TCP signaling handshake, and the WebRTC publisher —
/// mirroring the iPhone's CameraScreen wiring.
@MainActor
final class MacShareService: ObservableObject {
    let discovery = ReceiverDiscoveryService()
    let publisher: MacScreenPublisher

    @Published var configuration = StreamConfiguration()
    @Published private(set) var errorMessage: String?

    private let screenCapture: MacScreenCaptureService
    private var captureListenerID: UUID?

    init(screenCapture: MacScreenCaptureService) {
        self.screenCapture = screenCapture
        self.publisher = MacScreenPublisher(screenCapture: screenCapture)

        publisher.signalSender = { [unowned discovery] message in
            try discovery.send(message)
        }
        publisher.onError = { [weak self] error in
            self?.errorMessage = error.localizedDescription
        }
        discovery.onSignalMessage = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.publisher.handle(message)
                } catch {
                    self.errorMessage = error.localizedDescription
                }
            }
        }
        discovery.onControlDisconnected = { [weak self] in
            self?.stopSharing()
        }
    }

    var shareState: StreamConnectionState {
        publisher.state == .idle ? discovery.state : publisher.state
    }

    func startBrowsing() {
        discovery.startBrowsing()
    }

    func startSharing() async {
        guard discovery.state == .connected else {
            errorMessage = "Connect to a receiver Mac first."
            return
        }
        guard screenCapture.isCapturing else {
            errorMessage = "Choose a display, window, or region to share first."
            return
        }

        // Stop sharing automatically if the screen capture stops underneath us.
        captureListenerID = screenCapture.addCaptureStateChangedListener { [weak self] isCapturing in
            guard !isCapturing else { return }
            Task { @MainActor [weak self] in
                self?.stopSharing()
            }
        }

        do {
            try await publisher.startPublishing(configuration: configuration)
        } catch {
            removeCaptureListener()
            errorMessage = error.localizedDescription
        }
    }

    func stopSharing() {
        removeCaptureListener()
        publisher.stopPublishing()
    }

    func disconnect() {
        stopSharing()
        discovery.disconnect()
    }

    func dismissError() {
        errorMessage = nil
    }

    private func removeCaptureListener() {
        if let captureListenerID {
            screenCapture.removeCaptureStateChangedListener(captureListenerID)
        }
        captureListenerID = nil
    }
}
