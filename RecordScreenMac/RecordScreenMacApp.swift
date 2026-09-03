import SwiftUI

@main
struct RecordScreenMacApp: App {
    @StateObject private var receiver: ReceiverService
    @StateObject private var continuityCamera: ContinuityCameraService
    @StateObject private var screenCapture: IPhoneScreenCaptureService
    @StateObject private var macScreen: MacScreenCaptureService
    @StateObject private var shareService: MacShareService
    @StateObject private var recordingCoordinator: RecordingCoordinator

    init() {
        let receiver = ReceiverService()
        let continuityCamera = ContinuityCameraService()
        let screenCapture = IPhoneScreenCaptureService()
        let macScreen = MacScreenCaptureService()
        let shareService = MacShareService(screenCapture: macScreen)

        _receiver = StateObject(wrappedValue: receiver)
        _continuityCamera = StateObject(wrappedValue: continuityCamera)
        _screenCapture = StateObject(wrappedValue: screenCapture)
        _macScreen = StateObject(wrappedValue: macScreen)
        _shareService = StateObject(wrappedValue: shareService)
        _recordingCoordinator = StateObject(
            wrappedValue: RecordingCoordinator(
                receiver: receiver,
                continuityCamera: continuityCamera,
                screenCapture: screenCapture,
                macScreen: macScreen
            )
        )
    }

    var body: some Scene {
        WindowGroup {
            ReceiverScreen(
                receiver: receiver,
                continuityCamera: continuityCamera,
                screenCapture: screenCapture,
                macScreen: macScreen,
                shareService: shareService,
                recordingCoordinator: recordingCoordinator
            )
                .frame(minWidth: 760, minHeight: 520)
        }
        .windowStyle(.hiddenTitleBar)

        WindowGroup("iPhone Screen", id: "iphone-screen") {
            IPhoneScreenWindow()
                .environmentObject(screenCapture)
                .environmentObject(recordingCoordinator)
                .frame(minWidth: 320, minHeight: 240)
        }
        .windowStyle(.hiddenTitleBar)
    }
}
