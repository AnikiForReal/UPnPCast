// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "UPnPCast",
    platforms: [.macOS(.v12)],
    targets: [
        .target(name: "UPnPCastCore", path: "Sources/UPnPCastCore"),
        .executableTarget(name: "UPnPCast", dependencies: ["UPnPCastCore"], path: "Sources/UPnPCast"),
        .testTarget(name: "UPnPCastTests", dependencies: ["UPnPCastCore"], path: "Tests/UPnPCastTests"),
    ]
)