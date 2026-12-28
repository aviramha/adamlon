import AppKit
import Combine
import AdamlonCore
import SwiftUI

@MainActor
final class AppModel: NSObject, ObservableObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    enum Download: Equatable { case needed, running(Double), done, failed(String) }

    @Published private(set) var download = Download.needed
    @Published private(set) var canSeeScreen = CGPreflightScreenCaptureAccess()
    @Published private(set) var shortcutProblem: String?
    var hasModels: Bool { download == .done }
    var isReady: Bool { hasModels && canSeeScreen }

    let settings = Settings()
    private let store = ModelStore()
    private(set) lazy var speaker = Speaker(store: store, settings: settings)
    private lazy var panel = PlayerPanel(speaker: speaker, settings: settings)
    private let overlay = SelectionOverlay()
    private let watcher = ShortcutWatcher()
    private var statusItem: NSStatusItem?
    private var window: NSWindow?
    private var subscriptions = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "text.bubble.fill", accessibilityDescription: "Adamlon")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item

        if store.isComplete { download = .done }
        watcher.action = { [weak self] in self?.startSelecting() }
        settings.$shortcut.sink { [weak self] shortcut in
            guard let self else { return }
            shortcutProblem = watcher.watch(shortcut) ? nil : "Another app already uses \(shortcut.label)."
        }.store(in: &subscriptions)

        speaker.warmUp()
        if !isReady { showSettings() }
    }

    /// Opening the app again while it runs.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings()
        return false
    }

    // MARK: Reading

    @objc func startSelecting() {
        if overlay.isShown { return overlay.cancel() }
        canSeeScreen = CGPreflightScreenCaptureAccess()
        guard isReady else { return showSettings() }
        speaker.stop()
        panel.hide()
        overlay.show { [weak self] result in
            guard let self, let (rect, screen) = result else { return }
            speaker.read { (try await ScreenPicture.take(rect, on: screen), screen.backingScaleFactor) }
            panel.show(beside: rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY), on: screen)
        }
    }

    // MARK: Setting up

    func startDownload() {
        download = .running(0)
        Task {
            do {
                try await store.download { part in
                    Task { @MainActor in if case .running = self.download { self.download = .running(part) } }
                }
                download = .done
                speaker.warmUp()
            } catch {
                download = .failed(error.localizedDescription)
            }
        }
    }

    func askForScreen() {
        // The system asks only once. After that, the switch is in System Settings.
        if !CGRequestScreenCaptureAccess() {
            NSWorkspace.shared.open(URL(string:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
        canSeeScreen = CGPreflightScreenCaptureAccess()
    }

    /// The system tells a running app about the permission only after it was opened again.
    func reopen() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            if error == nil { Task { @MainActor in NSApp.terminate(nil) } }
        }
    }

    // MARK: Menu and window

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let read = menu.addItem(withTitle: "Read from the Screen", action: #selector(startSelecting), keyEquivalent: "")
        read.target = self
        let hint = menu.addItem(withTitle: settings.shortcut.label, action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Quit Adamlon", action: #selector(NSApplication.terminate), keyEquivalent: "q")
    }

    @objc func showSettings() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(app: self, settings: settings)))
            window.title = "Adamlon"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowDidBecomeKey(_ notification: Notification) { canSeeScreen = CGPreflightScreenCaptureAccess() }
}
