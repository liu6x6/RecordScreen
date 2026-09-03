import AppKit
import CoreGraphics

/// Presents a full-screen transparent overlay on the target display and lets the
/// user drag out a capture region. Implemented with pure AppKit (NSPanel + custom
/// NSView drawing); SwiftUI hosting views inside full-screen borderless overlays
/// proved crash-prone when torn down during event processing.
@MainActor
final class RegionSelectionCoordinator {
    private var panel: RegionSelectionPanel?

    func beginSelection(
        on display: MacScreenDisplay,
        onCancel: @escaping @MainActor () -> Void,
        onSelect: @escaping @MainActor (CGRect) -> Void
    ) {
        teardown()
        guard let screen = Self.screen(for: display) else {
            onCancel()
            return
        }

        let panel = RegionSelectionPanel(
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

        let view = RegionSelectionView(screenFrame: screen.frame)
        view.onCancel = { [weak self] in
            self?.teardown()
            onCancel()
        }
        view.onSelect = { [weak self] globalRect in
            self?.teardown()
            onSelect(Self.sourceRect(from: globalRect, on: screen))
        }
        panel.contentView = view
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
    }

    func teardown() {
        guard let panel else { return }
        self.panel = nil
        panel.contentView = nil
        panel.close()
        AppLog.recording.info("Region selection overlay torn down.")
    }

    private static func screen(for display: MacScreenDisplay) -> NSScreen? {
        NSScreen.screens.first { screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return number?.uint32Value == display.display.displayID
        }
    }

    /// Converts a global (bottom-left, points) rect into display-local points with a
    /// top-left origin, as expected by `SCStreamConfiguration.sourceRect`.
    private static func sourceRect(from globalRect: CGRect, on screen: NSScreen) -> CGRect {
        let frame = screen.frame
        let rect = CGRect(
            x: globalRect.minX - frame.minX,
            y: frame.maxY - globalRect.maxY,
            width: globalRect.width,
            height: globalRect.height
        )
        return CGRect(
            x: rect.minX.rounded(),
            y: rect.minY.rounded(),
            width: CGFloat(max(2, Int(rect.width.rounded()))),
            height: CGFloat(max(2, Int(rect.height.rounded())))
        )
    }
}

/// Borderless panel that can become key so it receives keyboard events.
final class RegionSelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// The drag-to-draw canvas. Drag to draw a rectangle, then click "Use This Region"
/// (or press Return) to confirm, "Cancel" (or Esc) to abort. Dragging again redraws.
final class RegionSelectionView: NSView {
    let screenFrame: CGRect

    /// Called with the selection rect in global bottom-left coordinates.
    var onSelect: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?

    private var startPoint: CGPoint?
    private var currentPoint: CGPoint?
    private var isDragging = false
    private var cancelButtonFrame: CGRect = .zero
    private var confirmButtonFrame: CGRect = .zero

    init(screenFrame: CGRect) {
        self.screenFrame = screenFrame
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

    private var selectionRect: CGRect? {
        guard let startPoint, let currentPoint else { return nil }
        let rect = CGRect(
            x: min(startPoint.x, currentPoint.x),
            y: min(startPoint.y, currentPoint.y),
            width: abs(currentPoint.x - startPoint.x),
            height: abs(currentPoint.y - startPoint.y)
        )
        guard rect.width > 8, rect.height > 8 else { return nil }
        return rect
    }

    // MARK: - Events

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        let point = convert(event.locationInWindow, from: nil)

        // Buttons take precedence once a region has been drawn.
        if selectionRect != nil {
            if confirmButtonFrame.contains(point) {
                confirm()
                return
            }
            if cancelButtonFrame.contains(point) {
                onCancel?()
                return
            }
        }

        // Start (or restart) drawing.
        startPoint = point
        currentPoint = point
        isDragging = true
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDragging else { return }
        currentPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        isDragging = false
        currentPoint = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // Escape
            onCancel?()
        case 36, 76: // Return / Enter
            confirm()
        default:
            super.keyDown(with: event)
        }
    }

