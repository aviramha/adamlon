import AVFoundation
import AdamlonCore
import SwiftUI

/// Reads pictures aloud: finds the text, makes the sound sentence by sentence, and plays it.
@MainActor
final class Speaker: ObservableObject {
    enum State: Equatable { case idle, reading, speaking, paused, finished, failed(String) }

    @Published private(set) var state = State.idle
    @Published private(set) var scripts: [Script] = []
    @Published private(set) var current = 0
    @Published private(set) var part: Int?     // of the current script, while it is heard

    private let store: ModelStore
    private let settings: Settings
    private let engines: SpeechEngine
    private let eyes = ReadingEngine()
    private var player: AVAudioPlayer?
    /// These calls wait for the sound device, which may take long to answer, or never do.
    private let device = DispatchQueue(label: "Adamlon sound")
    private var task: Task<Void, Never>?
    private var run = 0            // what an older run still reports is ignored
    private var unload: Task<Void, Never>?

    init(store: ModelStore, settings: Settings) {
        self.store = store
        self.settings = settings
        engines = SpeechEngine(models: store.folder)
    }

    /// Loads the networks ahead, so that the first sentence comes quickly.
    func warmUp() {
        guard store.isComplete else { return }
        Task { await engines.warmUp() }
        Task { await eyes.warmUp() }
        unloadLater()
    }

    func read(_ picture: @escaping () async throws -> ScreenPicture) {
        read { [eyes] in
            try await eyes.read(picture())
        }
    }

    private func read(_ text: @escaping () async throws -> String) {
        stop()
        state = .reading
        scripts = []
        let run = run
        task = Task {
            do {
                let text = try await text()
                guard run == self.run else { return }
                let scripts = try await engines.prepare(SpokenText.passages(text))
                guard run == self.run else { return }
                self.scripts = scripts
                if scripts.isEmpty {
                    state = .failed("No words found there. Try a bigger box around the text.")
                } else {
                    speak(from: 0)
                }
            } catch {
                if run == self.run { state = .failed(error.localizedDescription) }
            }
        }
    }

    func say(_ text: String) {
        read { text }
    }

    func speak(from index: Int) {
        stop()
        guard scripts.indices.contains(index) else { return }
        (state, current) = (.speaking, index)
        let (run, all) = (run, scripts)
        // The next sentence is made while this one plays.
        func make(_ i: Int) -> Task<SpeechEngine.Sound, Error>? {
            guard i < all.count else { return nil }
            return Task { try await engines.speak(all[i], voice: settings.voice, speed: settings.speed) }
        }
        task = Task {
            var next = make(index)
            do {
                for i in index..<all.count {
                    guard let sound = try await next?.value else { break }
                    guard run == self.run else { return }
                    next = make(i + 1)
                    (current, part) = (i, nil)
                    try await play(sound)
                    guard run == self.run else { return }
                }
                (state, part) = (.finished, nil)
                unloadLater()
            } catch {
                guard run == self.run else { return }
                stop()
                state = .failed(error.localizedDescription)
            }
        }
    }

    /// Returns when the sound ended, or this run did.
    private func play(_ sound: SpeechEngine.Sound) async throws {
        let player = try AVAudioPlayer(data: sound.data)
        self.player = player
        if state != .paused, await !start(player) { throw PlaybackError("The Mac could not play the sound.") }
        var silent = 0
        while !Task.isCancelled, silent < 4 {   // not just between a click on Play and the sound
            silent = player.isPlaying || state == .paused ? 0 : silent + 1
            if player.isPlaying {
                let time = player.currentTime
                let now = sound.starts.lastIndex { $0 <= time }
                if now != part { part = now }
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    private func start(_ player: AVAudioPlayer) async -> Bool {
        nonisolated(unsafe) let player = player
        return await withCheckedContinuation { done in device.async { done.resume(returning: player.play()) } }
    }

    func togglePause() {
        switch state {
        case .speaking: state = .paused; onDevice { $0.pause() }
        case .paused: state = .speaking; onDevice { $0.play() }
        case .finished: speak(from: 0)
        default: break
        }
    }

    private func onDevice(_ action: @escaping @Sendable (AVAudioPlayer) -> Void) {
        guard let player else { return }
        nonisolated(unsafe) let it = player
        device.async { action(it) }
    }

    func stop() {
        run += 1
        task?.cancel()
        onDevice { $0.stop() }
        player = nil
        (state, part) = (.idle, nil)
        unloadLater()
    }

    /// Gives the memory back when nobody listened for a while. Loading again takes about half a second.
    private func unloadLater() {
        unload?.cancel()
        unload = Task {
            try? await Task.sleep(for: .seconds(600))
            if !Task.isCancelled, state != .speaking, state != .paused, state != .reading {
                await engines.unload()
                await eyes.unload()
            }
        }
    }
}

/// Keeps finding text off the main thread, one picture at a time. Apart from the voice, because Apple's reader can
/// take half a minute the first time after installing.
private actor ReadingEngine {
    private var reader: TextReader?

    func read(_ picture: ScreenPicture) throws -> String {
        if reader == nil { reader = try TextReader(resources: AppFiles.resources) }
        return reader!.read(picture.image, box: picture.box, scale: picture.scale)
    }

    func warmUp() {
        let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        if let blank = context?.makeImage() { 
            _ = try? read(ScreenPicture(image: blank, box: CGRect(x: 0, y: 0, width: 64, height: 64), scale: 2))
        }
    }

    func unload() { reader = nil }
}

/// Keeps making sound off the main thread, one sentence at a time.
private actor SpeechEngine {
    private let models: URL
    private var voice: Voice?

    init(models: URL) { self.models = models }

    struct Sound: Sendable {
        let data: Data
        let starts: [Double]   // when each part of the script is heard, in seconds
    }

    private func loaded() throws -> Voice {
        try Task.checkCancellation()
        if voice == nil { voice = try Voice(models: models, resources: AppFiles.resources) }
        return voice!
    }

    func prepare(_ passages: [Passage]) throws -> [Script] {
        try passages.flatMap { try loaded().prepare($0) }
    }

    func speak(_ script: Script, voice name: String, speed: Double) throws -> Sound {
        let sound = try loaded().speak(script, voice: name, speed: speed)
        return Sound(data: WaveFile.data(sound.samples, pause: 0.12), starts: sound.starts)
    }

    func warmUp() {
        guard let hello = try? prepare([Passage(text: "שלום", language: .hebrew)]).first else { return }
        _ = try? speak(hello, voice: Voice.names[0], speed: 1)
    }

    func unload() { voice = nil }
}

private struct PlaybackError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
