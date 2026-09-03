@preconcurrency import AVFoundation
import Foundation
@preconcurrency import WebRTC

/// Publishes the captured Mac screen over WebRTC to a remote receiver,
/// mirroring the iPhone's WebRTCPublisher but sourcing frames from
/// ScreenCaptureKit via MacScreenCaptureService.
@MainActor
final class MacScreenPublisher: NSObject, ObservableObject, StreamPublisher {
    @Published private(set) var state: StreamConnectionState = .idle
    @Published private(set) var localVideoTrack: RTCVideoTrack?

    var signalSender: ((SignalingMessage) throws -> Void)?
    var onError: ((Error) -> Void)?

    private let streamID = "recordscreen-video"
    private let screenCapture: MacScreenCaptureService
    private var factory: RTCPeerConnectionFactory?
    private var peerConnection: RTCPeerConnection?
    private var videoSource: RTCVideoSource?
    private var capturer: RTCVideoCapturer?
    private var frameHandlerID: UUID?
    private var queuedRemoteCandidates: [RTCIceCandidate] = []
    private var hasRemoteDescription = false
    private var isPublishing = false

    init(screenCapture: MacScreenCaptureService) {
        self.screenCapture = screenCapture
        super.init()
    }

    func startPublishing(configuration: StreamConfiguration) async throws {
        guard !isPublishing else { return }
        guard signalSender != nil else {
            throw SignalingError.handshakeIncomplete
        }
        guard screenCapture.isCapturing else {
            throw MacScreenPublisherError.captureUnavailable
        }

        state = .preparing
        AppLog.webRTC.info("Preparing Mac screen WebRTC publisher.")
        do {
            let factory = RTCPeerConnectionFactory()
            let peerConnection = try makePeerConnection(factory: factory)
            let source = factory.videoSource()
            let videoTrack = factory.videoTrack(with: source, trackId: streamID)

            // Keep the encoded stream at the configured resolution regardless of
            // the (often Retina-scaled) capture size.
            let (width, height) = Self.targetSize(for: configuration.resolution)
            source.adaptOutputFormat(
                toWidth: Int32(width),
                height: Int32(height),
                fps: Int32(configuration.frameRate)
            )

            self.factory = factory
            self.peerConnection = peerConnection
            self.videoSource = source
            self.localVideoTrack = videoTrack
            isPublishing = true

            let capturer = RTCVideoCapturer(delegate: source)
            self.capturer = capturer
            frameHandlerID = screenCapture.addVideoFrameHandler { [weak source, weak capturer] pixelBuffer, presentationTime in
                guard let source, let capturer else { return }
                let frame = RTCVideoFrame(
                    buffer: RTCCVPixelBuffer(pixelBuffer: pixelBuffer),
                    rotation: ._0,
                    timeStampNs: Int64(CMTimeGetSeconds(presentationTime) * 1_000_000_000)
                )
                source.capturer(capturer, didCapture: frame)
            }

            peerConnection.add(videoTrack, streamIds: [streamID])
            AppLog.webRTC.info("Started Mac screen WebRTC frame feed.")

            let offer = try await createOffer(on: peerConnection)
            try await setLocalDescription(offer, on: peerConnection)
            AppLog.webRTC.info("Created and set Mac screen WebRTC offer.")
            try send(.offer(sdp: offer.sdp))
            state = .connecting
        } catch {
            fail(error)
            throw error
        }
    }

    func stopPublishing() {
        tearDown()
        state = .idle
    }

    func handle(_ message: SignalingMessage) async throws {
        guard let peerConnection else {
            throw MacScreenPublisherError.peerConnectionUnavailable
        }

        switch message.kind {
        case .answer:
            guard let sdp = message.sdp else {
                throw SignalingError.malformedMessage
            }
            let answer = RTCSessionDescription(type: .answer, sdp: sdp)
            try await setRemoteDescription(answer, on: peerConnection)
            hasRemoteDescription = true
            try await addQueuedCandidates(to: peerConnection)
        case .candidate:
            guard let candidate = message.candidate else {
                throw SignalingError.malformedMessage
            }
            let rtcCandidate = RTCIceCandidate(
                sdp: candidate.sdp,
                sdpMLineIndex: candidate.sdpMLineIndex,
                sdpMid: candidate.sdpMid
            )
            if hasRemoteDescription {
                try await add(candidate: rtcCandidate, to: peerConnection)
            } else {
                queuedRemoteCandidates.append(rtcCandidate)
            }
        case .disconnect:
            stopPublishing()
        case .hello, .ack, .offer:
            throw SignalingError.malformedMessage
        }
    }

    private static func targetSize(for resolution: StreamConfiguration.Resolution) -> (Int, Int) {
        switch resolution {
        case .hd:
            (1280, 720)
        case .fullHD:
            (1920, 1080)
        }
    }

