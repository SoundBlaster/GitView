// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "InteractiveGrid",
    platforms: [.iOS("26.0")],
    products: [.library(name: "InteractiveGrid", targets: ["InteractiveGrid"])],
    dependencies: [.package(path: "../WorkDomain")],
    targets: [
        .target(name: "InteractiveGrid", dependencies: [.product(name: "WorkDomain", package: "WorkDomain")]),
        .testTarget(name: "InteractiveGridTests", dependencies: ["InteractiveGrid"])
    ]
)
