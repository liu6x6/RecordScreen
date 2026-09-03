import AppKit
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// A display discovered through ScreenCaptureKit, with a human-readable name.
struct MacScreenDisplay: Identifiable {
    let display: SCDisplay
    let name: String
    let scale: CGFloat

    var id: CGDirectDisplayID { display.displayID }
}

/// A window discovered through ScreenCaptureKit, grouped under its owning app.
struct MacScreenWindowItem: Identifiable {
    let window: SCWindow
    let appName: String

    var id: CGWindowID { window.windowID }
}

enum MacScreenCaptureMode {
    /// Record an entire display (supports multi-monitor selection).
    case display(MacScreenDisplay)
    /// Record a single application window, independent of its position or occlusion.
    case window(SCWindow)
    /// Record a user-drawn region of a display (rect in display-local points, top-left origin).
    case region(display: MacScreenDisplay, sourceRect: CGRect)
}

@MainActor
final class MacScreenCaptureService: NSObject, ObservableObject {
    @Published private(set) var displays: [MacScreenDisplay] = []
    @Published private(set) var windows: [MacScreenWindowItem] = []
    @Published private(set) var hasScreenCaptureAccess = false
    @Published private(set) var isCapturing = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var videoSize = CGSize.zero
    @Published private(set) var activeModeDescription: String?

    var onCaptureStateChanged: ((Bool) -> Void)?

    private var stream: SCStream?
    private var captureStateListeners: [UUID: (Bool) -> Void] = [:]
    private nonisolated let frameDelivery = VideoFrameDelivery()
    private var sampleBufferHandler: (@MainActor (CMSampleBuffer) -> Void)?

    // MARK: - Permissions & discovery

    func requestScreenCaptureAccess() async {
        if CGPreflightScreenCaptureAccess() {
            hasScreenCaptureAccess = true
            return
        }
        hasScreenCaptureAccess = CGRequestScreenCaptureAccess()
        if !hasScreenCaptureAccess {
            errorMessage = MacScreenCaptureError.accessDenied.errorDescription
        }
    }

