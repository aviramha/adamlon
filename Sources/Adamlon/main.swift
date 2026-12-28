import AppKit

if let status = CommandLineMode.run(CommandLine.arguments) { exit(status) }

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let model = AppModel()
    app.delegate = model
    app.setActivationPolicy(.accessory)   // it lives in the menu bar
    withExtendedLifetime(model) { app.run() }
}
