// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HeyDecryptWidget",
    platforms: [.iOS(.v16)],
    products: [
        .executable(name: "HeyDecryptWidget", targets: ["HeyDecryptWidget"])
    ],
    targets: [
        .executableTarget(
            name: "HeyDecryptWidget",
            path: "Sources/HeyDecryptWidget"
        )
    ]
)
