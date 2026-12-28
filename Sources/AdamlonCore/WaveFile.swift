import Foundation

public enum WaveFile {
    /// A 16-bit mono WAV file of samples from -1 to 1, with silence after them.
    public static func data(_ samples: [Float], pause seconds: Double) -> Data {
        let sound = samples.map { Int16(max(-1, min(1, $0)) * 32767).littleEndian }
            + [Int16](repeating: 0, count: Int(seconds * Voice.sampleRate))
        let bytes = UInt32(sound.count * 2), rate = UInt32(Voice.sampleRate)
        var out = Data()
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) } }
        out.append(contentsOf: Array("RIFF".utf8)); add(36 + bytes)
        out.append(contentsOf: Array("WAVEfmt ".utf8)); add(UInt32(16)); add(UInt16(1)); add(UInt16(1))
        add(rate); add(rate * 2); add(UInt16(2)); add(UInt16(16))
        out.append(contentsOf: Array("data".utf8)); add(bytes)
        sound.withUnsafeBytes { out.append(contentsOf: $0) }
        return out
    }
}
