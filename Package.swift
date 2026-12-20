// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacStat",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "MacStatCore", targets: ["MacStatCore"]),
        .executable(name: "macstat-helper", targets: ["MacStatHelper"]),
        .executable(name: "MacStat", targets: ["MacStat"])
    ],
    targets: [
        .target(
            name: "CSMC",
            path: "Sources/CSMC",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "MacStatCore",
            dependencies: ["CSMC"],
            path: "Sources/MacStatCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Foundation"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "MacStatHelper",
            dependencies: ["CSMC"],
            path: "Sources/MacStatHelper",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Foundation")
            ]
        ),
        .executableTarget(
            name: "MacStat",
            dependencies: ["MacStatCore"],
            path: "Sources/MacStat",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("IOKit"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "MacStatTests",
            dependencies: ["MacStatCore"],
            path: "Tests/MacStatTests"
        )
    ]
)
