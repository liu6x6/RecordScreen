import AppKit
import SwiftUI

struct ReceiverScreen: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var receiver: ReceiverService
    @ObservedObject var continuityCamera: ContinuityCameraService
    @ObservedObject var screenCapture: IPhoneScreenCaptureService
    @ObservedObject var macScreen: MacScreenCaptureService
    @ObservedObject var shareService: MacShareService
    @ObservedObject var recordingCoordinator: RecordingCoordinator
    @State private var previewSource: PreviewSource = .webRTC
    @State private var isShowingCameraPicker = false
    @State private var isShowingScreenPicker = false
    @State private var isShowingMacScreenPicker = false
    @State private var isShowingShareSetup = false
    @State private var isShowingShareSheet = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.medium) {
            HStack {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xSmall) {
                    Text("Receiver")
                        .font(.title.bold())
                    Text(receiver.connectedPeerName.map { "Connected to \($0)." } ?? "Discoverable to iPhones on this Wi-Fi network.")
                        .foregroundStyle(AppTheme.Color.secondaryText)
                }
                Spacer()
                Button("Find iPhone Camera", systemImage: "iphone.and.arrow.forward") {
                    isShowingCameraPicker = true
                }
                Button("Find iPhone Screen", systemImage: "rectangle.on.rectangle") {
                    isShowingScreenPicker = true
                }
                Button("Record Mac Screen", systemImage: "record.circle") {
                    isShowingMacScreenPicker = true
                }
                Button("Share My Screen", systemImage: "antenna.radiowaves.left.and.right") {
                    isShowingShareSetup = true
                }
                Button("Choose Recording Folder", systemImage: "folder.badge.gearshape") {
                    Task {
                        await recordingCoordinator.chooseRecordingFolder()
                    }
                }
                .disabled(recordingCoordinator.recordingService.state.isBusy)
                recordingButton
                Button("Start Receiver") {
                    Task {
                        do {
                            try await receiver.startReceiving()
                        } catch {
                            receiver.report(error)
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(receiver.state.isActive)
            }

            Picker("Preview Source", selection: $previewSource) {
                ForEach(PreviewSource.allCases) { source in
                    Text(source.title).tag(source)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: previewSource) { previous, source in
                Task {
                    await recordingCoordinator.stopRecording(ifActiveSource: previous.recordingSource)
                }
                switch source {
                case .webRTC:
                    continuityCamera.stop()
                    screenCapture.stop()
                    Task {
                        await macScreen.stop()
                    }
                case .continuityCamera:
                    screenCapture.stop()
                    Task {
                        await macScreen.stop()
                    }
                case .macScreen:
                    continuityCamera.stop()
                    screenCapture.stop()
                }
            }

            ZStack {
                RoundedRectangle(cornerRadius: AppTheme.Radius.card)
                    .fill(AppTheme.Color.videoSurface)
                if previewSource == .continuityCamera, continuityCamera.isCapturing {
                    ContinuityCameraPreview(session: continuityCamera.captureSession)
                } else if previewSource == .webRTC, let remoteVideoTrack = receiver.remoteVideoTrack {
                    RemoteVideoView(videoTrack: remoteVideoTrack)
                } else if previewSource == .macScreen, macScreen.isCapturing {
                    MacScreenPreview(service: macScreen)
                } else {
                    ContentUnavailableView(
                        previewSource.emptyStateTitle,
                        systemImage: previewSource.emptyStateIcon,
                        description: Text(previewSource.emptyStateDescription
                        )
                    )
                    .foregroundStyle(.white)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            ReceiverStatusCard(state: receiver.state)

            HStack {
                Button("Stop Receiver", role: .cancel) {
                    receiver.stopReceiving()
                }
                .disabled(!receiver.isReceiving)
                Spacer()
                if case let .finished(url) = recordingCoordinator.recordingService.state {
                    Button("Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .controlSize(.small)
                }
                Text(recordingCoordinator.recordingService.state.statusText)
                    .font(.caption)
                    .foregroundStyle(AppTheme.Color.secondaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
            }
            if let recordingFolder = recordingCoordinator.recordingService.recordingFolderDescription {
                Label(recordingFolder, systemImage: "folder")
                    .font(.caption)
                    .foregroundStyle(AppTheme.Color.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(AppTheme.Spacing.large)
        .sheet(isPresented: $isShowingCameraPicker) {
            ContinuityCameraPickerScreen(
                cameraService: continuityCamera,
                onCameraSelected: {
                    previewSource = .continuityCamera
                    isShowingCameraPicker = false
                },
                onDismiss: { isShowingCameraPicker = false }
            )
        }
        .sheet(isPresented: $isShowingScreenPicker) {
            IPhoneScreenPickerScreen(
                screenCaptureService: screenCapture,
                onScreenSelected: {
                    isShowingScreenPicker = false
                    openWindow(id: "iphone-screen")
                },
                onDismiss: { isShowingScreenPicker = false }
            )
        }
        .sheet(isPresented: $isShowingMacScreenPicker) {
            MacScreenSourcePickerScreen(
                screenCaptureService: macScreen,
                onSourceSelected: {
                    previewSource = .macScreen
                    isShowingMacScreenPicker = false
                },
                onDismiss: { isShowingMacScreenPicker = false }
            )
        }
        .sheet(isPresented: $isShowingShareSetup) {
            MacScreenSourcePickerScreen(
                screenCaptureService: macScreen,
                onSourceSelected: {
                    previewSource = .macScreen
                    isShowingShareSetup = false
                    isShowingShareSheet = true
                },
                onDismiss: { isShowingShareSetup = false }
            )
        }
        .sheet(isPresented: $isShowingShareSheet) {
            MacShareScreen(
                shareService: shareService,
                screenCaptureService: macScreen,
                onDismiss: { isShowingShareSheet = false }
            )
        }
        .alert("Receiver Error", isPresented: Binding(
            get: { receiver.errorMessage != nil },
            set: { if !$0 { receiver.dismissError() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(receiver.errorMessage ?? "")
        }
        .alert("iPhone Camera Error", isPresented: Binding(
            get: { continuityCamera.errorMessage != nil },
            set: { if !$0 { continuityCamera.dismissError() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(continuityCamera.errorMessage ?? "")
        }
        .alert("iPhone Screen Error", isPresented: Binding(
            get: { screenCapture.errorMessage != nil },
            set: { if !$0 { screenCapture.dismissError() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(screenCapture.errorMessage ?? "")
        }
        .alert("Mac Screen Capture Error", isPresented: Binding(
            get: { macScreen.errorMessage != nil },
            set: { if !$0 { macScreen.dismissError() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(macScreen.errorMessage ?? "")
        }
        .alert("Screen Sharing Error", isPresented: Binding(
            get: { shareService.errorMessage != nil },
            set: { if !$0 { shareService.dismissError() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(shareService.errorMessage ?? "")
        }
        .onDisappear {
            Task {
                await recordingCoordinator.stopRecording()
                await macScreen.stop()
            }
            shareService.disconnect()
            continuityCamera.stop()
        }
    }

    @ViewBuilder
    private var recordingButton: some View {
        if recordingCoordinator.isRecording(from: previewSource.recordingSource) {
            Button("Stop Recording", systemImage: "stop.fill") {
                Task {
                    await recordingCoordinator.stopRecording()
                }
            }
            .buttonStyle(.borderedProminent)
        } else {
            Button("Record", systemImage: "record.circle") {
                Task {
                    await recordingCoordinator.startRecording(from: previewSource.recordingSource)
                }
            }
            .buttonStyle(.bordered)
            .disabled(recordingCoordinator.recordingService.state.isBusy)
        }
    }
}

private enum PreviewSource: String, CaseIterable, Identifiable {
    case webRTC
    case continuityCamera
    case macScreen

    var id: Self { self }

    var title: String {
        switch self {
        case .webRTC: "WebRTC Stream"
        case .continuityCamera: "iPhone Camera"
        case .macScreen: "Mac Screen"
        }
    }

    var emptyStateTitle: String {
        switch self {
        case .webRTC: "No WebRTC Video"
        case .continuityCamera: "No iPhone Camera Selected"
        case .macScreen: "No Mac Screen Selected"
        }
    }

    var emptyStateIcon: String {
        switch self {
        case .webRTC: "video.slash"
        case .continuityCamera: "iphone.slash"
        case .macScreen: "display.trianglebadge.exclamationmark"
        }
    }

    var emptyStateDescription: String {
        switch self {
        case .webRTC: "Start the receiver, then connect from the iPhone app."
        case .continuityCamera: "Find and select an iPhone camera connected to this Mac."
        case .macScreen: "Choose a display, window, or region to record."
        }
    }

    var recordingSource: RecordingSource {
        switch self {
        case .webRTC:
            .webRTC
        case .continuityCamera:
            .continuityCamera
        case .macScreen:
            .macScreen
        }
    }
}
