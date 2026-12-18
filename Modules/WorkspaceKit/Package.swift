// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "WorkspaceKit",
    platforms: [.iOS(.v15), .macOS(.v10_15)],
    products: [.library(name: "WorkspaceKit", targets: ["WorkspaceKit"])],
    targets: [
        .target(name: "WorkspaceKit"),
        .testTarget(name: "WorkspaceKitTests", dependencies: ["WorkspaceKit"])
    ]
)
