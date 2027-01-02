// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HeyDecryptShare",
    platforms: [.iOS(.v16)],
    products: [
        .executable(name: "HeyDecryptShare", targets: ["HeyDecryptShare"])
    ],
    targets: [
        .executableTarget(
            name: "HeyDecryptShare",
            path: "Sources/HeyDecryptShare",
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])
            ]
        )
    ]
)
