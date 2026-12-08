// swift-tools-version:5.9
import PackageDescription

// The core module (session model, ssh command line and ZMODEM transfers)
// only needs Foundation, so it also builds and tests on Linux.
// The app itself needs AppKit/SwiftUI and is only declared on macOS.
var targets: [Target] = [
    .target(name: "LiteSSHCore"),
    .testTarget(name: "LiteSSHCoreTests", dependencies: ["LiteSSHCore"]),
]
var products: [Product] = [
    .library(name: "LiteSSHCore", targets: ["LiteSSHCore"]),
]
var dependencies: [Package.Dependency] = []

#if os(macOS)
dependencies.append(.package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.13.0"))
targets.append(
    .executableTarget(
        name: "LiteSSH",
        dependencies: [
            "LiteSSHCore",
            .product(name: "SwiftTerm", package: "SwiftTerm"),
        ]
    )
)
targets.append(
    .testTarget(
        name: "LiteSSHMacOSTests",
        dependencies: [
            "LiteSSHCore",
            .product(name: "SwiftTerm", package: "SwiftTerm"),
        ]
    )
)
products.append(.executable(name: "LiteSSH", targets: ["LiteSSH"]))
#endif

let package = Package(
    name: "LiteSSH",
    platforms: [.macOS(.v13)],
    products: products,
    dependencies: dependencies,
    targets: targets
)
