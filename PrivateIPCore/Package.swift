// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PrivateIPCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "PrivateIPCore", targets: ["PrivateIPCore"])],
    targets: [
        .target(name: "PrivateIPCore"),
        .testTarget(name: "PrivateIPCoreTests", dependencies: ["PrivateIPCore"]),
    ]
)
