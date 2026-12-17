// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OboloCompareBackups",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "obolo-compare-backups", targets: ["OboloCompareBackups"])
    ],
    dependencies: [
        .package(path: "../../Packages/Core")
    ],
    targets: [
        .executableTarget(
            name: "OboloCompareBackups",
            dependencies: [.product(name: "OboloCore", package: "Core")]
        ),
        .testTarget(
            name: "OboloCompareBackupsTests",
            dependencies: [.product(name: "OboloCore", package: "Core")]
        )
    ]
)
