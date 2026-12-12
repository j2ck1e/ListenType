// swift-tools-version:6.0
import PackageDescription
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let vendorLib = "\(root)/Vendor/lib"

func whisperArchive(_ name: String) -> String { "\(vendorLib)/\(name)" }

var linkFlags: [LinkerSetting] = [
    .unsafeFlags([
        whisperArchive("libwhisper.a"),
        whisperArchive("libggml.a"),
        whisperArchive("libggml-base.a"),
        whisperArchive("libggml-cpu.a"),
        whisperArchive("libggml-metal.a"),
    ]),
    .linkedFramework("Accelerate"),
    .linkedFramework("CoreAudio"),
    .linkedFramework("AudioToolbox"),
    .linkedFramework("Metal"),
    .linkedFramework("Foundation"),
    .linkedLibrary("c++"),
]

let package = Package(
    name: "ListenType",
    platforms: [.macOS(.v13)],
    targets: [
        .systemLibrary(
            name: "WhisperC",
            path: "Vendor/include"
        ),
        .target(
            name: "ListenTypeCore",
            dependencies: ["WhisperC"],
            path: "Sources/ListenTypeCore",
            linkerSettings: linkFlags
        ),
        .executableTarget(
            name: "ListenType",
            dependencies: ["ListenTypeCore"],
            path: "Sources/ListenType"
        ),
        .testTarget(
            name: "ListenTypeTests",
            dependencies: ["ListenTypeCore"],
            path: "Tests/ListenTypeTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
