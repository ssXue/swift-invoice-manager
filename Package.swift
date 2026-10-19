// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "InvoiceManager",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "InvoiceManagerCore", targets: ["InvoiceManagerCore"]),
    ],
    targets: [
        .target(
            name: "InvoiceManagerCore",
            path: "Sources/InvoiceManagerCore"
        ),
        .testTarget(
            name: "InvoiceManagerCoreTests",
            dependencies: ["InvoiceManagerCore"],
            path: "Tests/InvoiceManagerCoreTests"
        ),
    ]
)
