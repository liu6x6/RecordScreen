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
    @State private var isShowingRecordingSettings = false
    @State private var hoveredToolbarHint: String?

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.medium) {
            Picker("Preview Source", selection: $previewSource) {
                ForEach(PreviewSource.allCases) { source in
                    Text(source.title).tag(source)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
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

            Text(recordingCoordinator.recordingService.state.statusText)
                .font(.caption)
                .foregroundStyle(AppTheme.Color.secondaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, AppTheme.Spacing.medium)
        .padding(.vertical, AppTheme.Spacing.small)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                receiverToolbarButton
            }
            ToolbarItem(placement: .principal) {
                Text(toolbarHint)
                    .font(.caption)
                    .foregroundStyle(AppTheme.Color.secondaryText)
                    .lineLimit(1)
                    .animation(AppTheme.Animation.feedback, value: toolbarHint)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                captureControls
                shareControls
                recordingControls
                Button {
                    isShowingRecordingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .help("Recording Settings")
                .accessibilityLabel("Recording Settings")
                .toolbarHint("Choose where recordings are saved", hoveredHint: $hoveredToolbarHint)
            }
        }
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
        .sheet(isPresented: $isShowingRecordingSettings) {
            RecordingSettingsScreen(
                recordingCoordinator: recordingCoordinator,
                onDismiss: { isShowingRecordingSettings = false }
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
    private var receiverToolbarButton: some View {
        if receiver.isReceiving {
            Button(role: .destructive) {
                receiver.stopReceiving()
            } label: {
                Image(systemName: "stop.fill")
            }
            .help("Stop Receiver")
            .accessibilityLabel("Stop Receiver")
            .toolbarHint("Stop receiving iPhone connections", hoveredHint: $hoveredToolbarHint)
        } else {
            Button {
                Task {
                    do {
                        try await receiver.startReceiving()
                    } catch {
                        receiver.report(error)
                    }
                }
            } label: {
                Image(systemName: "dot.radiowaves.left.and.right")
            }
            .help("Start Receiver")
            .accessibilityLabel("Start Receiver")
            .toolbarHint("Start receiving iPhone connections", hoveredHint: $hoveredToolbarHint)
        }
    }

    private var captureControls: some View {
        Menu {
            Button("Find iPhone Camera", systemImage: "iphone.and.arrow.forward") {
                isShowingCameraPicker = true
            }
            Button("Find iPhone Screen", systemImage: "rectangle.on.rectangle") {
                isShowingScreenPicker = true
            }
            Divider()
            Button("Record Mac Screen", systemImage: "record.circle") {
                isShowingMacScreenPicker = true
            }
        } label: {
            Image(systemName: "camera")
        }
        .help("Capture Sources")
        .accessibilityLabel("Capture Sources")
        .toolbarHint("Choose an iPhone or Mac capture source", hoveredHint: $hoveredToolbarHint)
    }

    private var shareControls: some View {
        Button {
            isShowingShareSetup = true
        } label: {
            Image(systemName: "antenna.radiowaves.left.and.right")
        }
        .help("Share My Screen")
        .accessibilityLabel("Share My Screen")
        .toolbarHint("Share the selected Mac screen with another Mac", hoveredHint: $hoveredToolbarHint)
    }

    @ViewBuilder
    private var recordingControls: some View {
        if recordingCoordinator.isRecording(from: previewSource.recordingSource) {
            Button {
                Task {
                    await recordingCoordinator.stopRecording()
                }
            } label: {
                Image(systemName: "stop.fill")
            }
            .help("Stop Recording")
            .accessibilityLabel("Stop Recording")
            .toolbarHint("Stop recording the current preview", hoveredHint: $hoveredToolbarHint)
        } else {
            Button {
                Task {
                    await recordingCoordinator.startRecording(from: previewSource.recordingSource)
                }
            } label: {
                Image(systemName: "record.circle")
            }
            .help("Record")
            .accessibilityLabel("Record")
            .toolbarHint("Record the current preview", hoveredHint: $hoveredToolbarHint)
            .disabled(recordingCoordinator.recordingService.state.isBusy)
        }
        if case let .finished(url) = recordingCoordinator.recordingService.state {
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                Image(systemName: "folder")
            }
            .help("Show Last Recording in Finder")
            .accessibilityLabel("Show Last Recording in Finder")
            .toolbarHint("Show the last recording in Finder", hoveredHint: $hoveredToolbarHint)
        }
    }

    private var toolbarHint: String {
        hoveredToolbarHint
            ?? receiver.connectedPeerName.map { "Connected to \($0)" }
            ?? "Ready to receive iPhone video"
    }
}

private extension View {
    func toolbarHint(_ hint: String, hoveredHint: Binding<String?>) -> some View {
        onHover { isHovering in
            if isHovering {
                hoveredHint.wrappedValue = hint
            } else if hoveredHint.wrappedValue == hint {
                hoveredHint.wrappedValue = nil
            }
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
