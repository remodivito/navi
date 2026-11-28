// swift-tools-version:5.10
import PackageDescription
import Foundation

// A `.dev-build` file next to this one (never committed; see .gitignore) turns
// on dev-only code: the History window then also keeps screenshots. Without
// it, as in any open-source build, that code isn't compiled in.
let devBuild = FileManager.default.fileExists(atPath: Context.packageDirectory + "/.dev-build")

let devDefines: [SwiftSetting] = devBuild ? [.define("SP_DEV_SCREENSHOTS")] : []

// Each platform resolves only the shell it can build.
#if os(macOS)
// Sparkle (MIT): the standard Mac updater, so beta users get fixes without re-downloading.
let shellDependencies: [Package.Dependency] = [
    .package(url: "https://github.com/sparkle-project/Sparkle", "2.9.6"..<"3.0.0"),
]
let shellProducts: [Product] = [
    .executable(name: "Navi", targets: ["NaviMac"]),
]
let shellTargets: [Target] = [
    // The Mac shell: windows, drawing, capture, hotkeys.
    .executableTarget(
        name: "NaviMac",
        dependencies: ["NaviCore", .product(name: "Sparkle", package: "Sparkle")],
        swiftSettings: devDefines,
        linkerSettings: [
            .linkedFramework("Carbon"),
            .linkedFramework("ScreenCaptureKit"),
        ]
    ),
]
#elseif os(Windows)
let shellDependencies: [Package.Dependency] = []
let shellProducts: [Product] = [
    .executable(name: "NaviWin", targets: ["NaviWin"]),
]
let shellTargets: [Target] = [
    // DirectComposition, Direct3D 11 and Direct2D behind a small C API: their
    // headers are C++ only, so Swift can't call them directly.
    .target(
        name: "NaviWinGfx",
        linkerSettings: [
            .linkedLibrary("d3d11"),
            .linkedLibrary("dxgi"),
            .linkedLibrary("d2d1"),
            .linkedLibrary("dcomp"),
            .linkedLibrary("dwmapi"),
        ]
    ),
    // The Windows shell: for now, a bare overlay on every screen.
    .executableTarget(
        name: "NaviWin",
        dependencies: ["NaviCore", "NaviWinGfx"],
        linkerSettings: [.linkedLibrary("user32")]
    ),
]
#else
let shellDependencies: [Package.Dependency] = []
let shellProducts: [Product] = []
let shellTargets: [Target] = []
#endif

let package = Package(
    name: "Navi",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "NaviCore", targets: ["NaviCore"]),
        .executable(name: "navi-core-check", targets: ["navi-core-check"]),
        .executable(name: "navi-replay", targets: ["navi-replay"]),
    ] + shellProducts,
    dependencies: shellDependencies,
    targets: [
        // The teaching logic, shared with a future Windows shell: Foundation only
        // (CGPoint and CGRect come with Foundation on every platform). No AppKit,
        // ScreenCaptureKit, Carbon or AVFoundation.
        .target(
            name: "NaviCore",
            swiftSettings: devDefines
        ),
        // The core's self-tests on their own, for any platform.
        .executableTarget(
            name: "navi-core-check",
            dependencies: ["NaviCore"]
        ),
        // Saved lessons replayed through the core, as a regression net for the teaching logic.
        .executableTarget(
            name: "navi-replay",
            dependencies: ["NaviCore"]
        ),
    ] + shellTargets
)
