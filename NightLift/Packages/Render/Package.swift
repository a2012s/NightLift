// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Render",
    platforms: [.iOS("26.0")],
    products: [
        .library(name: "Render", targets: ["Render"])
    ],
    dependencies: [
        .package(path: "../Core")
    ],
    targets: [
        .target(
            name: "Render",
            dependencies: [
                .product(name: "Core", package: "Core")
            ],
            path: "Sources/Render"
        ),
        .testTarget(
            name: "RenderTests",
            dependencies: [
                "Render",
                .product(name: "Core", package: "Core")
            ],
            path: "Tests/RenderTests"
        )
    ]
)
