import AdamlonCore
import AppKit
import ScreenCaptureKit

/// Dims every screen and lets the user draw a rectangle.
@MainActor
final class SelectionOverlay {
    private var windows: [NSPanel] = []
    private var finish: ((NSRect, NSScreen)?) -> Void = { _ in }
    var isShown: Bool { !windows.isEmpty }

    /// `finish` gets the rectangle in the screen's own coordinates, from its bottom left, or nil when cancelled.
    func show(finish: @escaping ((NSRect, NSScreen)?) -> Void) {
        guard !isShown else { return }
        self.finish = finish
        for screen in NSScreen.screens {
            let window = OverlayPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
            window.level = .screenSaver
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.acceptsMouseMovedEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.done = { [weak self] rect in self?.close(rect.map { ($0, screen) }) }
            window.contentView = view
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            windows.append(window)
        }
        // The key window gets Escape, so it is the one under the pointer.
        let under = windows.first { $0.frame.contains(NSEvent.mouseLocation) } ?? windows.first
        under?.makeKey()
        under?.makeFirstResponder(under?.contentView)
        NSCursor.crosshair.set()
    }

    func cancel() { if isShown { close(nil) } }

    private func close(_ result: (NSRect, NSScreen)?) {
        windows.forEach { $0.close() }
        windows = []
        NSCursor.arrow.set()
        finish(result)
    }
}

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class SelectionView: NSView {
    var done: (NSRect?) -> Void = { _ in }
    private var start: NSPoint?
    private var selection: NSRect?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseMoved(with event: NSEvent) { NSCursor.crosshair.set() }

    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { done(nil) } }
    override func cancelOperation(_ sender: Any?) { done(nil) }
    override func rightMouseDown(with event: NSEvent) { done(nil) }

    override func mouseDown(with event: NSEvent) { start = convert(event.locationInWindow, from: nil) }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let now = convert(event.locationInWindow, from: nil)
        selection = NSRect(x: min(start.x, now.x), y: min(start.y, now.y),
                           width: abs(now.x - start.x), height: abs(now.y - start.y)).intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        // A click, or a slip of the hand, is not a selection. The overlay stays for another try.
        guard let selection, selection.width >= 8, selection.height >= 8 else {
            (start, self.selection) = (nil, nil)
            needsDisplay = true
            return
        }
        done(selection)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()
        if let selection {
            // Almost clear, not clear: the system sends clicks on clear parts to the window behind.
            NSColor.black.withAlphaComponent(0.01).setFill()
            selection.fill(using: .copy)
            let border = NSBezierPath(roundedRect: selection.insetBy(dx: -1.5, dy: -1.5), xRadius: 4, yRadius: 4)
            border.lineWidth = 3
            NSColor.systemOrange.setStroke()
            border.stroke()
        } else {
            let text = "Draw a box around the words to hear them   •   Esc to cancel" as NSString
            let style: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 20, weight: .semibold), .foregroundColor: NSColor.white]
            let size = text.size(withAttributes: style)
            let box = NSRect(x: bounds.midX - size.width / 2 - 20, y: bounds.maxY - 130, width: size.width + 40, height: size.height + 20)
            NSColor.black.withAlphaComponent(0.6).setFill()
            NSBezierPath(roundedRect: box, xRadius: 14, yRadius: 14).fill()
            text.draw(at: NSPoint(x: box.minX + 20, y: box.minY + 10), withAttributes: style)
        }
    }
}

struct ScreenPicture: @unchecked Sendable {
    let image: CGImage
    let box: CGRect      // what the user drew, in pixels of the picture, from its top left
    let scale: CGFloat   // pixels per point

    /// The pixels of a part of the screen and a little around it, without this app's own windows.
    @MainActor
    static func take(_ rect: NSRect, on screen: NSScreen) async throws -> ScreenPicture {
        let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        let (scale, height) = (screen.backingScaleFactor, screen.frame.height)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CocoaError(.fileNoSuchFile) }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let configuration = SCStreamConfiguration()
        let box = CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
        // Whole points, so that the box is at the same place in the picture as on the screen.
        let area = Selection.searchArea(around: box, in: CGRect(origin: .zero, size: screen.frame.size)).integral
        configuration.sourceRect = area
        configuration.width = Int(area.width * scale)
        configuration.height = Int(area.height * scale)
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingApplications: own, exceptingWindows: []),
            configuration: configuration)
        let place = CGRect(x: (box.minX - area.minX) * scale, y: (box.minY - area.minY) * scale,
                           width: box.width * scale, height: box.height * scale)
        return ScreenPicture(image: image, box: place.integral, scale: scale)
    }
}
