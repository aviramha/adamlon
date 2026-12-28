// swift-tools-version:5.10
import PackageDescription

let vendor = Context.packageDirectory + "/Vendor"

let package = Package(
    name: "Adamlon",
    platforms: [.macOS(.v14)],
    targets: [
        // A small C interface over ONNX Runtime, Tesseract and the Rust text library.
        .target(
            name: "CNative",
            cxxSettings: [.unsafeFlags(["-I\(vendor)/include", "-I\(vendor)/include/onnxruntime"])],
            linkerSettings: [
                .unsafeFlags(["-L\(vendor)/lib"]),
                .linkedLibrary("tesseract"), .linkedLibrary("leptonica"), .linkedLibrary("adamlon_text"),
                .linkedLibrary("onnxruntime"), .linkedLibrary("c++"),
            ]),
        // Reading the screen's text and turning text into sound. No interface.
        .target(name: "AdamlonCore", dependencies: ["CNative"]),
        .executableTarget(
            name: "Adamlon", dependencies: ["AdamlonCore"],
            linkerSettings: [.unsafeFlags([
                "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                "-Xlinker", "-rpath", "-Xlinker", "\(vendor)/lib",
            ])]),
        .testTarget(
            name: "AdamlonCoreTests", dependencies: ["AdamlonCore"],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "\(vendor)/lib"])]),
    ],
    cxxLanguageStandard: .cxx17
)
