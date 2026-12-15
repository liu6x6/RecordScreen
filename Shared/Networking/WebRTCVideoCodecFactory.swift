@preconcurrency import WebRTC

enum WebRTCVideoCodecFactory {
    static func makePeerConnectionFactory() -> RTCPeerConnectionFactory {
        RTCPeerConnectionFactory(
            encoderFactory: makeEncoderFactory(),
            decoderFactory: makeDecoderFactory()
        )
    }

    static func makeEncoderFactory() -> RTCVideoEncoderFactory {
        FullHDEncoderFactory()
    }

    static func makeDecoderFactory() -> RTCVideoDecoderFactory {
        FullHDDecoderFactory()
    }

    private static func supportedCodecs() -> [RTCVideoCodecInfo] {
        // The macOS defaults advertise Level 3.1, which cannot encode 1080p.
        // Level 4.0 supports 1920x1080 at 30 fps, including portrait rotation.
        [RTCH264Profile.constrainedHigh, .constrainedBaseline].map { profile in
            RTCVideoCodecInfo(name: kRTCVideoCodecH264Name, parameters: [
                "profile-level-id": RTCH264ProfileLevelId(profile: profile, level: .level4).hexString,
                "level-asymmetry-allowed": "1",
                "packetization-mode": "1"
            ])
        }
    }

    private final class FullHDEncoderFactory: RTCVideoEncoderFactoryH264 {
        override func supportedCodecs() -> [RTCVideoCodecInfo] {
            WebRTCVideoCodecFactory.supportedCodecs()
        }
    }

    private final class FullHDDecoderFactory: RTCVideoDecoderFactoryH264 {
        override func supportedCodecs() -> [RTCVideoCodecInfo] {
            WebRTCVideoCodecFactory.supportedCodecs()
        }
    }
}
