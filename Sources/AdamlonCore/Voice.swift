import CNative
import Foundation

/// Text to sound, with the BlueV3 voice model. Not thread safe: use it from one queue.
public final class Voice {
    public static let sampleRate = 44_100.0
    /// The voices of the model. The names are its authors'.
    public static let names = ["noa", "maya", "lily", "tamar", "shira", "yael", "emma", "sara",
                               "adam", "daniel", "david", "jonathan", "ethan", "michael", "ariel"]

    private static let samplesPerFrame = 3072, channels = 144, steps = 8, guidance: Float = 4
    private static let maxTokens = 300
    /// Where the network looks at the text while it makes the sound: heads, with and without the text, frames, tokens.
    /// This head follows the sounds one by one, most sharply halfway through the steps.
    private static let attention = "/vf/main_blocks.15/attn/Softmax_output_0", attentionHead = 3, attentionStep = 4

    private struct Style {
        let sound, pace: [Float]
        let speedScale: [String: Float]
    }

    private let resources: URL
    let scriptWriter: ScriptWriter
    private let duration, encoder, flow, vocoder: Network
    private let vocabulary: [Unicode.Scalar: Int64]
    private var styles: [String: Style] = [:]

    /// - Parameters:
    ///   - models: the folder with the downloaded networks, see `ModelStore`.
    ///   - resources: the small files that ship inside the app.
    public init(models: URL, resources: URL) throws {
        self.resources = resources
        let threads = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        func network(_ file: ModelStore.File) throws -> Network {
            try Network(models.appendingPathComponent(file.name), threads: threads)
        }
        duration = try network(.duration)
        encoder = try network(.encoder)
        flow = try Network(models.appendingPathComponent(ModelStore.File.flow.name), threads: threads, inner: [Self.attention])
        vocoder = try network(.vocoder)
        scriptWriter = try ScriptWriter(models: models, resources: resources, threads: threads)

        struct Vocabulary: Decodable { let char_to_id: [String: Int64] }
        let vocab = try JSONDecoder().decode(
            Vocabulary.self, from: Data(contentsOf: resources.appendingPathComponent("vocab.json")))
        vocabulary = Dictionary(vocab.char_to_id.compactMap { k, v in
            k.unicodeScalars.count == 1 ? (k.unicodeScalars.first!, v) : nil
        }, uniquingKeysWith: { a, _ in a })
    }

    /// Works out how a passage is read. One that is too long to say in one breath becomes two.
    public func prepare(_ passage: Passage) throws -> [Script] {
        let script = try scriptWriter.script(passage)
        let words = passage.text.split(separator: " ")
        guard script.phonemes.unicodeScalars.count > Self.maxTokens, words.count > 1 else { return [script] }
        return try [words[..<(words.count / 2)], words[(words.count / 2)...]].flatMap {
            try prepare(Passage(text: $0.joined(separator: " "), language: passage.language))
        }
    }

    // MARK: Phonemes to sound

    /// Mono samples at `sampleRate`, and the second at which each part of the script starts. `speed` 1 is the natural
    /// pace of the voice.
    public func speak(_ script: Script, voice: String, speed: Double) throws -> (samples: [Float], starts: [Double]) {
        let language = script.language, style = try style(voice)
        let tag = "<\(language.rawValue)>", ending = "</\(language.rawValue)>"
        let ids = (tag + script.phonemes + ending).unicodeScalars.map { vocabulary[$0] ?? 0 }
        let n = ids.count
        let text = Network.Input.ints(ids, [1, n])
        let textMask = Network.Input.floats([Float](repeating: 1, count: n), [1, 1, n])
        let soundStyle = Network.Input.floats(style.sound, [1, 50, 256])

        let natural = try duration.run(
            ["text_ids": text, "style_dp": .floats(style.pace, [1, 8, 16]), "text_mask": textMask], outputs: ["duration"])
        let seconds = Double(natural[0].values[0]) / (speed * Double(style.speedScale[language.rawValue] ?? 1))
        guard seconds.isFinite, seconds > 0 else { return ([], []) }
        let meaning = try encoder.run(
            ["text_ids": text, "style_ttl": soundStyle, "text_mask": textMask], outputs: ["text_emb"])[0]

        // Start from noise and let the network turn it into speech in a few steps.
        let frames = max(1, (Int(seconds * Self.sampleRate) + Self.samplesPerFrame - 1) / Self.samplesPerFrame)
        let shape = [1, Self.channels, frames]
        var latent = Self.noise(Self.channels * frames)
        var path: [Int] = []
        for step in 0..<Self.steps {
            let looks = step == Self.attentionStep
            let result = try flow.run([
                "noisy_latent": .floats(latent, shape), "text_emb": .floats(meaning.values, meaning.shape),
                "style_ttl": soundStyle, "text_mask": textMask,
                "latent_mask": .floats([Float](repeating: 1, count: frames), [1, 1, frames]),
                "current_step": .floats([Float(step)], [1]), "total_step": .floats([Float(Self.steps)], [1]),
                "cfg_scale": .floats([Self.guidance], [1]),
            ], outputs: ["denoised_latent"] + (looks ? [Self.attention] : []))
            latent = result[0].values
            if looks, result[1].shape.count == 4, result[1].shape[2...] == [frames, n] {
                let from = Self.attentionHead * result[1].shape[1] * frames * n
                path = Alignment.path(Array(result[1].values[from..<(from + frames * n)]), frames: frames, tokens: n)
            }
        }
        let starts = script.parts.map { part in
            let token = tag.unicodeScalars.count + part.firstPhoneme
            return Double(path.firstIndex { $0 >= token } ?? frames) * Double(Self.samplesPerFrame) / Self.sampleRate
        }
        let wave = try vocoder.run(["latent": .floats(latent, shape)], outputs: ["waveform"])[0].values
        let peak = wave.reduce(Float(0)) { max($0, abs($1)) }
        return (peak > 0.95 ? wave.map { $0 * 0.95 / peak } : wave, starts)
    }

    private static func noise(_ count: Int) -> [Float] {
        (0..<count).map { _ in
            sqrt(-2 * log(Float.random(in: Float.leastNormalMagnitude..<1))) * cos(2 * .pi * Float.random(in: 0..<1))
        }
    }

    private func style(_ name: String) throws -> Style {
        if let style = styles[name] { return style }
        // The numbers are nested as deep as the tensor has dimensions.
        func flat(_ value: Any?) -> [Float] {
            if let number = value as? NSNumber { return [number.floatValue] }
            return (value as? [Any] ?? []).flatMap(flat)
        }
        let file = resources.appendingPathComponent("voices/\(name).json")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        let style = Style(sound: flat((json?["style_ttl"] as? [String: Any])?["data"]),
                          pace: flat((json?["style_dp"] as? [String: Any])?["data"]),
                          speedScale: (json?["speed_scale"] as? [String: NSNumber] ?? [:]).mapValues(\.floatValue))
        guard style.sound.count == 50 * 256, style.pace.count == 8 * 16 else {
            throw SpeechError("The voice \(name) is damaged")
        }
        styles[name] = style
        return style
    }

}
