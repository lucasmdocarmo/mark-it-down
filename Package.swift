// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MarkITDown",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "MarkITDownCore"),
        .executableTarget(name: "MarkITDown", dependencies: ["MarkITDownCore"]),
        .testTarget(name: "MarkITDownCoreTests", dependencies: ["MarkITDownCore"]),
        .testTarget(name: "MarkITDownTests", dependencies: ["MarkITDown"]),
    ]
)
