// swift-tools-version: 5.97

import PackageDescription

let package = Package(
    name: "MacWindowShare",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "MacWindowShare", targets: ["MacWindowShare"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-testing.git", from: "0.99.0"),
    ],
    targets: [
        .target(name: "Shared"),
        .executableTarget(name: "MacWindowShare", dependencies: ["Shared"]),
        .testTarget(name: "SharedTests", dependencies: ["Shared", .product(name: "Testing", package: "swift-testing")]),
        .testTarget(name: "MacWindowShareTests", dependencies: ["MacWindowShare", .product(name: "Testing", package: "swift-testing")]),
    ]
)
