import AppKit
import CoreGraphics
import ScreenCaptureKit

/// QuickTime-style interactive window picker: all screens dim, the window under
/// the pointer is highlighted, and clicking selects it for recording. Esc cancels.
///
/// Implemented with pure AppKit (NSPanel + custom NSView drawing). SwiftUI hosting
/// views inside full-screen borderless overlays proved crash-prone when torn down
/// during event processing.
@MainActor
final class WindowSelectionCoordinator {
    private var panels: [WindowSelectionPanel] = []
    private var eventMonitors: [Any] = []
    private var candidates: [WindowSelectionCandidate] = []
    private var primaryMaxY: CGFloat = 0
    private var isActive = false
    private var pendingSelection: ((MacScreenWindowItem) -> Void)?

    func beginSelection(
        onCancel: @escaping @MainActor () -> Void,
        onSelect: @escaping @MainActor (MacScreenWindowItem) -> Void
    ) async {
        teardown()

        // Fetch the window list right now; a stale snapshot taken when the picker
        // opened would miss windows the user has since opened or moved.
        let items: [MacScreenWindowItem]
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            items = content.windows
                .filter { $0.windowID != 0 }
                .map { window in
                    MacScreenWindowItem(
                        window: window,
                        appName: window.owningApplication?.applicationName ?? "Unknown App"
                    )
                }
        } catch {
            AppLog.recording.error("Window selection could not refresh shareable content: \(error.localizedDescription, privacy: .public)")
            onCancel()
            return
        }

        let candidates = Self.makeCandidates(from: items)
        AppLog.recording.info(
            "Window selection: \(candidates.count, privacy: .public) selectable candidate(s) out of \(items.count, privacy: .public) shareable window(s)."
        )
        guard !candidates.isEmpty else {
            onCancel()
            return
        }

        // Quartz (CGWindowList) global coordinates are top-left with the origin
        // pinned to the top-left corner of the PRIMARY display, while NSScreen
        // uses bottom-left coordinates with the primary's bottom-left at (0,0).
        // The primary's maxY is therefore the anchor for converting between them.
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? 0
        let mainScreen = NSScreen.main

        self.candidates = candidates
        self.primaryMaxY = primaryMaxY
        self.isActive = true
        self.pendingSelection = onSelect
        installClickMonitors()

        for screen in NSScreen.screens {
            let panel = WindowSelectionPanel(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .screenSaver
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.acceptsMouseMovedEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

            let view = WindowSelectionView(
                candidates: candidates,
                screenFrame: screen.frame,
                primaryMaxY: primaryMaxY,
                showsHint: screen == mainScreen
            )
            view.onSelect = { [weak self] item in
                self?.finishSelection(with: item)
            }
            view.onCancel = { [weak self] in
                self?.teardown()
                onCancel()
            }
            panel.contentView = view
            panel.makeKeyAndOrderFront(nil)
            panels.append(panel)
        }
    }

    func teardown() {
        isActive = false
        pendingSelection = nil
        candidates = []
        for monitor in eventMonitors {
            NSEvent.removeMonitor(monitor)
        }
        eventMonitors = []
        let panels = self.panels
        self.panels = []
        for panel in panels {
            panel.contentView = nil
            panel.close()
        }
        if !panels.isEmpty {
            AppLog.recording.info("Window selection overlay torn down (\(panels.count, privacy: .public) panel(s)).")
        }
    }

    private func finishSelection(with item: MacScreenWindowItem) {
        guard isActive else { return }
        let callback = pendingSelection
        teardown()
        AppLog.recording.info("Window selection confirmed: \(item.window.title ?? item.appName, privacy: .public)")
        callback?(item)
    }

