import CoreVideo
import Foundation
@preconcurrency import WebRTC
import XCTest

final class WebRTCVideoCodecTests: XCTestCase {
    func testNegotiates1080pCapableH264WithMacReceiver() async throws {
        let codecs = try await negotiate(
            receiverFactory: WebRTCVideoCodecFactory.makePeerConnectionFactory()
        )
        let h264 = try XCTUnwrap(codecs.first { $0.name == kRTCVideoCodecH264Name })
        let profile = try XCTUnwrap(RTCH264ProfileLevelId(
            hexString: try XCTUnwrap(h264.parameters["profile-level-id"] as? String)
        ))
        XCTAssertGreaterThanOrEqual(profile.level.rawValue, RTCH264Level.level4.rawValue)
    }

    func testStillNegotiatesWithLegacyLevel31Receiver() async throws {
        let codecs = try await negotiate(receiverFactory: RTCPeerConnectionFactory())
        XCTAssertTrue(codecs.contains { $0.name == kRTCVideoCodecH264Name })
    }

    func testContinuesEncodingAndDecodingAfter720pTo1080pTransition() throws {
        let codec = try XCTUnwrap(WebRTCVideoCodecFactory.makeEncoderFactory().supportedCodecs().first)
        let encoder = try XCTUnwrap(WebRTCVideoCodecFactory.makeEncoderFactory().createEncoder(codec))
        let decoder = try XCTUnwrap(WebRTCVideoCodecFactory.makeDecoderFactory().createDecoder(codec))
        defer {
            XCTAssertEqual(encoder.release(), 0)
            XCTAssertEqual(decoder.release(), 0)
        }
        try encodeAndDecode(width: 1280, height: 720, frameCount: 30, encoder: encoder, decoder: decoder)
        XCTAssertEqual(encoder.release(), 0)
        XCTAssertEqual(decoder.release(), 0)
        try encodeAndDecode(width: 1920, height: 1080, frameCount: 600, encoder: encoder, decoder: decoder)
    }

    func testEncodesAndDecodesPortrait1080pWithBaselineProfile() throws {
        let codec = try XCTUnwrap(WebRTCVideoCodecFactory.makeEncoderFactory().supportedCodecs().last)
        let encoder = try XCTUnwrap(WebRTCVideoCodecFactory.makeEncoderFactory().createEncoder(codec))
        let decoder = try XCTUnwrap(WebRTCVideoCodecFactory.makeDecoderFactory().createDecoder(codec))
        defer {
            XCTAssertEqual(encoder.release(), 0)
            XCTAssertEqual(decoder.release(), 0)
        }
        try encodeAndDecode(width: 1080, height: 1920, frameCount: 30, encoder: encoder, decoder: decoder)
    }

    private func encodeAndDecode(
        width: Int, height: Int, frameCount: Int,
        encoder: RTCVideoEncoder, decoder: RTCVideoDecoder
    ) throws {
        let decoded = expectation(description: "Decoded \(frameCount) frames at \(width)x\(height)")
        decoded.expectedFulfillmentCount = frameCount
        decoder.setCallback { frame in
            XCTAssertEqual(Int(frame.width), width)
            XCTAssertEqual(Int(frame.height), height)
            decoded.fulfill()
        }
        XCTAssertEqual(decoder.startDecode(withNumberOfCores: 4), 0)
        encoder.setCallback { image, info in
            XCTAssertEqual(Int(image.encodedWidth), width)
            XCTAssertEqual(Int(image.encodedHeight), height)
            XCTAssertEqual(decoder.decode(
                image, missingFrames: false, codecSpecificInfo: info, renderTimeMs: 0
            ), 0)
            return true
        }

        let settings = RTCVideoEncoderSettings()
        settings.name = kRTCVideoCodecH264Name
        settings.width = UInt16(width)
        settings.height = UInt16(height)
        settings.startBitrate = 3000
        settings.maxFramerate = 30
        XCTAssertEqual(encoder.startEncode(with: settings, numberOfCores: 4), 0)

        var buffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
            &buffer
        ), kCVReturnSuccess)
        let pixelBuffer = try XCTUnwrap(buffer)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(pixelBuffer, []), kCVReturnSuccess)
        for plane in 0..<CVPixelBufferGetPlaneCount(pixelBuffer) {
            let address = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, plane))
            memset(
                address, plane == 0 ? 16 : 128,
                CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, plane) *
                    CVPixelBufferGetHeightOfPlane(pixelBuffer, plane)
            )
        }
        XCTAssertEqual(CVPixelBufferUnlockBaseAddress(pixelBuffer, []), kCVReturnSuccess)

        for index in 0..<frameCount {
            let frame = RTCVideoFrame(
                buffer: RTCCVPixelBuffer(pixelBuffer: pixelBuffer),
                rotation: ._0, timeStampNs: 1_000_000_000 + Int64(index) * 1_000_000_000 / 30
            )
            frame.timeStamp = Int32(index * 3000)
            let type: RTCFrameType = index == 0 ? .videoFrameKey : .videoFrameDelta
            XCTAssertEqual(encoder.encode(
                frame, codecSpecificInfo: nil, frameTypes: [NSNumber(value: type.rawValue)]
            ), 0, "Encoding stopped at frame \(index)")
            Thread.sleep(forTimeInterval: 1.0 / 30)
        }
        wait(for: [decoded], timeout: 5)
    }

    private func negotiate(receiverFactory: RTCPeerConnectionFactory) async throws -> [RTCRtpCodecParameters] {
        let publisherFactory = WebRTCVideoCodecFactory.makePeerConnectionFactory()
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        configuration.iceServers = []
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let publisher = try XCTUnwrap(publisherFactory.peerConnection(
            with: configuration, constraints: constraints, delegate: nil
        ))
        let receiver = try XCTUnwrap(receiverFactory.peerConnection(
            with: configuration, constraints: constraints, delegate: nil
        ))
        defer {
            publisher.close()
            receiver.close()
        }
        let source = publisherFactory.videoSource()
        let track = publisherFactory.videoTrack(with: source, trackId: "test-video")
        let sender = try XCTUnwrap(publisher.add(track, streamIds: ["test-stream"]))
        let offer: RTCSessionDescription = try await withCheckedThrowingContinuation { continuation in
            publisher.offer(for: constraints) { description, error in
                if let description {
                    continuation.resume(returning: description)
                } else {
                    continuation.resume(throwing: error ?? TestError.missingDescription)
                }
            }
        }
        try await set(offer, on: publisher, local: true)
        try await set(offer, on: receiver, local: false)
        let answer: RTCSessionDescription = try await withCheckedThrowingContinuation { continuation in
            receiver.answer(for: constraints) { description, error in
                if let description {
                    continuation.resume(returning: description)
                } else {
                    continuation.resume(throwing: error ?? TestError.missingDescription)
                }
            }
        }
        try await set(answer, on: receiver, local: true)
        try await set(answer, on: publisher, local: false)
        return sender.parameters.codecs
    }

    private func set(_ description: RTCSessionDescription, on peer: RTCPeerConnection, local: Bool) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let completion: @Sendable (Error?) -> Void = { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
            if local {
                peer.setLocalDescription(description, completionHandler: completion)
            } else {
                peer.setRemoteDescription(description, completionHandler: completion)
            }
        }
    }

    private enum TestError: Error {
        case missingDescription
    }
}
