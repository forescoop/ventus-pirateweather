// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "VentusPirateWeather",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
        .tvOS(.v26),
        .visionOS(.v26),
        .watchOS(.v26)
    ],
    products: [
        .library(name: "VentusPirateWeather", targets: ["VentusPirateWeather"]),
    ],
    dependencies: [
        .package(url: "https://github.com/forescoop/ventus-core.git", branch: "dev"),
    ],
    targets: [
        .target(
            name: "VentusPirateWeather",
            dependencies: [.product(name: "Ventus", package: "ventus-core")],
            path: "Sources/VentusPirateWeather",
            resources: [.process("Resources")]),
        .testTarget(
            name: "VentusPirateWeatherTests",
            dependencies: ["VentusPirateWeather", .product(name: "Ventus", package: "ventus-core")],
            path: "Tests/VentusPirateWeatherTests"),
    ]
)
