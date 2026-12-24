// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "cursoradmin",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "cursoradmin", targets: ["cursoradmin"])
    ],
    targets: [
        .target(
            name: "NotifyShim",
            path: "Sources/NotifyShim",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "cursoradmin",
            dependencies: ["NotifyShim"],
            resources: [
                .copy("Resources/cursoroutline.svg"),
                .copy("Resources/IBeam.svg"),
                .copy("Resources/lapsus.svg")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Foundation"),
                .linkedFramework("Security"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("SwiftUI")
            ]
        )
    ]
)
