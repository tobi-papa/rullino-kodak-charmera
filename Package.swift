// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Rullino",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "RullinoCore", targets: ["RullinoCore"])],
    targets: [
        .target(name: "RullinoCore"),
        .executableTarget(name: "Rullino", dependencies: ["RullinoCore"]),
        .testTarget(name: "RullinoTests", dependencies: ["Rullino", "RullinoCore"]),
        .testTarget(name: "RullinoCoreTests", dependencies: ["RullinoCore"]),
    ]
)
