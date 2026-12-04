// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Apti",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "Apti", targets: ["Apti"])
    ],
    targets: [
        .target(
            name: "Apti",
            resources: [.copy("PrivacyInfo.xcprivacy")]
        ),
        .testTarget(name: "AptiTests", dependencies: ["Apti"])
    ]
)
