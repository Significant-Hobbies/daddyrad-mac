// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "daddyrad",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "daddyrad", targets: ["daddyrad"])],
    dependencies: [
        .package(url: "https://github.com/sass-maker/app-health", exact: "0.1.0"),
        .package(url: "https://github.com/sass-maker/ui-library", revision: "a55d1da212a8c5441f842906509984d27c35f881"),
        .package(path: "Modules/storagedaddy"),
        .package(path: "Modules/performancedaddy"),
        .package(path: "Modules/contextdaddy"),
        .package(path: "Modules/browserdaddy"),
    ],
    targets: [
        .executableTarget(name: "daddyrad", dependencies: [
            .product(name: "AppHealth", package: "app-health"),
            .product(name: "SaaSMakerUI", package: "ui-library"),
            .product(name: "StorageWorkspaceKit", package: "storagedaddy"),
            .product(name: "PerformanceWorkspaceKit", package: "performancedaddy"),
            .product(name: "ContextWorkspaceKit", package: "contextdaddy"),
            .product(name: "BrowserWorkspaceKit", package: "browserdaddy"),
        ], resources: [.process("Resources")], linkerSettings: [
            .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
        ]),
        .testTarget(name: "DaddyradNavigationTests", dependencies: [
            "daddyrad",
            .product(name: "AppHealth", package: "app-health"),
            .product(name: "PerformanceWorkspaceKit", package: "performancedaddy"),
            .product(name: "ContextWorkspaceKit", package: "contextdaddy"),
        ], linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@loader_path/../../.."])]),
    ]
)