    private func makePeerConnection(factory: RTCPeerConnectionFactory) throws -> RTCPeerConnection {
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        configuration.bundlePolicy = .maxBundle
        configuration.rtcpMuxPolicy = .require
        configuration.iceTransportPolicy = .all
        configuration.iceServers = []

        let constraints = RTCMediaConstraints(
            mandatoryConstraints: [
                "OfferToReceiveAudio": "false",
                "OfferToReceiveVideo": "false",
                "DtlsSrtpKeyAgreement": "true"
            ],
            optionalConstraints: nil
        )
        guard let peerConnection = factory.peerConnection(
            with: configuration,
            constraints: constraints,
            delegate: self
        ) else {
            throw MacScreenPublisherError.peerConnectionUnavailable
        }
        return peerConnection
    }

    private func createOffer(on peerConnection: RTCPeerConnection) async throws -> RTCSessionDescription {
        let constraints = RTCMediaConstraints(
            mandatoryConstraints: [
                "OfferToReceiveAudio": "false",
                "OfferToReceiveVideo": "false"
            ],
            optionalConstraints: nil
        )
        return try await withCheckedThrowingContinuation { continuation in
            peerConnection.offer(for: constraints) { description, error in
                if let description {
                    continuation.resume(returning: description)
                } else {
                    continuation.resume(throwing: error ?? MacScreenPublisherError.offerCreationFailed)
                }
            }
        }
    }

    private func setLocalDescription(
        _ description: RTCSessionDescription,
        on peerConnection: RTCPeerConnection
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            peerConnection.setLocalDescription(description) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    private func setRemoteDescription(
        _ description: RTCSessionDescription,
        on peerConnection: RTCPeerConnection
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            peerConnection.setRemoteDescription(description) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    private func addQueuedCandidates(to peerConnection: RTCPeerConnection) async throws {
        let candidates = queuedRemoteCandidates
        queuedRemoteCandidates.removeAll(keepingCapacity: false)
        for candidate in candidates {
            try await add(candidate: candidate, to: peerConnection)
        }
    }

    private func add(candidate: RTCIceCandidate, to peerConnection: RTCPeerConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            peerConnection.add(candidate) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }

    private func send(_ message: SignalingMessage) throws {
        guard let signalSender else {
            throw SignalingError.unavailable
        }
        try signalSender(message)
    }

    private func fail(_ error: Error) {
        AppLog.webRTC.error("Mac screen WebRTC failed: \(error.localizedDescription, privacy: .public)")
        tearDown()
        state = .failed(error.localizedDescription)
        onError?(error)
    }

    private func tearDown() {
        if let frameHandlerID {
            screenCapture.removeVideoFrameHandler(frameHandlerID)
        }
        frameHandlerID = nil
        peerConnection?.close()
        queuedRemoteCandidates.removeAll(keepingCapacity: false)
        hasRemoteDescription = false
        isPublishing = false
        capturer = nil
        localVideoTrack = nil
        videoSource = nil
        peerConnection = nil
        factory = nil
    }
}

extension MacScreenPublisher: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}

    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {
        AppLog.webRTC.info("Mac screen WebRTC negotiation was requested.")
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        Task { @MainActor [weak self] in
            self?.handleICEConnectionState(newState)
        }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        let message = SignalingMessage.candidate(ICECandidateMessage(
            sdp: candidate.sdp,
            sdpMid: candidate.sdpMid,
            sdpMLineIndex: candidate.sdpMLineIndex
        ))
        Task { @MainActor [weak self] in
            self?.sendLocalCandidate(message)
        }
    }

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        Task { @MainActor [weak self] in
            self?.handlePeerConnectionState(newState)
        }
    }
}

private extension MacScreenPublisher {
    func handleICEConnectionState(_ newState: RTCIceConnectionState) {
        AppLog.webRTC.info("Mac screen ICE connection state: \(String(describing: newState), privacy: .public).")
        switch newState {
        case .connected, .completed:
            state = .connected
        case .disconnected:
            if isPublishing {
                state = .reconnecting
            }
        case .failed:
            fail(MacScreenPublisherError.iceConnectionFailed)
        case .closed:
            break
        case .new, .checking, .count:
            break
        @unknown default:
            break
        }
    }

    func sendLocalCandidate(_ message: SignalingMessage) {
        AppLog.webRTC.info("Mac screen generated a local ICE candidate.")
        do {
            try send(message)
        } catch {
            fail(error)
        }
    }

    func handlePeerConnectionState(_ newState: RTCPeerConnectionState) {
        if newState == .failed {
            fail(MacScreenPublisherError.iceConnectionFailed)
        }
    }
}

private enum MacScreenPublisherError: LocalizedError {
    case peerConnectionUnavailable
    case captureUnavailable
    case offerCreationFailed
    case iceConnectionFailed

    var errorDescription: String? {
        switch self {
        case .peerConnectionUnavailable:
            "Could not create a WebRTC peer connection."
        case .captureUnavailable:
            "The Mac screen capture is not running."
        case .offerCreationFailed:
            "Could not create the WebRTC offer."
        case .iceConnectionFailed:
            "The WebRTC video connection failed."
        }
    }
}
