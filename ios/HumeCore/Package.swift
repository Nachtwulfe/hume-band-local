// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HumeCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "HumeCore", targets: ["HumeCore"]),
    ],
    targets: [
        .target(
            name: "HumeCore",
            path: "Sources/HumeCore"
        ),
        .testTarget(
            name: "HumeCoreTests",
            dependencies: ["HumeCore"],
            path: "Tests/HumeCoreTests"
        ),
    ]
)