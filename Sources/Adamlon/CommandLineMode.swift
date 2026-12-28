import Foundation
import ImageIO
import AdamlonCore

/// Runs the parts of the app without its interface, to check them:
///   Adamlon --read picture.png [pixels per point]
///   Adamlon --speak "text" out.wav [voice]
///   Adamlon --download folder
enum CommandLineMode {
    static func run(_ arguments: [String]) -> Int32? {
        guard arguments.count > 2, ["--read", "--speak", "--download"].contains(arguments[1]) else { return nil }
        do {
            let start = Date()
            func time() -> String { String(format: "%.2f s", Date().timeIntervalSince(start)) }
            if arguments[1] == "--download" {
                let store = ModelStore(folder: URL(fileURLWithPath: arguments[2]))
                let done = DispatchSemaphore(value: 0)
                nonisolated(unsafe) var failure: Error?
                nonisolated(unsafe) var reports = 0
                Task.detached {
                    do { try await store.download { _ in reports += 1 } } catch { failure = error }
                    done.signal()
                }
                done.wait()
                if let failure { throw failure }
                print("complete: \(store.isComplete), \(reports) progress reports, \(time())")
            } else if arguments[1] == "--read" {
                guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: arguments[2]) as CFURL, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { print("Not a picture"); return 1 }
                let scale = arguments.count > 3 ? Double(arguments[3]) ?? 2 : 2
                let reader = try TextReader(resources: AppFiles.resources)
                print(reader.read(image, scale: scale))
                FileHandle.standardError.write(Data("read in \(time())\n".utf8))
            } else {
                guard arguments.count > 3 else { print("Where should the sound go?"); return 1 }
                let voice = try Voice(models: ModelStore().folder, resources: AppFiles.resources)
                print("loaded after \(time())")
                var samples: [Float] = []
                for script in try SpokenText.passages(arguments[2]).flatMap({ try voice.prepare($0) }) {
                    print("\(time()) [\(script.language.rawValue)] \(script.text)")
                    let before = Double(samples.count) / Voice.sampleRate
                    let sound = try voice.speak(script, voice: arguments.count > 4 ? arguments[4] : "noa", speed: 1)
                    let letters = Array(script.text)
                    print(zip(script.parts, sound.starts).map { part, start in
                        String(format: "%.2f ", before + start) + String(letters[part.letters])
                    }.joined(separator: " | "))
                    samples += sound.samples
                    samples += [Float](repeating: 0, count: Int(Voice.sampleRate / 10))
                }
                print(time())
                try WaveFile.data(samples, pause: 0).write(to: URL(fileURLWithPath: arguments[3]))
                print(String(format: "%.1f s of sound", Double(samples.count) / Voice.sampleRate))
            }
            return 0
        } catch {
            print(error.localizedDescription)
            return 1
        }
    }
}

enum AppFiles {
    /// Inside the app, or in Vendor/ when run straight from the build folder.
    static let resources: URL = {
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("speech")
        if let bundled, FileManager.default.fileExists(atPath: bundled.path) { return bundled }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Vendor/resources")
    }()
}
