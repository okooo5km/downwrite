// swift-tools-version: 6.0
import PackageDescription

// DownwriteCore is pure Swift (Foundation + swift-markdown) so its logic can be
// built and tested on Linux CI as well as macOS. The app target is macOS-only.
var products: [Product] = [
    .library(name: "DownwriteCore", targets: ["DownwriteCore"]),
]

var targets: [Target] = [
    .target(
        name: "DownwriteCore",
        dependencies: [.product(name: "Markdown", package: "swift-markdown"), "DownwriteDiagrams"]
    ),
    .testTarget(name: "DownwriteCoreTests", dependencies: ["DownwriteCore"]),
    // Mermaid diagrams drawn in Swift: vendored beautiful-mermaid-swift and dagre-swift
    // (see Sources/DownwriteDiagrams/Vendor/*/VENDORED.md). Foundation only, builds on Linux.
    .target(
        name: "DownwriteDiagrams",
        exclude: [
            "Vendor/BeautifulMermaid/LICENSE",
            "Vendor/BeautifulMermaid/VENDORED.md",
            "Vendor/Dagre/LICENSE",
            "Vendor/Dagre/VENDORED.md",
        ]
    ),
    .testTarget(name: "DownwriteDiagramsTests", dependencies: ["DownwriteDiagrams", "DownwriteCore"]),
]

#if os(macOS)
products += [.executable(name: "Downwrite", targets: ["Downwrite"])]
targets += [
    // Vendored SwiftMath (Vendor/SwiftMath: UPSTREAM, PATCHES.md), macOS only and outside Sources/, so Linux never sees it.
    .target(name: "SwiftMath", path: "Vendor/SwiftMath/Sources"),
    .executableTarget(
        name: "Downwrite",
        dependencies: ["DownwriteCore", "SwiftMath"],
        resources: [.copy("Resources")]
    ),
    .testTarget(name: "DownwriteTests", dependencies: ["Downwrite", "DownwriteCore", "DownwriteDiagrams"]),
]
#endif

let package = Package(
    name: "Downwrite",
    platforms: [.macOS("26.0")],
    products: products,
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown.git", .upToNextMinor(from: "0.9.0")),
    ],
    targets: targets,
    swiftLanguageModes: [.v5]
)
