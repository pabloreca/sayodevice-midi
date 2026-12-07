// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "sayodevice-midi",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "SayoMidiCore"),
        .executableTarget(name: "sayodevice-midi", dependencies: ["SayoMidiCore"]),
        .testTarget(name: "SayoMidiCoreTests", dependencies: ["SayoMidiCore"]),
    ]
)
