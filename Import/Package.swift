// swift-tools-version: 6.0
import PackageDescription

// Platform-independent subscription Import engine shared by the macOS and iOS apps:
// read-only IMAP email scanning, MIME & receipt parsing, CSV/PDF bank statements,
// Vision OCR fallback, on-device FoundationModels extraction, SubscriptionLedger,
// ServiceCatalog, and the MailImport coordinator.
let package = Package(
    name: "OboloImport",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "OboloImport", targets: ["OboloImport"])
    ],
    dependencies: [
        .package(path: "../Core"),
        .package(url: "https://github.com/apple/swift-nio-imap", exact: "0.5.0"),
        .package(url: "https://github.com/apple/swift-nio-transport-services", exact: "1.28.0"),
    ],
    targets: [
        .target(
            name: "OboloImport",
            dependencies: [
                .product(name: "OboloCore", package: "Core"),
                .product(name: "NIOIMAP", package: "swift-nio-imap"),
                .product(name: "NIOTransportServices", package: "swift-nio-transport-services"),
            ],
            resources: [
                .process("Catalog/Services.json")
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "OboloImportTests",
            dependencies: [
                "OboloImport",
                .product(name: "OboloCore", package: "Core"),
                .product(name: "NIOIMAP", package: "swift-nio-imap"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
