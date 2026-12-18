// swift-tools-version: 6.0
import PackageDescription

// One package, one target per architecture module (docs/02 §4).
// The pure domain layer lives in the sibling `Domain` package and is the only
// shared dependency; no module depends on UI or system frameworks.
let package = Package(
    name: "OrcaDriveCore",
    platforms: [.macOS(.v12)],
    products: [
        .library(
            name: "OrcaDriveCore",
            targets: [
                "ApplicationServices",
                "CacheEngine",
                "CryptoEngine",
                "FileProviderAdapter",
                "IndexStore",
                "SecureStorage",
                "SharedContracts",
                "SyncEngine",
                "TelegramCore",
                "TransferEngine",
            ]
        )
    ],
    dependencies: [
        .package(name: "Domain", path: "../Domain"),
        // Pinned during the Phase 0 spike: TDLib 1.8.71, macOS slice contains
        // both x86_64 and arm64 (verified with lipo on 2026-12-17).
        .package(url: "https://github.com/Swiftgram/TDLibKit", exact: "1.5.2-tdlib-1.8.71-f10611ee"),
    ],
    targets: [
        .target(
            name: "TelegramCore",
            dependencies: [
                "SharedContracts",
                .product(name: "Domain", package: "Domain"),
                .product(name: "TDLibKit", package: "TDLibKit"),
            ]
        ),
        .target(name: "CryptoEngine", dependencies: [.product(name: "Domain", package: "Domain")]),
        .target(name: "CacheEngine", dependencies: [.product(name: "Domain", package: "Domain")]),
        .target(name: "IndexStore", dependencies: [.product(name: "Domain", package: "Domain")]),
        .target(name: "SecureStorage"),
        .target(name: "SharedContracts", dependencies: [.product(name: "Domain", package: "Domain")]),
        .target(
            name: "TransferEngine",
            dependencies: [
                "CryptoEngine",
                "TelegramCore",
                .product(name: "Domain", package: "Domain"),
            ]
        ),
        .target(name: "SyncEngine", dependencies: [.product(name: "Domain", package: "Domain")]),
        .target(
            name: "FileProviderAdapter",
            dependencies: [
                "ApplicationServices",
                "IndexStore",
                .product(name: "Domain", package: "Domain"),
            ]
        ),
        .target(
            name: "ApplicationServices",
            dependencies: [
                "CacheEngine",
                "CryptoEngine",
                "IndexStore",
                "SecureStorage",
                "SharedContracts",
                "TransferEngine",
                "TelegramCore",
                .product(name: "Domain", package: "Domain"),
            ]
        ),
        .testTarget(
            name: "OrcaDriveCoreTests",
            dependencies: [
                "ApplicationServices",
                "CacheEngine",
                "CryptoEngine",
                "FileProviderAdapter",
                "IndexStore",
                "SecureStorage",
                "SharedContracts",
                "SyncEngine",
                "TelegramCore",
                "TransferEngine",
                .product(name: "Domain", package: "Domain"),
                .product(name: "TDLibKit", package: "TDLibKit"),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
