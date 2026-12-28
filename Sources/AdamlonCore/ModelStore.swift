import CryptoKit
import Foundation

/// The networks, downloaded once into Application Support.
public final class ModelStore: NSObject, @unchecked Sendable {
    public struct File: Sendable {
        public let name: String
        let url: URL
        let size: Int64
        let sha256: String

        init(_ name: String, _ path: String, _ size: Int64, _ sha256: String) {
            self.name = name
            url = URL(string: path.hasPrefix("https:") ? path : "https://huggingface.co/\(path)")!
            self.size = size
            self.sha256 = sha256
        }

        // Pinned versions: a voice only works with the exact model it was made for.
        private static let blue = "notmax123/BlueV3-onnx/resolve/e9fbcd90b01e0f265c176ce00533bb14fc329944/onnx/"
        static let duration = File("duration_predictor_style.onnx", blue + "duration_predictor_style.onnx", 1_524_267,
                                   "46197a2c10f06e151adc6dd109082889e6aaf903c46ce25d798eebaa7b07e313")
        static let encoder = File("text_encoder.onnx", blue + "text_encoder.onnx", 27_951_369,
                                  "9dd84651a48048dce980d9d54c11fd3c04170602fb4f9e66957c08eeee2e55ba")
        static let flow = File("vector_estimator.int8.onnx", blue + "vector_estimator.int8.onnx", 66_080_072,
                               "0f9ac63e1e501a1b4996d508b2c3b1aeb5d4ff4b4e91aa5e46fdbe9dc967f61e")
        static let vocoder = File("vocoder.onnx", blue + "vocoder.onnx", 101_428_551,
                                  "054a700e9ef17d43de203212dca335fa2cd000cd9ca7701df49fcc544b49ccbe")
        static let hebrew = File("kolai-nikud-v10c-int8.onnx", "kolai-he/KolAI-Nikud/resolve/"
                                 + "9002cd55d701e66c402f33cb1cb584688f35318b/kolai-nikud-v10c-int8.onnx", 311_616_910,
                                 "55438b808b41f4105ed36e5f53b6923e7a95bbd09647f20faaa3e5e74e36923b")
        static let vowels = File("dicta-1.0.int8.onnx", "https://github.com/thewh1teagle/dicta-onnx/releases/download/"
                                 + "model-files-v1.0/dicta-1.0.int8.onnx", 307_492_637,
                                 "7cce394d6fce84d41fa37cc791e734aff3cb79ee44f2dec616d6cb1c6aa8a74d")
        static let all = [duration, encoder, flow, vocoder, hebrew, vowels]
    }

    public let folder: URL
    public static let totalSize = File.all.reduce(0) { $0 + $1.size }

    public init(folder: URL? = nil) {
        self.folder = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Adamlon/models")
    }

    /// Whether every file is here. A file only gets its final name once its checksum was right.
    public var isComplete: Bool { File.all.allSatisfy(has) }

    private func has(_ file: File) -> Bool {
        let path = folder.appendingPathComponent(file.name).path
        return (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) == file.size
    }

    /// Downloads what is missing. `progress` gets 0...1, on any thread.
    public func download(progress: @escaping @Sendable (Double) -> Void) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var done: Int64 = 0
        for file in File.all {
            if !has(file) {
                let before = done
                let watcher = Watcher { progress(Double(before + $0) / Double(Self.totalSize)) }
                let (temporary, response) = try await URLSession.shared.download(from: file.url, delegate: watcher)
                defer { try? FileManager.default.removeItem(at: temporary) }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw SpeechError("The server refused \(file.name). Please try again later.")
                }
                guard try Self.sha256(temporary) == file.sha256 else {
                    throw SpeechError("\(file.name) arrived damaged. Please try again.")
                }
                let place = folder.appendingPathComponent(file.name)
                try? FileManager.default.removeItem(at: place)
                try FileManager.default.moveItem(at: temporary, to: place)
            }
            done += file.size
            progress(Double(done) / Double(Self.totalSize))
        }
    }

    private static func sha256(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 4 << 20), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private final class Watcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let report: @Sendable (Int64) -> Void
        private var observation: NSKeyValueObservation?

        init(report: @escaping @Sendable (Int64) -> Void) { self.report = report }

        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            observation = task.observe(\.countOfBytesReceived) { [report] task, _ in report(task.countOfBytesReceived) }
        }
    }
}