    private func confirm() {
        guard let rect = selectionRect else { return }
        let globalRect = CGRect(
            x: screenFrame.minX + rect.minX,
            y: screenFrame.minY + rect.minY,
            width: rect.width,
            height: rect.height
        )
        onSelect?(globalRect)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        context.setFillColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        context.fill(CGRect(origin: .zero, size: bounds.size))

        drawHint(in: context)

        guard let rect = selectionRect else { return }

        // Punch a hole in the dimming layer and stroke the selection.
        context.clear(rect)
        context.setStrokeColor(NSColor.controlAccentColor.cgColor)
        context.setLineWidth(2)
        context.stroke(rect)

        drawSizeLabel(for: rect, in: context)
        drawButtons(below: rect, in: context)
    }

    private func drawHint(in context: CGContext) {
        let text = selectionRect == nil
            ? "Drag to draw the region you want to record."
            : "Click \"Use This Region\" or press Return to confirm. Drag again to redraw. Esc cancels."
        let size = textSize(text, font: .systemFont(ofSize: 13))
        let padding = CGSize(width: 12, height: 6)
        let pillRect = CGRect(
            x: (bounds.width - size.width) / 2 - padding.width,
            y: bounds.height - 72,
            width: size.width + padding.width * 2,
            height: size.height + padding.height * 2
        )
        drawPillBackground(pillRect, in: context)
        (text as NSString).draw(
            at: CGPoint(x: pillRect.minX + padding.width, y: pillRect.minY + padding.height),
            withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white]
        )
    }

    private func drawSizeLabel(for rect: CGRect, in context: CGContext) {
        let text = "\(Int(rect.width)) x \(Int(rect.height)) pt"
        let size = textSize(text, font: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold))
        let padding = CGSize(width: 8, height: 4)
        let labelRect = CGRect(
            x: rect.minX + 6,
            y: rect.minY + 6,
            width: size.width + padding.width * 2,
            height: size.height + padding.height * 2
        )
        drawPillBackground(labelRect, in: context)
        (text as NSString).draw(
            at: CGPoint(x: labelRect.minX + padding.width, y: labelRect.minY + padding.height),
            withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
        )
    }

    private func drawButtons(below rect: CGRect, in context: CGContext) {
        let cancelTitle = "Cancel"
        let confirmTitle = "Use This Region"
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let padding = CGSize(width: 14, height: 8)
        let spacing: CGFloat = 12

        let cancelSize = textSize(cancelTitle, font: font)
        let confirmSize = textSize(confirmTitle, font: font)
        let cancelFrame = CGRect(
            origin: .zero,
            size: CGSize(width: cancelSize.width + padding.width * 2, height: cancelSize.height + padding.height * 2)
        )
        let confirmFrame = CGRect(
            origin: .zero,
            size: CGSize(width: confirmSize.width + padding.width * 2, height: confirmSize.height + padding.height * 2)
        )

        let totalWidth = cancelFrame.width + spacing + confirmFrame.width
        let originX = rect.midX - totalWidth / 2
        let originY = max(8, rect.minY - confirmFrame.height - 12)

        cancelButtonFrame = CGRect(x: originX, y: originY, width: cancelFrame.width, height: cancelFrame.height)
        confirmButtonFrame = CGRect(
            x: originX + cancelFrame.width + spacing,
            y: originY,
            width: confirmFrame.width,
            height: confirmFrame.height
        )

        // Cancel
        drawPillBackground(cancelButtonFrame, in: context)
        (cancelTitle as NSString).draw(
            at: CGPoint(x: cancelButtonFrame.minX + padding.width, y: cancelButtonFrame.minY + padding.height),
            withAttributes: [.font: font, .foregroundColor: NSColor.white]
        )

        // Confirm (accent colored)
        let confirmPath = NSBezierPath(
            roundedRect: confirmButtonFrame,
            xRadius: AppTheme.Radius.control,
            yRadius: AppTheme.Radius.control
        )
        NSColor.controlAccentColor.setFill()
        confirmPath.fill()
        (confirmTitle as NSString).draw(
            at: CGPoint(x: confirmButtonFrame.minX + padding.width, y: confirmButtonFrame.minY + padding.height),
            withAttributes: [.font: font, .foregroundColor: NSColor.white]
        )
    }

    private func drawPillBackground(_ rect: CGRect, in context: CGContext) {
        let path = NSBezierPath(roundedRect: rect, xRadius: AppTheme.Radius.control, yRadius: AppTheme.Radius.control)
        context.saveGState()
        NSColor.black.withAlphaComponent(0.65).setFill()
        path.fill()
        context.restoreGState()
    }

    private func textSize(_ text: String, font: NSFont) -> CGSize {
        (text as NSString).size(withAttributes: [.font: font])
    }
}
