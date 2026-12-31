// swift-tools-version: 6.0
import Foundation
import PackageDescription

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let vendor = "\(root)/Vendor"

let package = Package(
    name: "HeyDecrypt",
    platforms: [.iOS(.v16)],
    products: [
        .library(name: "HeyDecrypt", targets: ["HeyDecrypt"])
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.19"),
        .package(path: "Vendor/AppleAuth")
    ],
    targets: [
        .target(
            name: "CEngine",
            path: "Sources/CEngine",
            publicHeadersPath: "include"
        ),
        .target(
            name: "CFairPlay",
            path: "Sources/CFairPlay",
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include"),
                .unsafeFlags(["-Wno-unused-function", "-Wno-unused-variable"])
            ]
        ),
        .target(
            name: "CHotd0g",
            path: "Sources/CHotd0g",
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include"),
                .unsafeFlags(["-fobjc-arc", "-Wno-unused-function", "-Wno-unused-variable", "-Wno-deprecated-declarations"])
            ]
        ),
        .target(
            name: "HeyDecrypt",
            dependencies: [
                "CEngine",
                "CFairPlay",
                "CHotd0g",
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
                .product(name: "AppleAuth", package: "AppleAuth")
            ],
            path: "Sources/HeyDecrypt",
            linkerSettings: [
                .unsafeFlags([
                    "-L\(vendor)",
                    "-Xlinker", "-force_load", "-Xlinker", "\(vendor)/libheydecrypt_engine.a",
                    "-Xlinker", "-force_load", "-Xlinker", "\(vendor)/libunicorn.a",
                    "-Xlinker", "-export_dynamic",
                    "-lresolv", "-liconv", "-lz", "-lc++",
                    "-framework", "Security",
                    "-framework", "CoreFoundation"
                ])
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
