// swift-tools-version:6.4
import PackageDescription

let package = Package(
    name: "Recess",
    platforms: [.macOS(.v27)],
    targets: [
        .executableTarget(
            name: "Recess",
            path: "Sources/Recess"
        )
    ]
)
