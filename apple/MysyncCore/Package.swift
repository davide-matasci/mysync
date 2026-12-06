// swift-tools-version:5.9
import PackageDescription

// The mysync core for Apple platforms. The library inside the .xcframework and
// Sources/MysyncCore/Generated.swift are written by scripts/build-apple.sh;
// neither is kept in the repository.
let package = Package(
    name: "MysyncCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "MysyncCore", targets: ["MysyncCore"])],
    targets: [
        .binaryTarget(name: "MysyncCoreFFI", path: "MysyncCoreFFI.xcframework"),
        .target(
            name: "MysyncCore",
            dependencies: ["MysyncCoreFFI"],
            path: "Sources/MysyncCore",
            linkerSettings: [.linkedFramework("Security")]
        ),
        .testTarget(name: "MysyncCoreTests", dependencies: ["MysyncCore"], path: "Tests/MysyncCoreTests"),
    ]
)
