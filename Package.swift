// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ClipLite",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "ClipLiteCore", targets: ["ClipLiteCore"]),
        .executable(name: "ClipLite", targets: ["ClipLite"]),
        .executable(name: "ClipLiteSelfTest", targets: ["ClipLiteSelfTest"])
    ],
    targets: [
        .target(
            name: "ClipLiteCore",
            path: "Sources/ClipLiteCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ImageIO"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .executableTarget(
            name: "ClipLite",
            dependencies: ["ClipLiteCore"],
            path: "Sources/ClipLite"
        ),
        .executableTarget(
            name: "ClipLiteSelfTest",
            dependencies: ["ClipLiteCore"],
            path: "Sources/ClipLiteSelfTest"
        )
    ]
)
