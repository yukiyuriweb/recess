// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Recess",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "Recess",
            path: "Sources/Recess"
        )
    ]
)
