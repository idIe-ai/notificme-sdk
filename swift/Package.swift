// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "NotificMe",
    platforms: [.iOS(.v16), .macOS(.v13), .watchOS(.v9)],
    products: [
        .library(name: "NotificMe", targets: ["NotificMe"]),
    ],
    targets: [
        .target(name: "NotificMe"),
        .testTarget(name: "NotificMeTests", dependencies: ["NotificMe"]),
    ]
)
