// swift-tools-version:6.0
import PackageDescription
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let vendorLib = "\(root)/Vendor/lib"

func vendorArchive(_ name: String) -> String { "\(vendorLib)/\(name)" }

var linkFlags: [LinkerSetting] = [
    .unsafeFlags([
        vendorArchive("libwhisper.a"),
        vendorArchive("libggml.a"),
        vendorArchive("libggml-base.a"),
        vendorArchive("libggml-cpu.a"),
        vendorArchive("libggml-metal.a"),
        vendorArchive("libtinyasr.a"),
    ]),
    .linkedFramework("Accelerate"),
    .linkedFramework("CoreAudio"),
    .linkedFramework("AudioToolbox"),
    .linkedFramework("Metal"),
    .linkedFramework("Foundation"),
    .linkedLibrary("c++"),
    .linkedLibrary("z"),
]

let package = Package(
    name: "ListenType",
    platforms: [.macOS(.v13)],
    targets: [
        .systemLibrary(
            name: "WhisperC",
            path: "Vendor/include"
        ),
        .systemLibrary(
            name: "TinyASRC",
            path: "Vendor/tinyasr-include"
        ),
        .target(
            name: "ListenTypeCore",
            dependencies: ["WhisperC", "TinyASRC"],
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
