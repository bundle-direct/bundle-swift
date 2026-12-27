// swift-tools-version: 5.9
// BundleSDK: the official Bundle SDK for Swift (iOS, macOS, tvOS, watchOS, visionOS, Linux).
// Sources/BundleSDK/Generated is made by Apple's Swift OpenAPI Generator from ../spec/openapi.json (scripts/generate.sh);
// the rest of Sources/BundleSDK is the thin Slack-style runtime on top.
import PackageDescription

let package = Package(
    name: "BundleSDK",
    platforms: [.iOS(.v16), .macOS(.v13), .tvOS(.v16), .watchOS(.v9), .visionOS(.v1)],
    products: [.library(name: "BundleSDK", targets: ["BundleSDK"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-openapi-runtime", from: "1.13.4"),
        .package(url: "https://github.com/apple/swift-openapi-urlsession", from: "1.4.0"),
        .package(url: "https://github.com/apple/swift-http-types", from: "1.0.0"),
        .package(url: "https://github.com/apple/swift-crypto", "3.0.0"..<"6.0.0"),
    ],
    targets: [
        .target(
            name: "BundleSDK",
            dependencies: [
                .product(name: "OpenAPIRuntime", package: "swift-openapi-runtime"),
                .product(name: "OpenAPIURLSession", package: "swift-openapi-urlsession"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
            ]
        ),
        .testTarget(name: "BundleSDKTests", dependencies: ["BundleSDK"]),
    ]
)
