// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "procon2",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "procon2",
            path: "Sources/procon2",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("IOUSBHost"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("Network"),
            ]
        )
    ]
)
