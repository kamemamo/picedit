// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "PicEdit",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "PicEdit", path: "Sources/PicEdit")
    ]
)
