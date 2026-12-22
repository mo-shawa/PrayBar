// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PrayBarCore",
    platforms: [.macOS("27.0")],
    products: [.library(name: "PrayBarCore", targets: ["PrayBarCore"])],
    dependencies: [
        .package(url: "https://github.com/batoulapps/adhan-swift.git", exact: "1.5.0")
    ],
    targets: [
        // The family's shared menu bar parts, prebuilt; see LICENSE and docs/maintaining.md. The Xcode
        // project links the same file directly, so Xcode doesn't embed an empty copy of the static framework.
        .binaryTarget(name: "BarKit", path: "Frameworks/BarKit.xcframework"),
        // Its family checks and offscreen helpers. Tests only; never linked into the app.
        .binaryTarget(name: "BarKitTesting", path: "Frameworks/BarKitTesting.xcframework"),
        .target(name: "PrayBarCore", dependencies: [.product(name: "Adhan", package: "adhan-swift")]),
        // Exercise the shipping adapters without an app host, real location or notification permission.
        .target(name: "PrayBarAppSupport", dependencies: ["PrayBarCore", "BarKit", .product(name: "Adhan", package: "adhan-swift")],
                path: "App", exclude: ["PrayBarApp.swift"]),
        .testTarget(name: "PrayBarCoreTests", dependencies: ["PrayBarCore", "PrayBarAppSupport", "BarKit", "BarKitTesting",
                                                            .product(name: "Adhan", package: "adhan-swift")])
    ]
)
