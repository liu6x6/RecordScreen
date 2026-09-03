import SwiftUI

/// Sheet for sharing the currently captured Mac screen with a receiver Mac:
/// discover receivers, connect, configure the stream, start/stop sharing.
struct MacShareScreen: View {
    @ObservedObject var shareService: MacShareService
    @ObservedObject var screenCaptureService: MacScreenCaptureService
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Receiver Macs (\(shareService.discovery.peers.count))") {
                    if shareService.discovery.peers.isEmpty {
                        ContentUnavailableView(
                            "No Receivers Found",
                            systemImage: "desktopcomputer.trianglebadge.exclamationmark",
                            description: Text("Start RecordScreen on another Mac on this Wi-Fi network, then refresh.")
                        )
                    } else {
                        ForEach(shareService.discovery.peers) { peer in
                            HStack {
                                Label(peer.name, systemImage: "desktopcomputer")
                                Spacer()
                                if isConnected(to: peer) {
                                    Label("Connected", systemImage: "checkmark.circle.fill")
                                        .foregroundStyle(AppTheme.Color.primary)
                                } else {
                                    Button("Connect") {
                                        shareService.discovery.connect(to: peer)
                                    }
                                    .disabled(shareService.publisher.state.isActive)
                                }
                            }
                        }
                    }
                }

                Section("Stream Settings") {
                    Picker("Resolution", selection: $shareService.configuration.resolution) {
                        ForEach(StreamConfiguration.Resolution.allCases) { resolution in
                            Text(resolution.rawValue).tag(resolution)
                        }
                    }
                    .disabled(shareService.publisher.state.isActive)
                }

                Section("Sharing") {
                    LabeledContent("Source", value: screenCaptureService.activeModeDescription ?? "Not capturing")
                    LabeledContent("Status", value: shareStatusDescription)

                    if shareService.publisher.state.isActive {
                        Button("Stop Sharing", systemImage: "stop.fill", role: .destructive) {
                            shareService.stopSharing()
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("Start Sharing", systemImage: "antenna.radiowaves.left.and.right") {
                            Task {
                                await shareService.startSharing()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canStartSharing)
                    }

                    if shareService.discovery.state != .idle {
                        Button("Disconnect", role: .cancel) {
                            shareService.disconnect()
                        }
                        .disabled(shareService.publisher.state.isActive)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(minWidth: 520, minHeight: 420)
            .navigationTitle("Share Mac Screen")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onDismiss)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        shareService.startBrowsing()
                    }
                }
            }
        }
        .frame(minWidth: 520, minHeight: 420)
        .task {
            shareService.startBrowsing()
        }
        .alert("Screen Sharing Error", isPresented: Binding(
            get: { shareService.errorMessage != nil },
            set: { if !$0 { shareService.dismissError() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(shareService.errorMessage ?? "")
        }
    }

    private var canStartSharing: Bool {
        shareService.discovery.state == .connected && screenCaptureService.isCapturing
    }

    private var shareStatusDescription: String {
        let peerName = shareService.discovery.connectedPeerName
        switch shareService.shareState {
        case .connected where shareService.publisher.state.isActive:
            return "Live to \(peerName ?? "receiver")"
        case .connected:
            return "Connected to \(peerName ?? "receiver")"
        default:
            return shareService.shareState.title
        }
    }

    private func isConnected(to peer: ReceiverPeer) -> Bool {
        guard shareService.discovery.state == .connected,
              let connectedName = shareService.discovery.connectedPeerName else { return false }
        return connectedName == peer.name
    }
}
