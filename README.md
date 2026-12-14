<img src="https://github.com/bundle-direct.png" alt="Bundle" width="64" height="64">

# BundleSDK (Swift)

The official Bundle SDK for Swift: iOS 16+, macOS 13+, tvOS, watchOS, visionOS and Linux. Guides: https://bundle.direct/developers/sdks

```swift
import BundleSDK

let bundle = BundleClient(token: ProcessInfo.processInfo.environment["BUNDLE_BOT_TOKEN"])
let sent = try await bundle.chat.postMessage(.init(channel: "C123", text: "Hello"))
```

- `BundleClient`: `bundle.chat.postMessage`, `bundle.conversations.history`, … (Sources/BundleSDK/Methods.swift), `paginate`.
- Retries (`RetryConfig`), `BundleAPIError` / `RateLimitedError` / `HTTPStatusError`.
- `RequestVerifier`, `OAuth`, `IncomingWebhook`, `respond(to:with:)`, `AgentClient` (with `listen` on Apple platforms).

## Install

Swift Package Manager, in `Package.swift`:

```swift
.package(url: "https://github.com/bundle-direct/bundle-swift", from: "0.1.0")
```

or in Xcode: File → Add Package Dependencies… → `https://github.com/bundle-direct/bundle-swift`, product `BundleSDK`.

`Sources/BundleSDK/Generated` is made by [Swift OpenAPI Generator](https://github.com/apple/swift-openapi-generator) from
Bundle's public OpenAPI spec. This repository is a release mirror; changes are made in Bundle's monorepo.

## License

MIT
