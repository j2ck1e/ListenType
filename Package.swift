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
    .linkedFramework("Metal"),
    .linkedFramework("Foundation"),
    .linkedLibrary("c++"),
]

let package = Package(
    name: "ListenType",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "ListenType",
            path: "Sources/ListenType",
            exclude: [],
            cSettings: [.headerSearchPath("../../Vendor/include")],
            cxxSettings: [.headerSearchPath("../../Vendor/include")],
            linkerSettings: linkFlags
        )
    ],
    swiftLanguageModes: [.v5]
)
