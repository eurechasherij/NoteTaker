// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "NoteTaker",
    platforms: [.macOS("26.0")],
    targets: [
        .systemLibrary(name: "CWhisper", path: "Sources/CWhisper", pkgConfig: "whisper"),
        .executableTarget(
            name: "NoteTaker", dependencies: ["CWhisper"], path: "Sources/NoteTaker",
            // whisper.h includes ggml.h; Homebrew keeps ggml in its own formula.
            swiftSettings: [.unsafeFlags(["-Xcc", "-I/opt/homebrew/opt/ggml/include"])],
            linkerSettings: [.unsafeFlags(["-L/opt/homebrew/opt/ggml/lib"])]
        ),
    ],
    swiftLanguageModes: [.v5]
)