    func refreshContent() async {
        await requestScreenCaptureAccess()
        guard hasScreenCaptureAccess else { return }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            displays = content.displays.map { display in
                MacScreenDisplay(
                    display: display,
                    name: Self.displayName(for: display),
                    scale: Self.displayScale(for: display)
                )
            }
            windows = content.windows
                .filter { $0.windowID != 0 }
                .map { window in
                    MacScreenWindowItem(
                        window: window,
                        appName: window.owningApplication?.applicationName ?? "Unknown App"
                    )
                }
                .sorted { ($0.window.title ?? $0.appName) < ($1.window.title ?? $1.appName) }
            AppLog.recording.info(
                "ScreenCaptureKit discovered \(self.displays.count, privacy: .public) display(s) and \(self.windows.count, privacy: .public) window(s)."
            )
        } catch {
            report(error)
        }
    }

    // MARK: - Capture lifecycle

    func start(mode: MacScreenCaptureMode) async {
        guard hasScreenCaptureAccess else {
            errorMessage = MacScreenCaptureError.accessDenied.errorDescription
            return
        }

        await stop()

        let configuration = Self.makeConfiguration(for: mode)
        let filter = Self.makeFilter(for: mode)
        let newStream = SCStream(filter: filter, configuration: configuration, delegate: self)

        do {
            try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
            try await newStream.startCapture()
            stream = newStream
            videoSize = CGSize(width: configuration.width, height: configuration.height)
            activeModeDescription = Self.modeDescription(for: mode)
            isCapturing = true
            errorMessage = nil
            notifyCaptureStateChanged(true)
            AppLog.recording.info(
                "Started Mac screen capture: \(self.activeModeDescription ?? "unknown mode", privacy: .public) at \(configuration.width, privacy: .public)x\(configuration.height, privacy: .public)."
            )
        } catch {
            report(error)
        }
    }

    func stop() async {
        guard let stream else { return }
        try? await stream.removeStreamOutput(self, type: .screen)
        try? await stream.stopCapture()
        self.stream = nil
        isCapturing = false
        activeModeDescription = nil
        videoSize = .zero
        notifyCaptureStateChanged(false)
        AppLog.recording.info("Stopped Mac screen capture.")
    }

    func dismissError() {
        errorMessage = nil
    }

    // MARK: - Frame delivery

    /// Frames used by the recording pipeline (pixel buffer + presentation time).
    func setVideoFrameHandler(_ handler: VideoFrameHandler?) {
        frameDelivery.setHandler(handler)
    }

    /// Adds an additional frame subscriber (e.g. the WebRTC publisher).
    @discardableResult
    func addVideoFrameHandler(_ handler: @escaping VideoFrameHandler) -> UUID {
        frameDelivery.addHandler(handler)
    }

    func removeVideoFrameHandler(_ id: UUID) {
        frameDelivery.removeHandler(id)
    }

    /// Adds an additional capture-state listener alongside `onCaptureStateChanged`.
    @discardableResult
    func addCaptureStateChangedListener(_ listener: @escaping (Bool) -> Void) -> UUID {
        let id = UUID()
        captureStateListeners[id] = listener
        return id
    }

    func removeCaptureStateChangedListener(_ id: UUID) {
        captureStateListeners.removeValue(forKey: id)
    }

    private func notifyCaptureStateChanged(_ isCapturing: Bool) {
        onCaptureStateChanged?(isCapturing)
        for listener in captureStateListeners.values {
            listener(isCapturing)
        }
    }

    /// Full sample buffers used by the live preview.
    func setSampleBufferHandler(_ handler: (@MainActor (CMSampleBuffer) -> Void)?) {
        sampleBufferHandler = handler
    }

    // MARK: - Configuration builders

    private nonisolated let captureQueue = DispatchQueue(label: "com.example.RecordScreen.macScreenCapture")

    private static func makeConfiguration(for mode: MacScreenCaptureMode) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.showsCursor = true
        configuration.capturesAudio = false

        switch mode {
        case let .display(display), let .region(display: display, sourceRect: _):
            let scale = display.scale
            configuration.width = even(Int(CGFloat(display.display.width) * scale))
            configuration.height = even(Int(CGFloat(display.display.height) * scale))
        case .window:
            break
        }

        // `sourceRect` crops the capture input (display-local points, top-left origin);
        // `destinationRect` maps it onto the output surface in pixels.
        if case let .region(display: display, sourceRect: rect) = mode {
            let scale = display.scale
            configuration.sourceRect = rect
            configuration.destinationRect = CGRect(
                x: 0,
                y: 0,
                width: CGFloat(even(Int((rect.width * scale).rounded()))),
                height: CGFloat(even(Int((rect.height * scale).rounded())))
            )
            configuration.width = Int(configuration.destinationRect.width)
            configuration.height = Int(configuration.destinationRect.height)
        }

        return configuration
    }

    private static func makeFilter(for mode: MacScreenCaptureMode) -> SCContentFilter {
        switch mode {
        case let .display(display):
            SCContentFilter(display: display.display, excludingWindows: [])
        case let .window(window):
            SCContentFilter(desktopIndependentWindow: window)
        case let .region(display: display, sourceRect: _):
            SCContentFilter(display: display.display, excludingWindows: [])
        }
    }

    private static func modeDescription(for mode: MacScreenCaptureMode) -> String {
        switch mode {
        case let .display(display):
            return "Display: \(display.name)"
        case let .window(window):
            let title = window.title ?? window.owningApplication?.applicationName
            return "Window: \(title ?? "Untitled")"
        case let .region(display: display, sourceRect: rect):
            return "Region on \(display.name): \(Int(rect.width))x\(Int(rect.height))pt"
        }
    }

    private static func even(_ value: Int) -> Int {
        value.isMultiple(of: 2) ? value : value + 1
    }

    private static func displayName(for display: SCDisplay) -> String {
        if let screen = Self.screen(for: display) {
            return screen.localizedName
        }
        return "Display \(display.displayID)"
    }

    private static func displayScale(for display: SCDisplay) -> CGFloat {
        Self.screen(for: display)?.backingScaleFactor ?? 2.0
    }

    private static func screen(for display: SCDisplay) -> NSScreen? {
        NSScreen.screens.first { screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return number?.uint32Value == display.displayID
        }
    }

    private func report(_ error: Error) {
        AppLog.recording.error("Mac screen capture failed: \(error.localizedDescription, privacy: .public)")
        errorMessage = error.localizedDescription
    }
}

extension MacScreenCaptureService: SCStreamOutput {
    nonisolated func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .screen, sampleBuffer.isValid else { return }

        if let pixelBuffer = sampleBuffer.imageBuffer {
            let presentationTime = sampleBuffer.presentationTimeStamp
            if presentationTime.isValid {
                frameDelivery.deliver(pixelBuffer: pixelBuffer, presentationTime: presentationTime)
            }
        }

        Task { @MainActor [weak self] in
            self?.sampleBufferHandler?(sampleBuffer)
        }
    }
}

extension MacScreenCaptureService: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in
            AppLog.recording.error("Mac screen capture stream stopped with an error: \(error.localizedDescription, privacy: .public)")
            self?.errorMessage = error.localizedDescription
            self?.isCapturing = false
            self?.activeModeDescription = nil
            self?.stream = nil
            self?.notifyCaptureStateChanged(false)
        }
    }
}

private enum MacScreenCaptureError: LocalizedError {
    case accessDenied

    var errorDescription: String? {
        switch self {
        case .accessDenied:
            "Screen recording permission is required. Grant it in System Settings → Privacy & Security → Screen Recording, then restart the app."
        }
    }
}
