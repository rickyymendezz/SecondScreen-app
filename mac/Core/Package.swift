// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SecondScreenCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "SecondScreenCore", targets: ["SecondScreenCore"])],
    targets: [
        .target(name: "SecondScreenCore"),
        .testTarget(name: "SecondScreenCoreTests", dependencies: ["SecondScreenCore"]),
    ]
)
