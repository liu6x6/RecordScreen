#if DEBUG
import Foundation
@preconcurrency import WebRTC

@MainActor
final class WebRTCVideoStatistics {
    enum Direction {
        case inbound
        case outbound

        var statsType: String {
            switch self {
            case .inbound: "inbound-rtp"
            case .outbound: "outbound-rtp"
            }
        }

        var label: String {
            switch self {
            case .inbound: "Mac inbound video stats"
            case .outbound: "iPhone outbound video stats"
            }
        }

        var fields: [String] {
            switch self {
            case .inbound:
                ["packetsReceived", "framesReceived", "framesDecoded", "framesDropped", "keyFramesDecoded"]
            case .outbound:
                ["framesEncoded", "framesSent", "packetsSent", "bytesSent", "retransmittedPacketsSent",
                 "keyFramesEncoded", "frameWidth", "frameHeight", "qualityLimitationReason", "targetBitrate"]
            }
        }
    }

    private var task: Task<Void, Never>?

    deinit {
        task?.cancel()
    }

    func start(on peerConnection: RTCPeerConnection, direction: Direction) {
        guard task == nil else { return }
        task = Task { [weak peerConnection] in
            while !Task.isCancelled {
                guard let peerConnection else { return }
                let report = await peerConnection.statistics()
                guard !Task.isCancelled else { return }
                Self.log(report, direction: direction)
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch is CancellationError {
                    return
                } catch {
                    AppLog.webRTC.error("Video statistics sampling stopped: \(error.localizedDescription, privacy: .public)")
                    return
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private static func log(_ report: RTCStatisticsReport, direction: Direction) {
        let streams = report.statistics.values.filter {
            $0.type == direction.statsType && ($0.values["kind"] as? String) == "video"
        }
        if streams.isEmpty {
            AppLog.webRTC.info("\(direction.label, privacy: .public): no video RTP stream reported.")
        }
        for stream in streams {
            let values = stream.values
            let codecStats = (values["codecId"] as? String).flatMap { report.statistics[$0] }
            let codec = codecStats?.values["mimeType"] as? String ?? "unknown"
            let format = codecStats?.values["sdpFmtpLine"] as? String ?? "unknown"
            let counters = fields(direction.fields, in: values)
            let path = selectedPath(for: stream, in: report)
            AppLog.webRTC.info("\(direction.label, privacy: .public): codec=\(codec, privacy: .public) fmtp=\(format, privacy: .public) \(counters, privacy: .public) \(path, privacy: .public)")
        }
    }

    private static func selectedPath(for stream: RTCStatistics, in report: RTCStatisticsReport) -> String {
        guard let transportID = stream.values["transportId"] as? String,
              let pairID = report.statistics[transportID]?.values["selectedCandidatePairId"] as? String,
              let pair = report.statistics[pairID] else { return "path=unavailable" }
        let localCandidate = (pair.values["localCandidateId"] as? String).flatMap { report.statistics[$0] }
        let route = localCandidate.map { fields(["protocol", "candidateType"], in: $0.values) } ?? ""
        let counters = fields(["state", "requestsSent", "responsesReceived", "currentRoundTripTime",
                               "availableOutgoingBitrate", "packetsDiscardedOnSend"], in: pair.values)
        return "path \(route) \(counters)"
    }

    private static func fields(_ keys: [String], in values: [String: NSObject]) -> String {
        keys.map { key in
            let value = values[key]
            return "\(key)=\((value as? NSNumber)?.stringValue ?? (value as? String) ?? "n/a")"
        }
        .joined(separator: " ")
    }
}
#endif
