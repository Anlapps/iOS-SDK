// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Apti",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "Apti", targets: ["Apti"]),
        .library(name: "AptiUI", targets: ["AptiUI"])
    ],
    targets: [
        .target(
            name: "Apti",
            resources: [.copy("PrivacyInfo.xcprivacy")]
        ),
        .target(name: "AptiUI", dependencies: ["Apti"]),
        .testTarget(
            name: "AptiTests",
            dependencies: ["Apti"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "AptiUITests",
            dependencies: ["Apti", "AptiUI"],
            resources: [.copy("Fixtures")]
        )
    ]
)
