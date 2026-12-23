// swift-tools-version: 6.4
import PackageDescription

// The control API, with no UI: its types, the state a client keeps, and the
// HTTP-over-Unix-socket client. The app is the Xcode project beside this folder.
let settings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("ImmutableWeakCaptures"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
]

let package = Package(
    name: "ReflectorKit",
    platforms: [.macOS(.v27)],
    products: [
        .library(name: "ReflectorKit", targets: ["ReflectorKit"]),
        .library(name: "ReflectorMock", targets: ["ReflectorMock"]),
        .executable(name: "mock-reflector", targets: ["mock-reflector"]),
    ],
    targets: [
        .target(name: "ReflectorKit", swiftSettings: settings),
        // A stand-in for a reflector, for the tests and for running the app with none.
        .target(name: "ReflectorMock", swiftSettings: settings),
        .executableTarget(name: "mock-reflector", dependencies: ["ReflectorMock"], swiftSettings: settings),
        .testTarget(
            name: "ReflectorKitTests", dependencies: ["ReflectorKit", "ReflectorMock"], swiftSettings: settings),
    ]
)
