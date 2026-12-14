// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "S400Kit",
    platforms: [.iOS(.v17), .macCatalyst(.v17), .macOS(.v14)],
    products: [.library(name: "S400Kit", targets: ["S400Kit"])],
    targets: [
        .target(name: "S400Kit"),
        .testTarget(name: "S400KitTests", dependencies: ["S400Kit"]),
    ]
)
