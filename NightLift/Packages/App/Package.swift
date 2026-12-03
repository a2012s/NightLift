// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "App",
    platforms: [.iOS("26.0")],
    products: [
        .library(name: "NightLiftApp", targets: ["NightLiftApp"])
    ],
    dependencies: [
        .package(path: "../Core"),
        .package(path: "../Capture"),
        .package(path: "../Render")
    ],
    targets: [
        .target(
            name: "NightLiftApp",
            dependencies: [
                .product(name: "Core", package: "Core"),
                .product(name: "Capture", package: "Capture"),
                .product(name: "Render", package: "Render")
            ],
            path: "Sources/NightLiftApp"
        )
    ]
)
