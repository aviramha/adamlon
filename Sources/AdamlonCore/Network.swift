import CNative
import Foundation

struct SpeechError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// One neural network, run by ONNX Runtime on the processor.
final class Network {
    enum Input {
        case floats([Float], [Int])
        case ints([Int64], [Int])
    }

    private let session: OpaquePointer
    private let name: String

    /// `inner` names values inside the network that `run` should also be able to return.
    init(_ file: URL, threads: Int, inner: [String] = []) throws {
        name = file.lastPathComponent
        var error: UnsafeMutablePointer<CChar>?
        let names = inner.map { strdup($0) }
        defer { names.forEach { free($0) } }
        guard let session = kt_session_open(file.path, Int32(threads), names.map { UnsafePointer($0!) },
                                            Int32(names.count), &error) else {
            defer { kt_free(error) }
            throw SpeechError("Could not load \(name): \(error.map { String(cString: $0) } ?? "unknown error")")
        }
        self.session = session
    }

    deinit { kt_session_close(session) }

    func metadata(_ key: String) -> String? {
        guard let value = kt_session_metadata(session, key) else { return nil }
        defer { kt_free(value) }
        return String(cString: value)
    }

    /// Runs the network and returns each named output with its shape.
    func run(_ inputs: [String: Input], outputs: [String]) throws -> [(values: [Float], shape: [Int])] {
        // Everything C reads is copied to memory that stays in place until the call returns.
        var cleanup: [() -> Void] = []
        defer { cleanup.forEach { $0() } }
        func hold<T>(_ values: [T]) -> UnsafePointer<T> {
            let memory = UnsafeMutablePointer<T>.allocate(capacity: max(values.count, 1))
            memory.initialize(from: values, count: values.count)
            cleanup.append { memory.deallocate() }
            return UnsafePointer(memory)
        }
        func hold(_ string: String) -> UnsafePointer<CChar> { hold(Array(string.utf8CString)) }

        let tensors = inputs.map { name, input -> KTTensor in
            switch input {
            case .floats(let data, let shape):
                precondition(data.count == shape.reduce(1, *))
                return KTTensor(name: hold(name), isInt64: false, data: UnsafeRawPointer(hold(data)),
                                shape: hold(shape.map(Int64.init)), rank: Int32(shape.count))
            case .ints(let data, let shape):
                precondition(data.count == shape.reduce(1, *))
                return KTTensor(name: hold(name), isInt64: true, data: UnsafeRawPointer(hold(data)),
                                shape: hold(shape.map(Int64.init)), rank: Int32(shape.count))
            }
        }
        var results = [KTOutput](repeating: KTOutput(), count: outputs.count)
        var error: UnsafeMutablePointer<CChar>?
        guard kt_session_run(session, tensors, Int32(tensors.count), outputs.map { hold($0) }, &results,
                             Int32(outputs.count), &error) else {
            defer { kt_free(error) }
            throw SpeechError("\(name) failed: \(error.map { String(cString: $0) } ?? "unknown error")")
        }
        return results.map { result in
            defer { kt_free(result.data) }
            let shape = withUnsafeBytes(of: result.shape) { Array($0.bindMemory(to: Int64.self)) }
            return (Array(UnsafeBufferPointer(start: result.data, count: Int(result.count))),
                    shape.prefix(Int(result.rank)).map(Int.init))
        }
    }
}
