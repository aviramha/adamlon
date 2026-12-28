import AdamlonCore
import SwiftUI

@MainActor
final class Settings: ObservableObject {
    @Published var voice: String { didSet { defaults.set(voice, forKey: "voice") } }
    @Published var speed: Double { didSet { defaults.set(speed, forKey: "speed") } }
    @Published var shortcut: Shortcut { didSet { defaults.set(try? JSONEncoder().encode(shortcut), forKey: "shortcut") } }

    private let defaults = UserDefaults.standard

    init() {
        let saved = defaults.string(forKey: "voice") ?? ""
        voice = Voice.names.contains(saved) ? saved : Voice.names[0]
        let speed = defaults.double(forKey: "speed")
        self.speed = (0.6...1.5).contains(speed) ? speed : 0.9   // a little slower than people read
        shortcut = defaults.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) }
            ?? .doubleTap(.shift)
    }
}
