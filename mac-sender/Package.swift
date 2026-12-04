// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TVExtend",
    platforms: [.macOS(.v13)],
    targets: [
        // Objective-C wrapper around the private CGVirtualDisplay API.
        .target(
            name: "VirtualDisplayBridge",
            path: "Sources/VirtualDisplayBridge",
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-fobjc-arc"])],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("CoreGraphics"),
            ]
        ),
        .executableTarget(
            name: "TVExtend",
            dependencies: ["VirtualDisplayBridge"],
            path: "Sources/TVExtend",
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Network"),
            ]
        ),
    ]
)