    /// Clicks on the overlay panels do not reliably reach the panels themselves
    /// (they get delivered to the window underneath instead), so mouse downs are
    /// additionally intercepted with global/local event monitors and resolved
    /// against the candidate list directly.
    private func installClickMonitors() {
        let globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleExternalClick(at: NSEvent.mouseLocation)
            }
        }
        let localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleExternalClick(at: NSEvent.mouseLocation)
            }
            return event
        }
        eventMonitors = [globalMonitor, localMonitor].compactMap { $0 }
    }

    private func handleExternalClick(at globalBottomLeft: CGPoint) {
        guard isActive else { return }
        let topLeft = CGPoint(x: globalBottomLeft.x, y: primaryMaxY - globalBottomLeft.y)
        guard let match = candidates.first(where: { $0.bounds.contains(topLeft) })
            ?? candidates.first(where: { $0.bounds.insetBy(dx: -6, dy: -6).contains(topLeft) })
        else {
            AppLog.recording.info(
                "Window selection external click at (\(Int(topLeft.x), privacy: .public), \(Int(topLeft.y), privacy: .public)) matched nothing."
            )
            return
        }
        AppLog.recording.info(
            "Window selection external click matched: \(match.item.window.title ?? match.item.appName, privacy: .public)."
        )
        finishSelection(with: match.item)
    }

    /// Builds the candidate list in front-to-back order (CGWindowListCopyWindowInfo
    /// with .optionOnScreenOnly guarantees z-order, frontmost first).
    ///
    /// No occlusion pre-filtering is done here: front-to-back hit testing already
    /// makes completely covered windows unselectable (any point inside them is also
    /// inside the covering window, which matches first).
    private static func makeCandidates(from windows: [MacScreenWindowItem]) -> [WindowSelectionCandidate] {
        let itemsByWindowID = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) })
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[CFString: Any]] else {
            return []
        }

        var candidates: [WindowSelectionCandidate] = []
        var unmatchedCount = 0
        var layerFilteredCount = 0

        for entry in info {
            guard let number = entry[kCGWindowNumber] as? NSNumber,
                  let boundsDictionary = entry[kCGWindowBounds] as? [CFString: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary)
            else { continue }

            // Only windows known to SCShareableContent can be selected.
            guard let item = itemsByWindowID[number.uint32Value] else {
                unmatchedCount += 1
                continue
            }
            guard item.window.windowLayer == 0 else {
                layerFilteredCount += 1
                continue
            }
            candidates.append(WindowSelectionCandidate(item: item, bounds: bounds))
        }

        AppLog.recording.info(
            "Window selection candidates: \(info.count, privacy: .public) CG window(s), \(unmatchedCount, privacy: .public) not shareable, \(layerFilteredCount, privacy: .public) non-zero layer."
        )
        return candidates
    }
}

/// Borderless panel that can become key so it receives keyboard events (Esc).
final class WindowSelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            AppLog.recording.info("Window selection panel received leftMouseDown.")
        }
        super.sendEvent(event)
    }
}

/// A selectable window with authoritative global top-left bounds.
struct WindowSelectionCandidate: Identifiable {
    let item: MacScreenWindowItem
    let bounds: CGRect

    var id: CGWindowID { item.id }
}

/// One dimming layer per screen; draws a highlight around the window under the
/// pointer, selects on click, cancels on Esc.
final class WindowSelectionView: NSView {
    let candidates: [WindowSelectionCandidate]
    let screenFrame: CGRect
    let primaryMaxY: CGFloat
    let showsHint: Bool

    var hovered: WindowSelectionCandidate?
    var onSelect: ((MacScreenWindowItem) -> Void)?
    var onCancel: (() -> Void)?

    private var trackingArea: NSTrackingArea?

