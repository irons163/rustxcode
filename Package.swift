// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RustXcode",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "RustXcode", targets: ["RustXcode"])
    ],
    targets: [
        .executableTarget(
            name: "RustXcode",
            path: "Sources/RustXcode"
        ),
        .testTarget(
            name: "RustXcodeTests",
            dependencies: ["RustXcode"],
            path: "Tests/RustXcodeTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
