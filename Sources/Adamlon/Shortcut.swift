import AppKit
import Carbon.HIToolbox
import AdamlonCore

/// What starts a selection.
enum Shortcut: Codable, Equatable {
    enum Modifier: String, Codable, CaseIterable {
        case shift, control, option, command

        var flag: CGEventFlags {
            switch self {
            case .shift: .maskShift
            case .control: .maskControl
            case .option: .maskAlternate
            case .command: .maskCommand
            }
        }
        var symbol: String {
            switch self {
            case .shift: "⇧"
            case .control: "⌃"
            case .option: "⌥"
            case .command: "⌘"
            }
        }
    }

    case doubleTap(Modifier)
    case keys(code: UInt32, modifiers: UInt32, label: String)   // Carbon's codes

    var label: String {
        switch self {
        case .doubleTap(let key): "\(key.symbol)\(key.symbol)  Double-tap \(key.rawValue.capitalized)"
        case .keys(_, _, let label): label
        }
    }

    init?(event: NSEvent) {
        let pairs: [(NSEvent.ModifierFlags, Int, String)] = [
            (.control, controlKey, "⌃"), (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")]
        let used = pairs.filter { event.modifierFlags.contains($0.0) }
        // Shift alone would take a capital letter away from every other app.
        guard used.contains(where: { $0.1 != shiftKey }) else { return nil }
        let names: [Int: String] = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←",
                                    kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        guard let key = names[Int(event.keyCode)] ?? event.charactersIgnoringModifiers?.uppercased(),
              !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self = .keys(code: UInt32(event.keyCode), modifiers: UInt32(used.reduce(0) { $0 | $1.1 }),
                     label: used.map(\.2).joined() + key)
    }
}

/// Calls `action` when the shortcut is used in any app.
///
/// This needs no permission. Key combinations are registered with the system. For double taps it looks at which
/// modifiers are down, and at how many keys were pressed in total, which never says which keys those were.
@MainActor
final class ShortcutWatcher {
    var action: () -> Void = {}
    private var timer: Timer?
    private var detector = DoubleTapDetector()
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// Returns false when another app already uses the keys.
    @discardableResult
    func watch(_ shortcut: Shortcut?) -> Bool {
        timer?.invalidate()
        timer = nil
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        switch shortcut {
        case .doubleTap(let key):
            watchTaps(of: key)
            return true
        case .keys(let code, let modifiers, _):
            installHandler()
            let id = EventHotKeyID(signature: OSType(0x4144_4C4E), id: 1)   // "ADLN"
            return RegisterEventHotKey(code, modifiers, id, GetApplicationEventTarget(), 0, &hotKey) == noErr
        case nil:
            return true
        }
    }

    private func watchTaps(of key: Shortcut.Modifier) {
        detector = DoubleTapDetector()
        let others = Shortcut.Modifier.allCases.filter { $0 != key }.map(\.flag)
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
            let flags = CGEventSource.flagsState(.combinedSessionState)
            let events = [CGEventType.keyDown, .leftMouseDown, .rightMouseDown].reduce(0) {
                $0 + Int(CGEventSource.counterForEventType(.combinedSessionState, eventType: $1))
            }
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.detector.update(time: ProcessInfo.processInfo.systemUptime, isDown: flags.contains(key.flag),
                                        othersDown: others.contains { flags.contains($0) }, otherEvents: events) {
                    self.action()
                }
            }
        }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func installHandler() {
        guard handler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            MainActor.assumeIsolated {
                Unmanaged<ShortcutWatcher>.fromOpaque(context!).takeUnretainedValue().action()
            }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}
