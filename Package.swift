// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SwiftLogi",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SwiftLogiCore", targets: ["SwiftLogiCore"]),
        .executable(name: "SwiftLogi", targets: ["SwiftLogi"])
    ],
    targets: [
        .target(name: "SwiftLogiCore", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(name: "SwiftLogi", dependencies: ["SwiftLogiCore"]),
        .testTarget(name: "SwiftLogiCoreTests", dependencies: ["SwiftLogiCore"])
    ]
)
