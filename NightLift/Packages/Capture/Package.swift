// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Capture",
    platforms: [.iOS("26.0")],
    products: [
        .library(name: "Capture", targets: ["Capture"])
    ],
    dependencies: [
        .package(path: "../Core")
    ],
    targets: [
        .target(
            name: "Capture",
            dependencies: [
                .product(name: "Core", package: "Core")
            ],
            path: "Sources/Capture"
        ),
        .testTarget(
            name: "CaptureTests",
            dependencies: [
                "Capture",
                .product(name: "Core", package: "Core")
            ],
            path: "Tests/CaptureTests"
        )
    ]
)
