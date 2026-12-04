// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SmapViewer",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "SmapViewer",
            path: "Sources"
        )
    ]
)