    init(candidates: [WindowSelectionCandidate], screenFrame: CGRect, primaryMaxY: CGFloat, showsHint: Bool) {
        self.candidates = candidates
        self.screenFrame = screenFrame
        self.primaryMaxY = primaryMaxY
        self.showsHint = showsHint
        super.init(frame: NSRect(origin: .zero, size: screenFrame.size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override var acceptsFirstResponder: Bool { true }

    /// Deliver the first click even though the panel is not the key window yet;
    /// otherwise AppKit consumes the click just to activate the panel.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: - Events

    override func mouseMoved(with event: NSEvent) {
        let point = globalTopLeft(from: convert(event.locationInWindow, from: nil))
        let match = candidate(at: point)
        if match?.id != hovered?.id {
            hovered = match
            needsDisplay = true
            AppLog.recording.info(
                "Window selection hover: \(match?.item.window.title ?? match?.item.appName ?? "no window", privacy: .public) at (\(Int(point.x), privacy: .public), \(Int(point.y), privacy: .public))."
            )
        }
    }

    override func mouseExited(with event: NSEvent) {
        guard hovered != nil else { return }
        hovered = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        AppLog.recording.info("Window selection view received mouseDown.")
        // Take key focus so Esc works no matter which screen the click happens on.
        window?.makeKey()
        window?.makeFirstResponder(self)
        // Refresh the hovered window for the click location before selecting;
        // fall back to the last highlighted window so clicks on window edges and
        // double-clicks are forgiving.
        let point = globalTopLeft(from: convert(event.locationInWindow, from: nil))
        if let match = candidate(at: point) ?? candidate(near: point, tolerance: 6) {
            hovered = match
        } else {
            logCandidates(near: point)
        }
        AppLog.recording.info(
            "Window selection click at (\(Int(point.x), privacy: .public), \(Int(point.y), privacy: .public)); matched: \(self.hovered?.item.window.title ?? self.hovered?.item.appName ?? "no window", privacy: .public)."
        )
        if let hovered {
            onSelect?(hovered.item)
        }
    }

    /// Front-to-back hit test: the frontmost window containing the point wins.
    /// Completely covered windows can therefore never be selected.
    private func candidate(at point: CGPoint) -> WindowSelectionCandidate? {
        candidates.first { $0.bounds.contains(point) }
    }

    private func candidate(near point: CGPoint, tolerance: CGFloat) -> WindowSelectionCandidate? {
        candidates.first { $0.bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }
    }

    private func logCandidates(near point: CGPoint) {
        let nearby = candidates
            .filter { $0.bounds.insetBy(dx: -50, dy: -50).contains(point) }
            .prefix(3)
            .map { "\($0.item.window.title ?? $0.item.appName)[\(Int($0.bounds.minX)),\(Int($0.bounds.minY)) \(Int($0.bounds.width))x\(Int($0.bounds.height))]" }
            .joined(separator: ", ")
        AppLog.recording.info("Window selection click matched nothing; nearby candidates: \(nearby.isEmpty ? "none" : nearby, privacy: .public)")
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onCancel?()
        } else {
            super.keyDown(with: event)
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        context.setFillColor(NSColor.black.withAlphaComponent(0.45).cgColor)
        context.fill(CGRect(origin: .zero, size: bounds.size))

        if let hovered, let rect = localRect(for: hovered.bounds) {
            context.clear(rect)
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(3)
            context.stroke(rect)
            drawLabel(for: hovered.item, near: rect, in: context)
        }

        if showsHint {
            drawHint(in: context)
        }
    }

    private func drawLabel(for item: MacScreenWindowItem, near rect: CGRect, in context: CGContext) {
        let text = item.window.title ?? item.appName
        drawPill(text: text, font: .boldSystemFont(ofSize: 12), at: CGPoint(x: rect.minX + 8, y: rect.minY + 8), in: context)
    }

    private func drawHint(in context: CGContext) {
        let text = "Move the pointer over a window, then click to record it. Press Esc to cancel."
        let size = textSize(text, font: .systemFont(ofSize: 13))
        let origin = CGPoint(
            x: (bounds.width - size.width) / 2,
            y: bounds.height - 72
        )
        drawPill(text: text, font: .systemFont(ofSize: 13), at: origin, in: context)
    }

    private func drawPill(text: String, font: NSFont, at origin: CGPoint, in context: CGContext) {
        let size = textSize(text, font: font)
        let padding = CGSize(width: 12, height: 6)
        let pillRect = CGRect(
            x: origin.x,
            y: origin.y,
            width: size.width + padding.width * 2,
            height: size.height + padding.height * 2
        )

        let path = NSBezierPath(roundedRect: pillRect, xRadius: pillRect.height / 2, yRadius: pillRect.height / 2)
        context.saveGState()
        NSColor.black.withAlphaComponent(0.65).setFill()
        path.fill()
        (text as NSString).draw(
            at: CGPoint(x: pillRect.minX + padding.width, y: pillRect.minY + padding.height),
            withAttributes: [
                .font: font,
                .foregroundColor: NSColor.white
            ]
        )
        context.restoreGState()
    }

    private func textSize(_ text: String, font: NSFont) -> CGSize {
        (text as NSString).size(withAttributes: [.font: font])
    }

    // MARK: - Coordinate conversion

    /// CGWindowList bounds use global top-left coordinates (origin at the primary
    /// display's top-left); this view draws in local bottom-left coordinates.
    private func localRect(for windowBounds: CGRect) -> CGRect? {
        let x = windowBounds.minX - screenFrame.minX
        let bottomLeftGlobalY = primaryMaxY - windowBounds.maxY
        let y = bottomLeftGlobalY - screenFrame.minY
        let rect = CGRect(x: x, y: y, width: windowBounds.width, height: windowBounds.height)
        let screenRect = CGRect(origin: .zero, size: bounds.size)
        let clipped = rect.intersection(screenRect)
        return clipped.isNull ? nil : clipped
    }

    /// Converts a view-local bottom-left point into global top-left coordinates.
    private func globalTopLeft(from localBottomLeft: CGPoint) -> CGPoint {
        let globalBottomLeft = CGPoint(
            x: screenFrame.minX + localBottomLeft.x,
            y: screenFrame.minY + localBottomLeft.y
        )
        return CGPoint(x: globalBottomLeft.x, y: primaryMaxY - globalBottomLeft.y)
    }
}
