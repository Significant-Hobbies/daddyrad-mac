// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "daddyrad",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "daddyrad", targets: ["daddyrad"])],
    dependencies: [
        .package(path: "Modules/storagedaddy"),
        .package(path: "Modules/performancedaddy"),
        .package(path: "Modules/contextdaddy"),
        .package(path: "Modules/browserdaddy"),
    ],
    targets: [
        .executableTarget(name: "daddyrad", dependencies: [
            .product(name: "StorageWorkspaceKit", package: "storagedaddy"),
            .product(name: "PerformanceWorkspaceKit", package: "performancedaddy"),
            .product(name: "ContextWorkspaceKit", package: "contextdaddy"),
            .product(name: "BrowserWorkspaceKit", package: "browserdaddy"),
        ], resources: [.process("Resources")], linkerSettings: [
            .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
        ]),
        .testTarget(name: "DaddyradNavigationTests", dependencies: [
            "daddyrad",
            .product(name: "PerformanceWorkspaceKit", package: "performancedaddy"),
            .product(name: "ContextWorkspaceKit", package: "contextdaddy"),
        ], linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@loader_path/../../.."])]),
    ]
)
