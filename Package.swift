// swift-tools-version:6.0
import PackageDescription

// granular -- GPU falling sand spike.
//
// Build:  swift build            (headless, no Xcode project, no .xcodeproj)
// Bench:  .build/debug/granular --bench --scheme passthrough --size 4096 --steps 200
//
// Metal shaders in Sources/granular/Kernels/*.metal are compiled by the
// GranularMetalPlugin build-tool plugin (see Plugins/GranularMetalPlugin).
// A shader syntax error fails `swift build` with exit status 1.

let package = Package(
    name: "granular",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "granular", targets: ["granular"])
    ],
    targets: [
        // Header-only C target holding the ONE authoritative definition of the
        // GPU/CPU shared uniform struct and the material bit layout.
        // Imported by Swift, #included by every .metal file.
        .target(
            name: "GranularShaderTypes",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "granular",
            dependencies: ["GranularShaderTypes"],
            // Kernels/ is excluded from the Swift target's own build; the
            // plugin globs it directly and compiles it with `xcrun metal`.
            exclude: ["Kernels"],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            plugins: [.plugin(name: "GranularMetalPlugin")]
        ),
        .plugin(
            name: "GranularMetalPlugin",
            capability: .buildTool()
        ),
    ]
)
