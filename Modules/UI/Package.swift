// swift-tools-version: 6.2

import PackageDescription

/// The LGPL FFmpeg that AudioEngine links (AudioEngine/Package.swift, ADR-096).
/// This package loads the CFFmpeg module through AudioEngine, and unsafeFlags
/// do not cross package boundaries, so it names the same headers. Never point
/// this at /opt/homebrew/include: that is Homebrew's GPL FFmpeg.
let ffmpegPrefix = Context.environment["FFMPEG_PREFIX"]
    ?? "\(Context.packageDirectory)/../../build/ffmpeg-lgpl"

let package = Package(
    name: "UI",
    // Required so SwiftPM treats Resources/Localizable.xcstrings as a localization
    // resource and extracts/compiles strings for the module bundle (#314). Without
    // it the catalog ships but the module's own LocalizedStringKey lookups can't
    // resolve against it.
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .library(name: "UI", targets: ["UI"]),
    ],
    dependencies: [
        .package(path: "../Observability"),
        .package(path: "../Persistence"),
        .package(path: "../AudioEngine"),
        .package(path: "../Playback"),
        .package(path: "../Library"),
        .package(path: "../Acoustics"),
        .package(path: "../Scrobble"),
        .package(path: "../Subsonic"),
        .package(path: "../Jellyfin"),
        .package(
            url: "https://github.com/MathieuDubart/swiftsonic.git",
            from: "0.10.0"
        ),
        .package(
            url: "https://github.com/pointfreeco/swift-snapshot-testing",
            from: "1.19.7"
        ),
    ],
    targets: [
        .target(
            name: "UI",
            dependencies: [
                .product(name: "Observability", package: "Observability"),
                .product(name: "Persistence", package: "Persistence"),
                .product(name: "AudioEngine", package: "AudioEngine"),
                .product(name: "Playback", package: "Playback"),
                .product(name: "Library", package: "Library"),
                .product(name: "Acoustics", package: "Acoustics"),
                .product(name: "Scrobble", package: "Scrobble"),
                .product(name: "Subsonic", package: "Subsonic"),
                .product(name: "Jellyfin", package: "Jellyfin"),
                .product(name: "SwiftSonic", package: "swiftsonic"),
            ],
            resources: [
                // Process the string catalog for localization, but copy the
                // shader sources verbatim: MetalShaderLibrary compiles them at
                // runtime from source, so they must ship as .metal text, not be
                // pre-compiled into a metallib (which .process would do and which
                // swift test cannot then load by resource name).
                .process("Resources/Localizable.xcstrings"),
                .copy("Resources/Shaders"),
            ],
            swiftSettings: [
                // SwiftUI on macOS 15 runs some view closures (layout and
                // container content) off the main thread, and the Swift 6
                // runtime isolation check traps on a main-actor closure there.
                // Drop that one runtime check. Compile-time checking stays.
                .unsafeFlags(["-Xfrontend", "-disable-dynamic-actor-isolation"]),
                .enableExperimentalFeature("StrictConcurrency"),
                .unsafeFlags(["-Xcc", "-I\(ffmpegPrefix)/include"]),
            ],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("WebKit"),
            ]
        ),
        // Test-host process defaults. The constructor catches SIGPIPE before any
        // test runs so a stray write to a closed pipe or socket surfaces as
        // EPIPE in that test instead of killing the whole Swift Testing process.
        .target(
            name: "UITestSupport",
            path: "Tests/UITestSupport",
            publicHeadersPath: "include"
        ),
        .testTarget(
            name: "UITests",
            dependencies: [
                "UITestSupport",
                "UI",
                .product(name: "AudioEngine", package: "AudioEngine"),
                .product(name: "Persistence", package: "Persistence"),
                .product(name: "Library", package: "Library"),
                .product(name: "Subsonic", package: "Subsonic"),
                .product(name: "Jellyfin", package: "Jellyfin"),
                .product(name: "SwiftSonic", package: "swiftsonic"),
                .product(name: "SnapshotTesting", package: "swift-snapshot-testing"),
            ],
            // The reference images are read by SnapshotTesting from the source
            // tree via #filePath, not from the bundle; without this SwiftPM
            // warns about 181 unhandled files on every build (#458).
            exclude: ["SnapshotTests/__Snapshots__"],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency"),
                .unsafeFlags(["-Xcc", "-I\(ffmpegPrefix)/include"]),
            ]
        ),
    ]
)
