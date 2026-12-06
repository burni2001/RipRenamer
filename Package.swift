// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "RipRenamer",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "RipRenamer", targets: ["RipRenamer"]),
        .library(name: "RipRenamerCore", targets: ["RipRenamerCore"])
    ],
    targets: [
        .target(
            name: "RipRenamerCore",
            path: "Sources/RipRenamerCore"
        ),
        .executableTarget(
            name: "RipRenamer",
            dependencies: ["RipRenamerCore"],
            path: "Sources/RipRenamer"
        ),
        .executableTarget(
            name: "ripmatch",
            dependencies: ["RipRenamerCore"],
            path: "Sources/ripmatch"
        ),
        .testTarget(
            name: "RipRenamerCoreTests",
            dependencies: ["RipRenamerCore"],
            path: "Tests/RipRenamerCoreTests",
            resources: [.copy("Fixtures")]
        )
    ],
    swiftLanguageModes: [.v5]
)
