import AdamlonCore
import ServiceManagement
import SwiftUI

/// Setting up and settings, in one window.
struct SettingsView: View {
    @ObservedObject var app: AppModel
    @ObservedObject var settings: Settings
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            if !app.isReady {
                Section("Two steps to get started") {
                    download
                    permission
                }
            }
            Section("Shortcut") {
                Picker("Start with", selection: doubleTap) {
                    ForEach(Shortcut.Modifier.allCases, id: \.self) {
                        Text(Shortcut.doubleTap($0).label).tag(Shortcut.Modifier?.some($0))
                    }
                    Divider()
                    Text("Keys of your own").tag(Shortcut.Modifier?.none)
                }
                if case .keys(_, _, let label) = settings.shortcut { KeyRecorder(label: label, settings: settings) }
                if let problem = app.shortcutProblem { Text(problem).foregroundStyle(.red) }
            }
            Section("Voice") {
                Picker("Voice", selection: $settings.voice) {
                    ForEach(Voice.names, id: \.self) { Text($0.capitalized).tag($0) }
                }
                LabeledContent("Speed") { SpeedSlider(speed: $settings.speed).frame(width: 220) }
                Button("Listen") { app.speaker.say("שלום! אני \(Self.hebrewNames[settings.voice] ?? ""). בואו נקרא ביחד.\nLet's read together!") }
                    .disabled(!app.hasModels)
            }
            Section {
                Toggle("Open when the Mac starts", isOn: $opensAtLogin).onChange(of: opensAtLogin) { _, on in
                    do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() } catch {
                        opensAtLogin = SMAppService.mainApp.status == .enabled
                    }
                }
            } footer: {
                Text("Everything happens on this Mac. The screen and its words are never sent anywhere or saved.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: app.isReady ? 430 : 610)
    }

    private static let hebrewNames = [
        "noa": "נועה", "maya": "מאיה", "lily": "לילי", "tamar": "תמר", "shira": "שירה", "yael": "יעל", "emma": "אמה",
        "sara": "שרה", "adam": "אדם", "daniel": "דניאל", "david": "דוד", "jonathan": "יונתן", "ethan": "איתן",
        "michael": "מיכאל", "ariel": "אריאל"]

    private var doubleTap: Binding<Shortcut.Modifier?> {
        Binding {
            if case .doubleTap(let key) = settings.shortcut { key } else { nil }
        } set: { key in
            settings.shortcut = key.map(Shortcut.doubleTap)
                ?? .keys(code: 15, modifiers: 0x0100 | 0x0800, label: "⌥⌘R")   // R, with Command and Option
        }
    }

    @ViewBuilder private var download: some View {
        LabeledContent {
            switch app.download {
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .running(let part): ProgressView(value: part).frame(width: 160)
            case .needed, .failed: Button("Download") { app.startDownload() }
            }
        } label: {
            Text("1. Download the voice and the vowel points")
            Text("\(ModelStore.totalSize.formatted(.byteCount(style: .file))), once. After that it works without internet.")
            if case .failed(let message) = app.download { Text(message).foregroundStyle(.red) }
        }
    }

    private var permission: some View {
        LabeledContent {
            if app.canSeeScreen {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                VStack(alignment: .trailing) {
                    Button("Allow…") { app.askForScreen() }
                    Button("Reopen Adamlon") { app.reopen() }
                }
            }
        } label: {
            Text("2. Allow reading the screen")
            if !app.canSeeScreen {
                Text("Turn on Adamlon under Screen & System Audio Recording, then reopen it here.")
            }
        }
    }
}

private struct KeyRecorder: View {
    let label: String
    let settings: Settings
    @State private var monitor: Any?

    var body: some View {
        LabeledContent("Keys") {
            Button(monitor == nil ? label : "Press the keys… (Esc to cancel)") { monitor == nil ? listen() : stop() }
        }
        .onDisappear(perform: stop)
    }

    private func listen() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stop()
            } else if let shortcut = Shortcut(event: event) {
                settings.shortcut = shortcut
                stop()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
